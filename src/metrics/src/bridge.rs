mod desktop;
mod stats;

#[cfg(test)]
mod tests;

use crate::remote::NativeCommands;
use desktop::Desktop;
use serde_json::{json, Value};
use std::env;
use std::fs;
use std::io::{self, BufRead, BufReader, Write};
use std::os::unix::{io::AsRawFd, net::UnixStream, process::CommandExt};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Sender};
use std::thread;

struct Resources {
    cards: String,
    composer: String,
    controls_css: String,
    cards_css: String,
}

impl Resources {
    fn read(root: &Path) -> io::Result<Self> {
        let ui = root.join("ui");
        Ok(Self {
            cards: fs::read_to_string(ui.join("cards.js"))?,
            composer: fs::read_to_string(ui.join("composer.js"))?,
            controls_css: fs::read_to_string(ui.join("composer.css"))?,
            cards_css: fs::read_to_string(ui.join("cards.css"))?,
        })
    }
}

struct Document {
    session: String,
    loader: String,
    context: u64,
}

enum Job {
    CommandReady,
    Snapshot {
        document: Document,
        request: u64,
        query: Value,
    },
    Status {
        sequence: u64,
        state: String,
        thread: String,
    },
}

enum Event {
    Desktop(Value),
    CommandReady,
    Settings(Value),
    Native(Value),
    Refresh(String),
    Snapshot {
        document: Document,
        request: u64,
        data: Value,
    },
    Status {
        sequence: u64,
        message: Value,
    },
    WorkerFailed,
    Disconnected,
}

fn launch(mut command: Command) -> io::Result<(Child, UnixStream, UnixStream)> {
    let (output, client_input) = UnixStream::pair()?;
    let (input, client_output) = UnixStream::pair()?;
    let read_fd = client_input.as_raw_fd();
    let write_fd = client_output.as_raw_fd();
    if read_fd <= 3 || write_fd <= 4 {
        return Err(io::Error::other("Unexpected debugging pipe descriptors"));
    }
    command
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // SAFETY: Both sockets remain open through spawn. Only async-signal-safe
    // dup2 runs in the child, mapping Chromium's input to fd 3 and output to fd 4.
    unsafe {
        command.pre_exec(move || {
            if libc::dup2(read_fd, 3) < 0 || libc::dup2(write_fd, 4) < 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        });
    }
    Ok((command.spawn()?, input, output))
}

fn read_desktop(input: UnixStream, events: Sender<Event>) {
    for packet in BufReader::new(input).split(0) {
        let Ok(packet) = packet else { break };
        match serde_json::from_slice(&packet) {
            Ok(message) => {
                if events.send(Event::Desktop(message)).is_err() {
                    return;
                }
            }
            Err(_) => eprintln!("无法解析客户端消息。"),
        }
    }
    let _ = events.send(Event::Disconnected);
}

fn read_settings(input: impl BufRead, events: Sender<Event>, commands: &NativeCommands) {
    for line in input.lines() {
        let Ok(line) = line else { break };
        match serde_json::from_str::<Value>(&line) {
            Ok(message) if message.is_object() => {
                let event = if message.get("action").is_some() {
                    commands.enqueue(message);
                    Event::CommandReady
                } else {
                    Event::Settings(message)
                };
                if events.send(event).is_err() {
                    break;
                }
            }
            _ => eprintln!("无法解析输入框设置。"),
        }
    }
    // Closing the menu bar must leave the client's debugging pipe alive.
}

pub fn run(home: &Path) -> io::Result<()> {
    let executable = env::current_exe()?;
    let root = executable
        .parent()
        .and_then(Path::parent)
        .ok_or_else(|| io::Error::other("Missing bundle resources"))?;
    let mut command = Command::new("/Applications/ChatGPT.app/Contents/MacOS/ChatGPT");
    command.arg("--remote-debugging-pipe");
    if let Some(profile) =
        env::var_os("CODEX_ELECTRON_USER_DATA_PATH").filter(|path| !path.is_empty())
    {
        let mut argument = std::ffi::OsString::from("--user-data-dir=");
        argument.push(profile);
        command.arg(argument);
    }
    run_client(
        home,
        root,
        command,
        BufReader::new(io::stdin()),
        io::stdout(),
    )
}

fn run_client(
    home: &Path,
    root: &Path,
    command: Command,
    settings: impl BufRead + Send + 'static,
    native: impl Write,
) -> io::Result<()> {
    let resources = Resources::read(root)?;
    let (mut child, input, output) = launch(command)?;
    let (events, inbox) = mpsc::channel();
    let commands = NativeCommands::default();
    let (jobs, worker) = stats::start(home, root, events.clone(), commands.clone());
    let mut desktop = Desktop::new(resources, output, jobs, native);
    desktop.report(json!({"state":"started","pid":child.id()}));
    let settings_events = events.clone();
    thread::spawn(move || read_settings(settings, settings_events, &commands));
    thread::spawn(move || read_desktop(input, events));
    if desktop.listen(inbox).is_err() {
        desktop.report(json!({"state":"failed"}));
    }
    desktop.report(json!({"state":"disconnected"}));
    // Keep the write end open until the client exits, even on a protocol error.
    let status = child.wait()?;
    drop(desktop);
    worker
        .join()
        .map_err(|_| io::Error::other("Statistics worker failed"))?;
    if !status.success() {
        return Err(io::Error::other("ChatGPT exited unexpectedly"));
    }
    Ok(())
}
