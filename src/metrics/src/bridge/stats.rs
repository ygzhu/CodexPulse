use super::{Event, Job, NativeCommands};
use crate::{remote::RemoteHosts, statistics_reply, Reader, Storage};
use serde_json::json;
use std::path::Path;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const MAINTENANCE_INTERVAL: Duration = Duration::from_secs(1);

pub(super) fn start(
    home: &Path,
    root: &Path,
    events: Sender<Event>,
    commands: NativeCommands,
) -> (Sender<Job>, JoinHandle<()>) {
    let home = home.to_owned();
    let root = root.to_owned();
    spawn(events, move |events, jobs| {
        serve(&home, &root, events, jobs, commands)
    })
}

pub(super) fn spawn(
    events: Sender<Event>,
    run: impl FnOnce(&Sender<Event>, Receiver<Job>) + std::panic::UnwindSafe + Send + 'static,
) -> (Sender<Job>, JoinHandle<()>) {
    let (sender, jobs) = mpsc::channel();
    let worker = thread::spawn(move || {
        if std::panic::catch_unwind(|| run(&events, jobs)).is_err() {
            let _ = events.send(Event::WorkerFailed);
        }
    });
    (sender, worker)
}

// SSH, SQLite and tokenization can all block. Only this worker owns the readers.
fn serve(
    home: &Path,
    root: &Path,
    events: &Sender<Event>,
    jobs: Receiver<Job>,
    commands: NativeCommands,
) {
    let reports = events.clone();
    let refresh = events.clone();
    let mut remote = RemoteHosts::new(
        home,
        root,
        Box::new(move |value| {
            let _ = reports.send(Event::Native(value));
        }),
        Box::new(move |host| {
            let _ = refresh.send(Event::Refresh(host));
        }),
    );
    remote.commands = commands;
    process_jobs(home, events, jobs, remote);
}

fn process_jobs(home: &Path, events: &Sender<Event>, jobs: Receiver<Job>, mut remote: RemoteHosts) {
    remote.command(json!({"action":"machines"}));
    let storage = Storage::local(home);
    let mut reader = Reader::default();
    let mut next_tick = Instant::now() + MAINTENANCE_INTERVAL;
    loop {
        if Instant::now() >= next_tick {
            remote.tick();
            next_tick = Instant::now() + MAINTENANCE_INTERVAL;
        }
        if reader.idle_remaining().is_some_and(|time| time.is_zero()) {
            reader.release_tokenizer();
        }
        let job = match jobs.recv_timeout(next_tick.saturating_duration_since(Instant::now())) {
            Ok(job) => job,
            Err(RecvTimeoutError::Timeout) => {
                remote.process_revocations();
                continue;
            }
            Err(RecvTimeoutError::Disconnected) => break,
        };
        remote.process_revocations();
        let sent = match job {
            Job::CommandReady => {
                if let Some(command) = remote.commands.next_command() {
                    remote.command(command);
                }
                continue;
            }
            Job::Snapshot {
                document,
                request,
                query,
            } => {
                let data = remote.snapshot(&query).unwrap_or_else(|| {
                    let local = json!({
                        "metrics":true,
                        "thread":query["thread"],
                        "details": !query["thread"].is_null() && query["details"] == true
                    });
                    statistics_reply(reader.query(&storage, &local))
                });
                remote.send_snapshot(data, |data| {
                    events
                        .send(Event::Snapshot {
                            document,
                            request,
                            data,
                        })
                        .is_ok()
                })
            }
            Job::Status {
                sequence,
                state,
                thread,
            } => {
                let mut message = json!({"state":state});
                if let Some(host) = remote.host_id(&thread) {
                    message["hostId"] = json!(host);
                }
                if state == "connected" {
                    message["thread"] = json!(thread);
                }
                events.send(Event::Status { sequence, message }).is_ok()
            }
        };
        if !sent {
            break;
        }
    }
    // A native revoke remains effective even if the desktop closed its inbox.
    remote.process_revocations();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bridge::Document;
    use crate::remote::tests::{command, Fixture, THREAD};

    #[test]
    fn revoke_preempts_a_blocked_reconnect_and_survives_desktop_exit() {
        let fixture = Fixture::new();
        fixture.open("fixture").command(command("authorize"));
        assert!(fixture.grants.exists());
        let home = fixture.home.clone();
        let (started, connections) = mpsc::channel();
        let remote = fixture.blocked_reconnect(started);
        let commands = remote.commands.clone();
        let (events, desktop) = mpsc::channel();
        let (sender, jobs) = mpsc::channel();
        let worker = thread::spawn(move || process_jobs(&home, &events, jobs, remote));
        sender
            .send(Job::Snapshot {
                document: Document {
                    session: "target".into(),
                    loader: "loader".into(),
                    context: 1,
                },
                request: 1,
                query: json!({"thread":THREAD}),
            })
            .unwrap();
        assert_eq!(
            connections.recv_timeout(Duration::from_secs(2)).unwrap(),
            "lab"
        );
        let (native, incoming) = mpsc::channel();
        let before_revoke = Instant::now();
        for action in ["authorize", "revoke"] {
            crate::bridge::read_settings(
                command(action).to_string().as_bytes(),
                native.clone(),
                &commands,
            );
            assert!(matches!(incoming.recv().unwrap(), Event::CommandReady));
            sender.send(Job::CommandReady).unwrap();
        }
        drop(desktop);
        drop(sender);
        worker.join().unwrap();
        assert_eq!(std::fs::read_to_string(&fixture.grants).unwrap(), "[]");
        assert!(before_revoke.elapsed() < Duration::from_secs(1));
        assert!(connections.try_recv().is_err());
    }
}
