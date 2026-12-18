//! The statistics worker serializes local authorization commands and queries.
//! Only the native stdin channel can approve a new destination or change its update policy.
mod analysis;
mod cache;
pub(crate) mod catalog;
mod commands;
mod ssh;
#[cfg(test)]
pub(crate) mod tests;

use catalog::{load_grants, save_grants, Catalog, Grant};
pub(crate) use commands::NativeCommands;
use serde::Serialize;
use serde_json::{json, Value};
use ssh::{ssh_command, Operation, Session};
use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

const IDLE: Duration = Duration::from_secs(5 * 60);
const UNAVAILABLE: &str = "无法读取远程机器配置，请检查 Codex 本地索引。";
const GRANTS_ERROR: &str = "无法读取本机保存的远程授权。";
const DISABLED: &str = "远程统计已停用，请在偏好设置中恢复。";
const CACHE_CLEAR_ERROR: &str = "无法清理此机器的本地统计缓存。";
const NO_GRANT: &str = "此机器尚未授权。";

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
enum Status {
    Idle,
    Offline,
    Auth,
    Disabled,
    Denied,
    Busy,
    Changed,
    Deployment,
    Ready,
    Error,
}

#[derive(Debug, Clone, Copy)]
struct Failure {
    status: Status,
    message: &'static str,
}

impl Failure {
    fn offline(message: &'static str) -> Self {
        Self {
            status: Status::Offline,
            message,
        }
    }

    fn error(message: &'static str) -> Self {
        Self {
            status: Status::Error,
            message,
        }
    }
}

struct Machine {
    alias: String,
    grant: Option<Grant>,
    removed: bool,
    status: Status,
    message: Option<&'static str>,
    session: Option<Session>,
}

impl Machine {
    fn configured(alias: String, grant: Option<Grant>) -> Self {
        let mut machine = Self {
            alias,
            grant,
            removed: false,
            status: Status::Denied,
            message: None,
            session: None,
        };
        if let Some(saved) = &machine.grant {
            if saved.alias != machine.alias {
                machine.status = Status::Changed;
                machine.message = Some("SSH 别名已改变，请重新授权。");
            } else if saved.disabled {
                machine.status = Status::Disabled;
                machine.message = Some(DISABLED);
            } else {
                machine.status = Status::Idle;
            }
        }
        machine
    }

    fn removed(grant: Grant) -> Self {
        let mut machine = Self::configured(grant.alias.clone(), Some(grant));
        machine.removed = true;
        machine.status = Status::Changed;
        machine.message = Some("Codex 已移除此机器，请撤销本机授权。");
        machine
    }

    fn disabled(&self) -> bool {
        self.grant.as_ref().is_some_and(|grant| grant.disabled)
    }

    fn describe(&self, id: &str) -> Value {
        json!({
            "id": id,
            "alias": self.alias,
            "status": self.status,
            "message": self.message,
            "removed": self.removed,
            "authorized": self.grant.is_some(),
            "disabled": self.disabled(),
            "lastConnectedAt": self.grant.as_ref().and_then(|grant| grant.last_connected_at),
            "autoUpdate": self.grant.as_ref().is_none_or(|grant| grant.auto_update)
        })
    }

    fn fail(&mut self, failure: Failure) {
        self.session = None;
        self.status = failure.status;
        self.message = Some(failure.message);
    }
}

type Connector = dyn Fn(&str, &Path) -> io::Result<Command> + Send;

pub struct RemoteHosts {
    home: PathBuf,
    resources: PathBuf,
    emit: Box<dyn Fn(Value) + Send>,
    invalidate: Box<dyn Fn(String) + Send>,
    connector: Box<Connector>,
    catalog: Catalog,
    machines: BTreeMap<String, Machine>,
    grants_loaded: bool,
    cache_warning: Option<&'static str>,
    pub(crate) commands: NativeCommands,
}

impl RemoteHosts {
    pub fn new(
        home: &Path,
        resources: &Path,
        emit: Box<dyn Fn(Value) + Send>,
        invalidate: Box<dyn Fn(String) + Send>,
    ) -> Self {
        Self {
            home: home.to_owned(),
            resources: resources.to_owned(),
            emit,
            invalidate,
            connector: Box::new(ssh_command),
            catalog: Catalog::default(),
            machines: BTreeMap::new(),
            grants_loaded: false,
            cache_warning: None,
            commands: NativeCommands::default(),
        }
    }

    pub fn host_id(&self, thread: &str) -> Option<String> {
        self.catalog.threads.get(thread).cloned()
    }

    fn publish(&self, error: Option<&str>) {
        self.publish_machines(error, None);
    }

    fn publish_machines(&self, error: Option<&str>, passed_test: Option<&str>) {
        let machines: Vec<_> = self
            .machines
            .iter()
            .map(|(id, machine)| {
                let mut description = machine.describe(id);
                if passed_test == Some(id) {
                    // SSH reachability alone does not restore the reader or replace the
                    // last connection error in the dashboard and composer.
                    description["message"] = json!(match machine.status {
                        Status::Deployment => "SSH 测试通过，请重新部署统计组件。",
                        Status::Ready | Status::Idle => "SSH 测试通过，已核验主机与登录用户。",
                        _ => "SSH 测试通过，请在统计面板点击「重新连接」恢复读取。",
                    });
                }
                description
            })
            .collect();
        let error = error.or(self.cache_warning);
        (self.emit)(json!({"event":"machines", "machines":machines, "error":error}));
    }

    fn reload(&mut self) -> Result<(), &'static str> {
        // Read the routing table even if the grant file is damaged. We still
        // need to distinguish local reads from known remote conversations.
        let changed = self.catalog.reload(&self.home);
        let initial = !self.grants_loaded;
        if initial {
            for grant in load_grants(&self.home).map_err(|_| GRANTS_ERROR)? {
                self.machines
                    .insert(grant.id.clone(), Machine::removed(grant));
            }
            self.grants_loaded = true;
        }
        if !changed.map_err(|_| UNAVAILABLE)? && !initial {
            return Ok(());
        }
        let mut updated = initial && !self.machines.is_empty();
        for (id, alias) in &self.catalog.hosts {
            if self
                .machines
                .get(id)
                .is_some_and(|machine| !machine.removed && machine.alias == *alias)
            {
                continue;
            }
            let grant = self.machines.remove(id).and_then(|machine| machine.grant);
            if grant
                .as_ref()
                .is_some_and(|previous| previous.alias != *alias)
                && cache::clear(&self.home, id).is_err()
            {
                self.cache_warning = Some(CACHE_CLEAR_ERROR);
            }
            self.machines
                .insert(id.clone(), Machine::configured(alias.clone(), grant));
            updated = true;
        }
        // Keep old grants available for local revocation, never as SSH destinations.
        self.machines.retain(|id, machine| {
            if self.catalog.hosts.contains_key(id) || (machine.removed && !initial) {
                return true;
            }
            updated = true;
            if let Some(grant) = machine.grant.take() {
                if cache::clear(&self.home, id).is_err() {
                    self.cache_warning = Some(CACHE_CLEAR_ERROR);
                }
                *machine = Machine::removed(grant);
                return true;
            }
            false
        });
        if updated {
            self.publish(None);
        }
        Ok(())
    }

    fn save(&mut self, id: &str, next: Option<Grant>) -> Result<(), Failure> {
        let mut records: Vec<_> = self
            .machines
            .values()
            .filter_map(|machine| machine.grant.as_ref())
            .filter(|grant| grant.id != id)
            .collect();
        records.extend(next.as_ref());
        save_grants(&self.home, &records).map_err(|_| Failure::error("无法保存本机远程授权。"))?;
        self.machines.get_mut(id).unwrap().grant = next;
        Ok(())
    }

    fn connect(&mut self, id: &str, operation: Operation<'_>) -> Result<(), Failure> {
        let machine = self.machines.get_mut(id).unwrap();
        if let Operation::Resume(grant) | Operation::Test(grant) | Operation::Uninstall(grant) =
            operation
        {
            if grant.alias != machine.alias {
                return Err(Failure {
                    status: Status::Changed,
                    message: "SSH 别名已改变，请重新授权。",
                });
            }
        }
        let previous_status = machine.status;
        let previous_message = machine.message;
        if !matches!(operation, Operation::Test(_)) {
            machine.session = None;
        }
        machine.status = Status::Busy;
        machine.message = Some(match operation {
            Operation::Uninstall(_) => "正在卸载…",
            Operation::Test(_) => "正在测试 SSH 连接…",
            _ => "正在检查 SSH 连接和远程组件…",
        });
        self.publish(None);
        let alias = &self.machines[id].alias;
        drop(self.commands.permission(id, alias)?);
        let command = (self.connector)(alias, &self.resources)
            .map_err(|_| Failure::error("无法启动 SSH 连接。"))?;
        let mut session = Session::spawn(command, self.commands.clone(), id, alias)?;
        let identity = session.open(&self.resources, operation)?;
        let commands = self.commands.clone();
        let _permission = commands.permission(id, alias)?;
        if let Operation::Test(saved) = operation {
            let mut grant = saved.clone();
            grant.last_connected_at = Some(chrono::Utc::now().timestamp());
            self.save(id, Some(grant))?;
            let machine = self.machines.get_mut(id).unwrap();
            machine.status = previous_status;
            machine.message = previous_message;
        } else if let Some(grant) = identity {
            let identity_changed = self.machines[id].grant.as_ref().is_some_and(|old| {
                old.fingerprint != grant.fingerprint
                    || old.login != grant.login
                    || old.alias != grant.alias
            });
            if identity_changed && cache::clear(&self.home, id).is_err() {
                self.cache_warning = Some(CACHE_CLEAR_ERROR);
            }
            self.save(id, Some(grant))?;
            let machine = self.machines.get_mut(id).unwrap();
            machine.session = Some(session);
            machine.status = Status::Ready;
            machine.message = None;
        } else {
            let machine = self.machines.get_mut(id).unwrap();
            machine.status = Status::Denied;
            machine.message = None;
        }
        Ok(())
    }

    fn change_availability(&mut self, id: &str, action: &str) -> Result<(), Failure> {
        let machine = self.machines.get_mut(id).unwrap();
        let Some(mut grant) = machine.grant.clone() else {
            return Ok(());
        };
        if machine.status == Status::Changed || grant.alias != machine.alias {
            return Ok(());
        }
        if grant.disabled == (action == "disable") {
            return Ok(());
        }
        machine.session = None;
        grant.disabled = action == "disable";
        self.save(id, Some(grant))?;
        let machine = self.machines.get_mut(id).unwrap();
        if machine.disabled() {
            machine.status = Status::Disabled;
            machine.message = Some(DISABLED);
        } else {
            machine.status = Status::Idle;
            machine.message = None;
        }
        Ok(())
    }

    fn revoke(&mut self, id: &str, action: &str) -> Result<(), Failure> {
        let machine = self.machines.get_mut(id).unwrap();
        machine.session = None;
        let grant = machine.grant.clone();
        self.save(id, None)?;
        if cache::clear(&self.home, id).is_err() {
            self.cache_warning = Some(CACHE_CLEAR_ERROR);
        }
        let machine = self.machines.get_mut(id).unwrap();
        machine.status = Status::Denied;
        machine.message = None;
        if machine.removed {
            self.machines.remove(id);
        } else if action == "uninstall" {
            let Some(grant) = grant.filter(|saved| saved.alias == machine.alias) else {
                return Ok(());
            };
            // A broken or changed catalog can prevent deleting the remote file,
            // but cannot delay or undo cancellation of local access.
            self.reload().map_err(Failure::error)?;
            if self.catalog.hosts.get(id) != Some(&grant.alias) {
                return Err(Failure::error("远程机器已变更，未尝试卸载。"));
            }
            return self.connect(id, Operation::Uninstall(&grant));
        }
        Ok(())
    }

    // Only the native launcher supplies these commands. The composer can request
    // confirmation, but neither selects a host nor grants access.
    pub fn command(&mut self, command: Value) {
        let action = command["action"].as_str().unwrap_or_default();
        let id = command["hostId"].as_str().unwrap_or_default();
        if action == "analysis" {
            return self.analyze(&command);
        }
        if action == "cancelAnalysis" {
            // The running request observes cancellation in the command queue.
            return;
        }
        if action == "history" {
            let mut event = json!({"event":"history", "request":command["request"]});
            if let Err(error) = self.history(id, &command, &mut event) {
                event["error"] = json!(error);
            }
            let permission = self
                .machines
                .get(id)
                .map(|machine| self.commands.permission(id, &machine.alias))
                .transpose();
            if let Err(failure) = permission {
                event =
                    json!({"event":"history","request":command["request"],"error":failure.message});
            }
            (self.emit)(event);
            return;
        }
        // Keep cleanup warnings visible across progress events for this action.
        self.cache_warning = None;
        // A previously displayed grant can still be revoked with a broken index.
        if !self.grants_loaded || !matches!(action, "revoke" | "forget" | "disable" | "uninstall") {
            if let Err(error) = self.reload() {
                self.publish(Some(error));
                return;
            }
        }
        if action == "machines" {
            return self.publish(None);
        }
        let Some(machine) = self.machines.get(id) else {
            return self.publish(None);
        };
        if command["alias"] != machine.alias
            || (machine.removed && !matches!(action, "revoke" | "forget"))
        {
            return self.publish(None);
        }
        if machine.disabled() && !matches!(action, "enable" | "forget" | "revoke" | "uninstall") {
            return self.publish(None);
        }
        let auto_update = command["autoUpdate"] == true;
        let result = match action {
            "authorize" => self.connect(id, Operation::Authorize { auto_update }),
            "revoke" | "forget" | "uninstall" => self.revoke(id, action),
            "disable" | "enable" => self.change_availability(id, action),
            "test" => {
                let Some(grant) = machine.grant.clone() else {
                    return self.publish(None);
                };
                if machine.status == Status::Changed {
                    return self.publish(None);
                }
                self.connect(id, Operation::Test(&grant))
            }
            "autoUpdate" => {
                let Some(mut grant) = machine.grant.clone() else {
                    return;
                };
                grant.auto_update = auto_update;
                self.save(id, Some(grant))
            }
            _ => return,
        };
        if let Err(error) = result {
            if self.machines.contains_key(id) {
                self.fail_connection(id, error);
            } else {
                self.publish(Some(error.message));
                (self.invalidate)(id.to_owned());
                return;
            }
        }
        if action == "test" && result.is_ok() {
            return self.publish_machines(None, Some(id));
        }
        self.publish(None);
        if action != "autoUpdate" {
            (self.invalidate)(id.to_owned());
        }
    }

    fn fail_connection(&mut self, id: &str, error: Failure) {
        let machine = self.machines.get_mut(id).unwrap();
        machine.fail(error);
        if error.status == Status::Changed && cache::clear(&self.home, id).is_err() {
            self.cache_warning = Some(CACHE_CLEAR_ERROR);
        }
    }

    fn query(&mut self, id: &str, request: &Value, retry: bool) -> Value {
        let machine = &self.machines[id];
        if machine.disabled() {
            return json!({"error":DISABLED});
        }
        let retryable = matches!(
            machine.status,
            Status::Offline | Status::Auth | Status::Error
        );
        if machine.status == Status::Idle || (retry && retryable) {
            if let Some(grant) = machine.grant.clone() {
                if let Err(error) = self.connect(id, Operation::Resume(&grant)) {
                    self.fail_connection(id, error);
                }
                self.publish(None);
            }
        }
        let machine = self.machines.get_mut(id).unwrap();
        let Some(session) = &mut machine.session else {
            return json!({"error":machine.message.unwrap_or(NO_GRANT)});
        };
        match session.query(request) {
            Ok(data) => data,
            Err(error) => {
                machine.fail(error);
                self.publish(None);
                json!({"error":error.message})
            }
        }
    }

    fn history(&mut self, id: &str, command: &Value, event: &mut Value) -> Result<(), String> {
        self.reload()?;
        let days = command["days"].as_i64().ok_or("无效统计周期。")?;
        let thread = command["thread"].as_str();
        let Some(alias) = self.catalog.hosts.get(id).cloned() else {
            return Err("会话来源已改变，请重新选择统计来源。".into());
        };
        if thread.is_some_and(|key| self.host_id(key).as_deref() != Some(id)) {
            return Err("会话来源已改变，请重新选择统计来源。".into());
        }
        let request = json!({"history":true, "thread":thread, "days":command["days"]});
        let previous = self.machines[id].status;
        let result = self.query(id, &request, command["retry"] == true);
        self.reload()?;
        if self.catalog.hosts.get(id) != Some(&alias)
            || thread.is_some_and(|key| self.host_id(key).as_deref() != Some(id))
        {
            return Err("远程机器已变更。".into());
        }
        let machine = &self.machines[id];
        if previous != machine.status && matches!(machine.status, Status::Ready | Status::Changed) {
            (self.invalidate)(id.to_owned());
        }
        let Some(grant) = machine
            .grant
            .as_ref()
            .filter(|grant| grant.alias == alias && machine.status != Status::Changed)
        else {
            return Err(machine.message.unwrap_or(NO_GRANT).to_owned());
        };
        if let Some(error) = result["error"].as_str() {
            match cache::load(&self.home, grant, days) {
                Ok(Some(cached)) => {
                    event["snapshot"] = cached.snapshot;
                    event["cachedAt"] = json!(cached.saved_at);
                }
                Ok(None) => {}
                Err(_) => event["cacheError"] = json!("无法读取本机离线统计缓存。"),
            }
            return Err(error.to_owned());
        }
        if cache::store(&self.home, grant, days, &result).is_err() {
            event["cacheError"] = json!("无法保存离线统计，当前读数仍为实时数据。");
        }
        event["snapshot"] = result;
        Ok(())
    }

    pub fn snapshot(&mut self, request: &Value) -> Option<Value> {
        let thread = request["thread"].as_str()?;
        let loaded = self.reload();
        let id = self.host_id(thread)?;
        if let Err(error) = loaded {
            return Some(json!({"error":error}));
        }
        let Some(alias) = self.catalog.hosts.get(&id).cloned() else {
            return Some(json!({"error":"请检查 Codex 中的 SSH 连接配置。"}));
        };
        let mut data = if self.machines[&id].disabled() {
            json!({"error":DISABLED})
        } else if request["action"] == "requestAuthorization" {
            self.publish(None);
            (self.emit)(json!({"event":"requestAuthorization", "hostId":id}));
            json!({"error":"请在 Mac 上确认授权。"})
        } else {
            let query = json!({
                "metrics":true,
                "thread":thread,
                "details":request["details"] == true,
                "speedDetails":request["speedDetails"] == true
            });
            let result = self.query(&id, &query, request["action"] == "retry");
            if let Err(error) = self.reload() {
                return Some(json!({"error":error}));
            }
            if self.catalog.hosts.get(&id) != Some(&alias)
                || self.host_id(thread).as_ref() != Some(&id)
            {
                return Some(json!({"error":"会话所属机器已改变，请刷新。"}));
            }
            result
        };
        data["remote"] = self.machines[&id].describe(&id);
        Some(data)
    }

    pub(crate) fn process_revocations(&mut self) {
        while let Some(command) = self.commands.take_revocation() {
            self.command(command);
        }
    }

    pub(crate) fn send_snapshot<T>(&self, data: Value, send: impl FnOnce(Value) -> T) -> T {
        let remote = &data["remote"];
        let (Some(id), Some(alias)) = (remote["id"].as_str(), remote["alias"].as_str()) else {
            return send(data);
        };
        match self.commands.permission(id, alias) {
            Ok(_permission) => send(data),
            Err(failure) => send(json!({"error":failure.message,"remote":remote})),
        }
    }

    pub fn tick(&mut self) {
        let mut changed = false;
        for (id, machine) in &mut self.machines {
            let Some(session) = &mut machine.session else {
                continue;
            };
            if session.disconnected() {
                machine.fail(Failure::offline("SSH 连接已断开，请重试。"));
                (self.invalidate)(id.clone());
                changed = true;
            } else if session.last_used.elapsed() >= IDLE {
                machine.session = None;
                machine.status = Status::Idle;
                changed = true;
            }
        }
        if changed {
            self.publish(None);
        }
    }
}
