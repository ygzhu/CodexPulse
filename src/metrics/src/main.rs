#[cfg(target_os = "macos")]
mod bridge;
mod history;
mod reader;
#[cfg(target_os = "macos")]
mod remote;
mod rollout;
mod samples;
mod session;
mod window;

use reader::Reader;
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{sync_channel, RecvTimeoutError};
use std::thread;

enum Source {
    Remote,
    Local,
}

struct Storage {
    index: PathBuf,
    cache: PathBuf,
    source: Source,
}

impl Storage {
    fn remote(home: &Path) -> Self {
        use sha2::{Digest, Sha256};
        let root = std::env::var_os("CODEX_HOME")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".codex"));
        let key = Sha256::digest(root.as_os_str().as_encoded_bytes());
        Self {
            index: root.join("state_5.sqlite"),
            cache: home.join(".cache/codex-pulse").join(format!("{key:x}")),
            source: Source::Remote,
        }
    }

    fn local(home: &Path) -> Self {
        Self {
            index: home.join(".codex/state_5.sqlite"),
            cache: home.join("Library/Caches/io.github.ygzhu.codex-pulse"),
            source: Source::Local,
        }
    }
}

fn statistics_reply(result: anyhow::Result<Value>) -> Value {
    // Errors from the filesystem, parser or database can contain private paths and data.
    match result {
        Ok(value) => value,
        Err(error) if error.is::<rusqlite::Error>() => {
            json!({"error":"无法读取 Codex 索引或统计缓存。"})
        }
        Err(error) if error.is::<io::Error>() => {
            json!({"error":"无法读取日志或访问统计缓存。"})
        }
        Err(_) => json!({"error":"无法解析统计请求或会话记录。"}),
    }
}

fn respond(request: &str, run: impl FnOnce(&Value) -> anyhow::Result<Value>) -> io::Result<()> {
    let reply = match serde_json::from_str(request) {
        Ok(query) => statistics_reply(run(&query)),
        Err(_) => json!({"error":"无效的统计请求。"}),
    };
    let mut output = io::stdout().lock();
    writeln!(output, "{reply}")?;
    output.flush()
}

fn serve(storage: &Storage) -> io::Result<()> {
    // Blocking stdin must not keep the vocabulary alive when no more requests arrive.
    let (sender, requests) = sync_channel(0);
    thread::spawn(move || {
        for line in io::stdin().lock().lines() {
            if sender.send(line).is_err() {
                break;
            }
        }
    });
    let mut reader = Reader::default();
    loop {
        let line = match reader.idle_remaining() {
            Some(remaining) if remaining.is_zero() => {
                reader.release_tokenizer();
                continue;
            }
            Some(remaining) => match requests.recv_timeout(remaining) {
                Ok(request) => request?,
                Err(RecvTimeoutError::Timeout) => {
                    reader.release_tokenizer();
                    continue;
                }
                Err(RecvTimeoutError::Disconnected) => break,
            },
            None => match requests.recv() {
                Ok(request) => request?,
                Err(_) => break,
            },
        };
        respond(&line, |query| {
            if query["analytics"] == true {
                history::analytics::read_source(storage, query)
            } else if query["history"] == true {
                history::snapshot(storage, query)
            } else {
                reader.query(storage, query)
            }
        })?;
    }
    Ok(())
}

fn main() -> io::Result<()> {
    let home = std::env::var_os("HOME").ok_or_else(|| io::Error::other("HOME unavailable"))?;
    let home = Path::new(&home);
    let command = std::env::args().nth(1);
    let storage = if cfg!(target_os = "linux") || command.as_deref() == Some("remote-reader") {
        Storage::remote(home)
    } else {
        Storage::local(home)
    };
    match command.as_deref() {
        #[cfg(target_os = "macos")]
        Some("bridge") => bridge::run(home),
        Some("remote-reader") => {
            writeln!(io::stdout(), "PULSE/1 ready")?;
            io::stdout().flush()?;
            serve(&storage)
        }
        Some("reader") => serve(&storage),
        #[cfg(target_os = "macos")]
        Some("analysis") => {
            let mut line = String::new();
            io::stdin().read_line(&mut line)?;
            respond(&line, |range| {
                history::analytics::collect(range, &[String::new()], |_, query| {
                    history::analytics::read_source(&storage, query)
                })
            })
        }
        Some("history") => {
            let mut line = String::new();
            io::stdin().read_line(&mut line)?;
            respond(&line, |query| history::snapshot(&storage, query))
        }
        _ => Err(io::Error::other("Unknown pulse-core command")),
    }
}
