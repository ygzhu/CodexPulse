//! The native window selects sources. The page can never submit an analysis command.
use super::{RemoteHosts, Status};
use crate::{history::analytics, Storage};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::collections::BTreeMap;

impl RemoteHosts {
    pub(super) fn analyze(&mut self, command: &Value) {
        let request = &command["request"];
        let mut event = json!({"event": "analysis", "request": request});
        let targets: BTreeMap<String, String> =
            match serde_json::from_value(command["targets"].clone()) {
                Ok(targets) => targets,
                Err(_) => {
                    event["error"] = json!("无效的统计请求。");
                    return (self.emit)(event);
                }
            };
        let sources: Vec<_> = targets.keys().cloned().collect();
        let local = Storage::local(&self.home);
        let commands = self.commands.clone();
        let result = analytics::collect(&command["range"], &sources, |id, query| {
            drop(
                commands
                    .analysis_permission(request, &targets)
                    .context("cancelled")?,
            );
            if id.is_empty() {
                return analytics::read_source(&local, query);
            }
            self.read_analysis_page(id, &targets[id], query)
        });

        let _permission = commands.analysis_permission(request, &targets);
        match result {
            Ok(report) if _permission.is_some() && self.report_still_allowed(&report, &targets) => {
                event["report"] = report;
            }
            Ok(_) => event["error"] = json!("会话来源已改变，请重新选择统计来源。"),
            Err(_) => event["error"] = json!("无法读取 Codex 索引或统计缓存。"),
        }
        (self.emit)(event);
    }

    fn can_analyze(&self, id: &str, alias: &str) -> bool {
        let Some(machine) = self.machines.get(id) else {
            return false;
        };
        !machine.removed
            && machine.alias == alias
            && matches!(machine.status, Status::Idle | Status::Ready)
            && machine
                .grant
                .as_ref()
                .is_some_and(|grant| !grant.disabled && grant.alias == alias)
    }

    fn read_analysis_page(&mut self, id: &str, alias: &str, query: &Value) -> Result<Value> {
        self.reload().map_err(anyhow::Error::msg)?;
        ensure!(self.can_analyze(id, alias), "source unavailable");
        // Only idle, approved readers may be opened. A failed SSH connection
        // stays offline until reconnected using the existing dashboard controls.
        let data = self.query(id, query, false);
        ensure!(data["error"].is_null(), "reader unavailable");
        Ok(data)
    }

    fn report_still_allowed(&mut self, report: &Value, targets: &BTreeMap<String, String>) -> bool {
        let Some(sources) = report["included"].as_array() else {
            return false;
        };
        if sources.iter().any(|source| source != "") && self.reload().is_err() {
            return false;
        }
        sources.iter().all(|source| {
            let Some(id) = source.as_str() else {
                return false;
            };
            targets
                .get(id)
                .is_some_and(|alias| id.is_empty() || self.can_analyze(id, alias))
        })
    }
}
