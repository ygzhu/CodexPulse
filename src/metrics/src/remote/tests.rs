//! Run the packaged installer and native reader in an isolated HOME. The only
//! substituted transport is the local shell that supplies SSH diagnostics.
use super::*;
use rusqlite::{params, Connection};
use sha2::{Digest, Sha256};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

pub(crate) const THREAD: &str = "00000000-0000-4000-8000-000000000001";
const OTHER: &str = "00000000-0000-4000-8000-000000000002";
const TARGET: &str = "ssh:lab";

pub(crate) struct Fixture {
    pub(crate) home: PathBuf,
    resources: PathBuf,
    executable: PathBuf,
    installed: PathBuf,
    pub(crate) grants: PathBuf,
    index: Connection,
    connections: Arc<Mutex<Vec<String>>>,
    events: Arc<Mutex<Vec<Value>>>,
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.home);
    }
}

impl Fixture {
    pub(crate) fn new() -> Self {
        static NEXT_ID: AtomicUsize = AtomicUsize::new(0);
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
        let bundle = root.join(".build/Codex Pulse.app/Contents/Resources");
        let workspace = root.join(".build/v8-remote");
        fs::create_dir_all(&workspace).unwrap();
        let number = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let home = workspace.join(format!("test home {}-{number}", std::process::id()));
        fs::create_dir(&home).unwrap();
        let resources = home.join("Resources");
        let package = resources.join("remote/linux-aarch64");
        fs::create_dir_all(&package).unwrap();
        let executable = package.join("pulse-core");
        fs::copy(bundle.join("bin/pulse-core"), &executable).expect("run scripts/build.sh first");
        let digest = Sha256::digest(fs::read(&executable).unwrap());
        let manifest = json!({"sha256":{"aarch64":format!("{digest:x}")}});
        fs::write(resources.join("remote/manifest.json"), manifest.to_string()).unwrap();
        fs::create_dir(resources.join("host")).unwrap();
        fs::copy(
            bundle.join("host/remote.sh"),
            resources.join("host/remote.sh"),
        )
        .unwrap();

        fs::create_dir(home.join(".codex")).unwrap();
        let index = Connection::open(home.join(".codex/.codex-global-state.sqlite")).unwrap();
        index
            .execute("CREATE TABLE settings(scope, key PRIMARY KEY, value)", [])
            .unwrap();
        let hosts = json!([{"hostId":TARGET,"alias":"lab"},{"hostId":"ssh:other","alias":"other"}]);
        let threads = json!({(THREAD):TARGET, (OTHER):"ssh:other"});
        index
            .execute(
                "INSERT INTO settings VALUES ('global','codex-managed-remote-connections',?1),
               ('global','thread-project-membership-host-ids',?2)",
                params![hosts.to_string(), threads.to_string()],
            )
            .unwrap();
        let guest = home.join("guest");
        let installed = guest.join(".local/share/codex-pulse/bin/pulse-core");
        fs::create_dir_all(guest.join(".codex")).unwrap();
        let rollout = guest.join(".codex/rollout.jsonl");
        let usage = json!({"input_tokens":10000,"cached_input_tokens":8000,"output_tokens":100,"total_tokens":10100});
        let request = json!({"type":"token_usage_record","timestamp":"2025-01-01T00:00:00Z",
            "payload":{"response_id":"sample","model":"sample-model","usage":usage}});
        let event = json!({"type":"event_msg","timestamp":"2025-01-01T00:00:00Z",
            "payload":{"type":"token_count","info":{"model_context_window":128000,
                "last_token_usage":usage,"total_token_usage":{"total_tokens":10100}}}});
        fs::write(&rollout, format!("{request}\n{event}\n")).unwrap();
        let guest_index = Connection::open(guest.join(".codex/state_5.sqlite")).unwrap();
        guest_index
            .execute(
                "CREATE TABLE threads (id, rollout_path, model, archived, thread_source)",
                [],
            )
            .unwrap();
        guest_index
            .execute(
                "INSERT INTO threads VALUES (?1, ?2, 'sample-model', 0, 'user')",
                params![THREAD, rollout.to_str()],
            )
            .unwrap();
        let grants =
            home.join("Library/Application Support/io.github.ygzhu.codex-pulse/remote-grants.json");
        Self {
            home,
            resources,
            executable,
            installed,
            grants,
            index,
            connections: Arc::default(),
            events: Arc::default(),
        }
    }

    pub(crate) fn open(&self, key: &str) -> RemoteHosts {
        let guest = self.home.join("guest");
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/remote-shell.sh");
        let key = key.to_owned();
        let connections = self.connections.clone();
        let events = self.events.clone();
        let mut hosts = RemoteHosts::new(
            &self.home,
            &self.resources,
            Box::new(move |event| events.lock().unwrap().push(event)),
            Box::new(|_| {}),
        );
        hosts.connector = Box::new(move |alias, resources| {
            connections.lock().unwrap().push(alias.to_owned());
            let mut command = Command::new("/bin/sh");
            command
                .arg(&fixture)
                .arg(resources.join("host/remote.sh"))
                .env_clear()
                .env("HOME", &guest)
                .env("PATH", "/bin:/usr/bin:/sbin")
                .env("TEST_HOST_KEY", &key);
            Ok(command)
        });
        hosts
    }

    pub(crate) fn blocked_reconnect(
        &self,
        started: std::sync::mpsc::Sender<String>,
    ) -> RemoteHosts {
        let mut remote = self.open("fixture");
        remote.connector = Box::new(move |alias, _| {
            started.send(alias.to_owned()).unwrap();
            let mut sleeper = Command::new("/bin/sleep");
            sleeper.arg("3");
            Ok(sleeper)
        });
        remote
    }

    fn latest(&self) -> Value {
        self.events.lock().unwrap().last().unwrap().clone()
    }

    fn machine(&self) -> Value {
        self.latest()["machines"]
            .as_array()
            .unwrap()
            .iter()
            .find(|machine| machine["id"] == TARGET)
            .unwrap()
            .clone()
    }

    fn update_hosts(&self, hosts: Value) {
        self.index
            .execute(
                "UPDATE settings SET value=? WHERE key='codex-managed-remote-connections'",
                [hosts.to_string()],
            )
            .unwrap();
    }
}

pub(crate) fn command(action: &str) -> Value {
    json!({"action":action, "hostId":TARGET, "alias":"lab", "autoUpdate":true})
}

fn snapshot(hosts: &mut RemoteHosts) -> Value {
    hosts.snapshot(&json!({"thread":THREAD})).unwrap()
}

#[test]
fn only_native_confirmation_for_the_matching_machine_can_install_or_revoke() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    let denied = hosts
        .snapshot(&json!({"thread":THREAD,"action":"authorize","hostId":"ssh:other"}))
        .unwrap();
    assert_eq!(denied["remote"]["status"], "denied");
    hosts.snapshot(&json!({"thread":THREAD,"action":"requestAuthorization","hostId":"ssh:other"}));
    assert_eq!(
        fixture.latest(),
        json!({"event":"requestAuthorization","hostId":TARGET})
    );
    hosts.command(json!({"action":"authorize","hostId":TARGET,"alias":"other"}));
    assert!(fixture.connections.lock().unwrap().is_empty());
    hosts.command(command("authorize"));
    assert_eq!(fixture.connections.lock().unwrap().as_slice(), ["lab"]);
    let result = snapshot(&mut hosts);
    assert_eq!(result["remote"]["status"], "ready", "{result}");
    assert_eq!(result["selected"], THREAD);
    assert_eq!(result["used"], 10100);
    assert_eq!(result["cached"], 8000);
    let other = hosts.snapshot(&json!({"thread":OTHER})).unwrap();
    assert_eq!(other["remote"]["status"], "denied");
    assert!(fixture.installed.exists());
    assert_eq!(
        fs::metadata(&fixture.grants).unwrap().permissions().mode() & 0o777,
        0o600
    );
    hosts.command(json!({"action":"history","request":"wrong-source","hostId":TARGET,"thread":OTHER,"days":1}));
    assert!(fixture.latest()["error"].as_str().unwrap().contains("来源"));
    for request in ["initial", "cached"] {
        hosts.command(
            json!({"action":"history","request":request,"hostId":TARGET,"thread":THREAD,"days":0}),
        );
        let response = fixture.latest();
        assert_eq!(response["request"], request);
        assert_eq!(response["snapshot"]["input"], 10000, "{response}");
        assert_eq!(response["snapshot"]["cached"], 8000);
    }
    hosts.command(command("revoke"));
    assert!(fixture.installed.exists());
    assert_eq!(
        snapshot(&mut fixture.open("fixture"))["remote"]["status"],
        "denied"
    );
    assert_eq!(fixture.connections.lock().unwrap().as_slice(), ["lab"]);
}

#[test]
fn reconnect_checks_identity_manual_updates_and_uninstall() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    hosts.command(json!({"action":"autoUpdate","hostId":TARGET,"alias":"lab","autoUpdate":false}));
    let live = history(&mut hosts, &fixture, 0);
    assert_eq!(live["snapshot"]["input"], 10000);
    drop(hosts);
    fs::write(&fixture.installed, b"outdated").unwrap();
    let mut manual = fixture.open("fixture");
    let pending = snapshot(&mut manual);
    let cached = history(&mut manual, &fixture, 0);
    assert_eq!(cached["snapshot"]["input"], live["snapshot"]["input"]);
    assert_eq!(cached["snapshot"]["source"], "offline");
    assert_eq!(pending["remote"]["status"], "deployment");
    assert_eq!(fs::read(&fixture.installed).unwrap(), b"outdated");
    manual.command(command("authorize"));
    let executable = fs::read(&fixture.executable).unwrap();
    assert_eq!(fs::read(&fixture.installed).unwrap(), executable);
    drop(manual);
    fs::write(&fixture.installed, b"outdated").unwrap();
    assert_eq!(
        snapshot(&mut fixture.open("replacement"))["remote"]["status"],
        "changed"
    );
    assert_eq!(fs::read(&fixture.installed).unwrap(), b"outdated");
    let saved = fs::read(&fixture.grants).unwrap();
    let mut different_user: Value = serde_json::from_slice(&saved).unwrap();
    different_user[0]["login"] = json!("previous-login");
    fs::write(&fixture.grants, different_user.to_string()).unwrap();
    assert_eq!(
        snapshot(&mut fixture.open("fixture"))["remote"]["status"],
        "changed"
    );
    assert_eq!(fs::read(&fixture.installed).unwrap(), b"outdated");
    fs::write(&fixture.grants, saved).unwrap();
    let mut restored = fixture.open("fixture");
    assert_eq!(snapshot(&mut restored)["remote"]["status"], "ready");
    assert_eq!(fs::read(&fixture.installed).unwrap(), executable);
    restored.command(command("uninstall"));
    assert!(!fixture.installed.exists());
    assert_eq!(fixture.machine()["authorized"], false);
}

#[test]
fn ambiguous_host_keys_cannot_authorize_a_jump_host() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("jump\ndebug1: Server host key: ssh-ed25519 SHA256:destination");
    hosts.command(command("authorize"));
    assert_eq!(fixture.machine()["authorized"], false);
    assert!(!fixture.installed.exists());
}

#[test]
fn broken_catalog_allows_local_reads_and_revocation_without_rerouting_known_remotes() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    fixture.index.execute("DROP TABLE settings", []).unwrap();
    assert!(hosts.snapshot(&json!({"thread":"local-thread"})).is_none());
    assert!(snapshot(&mut hosts)["error"].is_string());
    hosts.command(command("revoke"));
    assert_eq!(fixture.connections.lock().unwrap().len(), 1);
    fixture
        .open("fixture")
        .command(json!({"action":"machines"}));
    assert_eq!(fixture.latest()["machines"], json!([]));
}

#[test]
fn damaged_grants_do_not_block_local_statistics() {
    let fixture = Fixture::new();
    fs::create_dir_all(fixture.grants.parent().unwrap()).unwrap();
    fs::write(&fixture.grants, b"{").unwrap();
    let mut hosts = fixture.open("fixture");
    assert!(hosts.snapshot(&json!({"thread":"local-thread"})).is_none());
    assert!(snapshot(&mut hosts)["error"].is_string());
    assert!(fixture.connections.lock().unwrap().is_empty());
}

#[test]
fn changed_alias_and_removed_targets_do_not_reuse_grants() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    fixture.update_hosts(json!([{"hostId":TARGET,"alias":"new-name"}]));
    assert_eq!(snapshot(&mut hosts)["remote"]["status"], "changed");
    hosts.command(command("authorize"));
    fixture.update_hosts(json!([{"hostId":TARGET,"alias":"-oBadOption"}]));
    hosts.command(json!({"action":"authorize","hostId":TARGET,"alias":"-oBadOption"}));
    assert_eq!(fixture.machine()["removed"], true);
    assert!(snapshot(&mut hosts)["error"].is_string());
    hosts.command(command("uninstall"));
    assert!(fixture.installed.exists());
    hosts.command(command("revoke"));
    assert_eq!(fixture.latest()["machines"], json!([]));
    assert_eq!(fixture.connections.lock().unwrap().as_slice(), ["lab"]);
}

#[test]
fn idle_disconnect_rechecks_identity_and_uninstall_preserves_unknown_files() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    hosts
        .machines
        .get_mut(TARGET)
        .unwrap()
        .session
        .as_mut()
        .unwrap()
        .last_used = Instant::now() - IDLE;
    hosts.tick();
    assert_eq!(fixture.machine()["status"], "idle");
    assert_eq!(snapshot(&mut hosts)["used"], 10100);
    assert_eq!(
        fixture.connections.lock().unwrap().as_slice(),
        ["lab", "lab"]
    );
    drop(hosts);
    fs::write(&fixture.installed, b"replaced").unwrap();
    let mut reopened = fixture.open("fixture");
    reopened.command(command("uninstall"));
    assert_eq!(fixture.machine()["authorized"], false);
    assert_eq!(fixture.machine()["status"], "error");
    assert_eq!(fs::read(&fixture.installed).unwrap(), b"replaced");
}

#[test]
fn corrupt_bundle_never_installs_or_grants_access() {
    let fixture = Fixture::new();
    fs::write(&fixture.executable, b"corrupt").unwrap();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    assert_eq!(fixture.machine()["status"], "error");
    assert_eq!(fixture.machine()["authorized"], false);
    assert!(!fixture.installed.exists());
}

#[test]
fn queued_revoke_rejects_stale_results_and_prior_approval_only_for_its_target() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    let result = snapshot(&mut hosts);
    assert_eq!(result["used"], 10100);
    let unrelated = [
        json!({"action":"revoke", "hostId":TARGET, "alias":"other"}),
        json!({"action":"uninstall", "hostId":"ssh:other", "alias":"lab"}),
    ];
    for action in &unrelated {
        hosts.commands.enqueue(action.clone());
    }
    assert_eq!(snapshot(&mut hosts)["used"], 10100);
    hosts.process_revocations();
    assert_eq!(fixture.machine()["authorized"], true);
    let targeted = [command("authorize"), command("revoke")];
    for action in &targeted {
        hosts.commands.enqueue(action.clone());
    }
    hosts.send_snapshot(result, |data| {
        assert!(data["error"].is_string());
        assert!(data.get("used").is_none());
        assert_eq!(data["remote"]["id"], TARGET);
    });
    hosts.process_revocations();
    assert_eq!(fixture.machine()["authorized"], false);
    hosts.commands.enqueue(command("authorize"));
    for _ in unrelated.iter().chain(&targeted) {
        if let Some(command) = hosts.commands.next_command() {
            hosts.command(command);
        }
    }
    assert_eq!(snapshot(&mut hosts)["remote"]["status"], "denied");
    assert_eq!(fixture.connections.lock().unwrap().as_slice(), ["lab"]);
    hosts.command(hosts.commands.next_command().unwrap());
    assert_eq!(snapshot(&mut hosts)["remote"]["status"], "ready");
}

#[test]
fn refused_ssh_is_offline_and_does_not_retry_on_poll() {
    let fixture = Fixture::new();
    fixture.open("fixture").command(command("authorize"));
    let mut hosts = fixture.open("fixture");
    let attempts = fixture.connections.clone();
    hosts.connector = Box::new(move |alias, _| {
        attempts.lock().unwrap().push(alias.to_owned());
        let mut ssh = Command::new("/bin/sh");
        ssh.args([
            "-c",
            "echo 'ssh: connect to host lab port 22: Connection refused' >&2; exit 255",
        ]);
        Ok(ssh)
    });
    let failure = snapshot(&mut hosts);
    assert_eq!(failure["remote"]["status"], "offline", "{failure}");
    assert!(failure["error"].as_str().unwrap().contains("拒绝"));
    assert_eq!(snapshot(&mut hosts), failure);
    assert_eq!(fixture.connections.lock().unwrap().len(), 2);
    hosts.snapshot(&json!({"thread":THREAD,"action":"retry"}));
    assert_eq!(fixture.connections.lock().unwrap().len(), 3);
}

fn history(hosts: &mut RemoteHosts, fixture: &Fixture, days: i64) -> Value {
    hosts.command(json!({
        "action": "history", "request": "dashboard", "hostId": TARGET, "thread": THREAD, "days": days
    }));
    let event = fixture.latest();
    assert_eq!(event["request"], "dashboard");
    event
}

#[test]
fn disabling_survives_restart_and_preserves_only_the_matching_summary() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    let machine = fixture.machine();
    assert!(machine["lastConnectedAt"].is_number());
    assert_eq!(machine["disabled"], false);
    let live = history(&mut hosts, &fixture, 0);
    assert_eq!(live["snapshot"]["input"], 10000);
    assert!(live["cachedAt"].is_null());
    assert!(live["cacheError"].is_null(), "{live}");
    hosts.command(command("disable"));
    assert_eq!(fixture.machine()["status"], "disabled");
    drop(hosts);

    let mut reopened = fixture.open("fixture");
    reopened.command(command("machines"));
    let paused = fixture.machine();
    assert_eq!(paused["disabled"], true);
    assert_eq!(paused["authorized"], true);
    assert_eq!(paused["lastConnectedAt"], machine["lastConnectedAt"]);
    for action in ["test", "authorize"] {
        reopened.command(command(action));
    }
    for action in ["retry", "requestAuthorization"] {
        let result = reopened
            .snapshot(&json!({"thread": THREAD, "action": action}))
            .unwrap();
        assert_eq!(result["remote"]["status"], "disabled");
        assert!(result["error"].as_str().unwrap().contains("停用"));
        assert!(result["used"].is_null());
    }
    let cached = history(&mut reopened, &fixture, 0);
    assert_eq!(cached["snapshot"]["input"], live["snapshot"]["input"]);
    assert_eq!(cached["snapshot"]["source"], "offline");
    assert_eq!(cached["snapshot"]["quotas"], json!([]));
    assert!(cached["cachedAt"].is_number());
    assert!(cached["error"].as_str().unwrap().contains("停用"));
    let missing = history(&mut reopened, &fixture, 7);
    assert!(missing["snapshot"].is_null());
    assert!(missing["cachedAt"].is_null());
    assert_eq!(fixture.connections.lock().unwrap().len(), 1);
    reopened.command(command("enable"));
    assert_eq!(fixture.machine()["status"], "idle");
    assert_eq!(snapshot(&mut reopened)["used"], 10100);
    assert_eq!(fixture.connections.lock().unwrap().len(), 2);
}

#[test]
fn auth_failure_retains_the_cache_until_forgotten_locally() {
    let fixture = Fixture::new();
    let mut original = fixture.open("fixture");
    original.command(command("authorize"));
    history(&mut original, &fixture, 0);
    let saved = load_grants(&fixture.home).unwrap().pop().unwrap();
    drop(original);

    let mut hosts = fixture.open("fixture");
    hosts.connector = Box::new(|_, _| {
        let mut ssh = Command::new("/bin/sh");
        ssh.args([
            "-c",
            "echo 'private-login@lab: Permission denied (publickey).' >&2; exit 255",
        ]);
        Ok(ssh)
    });
    let failure = history(&mut hosts, &fixture, 0);
    assert_eq!(failure["snapshot"]["source"], "offline");
    assert!(failure["error"].as_str().unwrap().contains("认证失败"));
    assert!(!failure.to_string().contains("private-login"));
    assert_eq!(snapshot(&mut hosts)["remote"]["status"], "auth");
    hosts.connector = Box::new(|_, _| panic!("forget must work without any SSH access"));
    hosts.command(command("forget"));
    assert!(fixture.installed.exists());
    assert_eq!(fixture.machine()["authorized"], false);
    assert!(load_grants(&fixture.home).unwrap().is_empty());
    assert!(cache::load(&fixture.home, &saved, 0).unwrap().is_none());
    let after = history(&mut hosts, &fixture, 0);
    assert!(after["snapshot"].is_null());
    assert!(after["cachedAt"].is_null());
}

#[test]
fn test_connection_only_verifies_identity_and_rejects_changed_keys() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("test"));
    assert!(fixture.connections.lock().unwrap().is_empty());
    hosts.command(command("authorize"));
    let saved = load_grants(&fixture.home).unwrap().pop().unwrap();
    history(&mut hosts, &fixture, 0);
    hosts.command(command("test"));
    assert_eq!(fixture.machine()["status"], "ready");
    assert!(fixture.machine()["message"]
        .as_str()
        .unwrap()
        .contains("测试通过"));
    assert_eq!(snapshot(&mut hosts)["used"], 10100);
    assert_eq!(fixture.connections.lock().unwrap().len(), 2);
    drop(hosts);

    fs::write(&fixture.installed, b"old reader").unwrap();
    let mut reopened = fixture.open("fixture");
    reopened.command(command("test"));
    assert_eq!(fixture.machine()["status"], "idle");
    assert_eq!(fs::read(&fixture.installed).unwrap(), b"old reader");
    let mut changed = fixture.open("changed-key");
    changed.command(command("test"));
    assert_eq!(fixture.machine()["status"], "changed");
    assert!(cache::load(&fixture.home, &saved, 0).unwrap().is_none());
    let blocked = history(&mut changed, &fixture, 0);
    assert!(blocked["snapshot"].is_null());
    assert_eq!(fs::read(&fixture.installed).unwrap(), b"old reader");
}

#[test]
fn cache_io_failure_does_not_hide_live_statistics_or_prevent_revocation() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    let cache = crate::Storage::local(&fixture.home).cache;
    fs::create_dir_all(&cache).unwrap();
    fs::create_dir(cache.join("remote-history.sqlite")).unwrap();
    let event = history(&mut hosts, &fixture, 0);
    assert_eq!(event["snapshot"]["input"], 10000);
    assert!(event["error"].is_null());
    assert!(event["cacheError"].is_string());
    hosts.command(command("disable"));
    let missing = history(&mut hosts, &fixture, 0);
    assert!(missing["error"].is_string());
    assert!(missing["cacheError"].is_string());
    assert!(missing["snapshot"].is_null());
    hosts.command(command("forget"));
    assert!(load_grants(&fixture.home).unwrap().is_empty());
    assert_eq!(fixture.latest()["error"], CACHE_CLEAR_ERROR);
}

#[test]
fn upgrading_legacy_grants_and_local_forget_cancel_pending_reactivation() {
    let fixture = Fixture::new();
    fixture.open("fixture").command(command("authorize"));
    let mut legacy: Vec<Value> =
        serde_json::from_slice(&fs::read(&fixture.grants).unwrap()).unwrap();
    let grant = legacy[0].as_object_mut().unwrap();
    grant.remove("disabled");
    grant.remove("lastConnectedAt");
    fs::write(&fixture.grants, serde_json::to_vec(&legacy).unwrap()).unwrap();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("machines"));
    assert_eq!(fixture.machine()["disabled"], false);
    assert!(fixture.machine()["lastConnectedAt"].is_null());
    let result = snapshot(&mut hosts);
    assert_eq!(result["remote"]["status"], "ready");
    assert!(result["remote"]["lastConnectedAt"].is_number());
    for action in ["disable", "forget"] {
        hosts.commands.enqueue(command("enable"));
        hosts.commands.enqueue(command("authorize"));
        hosts.commands.enqueue(command("test"));
        hosts.commands.enqueue(command(action));
        hosts.send_snapshot(result.clone(), |event| {
            assert!(event["error"].is_string());
            assert!(event["used"].is_null());
        });
        hosts.process_revocations();
        for _ in 0..4 {
            assert!(hosts.commands.next_command().is_none());
        }
    }
    assert!(load_grants(&fixture.home).unwrap().is_empty());
    assert_eq!(fixture.connections.lock().unwrap().len(), 2);
}

#[test]
fn ssh_test_preserves_connection_error_until_a_dashboard_retry_refreshes_the_composer() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    let refreshes = Arc::new(Mutex::new(Vec::new()));
    let events = refreshes.clone();
    hosts.invalidate = Box::new(move |id| events.lock().unwrap().push(id));
    let session = hosts
        .machines
        .get_mut(TARGET)
        .unwrap()
        .session
        .as_mut()
        .unwrap();
    session.last_used = Instant::now() - IDLE;
    hosts.tick();
    let normal = hosts.connector;
    hosts.connector = Box::new(|_, _| {
        let mut ssh = Command::new("/bin/sh");
        ssh.args([
            "-c",
            "echo 'ssh: connect to host lab port 22: Connection refused' >&2; exit 255",
        ]);
        Ok(ssh)
    });
    let original = history(&mut hosts, &fixture, 0);
    hosts.connector = normal;
    hosts.command(command("test"));
    assert!(fixture.machine()["message"]
        .as_str()
        .unwrap()
        .contains("测试通过"));
    assert_eq!(fixture.machine()["status"], "offline");
    assert_eq!(history(&mut hosts, &fixture, 0)["error"], original["error"]);
    assert!(refreshes.lock().unwrap().is_empty());
    hosts.command(json!({"action":"history","retry":true,"hostId":TARGET,"days":0}));
    assert_eq!(fixture.latest()["snapshot"]["input"], 10000);
    history(&mut hosts, &fixture, 0);
    assert_eq!(*refreshes.lock().unwrap(), [TARGET]);
}

fn analysis_request(alias: &str) -> Value {
    json!({
        "action": "analysis",
        "request": "statistics-window",
        "targets": {"": "", (TARGET): alias},
        "range": {
            "start": 1735689600, "end": 1735776000,
            "boundaries": [1735689600, 1735776000],
            "previousStart": 1735603200, "salt": "ef".repeat(32)
        }
    })
}

#[test]
fn analysis_excludes_mirrors_and_deduplicates_overlapping_readers() {
    let fixture = Fixture::new();
    fs::copy(
        fixture.home.join("guest/.codex/state_5.sqlite"),
        fixture.home.join(".codex/state_5.sqlite"),
    )
    .unwrap();
    let mut hosts = fixture.open("fixture");
    hosts.command(command("authorize"));
    hosts.command(analysis_request("lab"));
    let mirrored = fixture.latest();
    let report = &mirrored["report"];
    assert_eq!(report["included"], json!(["", TARGET]), "{mirrored}");
    assert_eq!(report["current"]["requests"], 1);
    assert_eq!(report["duplicates"], 0);
    assert_eq!(report["projects"][0]["source"], TARGET);
    fixture
        .index
        .execute(
            "DELETE FROM settings WHERE key='thread-project-membership-host-ids'",
            [],
        )
        .unwrap();
    hosts.command(analysis_request("lab"));
    let merged = fixture.latest();
    let report = &merged["report"];
    assert_eq!(report["included"], json!(["", TARGET]), "{merged}");
    assert_eq!(report["duplicates"], 1);
    assert_eq!(report["current"]["input"], 10000);
    assert_eq!(report["current"]["cached"], 8000);
    assert_eq!(report["current"]["output"], 100);
    assert!(!merged.to_string().contains(THREAD));
}

#[test]
fn analysis_respects_alias_pause_cancellation_and_queued_revocation() {
    let fixture = Fixture::new();
    let mut hosts = fixture.open("fixture");
    hosts.command(analysis_request("lab"));
    assert!(fixture.connections.lock().unwrap().is_empty());
    hosts.command(command("authorize"));
    hosts.command(analysis_request("different-alias"));
    assert_eq!(fixture.latest()["report"]["included"], json!([]));
    hosts
        .commands
        .enqueue(json!({"action":"cancelAnalysis","request":"statistics-window"}));
    hosts.command(analysis_request("lab"));
    assert!(fixture.latest()["report"].is_null());
    hosts.commands.next_command();
    hosts.commands.enqueue(command("disable"));
    hosts.command(analysis_request("lab"));
    assert!(fixture.latest()["report"].is_null());
    hosts.command(hosts.commands.next_command().unwrap());
    hosts.command(analysis_request("lab"));
    assert_eq!(fixture.latest()["report"]["included"], json!([]));
    assert_eq!(fixture.connections.lock().unwrap().len(), 1);
}
