use super::*;
use std::io::{Read, Write};
use std::sync::mpsc::Receiver;
use std::thread::JoinHandle;
use std::time::Duration;

const THREAD: &str = "00000000-0000-4000-8000-000000000001";
const URL: &str = "app://-/index.html";
const TIMEOUT: Duration = Duration::from_secs(5);

fn bundle() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../.build/Codex Pulse.app/Contents/Resources")
}

struct Client {
    events: Sender<Event>,
    jobs: Receiver<Job>,
    commands: BufReader<UnixStream>,
    reports: JoinHandle<Vec<u8>>,
}

impl Client {
    fn connect() -> Self {
        let (pipe, client) = UnixStream::pair().unwrap();
        client.set_read_timeout(Some(TIMEOUT)).unwrap();
        let resources = Resources::read(&bundle()).unwrap();
        let (events, inbox) = mpsc::channel();
        let (worker, jobs) = mpsc::channel();
        let reports = thread::spawn(move || {
            let mut output = Vec::new();
            let mut desktop = Desktop::new(resources, pipe, worker, &mut output);
            desktop.listen(inbox).unwrap();
            output
        });
        let mut client = Self {
            events,
            jobs,
            commands: BufReader::new(client),
            reports,
        };
        let discovery = client.reply("Target.setDiscoverTargets", json!({}));
        assert_eq!(
            discovery["params"],
            json!({"discover":true,"filter":[{"type":"page"}]})
        );
        client
    }

    fn finish(mut self) -> Vec<Value> {
        self.events.send(Event::Disconnected).unwrap();
        let reports = self.reports.join().unwrap();
        assert!(self.events.send(Event::Settings(json!({}))).is_err());
        let mut remainder = Vec::new();
        self.commands.read_to_end(&mut remainder).unwrap();
        assert!(remainder.is_empty(), "unexpected client commands");
        assert!(self.jobs.try_recv().is_err(), "unexpected worker command");
        reports
            .lines()
            .map(|line| serde_json::from_str(&line.unwrap()).unwrap())
            .collect()
    }

    fn emit(&self, message: Value) {
        self.events.send(Event::Desktop(message)).unwrap();
    }

    fn reply(&mut self, method: &str, result: Value) -> Value {
        let mut bytes = Vec::new();
        self.commands.read_until(0, &mut bytes).unwrap();
        assert_eq!(bytes.pop(), Some(0));
        let request: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(request["method"], method);
        let mut reply = json!({"id":request["id"],"result":result});
        if let Some(session) = request.get("sessionId") {
            reply["sessionId"] = session.clone();
        }
        self.emit(reply);
        request
    }

    fn mount(&mut self, session: &str, context: u64) -> Value {
        let world = self.reply(
            "Page.createIsolatedWorld",
            json!({"executionContextId":context}),
        );
        assert_eq!(world["sessionId"], session);
        assert_eq!(world["params"]["worldName"], "Codex Pulse");
        for name in ["requestMeterSnapshot", "reportMeterStatus"] {
            let binding = self.reply("Runtime.addBinding", json!({}));
            assert_eq!(
                binding["params"],
                json!({"name":name,"executionContextId":context})
            );
        }
        for script in ["cards.js", "composer.js"] {
            let eval = self.reply("Runtime.evaluate", json!({}));
            assert_eq!(eval["params"]["contextId"], context);
            assert_eq!(
                eval["params"]["expression"],
                fs::read_to_string(bundle().join("ui").join(script)).unwrap()
            );
        }
        let install = self.reply("Runtime.callFunctionOn", json!({}));
        let params = &install["params"];
        assert_eq!(params["executionContextId"], context);
        assert!(params["functionDeclaration"]
            .as_str()
            .unwrap()
            .contains("installMeter"));
        for (index, css) in ["composer.css", "cards.css"].iter().enumerate() {
            assert_eq!(
                params["arguments"][index]["value"],
                fs::read_to_string(bundle().join("ui").join(css)).unwrap()
            );
        }
        params["arguments"][2]["value"].clone()
    }

    fn open(&mut self, session: &str, context: u64) -> Value {
        let target = format!("target-{session}");
        self.emit(json!({"method":"Target.targetCreated","params":{
            "targetInfo":{"targetId":target,"type":"page","url":URL}
        }}));
        let attach = self.reply("Target.attachToTarget", json!({"sessionId":session}));
        assert_eq!(attach["params"], json!({"targetId":target,"flatten":true}));
        self.reply("Page.enable", json!({}));
        self.reply(
            "Page.getFrameTree",
            json!({"frameTree":{"frame":{"url":URL,"id":"main","loaderId":"initial"}}}),
        );
        self.mount(session, context)
    }

    fn reload(&mut self, session: &str, context: u64) -> Value {
        self.emit(
            json!({"method":"Page.frameNavigated","sessionId":session,"params":{
                "frame":{"url":URL,"id":"main","loaderId":"reloaded"}
            }}),
        );
        self.mount(session, context)
    }

    fn binding(&self, session: &str, context: u64, name: &str, payload: Value) {
        self.emit(
            json!({"method":"Runtime.bindingCalled","sessionId":session,"params":{
                "name":name,"executionContextId":context,"payload":payload.to_string()
            }}),
        );
    }

    fn status(&self, session: &str, context: u64, payload: Value) {
        self.binding(session, context, "reportMeterStatus", payload);
    }
}

#[test]
fn packaged_resources_and_discovery_need_no_running_client() {
    let client = Client::connect();
    assert!(client.finish().is_empty());
}

#[test]
fn menu_follows_focus_and_ignores_old_documents() {
    let mut client = Client::connect();
    client.open("first", 1);
    client.status(
        "first",
        1,
        json!({"state":"connected","thread":THREAD,"focused":true}),
    );
    let job = client.jobs.recv_timeout(TIMEOUT).unwrap();
    let (worker, handle) = stats::start(
        &bundle().join("no-user-data"),
        &bundle(),
        client.events.clone(),
        NativeCommands::default(),
    );
    worker.send(job).unwrap();
    drop(worker);
    handle.join().unwrap();
    client.open("second", 2);
    client.status(
        "second",
        2,
        json!({"state":"reading","thread":THREAD,"focused":true}),
    );
    client.status("first", 1, json!({"state":"connected","focused":false}));
    client.reload("second", 3);
    client.status("second", 2, json!({"state":"connected","focused":true}));
    client.status("second", 3, json!({"state":"unavailable","focused":true}));
    client.status(
        "second",
        3,
        json!({"state":"connected","focused":true,"thread":"private text"}),
    );
    client.emit(json!({"method":"Target.detachedFromTarget","params":{"sessionId":"second"}}));
    client.status("second", 3, json!({"state":"connected","focused":true}));
    let reports = client.finish();
    assert!(reports.iter().any(|event| event["event"] == "machines"));
    let states: Vec<_> = reports
        .iter()
        .filter(|report| report.get("state").is_some())
        .collect();
    assert_eq!(
        json!(states),
        json!([
            {"state":"connected","thread":THREAD},{"state":"reading"},{"state":"waiting"},
            {"state":"unavailable"},{"state":"connected"},{"state":"waiting"}
        ])
    );
}

#[test]
fn settings_apply_before_install_after_mount_and_on_reload_even_after_stdin_eof() {
    let mut client = Client::connect();
    let initial =
        json!({"context":false,"session":true,"quota":true,"theme":"system","refreshSeconds":15});
    let changed =
        json!({"context":false,"session":true,"quota":false,"theme":"dark","refreshSeconds":30});
    read_settings(
        initial.to_string().as_bytes(),
        client.events.clone(),
        &NativeCommands::default(),
    );
    assert_eq!(client.open("chat", 1), initial);
    read_settings(
        changed.to_string().as_bytes(),
        client.events.clone(),
        &NativeCommands::default(),
    );
    let update = client.reply("Runtime.callFunctionOn", json!({}));
    assert_eq!(update["params"]["executionContextId"], 1);
    assert!(update["params"]["functionDeclaration"]
        .as_str()
        .unwrap()
        .contains("setMeterPreferences"));
    assert_eq!(update["params"]["arguments"][0]["value"], changed);
    assert_eq!(client.reload("chat", 2), changed);
    assert!(client.finish().is_empty());
}

#[test]
fn stopped_statistics_worker_latches_failure_across_focus_and_detach() {
    let mut client = Client::connect();
    client.open("active", 1);
    client.status("active", 1, json!({"state":"unavailable","focused":true}));
    client.binding(
        "active",
        1,
        "requestMeterSnapshot",
        json!({"request":1,"thread":THREAD}),
    );
    assert!(matches!(
        client.jobs.recv_timeout(TIMEOUT).unwrap(),
        Job::Snapshot { request: 1, .. }
    ));
    let (worker, handle) = stats::spawn(client.events.clone(), |_, _| panic!("worker failed"));
    handle.join().unwrap();
    assert!(worker.send(Job::CommandReady).is_err());
    let notification = client.reply("Runtime.callFunctionOn", json!({}));
    assert_eq!(notification["params"]["executionContextId"], 1);
    let error = &notification["params"]["arguments"][0]["value"];
    assert!(error.as_str().unwrap().contains("统计服务已断开"));
    client.binding(
        "active",
        1,
        "requestMeterSnapshot",
        json!({"request":2,"thread":null}),
    );
    let reply = client.reply("Runtime.callFunctionOn", json!({}));
    assert_eq!(
        reply["params"]["arguments"],
        json!([{"value":2},{"value":{"error":error}}])
    );
    client.status("active", 1, json!({"state":"connected","focused":true}));
    client.emit(json!({"method":"Target.detachedFromTarget","params":{"sessionId":"active"}}));
    assert_eq!(
        client.finish(),
        [
            json!({"state":"unavailable"}),
            json!({"state":"workerStopped"})
        ]
    );
}

#[test]
fn page_cannot_choose_host_grant_access_or_deliver_a_stale_response() {
    let mut client = Client::connect();
    client.emit(json!({"method":"Target.targetCreated","params":{
        "targetInfo":{"targetId":"external","type":"page","url":"https://example.com/"}
    }}));
    client.open("chat", 1);
    let hostile = json!({"request":1,"thread":THREAD,"action":"authorize","hostId":"other","details":"true","speedDetails":true});
    client.binding("other", 1, "requestMeterSnapshot", hostile.clone());
    client.binding("chat", 2, "requestMeterSnapshot", hostile.clone());
    client.binding(
        "chat",
        1,
        "requestMeterSnapshot",
        json!({"thread":THREAD,"request":9007199254740992_u64}),
    );
    client.binding("chat", 1, "requestMeterSnapshot", hostile);
    let Job::Snapshot {
        document,
        request,
        query,
    } = client.jobs.recv_timeout(TIMEOUT).unwrap()
    else {
        panic!("page invoked a native command")
    };
    assert_eq!(
        query,
        json!({"request":1,"thread":THREAD,"action":null,"details":false,"speedDetails":true})
    );
    client.reload("chat", 2);
    client
        .events
        .send(Event::Snapshot {
            document,
            request,
            data: json!({"selected":THREAD}),
        })
        .unwrap();
    client.binding(
        "chat",
        2,
        "requestMeterSnapshot",
        json!({"request":2,"thread":"private text"}),
    );
    let invalid = client.reply("Runtime.callFunctionOn", json!({}));
    assert_eq!(invalid["params"]["executionContextId"], 2);
    assert_eq!(
        invalid["params"]["arguments"],
        json!([{"value":2},{"value":{"error":"当前会话没有可用的用量记录。"}}])
    );
    client
        .events
        .send(Event::Refresh("remote".to_owned()))
        .unwrap();
    let refresh = client.reply("Runtime.callFunctionOn", json!({}));
    assert_eq!(refresh["params"]["arguments"], json!([{"value":"remote"}]));
    assert!(refresh["params"]["functionDeclaration"]
        .as_str()
        .unwrap()
        .contains("refreshMeterSource"));
    assert!(client.finish().is_empty());
}

#[test]
fn child_exchanges_nul_delimited_packets_on_chromium_descriptors() {
    let mut echo = Command::new("/bin/sh");
    echo.args(["-c", "exec /bin/cat <&3 >&4"]);
    let (mut child, input, mut output) = launch(echo).unwrap();
    let (sender, events) = mpsc::channel();
    let reader = thread::spawn(move || read_desktop(input, sender));
    output.write_all(b"{\"id\":").unwrap();
    output.write_all(b"1}\0{\"id\":2}\0").unwrap();
    for id in [1, 2] {
        let Event::Desktop(message) = events.recv_timeout(TIMEOUT).unwrap() else {
            panic!("expected desktop message")
        };
        assert_eq!(message, json!({"id":id}));
    }
    drop(output);
    assert!(matches!(
        events.recv_timeout(TIMEOUT),
        Ok(Event::Disconnected)
    ));
    assert!(child.wait().unwrap().success());
    reader.join().unwrap();
}

#[test]
fn duplicate_windows_and_navigating_away_never_reinstall_an_old_world() {
    let mut client = Client::connect();
    client.open("chat", 1);
    client.emit(json!({"method":"Target.targetInfoChanged","params":{
        "targetInfo":{"targetId":"target-chat","type":"page","url":"app://-/index.html?tab=chat"}
    }}));
    client.emit(
        json!({"method":"Page.frameNavigated","sessionId":"chat","params":{
            "frame":{"url":URL,"id":"embedded","parentId":"main","loaderId":"child"}
        }}),
    );
    client.emit(
        json!({"method":"Page.frameNavigated","sessionId":"chat","params":{
            "frame":{"url":URL,"id":"main","loaderId":"pending"}
        }}),
    );
    client.emit(
        json!({"method":"Page.frameNavigated","sessionId":"chat","params":{
            "frame":{"url":"https://example.com/","id":"main","loaderId":"pending"}
        }}),
    );
    client.reply("Page.createIsolatedWorld", json!({"executionContextId":2}));
    client.status("chat", 1, json!({"state":"connected","focused":true}));
    client.emit(json!({"method":"Target.targetDestroyed","params":{"targetId":"target-chat"}}));
    assert!(client.finish().is_empty());
}

#[test]
fn client_survives_closed_menu_pipes_and_exits_normally() {
    fn client() -> Command {
        let mut command = Command::new("/bin/bash");
        command.args(["-c", r#"
            IFS= read -r -t 5 -d '' discover <&3 || exit 1
            [[ "$discover" == *Target.setDiscoverTargets* ]] || exit 2
            printf '%s\0' '{"method":"Target.targetCreated","params":{"targetInfo":{"targetId":"chat","type":"page","url":"app://-/index.html"}}}' >&4
            IFS= read -r -t 5 -d '' attach <&3 || exit 3
            [[ "$attach" == *Target.attachToTarget* ]] || exit 4
        "#]);
        command
    }

    let home = bundle().join("no-user-data");
    let mut reports = Vec::new();
    let (input, settings_writer) = UnixStream::pair().unwrap();
    run_client(
        &home,
        &bundle(),
        client(),
        BufReader::new(input),
        &mut reports,
    )
    .unwrap();
    drop(settings_writer);
    let messages: Vec<Value> = reports
        .lines()
        .map(|line| serde_json::from_str(&line.unwrap()).unwrap())
        .collect();
    assert_eq!(messages[0]["state"], "started");
    assert!(messages[0]["pid"].as_u64().unwrap() > 1);
    assert_eq!(messages.last().unwrap()["state"], "disconnected");

    let (native, closed) = UnixStream::pair().unwrap();
    drop(closed);
    run_client(&home, &bundle(), client(), io::empty(), native).unwrap();
}
