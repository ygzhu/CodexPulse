mod history;
mod reader;
mod rollout;
mod samples;
mod session;
mod window;

use reader::Reader;
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};
use std::path::Path;
use std::sync::mpsc::{sync_channel, RecvTimeoutError};
use std::thread;

fn respond(request: &str, run: impl FnOnce(&Value) -> anyhow::Result<Value>) -> io::Result<()> {
    // Errors from the filesystem, parser or database can contain private paths and data.
    let reply = match serde_json::from_str(request) {
        Ok(query) => match run(&query) {
            Ok(value) => value,
            Err(error) if error.is::<rusqlite::Error>() => {
                json!({"error":"无法读取 Codex 索引或统计缓存。"})
            }
            Err(error) if error.is::<io::Error>() => {
                json!({"error":"无法读取本地日志或访问统计缓存。"})
            }
            Err(_) => json!({"error":"无法解析统计请求或本地会话记录。"}),
        },
        Err(_) => json!({"error":"无效的统计请求。"}),
    };
    let mut output = io::stdout().lock();
    writeln!(output, "{reply}")?;
    output.flush()
}

fn serve(home: &Path) -> io::Result<()> {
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
        respond(&line, |query| reader.query(home, query))?;
    }
    Ok(())
}

fn main() -> io::Result<()> {
    let home = std::env::var_os("HOME").ok_or_else(|| io::Error::other("HOME unavailable"))?;
    let home = Path::new(&home);
    match std::env::args().nth(1).as_deref() {
        Some("reader") => serve(home),
        Some("history") => {
            let mut line = String::new();
            io::stdin().read_line(&mut line)?;
            respond(&line, |query| history::snapshot(home, query))
        }
        _ => Err(io::Error::other("Expected reader or history")),
    }
}
