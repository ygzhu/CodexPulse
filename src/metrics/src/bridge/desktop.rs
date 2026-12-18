use super::{Document, Event, Job, Resources};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::io::{self, Write};
use std::os::unix::net::UnixStream;
use std::sync::mpsc::{Receiver, Sender};

const SNAPSHOT: &str = "requestMeterSnapshot";
const STATUS: &str = "reportMeterStatus";
const WORKER_ERROR: &str = "统计服务已断开，请从菜单栏重新启动 ChatGPT 并启用增强。";
const MAX_SAFE_INTEGER: u64 = (1 << 53) - 1;

struct Page {
    target: String,
    loader: Option<String>,
    context: Option<u64>,
}

// Each reply advances only its own document. Navigation and other windows
// continue to receive events while a command is outstanding.
enum Next {
    Attach { target: String },
    FrameTree,
    Mount,
    World,
    BindStatus { context: u64 },
    Cards { context: u64 },
    Composer { context: u64 },
    Install { context: u64 },
    Done,
}

struct Call {
    session: Option<String>,
    next: Next,
}

pub(super) struct Desktop<W> {
    resources: Resources,
    pipe: UnixStream,
    jobs: Sender<Job>,
    native: W,
    sequence: u64,
    pending: HashMap<u64, Call>,
    targets: HashSet<String>,
    pages: HashMap<String, Page>,
    active: Option<String>,
    preferences: Value,
    status_sequence: u64,
    worker_stopped: bool,
}

fn is_client(url: &Value) -> bool {
    url.as_str().and_then(|url| url.split(['?', '#']).next()) == Some("app://-/index.html")
}

fn is_thread(value: &str) -> bool {
    value.len() == 36
        && value.bytes().enumerate().all(|(index, byte)| {
            if matches!(index, 8 | 13 | 18 | 23) {
                byte == b'-'
            } else {
                byte.is_ascii_hexdigit()
            }
        })
}

impl<W: Write> Desktop<W> {
    pub(super) fn new(
        resources: Resources,
        pipe: UnixStream,
        jobs: Sender<Job>,
        native: W,
    ) -> Self {
        Self {
            resources,
            pipe,
            jobs,
            native,
            sequence: 0,
            pending: HashMap::new(),
            targets: HashSet::new(),
            pages: HashMap::new(),
            active: None,
            preferences: Value::Null,
            status_sequence: 0,
            worker_stopped: false,
        }
    }

    pub(super) fn report(&mut self, value: Value) {
        // The launcher can quit independently of the client.
        let _ = writeln!(self.native, "{value}");
    }

    pub(super) fn listen(&mut self, inbox: Receiver<Event>) -> io::Result<()> {
        self.send(
            None,
            "Target.setDiscoverTargets",
            json!({"discover":true,"filter":[{"type":"page"}]}),
            Next::Done,
        )?;
        for event in inbox {
            match event {
                Event::Desktop(message) => self.receive(message)?,
                Event::CommandReady => self.submit(Job::CommandReady),
                Event::Settings(settings) => {
                    self.preferences = settings;
                    self.broadcast(
                        "function (preferences) { globalThis.setMeterPreferences(preferences) }",
                        self.preferences.clone(),
                    )?;
                }
                Event::Native(value) => self.report(value),
                Event::Refresh(host) => {
                    self.broadcast(
                        "function (hostId) { globalThis.refreshMeterSource(hostId) }",
                        json!(host),
                    )?;
                }
                Event::Snapshot {
                    document,
                    request,
                    data,
                } => self.deliver(document, request, data)?,
                Event::Status { sequence, message } => {
                    if self.status_sequence == sequence && !self.worker_stopped {
                        self.report(message);
                    }
                }
                Event::WorkerFailed => self.worker_failed(),
                Event::Disconnected => break,
            }
        }
        Ok(())
    }

    fn worker_failed(&mut self) {
        if !self.worker_stopped {
            self.worker_stopped = true;
            self.report(json!({"state":"workerStopped"}));
            let notified = self.broadcast(
                "function (error) { globalThis.failMeterRequests(error) }",
                json!(WORKER_ERROR),
            );
            if notified.is_err() {
                eprintln!("无法通知输入框结束待处理的统计请求。");
            }
        }
    }

    fn submit(&mut self, job: Job) {
        if self.jobs.send(job).is_err() {
            self.worker_failed();
        }
    }

    fn send(
        &mut self,
        session: Option<&str>,
        method: &str,
        params: Value,
        next: Next,
    ) -> io::Result<()> {
        self.sequence += 1;
        let mut message = json!({"id":self.sequence, "method":method, "params":params});
        if let Some(session) = session {
            message["sessionId"] = json!(session);
        }
        let mut bytes = serde_json::to_vec(&message)?;
        bytes.push(0);
        self.pipe.write_all(&bytes)?;
        self.pending.insert(
            self.sequence,
            Call {
                session: session.map(str::to_owned),
                next,
            },
        );
        Ok(())
    }

    fn receive(&mut self, message: Value) -> io::Result<()> {
        let session = message["sessionId"].as_str();
        let params = &message["params"];
        match message["method"].as_str() {
            Some("Target.targetCreated" | "Target.targetInfoChanged") => {
                let info = &params["targetInfo"];
                let Some(target) = info["targetId"].as_str() else {
                    return Ok(());
                };
                if info["type"] == "page"
                    && is_client(&info["url"])
                    && self.targets.insert(target.to_owned())
                {
                    self.send(
                        None,
                        "Target.attachToTarget",
                        json!({"targetId":target,"flatten":true}),
                        Next::Attach {
                            target: target.to_owned(),
                        },
                    )?;
                }
            }
            Some("Target.targetDestroyed") => {
                if let Some(target) = params["targetId"].as_str() {
                    self.targets.remove(target);
                    let session = self
                        .pages
                        .iter()
                        .find(|(_, page)| page.target == target)
                        .map(|(id, _)| id.clone());
                    if let Some(id) = session {
                        self.detach(&id);
                    }
                }
            }
            Some("Target.detachedFromTarget") => {
                if let Some(id) = params["sessionId"].as_str() {
                    self.detach(id);
                }
            }
            Some("Page.frameNavigated") => {
                if let Some(id) = session {
                    self.mount(id, &params["frame"])?;
                }
            }
            Some("Runtime.bindingCalled") => {
                if let Some(id) = session {
                    self.binding(id, params)?;
                }
            }
            None => self.reply(session, &message)?,
            _ => {}
        }
        Ok(())
    }

    fn detach(&mut self, session: &str) {
        if let Some(page) = self.pages.remove(session) {
            self.targets.remove(&page.target);
        }
        self.pending
            .retain(|_, call| call.session.as_deref() != Some(session));
        if self.active.as_deref() == Some(session) {
            self.active = None;
            self.status("waiting", None);
        }
    }

    fn mount(&mut self, session: &str, frame: &Value) -> io::Result<()> {
        let Some(page) = self.pages.get_mut(session) else {
            return Ok(());
        };
        if frame.get("parentId").is_some() {
            return Ok(());
        }
        let loader = frame["loaderId"]
            .as_str()
            .filter(|_| is_client(&frame["url"]));
        if loader.is_some() && loader == page.loader.as_deref() {
            return Ok(());
        }
        // A late world or evaluation reply must never continue installation
        // in another document, including navigation away from the app.
        self.pending
            .retain(|_, call| call.session.as_deref() != Some(session));
        page.context = None;
        page.loader = loader.map(str::to_owned);
        if self.active.as_deref() == Some(session) {
            self.status("waiting", None);
        }
        if loader.is_none() || !frame["id"].is_string() {
            return Ok(());
        }
        self.send(
            Some(session),
            "Page.createIsolatedWorld",
            json!({"frameId":frame["id"],"worldName":"Codex Pulse"}),
            Next::World,
        )
    }

    fn failure(&mut self, session: Option<&str>) {
        if self.active.is_none() || self.active.as_deref() == session {
            self.status("failed", None);
        }
    }

    fn reply(&mut self, session: Option<&str>, message: &Value) -> io::Result<()> {
        let Some(id) = message["id"].as_u64() else {
            return Ok(());
        };
        let Some(call) = self.pending.get(&id) else {
            return Ok(());
        };
        if call.session.as_deref() != session {
            return Ok(());
        }
        let call = self.pending.remove(&id).unwrap();
        if let Next::Attach { target } = &call.next {
            if !self.targets.contains(target) {
                return Ok(());
            }
        }
        let result = &message["result"];
        if message.get("error").is_some() || result.get("exceptionDetails").is_some() {
            self.failure(session);
            return Ok(());
        }
        match call.next {
            Next::Attach { target } => {
                let Some(id) = result["sessionId"].as_str() else {
                    self.failure(None);
                    return Ok(());
                };
                self.pages.insert(
                    id.to_owned(),
                    Page {
                        target,
                        loader: None,
                        context: None,
                    },
                );
                self.send(Some(id), "Page.enable", json!({}), Next::FrameTree)
            }
            Next::FrameTree => self.send(session, "Page.getFrameTree", json!({}), Next::Mount),
            Next::Mount => self.mount(session.unwrap(), &result["frameTree"]["frame"]),
            Next::World => {
                let Some(context) = result["executionContextId"].as_u64() else {
                    self.failure(session);
                    return Ok(());
                };
                self.send(
                    session,
                    "Runtime.addBinding",
                    json!({"name":SNAPSHOT,"executionContextId":context}),
                    Next::BindStatus { context },
                )
            }
            Next::BindStatus { context } => self.send(
                session,
                "Runtime.addBinding",
                json!({"name":STATUS,"executionContextId":context}),
                Next::Cards { context },
            ),
            Next::Cards { context } => self.send(
                session,
                "Runtime.evaluate",
                json!({"contextId":context,"expression":self.resources.cards}),
                Next::Composer { context },
            ),
            Next::Composer { context } => self.send(
                session,
                "Runtime.evaluate",
                json!({"contextId":context,"expression":self.resources.composer}),
                Next::Install { context },
            ),
            Next::Install { context } => {
                let session = session.unwrap();
                self.pages.get_mut(session).unwrap().context = Some(context);
                let settings = if self.preferences.is_null() {
                    json!({})
                } else {
                    json!({"value":self.preferences})
                };
                self.send(Some(session), "Runtime.callFunctionOn", json!({
                    "executionContextId":context,
                    "functionDeclaration":"function (controls, cards, preferences) { globalThis.installMeter(controls, cards, preferences) }",
                    "arguments":[{"value":self.resources.controls_css},{"value":self.resources.cards_css}, settings]
                }), Next::Done)
            }
            Next::Done => Ok(()),
        }
    }

    fn broadcast(&mut self, function: &str, argument: Value) -> io::Result<()> {
        let mounted: Vec<_> = self
            .pages
            .iter()
            .filter_map(|(id, page)| Some((id.clone(), page.context?)))
            .collect();
        for (session, context) in mounted {
            self.send(
                Some(&session),
                "Runtime.callFunctionOn",
                json!({
                    "executionContextId":context,"functionDeclaration":function,
                    "arguments":[{"value":argument}]
                }),
                Next::Done,
            )?;
        }
        Ok(())
    }

    fn status(&mut self, state: &str, thread: Option<&str>) {
        if self.worker_stopped {
            return;
        }
        self.status_sequence += 1;
        if let Some(thread) =
            thread.filter(|id| is_thread(id) && matches!(state, "connected" | "unavailable"))
        {
            self.submit(Job::Status {
                sequence: self.status_sequence,
                state: state.to_owned(),
                thread: thread.to_owned(),
            });
        } else {
            self.report(json!({"state":state}));
        }
    }

    fn page_status(&mut self, session: &str, payload: &Value) {
        let Some(state @ ("waiting" | "reading" | "connected" | "unavailable" | "missingControls")) =
            payload["state"].as_str()
        else {
            return;
        };
        if payload["focused"] == true {
            self.active = Some(session.to_owned());
        }
        match self.active.as_deref() {
            None => self.status("waiting", None),
            Some(active) if active == session => self.status(state, payload["thread"].as_str()),
            _ => {}
        }
    }

    fn binding(&mut self, session: &str, params: &Value) -> io::Result<()> {
        let Some(page) = self.pages.get(session) else {
            return Ok(());
        };
        let (Some(context), Some(loader)) = (page.context, page.loader.as_ref()) else {
            return Ok(());
        };
        if params["executionContextId"] != context {
            return Ok(());
        }
        let Some(text) = params["payload"].as_str() else {
            return Ok(());
        };
        let Ok(payload) = serde_json::from_str::<Value>(text) else {
            self.failure(Some(session));
            return Ok(());
        };
        if params["name"] == STATUS {
            self.page_status(session, &payload);
            return Ok(());
        }
        if params["name"] != SNAPSHOT {
            return Ok(());
        }
        let Some(request) = payload["request"]
            .as_u64()
            .filter(|value| *value <= MAX_SAFE_INTEGER)
        else {
            return Ok(());
        };
        let document = Document {
            session: session.to_owned(),
            loader: loader.to_owned(),
            context,
        };
        let valid = matches!(payload.get("thread"), Some(Value::Null))
            || payload["thread"].as_str().is_some_and(is_thread);
        if !valid {
            return self.deliver(
                document,
                request,
                json!({"error":"当前会话没有可用的用量记录。"}),
            );
        }
        if self.worker_stopped {
            return self.deliver(document, request, json!({"error":WORKER_ERROR}));
        }
        // A page can request a native prompt, never select a machine or grant access.
        let action = payload["action"]
            .as_str()
            .filter(|action| matches!(*action, "requestAuthorization" | "retry"));
        let query = json!({
            "request":request,"thread":payload["thread"],"details":payload["details"]==true,
            "speedDetails":payload["speedDetails"]==true,"action":action
        });
        self.submit(Job::Snapshot {
            document,
            request,
            query,
        });
        Ok(())
    }

    fn deliver(&mut self, document: Document, request: u64, data: Value) -> io::Result<()> {
        let Some(page) = self.pages.get(&document.session) else {
            return Ok(());
        };
        if page.loader.as_ref() != Some(&document.loader) || page.context != Some(document.context)
        {
            return Ok(());
        }
        self.send(Some(&document.session), "Runtime.callFunctionOn", json!({
            "executionContextId":document.context,
            "functionDeclaration":"function (request, data) { globalThis.receiveMeterSnapshot(request, data) }",
            "arguments":[{"value":request},{"value":data}]
        }), Next::Done)
    }
}
