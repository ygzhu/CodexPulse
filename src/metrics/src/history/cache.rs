//! Incremental history cache. The schema and byte keys match the v0.5.0 reader.
use crate::rollout::read_boundary;
use crate::samples::{cached_input, message_sample, quota_samples, timestamp_ms};
use anyhow::{ensure, Context, Result};
use memchr::memmem;
use rusqlite::{params, types::Value as SqlValue, Connection, OpenFlags, OptionalExtension};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::fs::{DirBuilder, File};
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::os::unix::fs::{DirBuilderExt, MetadataExt};
use std::path::Path;

const READ_CHUNK_BYTES: usize = 64 * 1024;
const MARKERS: [&[u8]; 3] = [
    br#""token_usage_record""#,
    br#""AgentMessage""#,
    br#""rate_limits""#,
];

pub type ThreadKey = [u8; 32];

#[derive(Default)]
pub struct Sources {
    pub current: Option<ThreadKey>,
    pub account: Option<String>,
    pub skipped: usize,
}

pub fn open(home: &Path) -> Result<Connection> {
    let directory = home.join("Library/Caches/io.github.ygzhu.codex-pulse");
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&directory)?;
    let cache = Connection::open(directory.join("history.sqlite"))?;
    cache.execute_batch(
        "
        PRAGMA foreign_keys = ON;
        CREATE TABLE IF NOT EXISTS logs (
            thread BLOB PRIMARY KEY, device INTEGER, inode INTEGER, modified INTEGER,
            size INTEGER, offset INTEGER, boundary BLOB
        );
        CREATE TABLE IF NOT EXISTS requests (
            thread BLOB REFERENCES logs ON DELETE CASCADE, response BLOB,
            at INTEGER, model TEXT, input INTEGER, output INTEGER, cached INTEGER,
            PRIMARY KEY(thread, response)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS messages (
            thread BLOB REFERENCES logs ON DELETE CASCADE, message BLOB,
            at INTEGER, output INTEGER, duration INTEGER, PRIMARY KEY(thread, message)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS quotas (
            thread BLOB REFERENCES logs ON DELETE CASCADE, at INTEGER, minutes INTEGER,
            resets INTEGER, remaining REAL, PRIMARY KEY(thread, at, minutes)
        ) WITHOUT ROWID;
    ",
    )?;
    Ok(cache)
}

struct Rollout {
    id: String,
    path: Option<String>,
    archived: bool,
    account: Option<String>,
    user: Option<String>,
}

fn read_rollouts(home: &Path) -> Result<Vec<Rollout>> {
    let index = Connection::open_with_flags(
        home.join(".codex/state_5.sqlite"),
        OpenFlags::SQLITE_OPEN_READ_ONLY,
    )?;
    let owner_fields: i64 = index.query_row(
        "SELECT count(*) FROM pragma_table_info('threads')
         WHERE name IN ('creator_account_id', 'creator_user_id')",
        [],
        |row| row.get(0),
    )?;
    let query = if owner_fields == 2 {
        "SELECT id, rollout_path, archived, creator_account_id, creator_user_id
         FROM threads WHERE thread_source='user'"
    } else {
        "SELECT id, rollout_path, archived, NULL AS creator_account_id, NULL AS creator_user_id
         FROM threads WHERE thread_source='user'"
    };
    let mut statement = index.prepare(query)?;
    let rows = statement.query_map([], |row| {
        Ok(Rollout {
            id: row.get("id")?,
            path: row.get("rollout_path")?,
            archived: row.get("archived")?,
            account: row.get("creator_account_id")?,
            user: row.get("creator_user_id")?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

fn owner_key(account: &str, user: &str) -> Result<String> {
    // Retain the v0.5.0 notification key, including Python's JSON spacing and ASCII escapes.
    let mut encoded = String::new();
    let pair = format!(
        "[{}, {}]",
        serde_json::to_string(account)?,
        serde_json::to_string(user)?
    );
    for unit in pair.encode_utf16() {
        if unit < 0x7f {
            encoded.push(unit as u8 as char);
        } else {
            use std::fmt::Write;
            write!(&mut encoded, "\\u{unit:04x}")?;
        }
    }
    Ok(format!("{:x}", Sha256::digest(encoded)))
}

pub fn refresh(cache: &Connection, home: &Path, active: Option<&str>) -> Result<Sources> {
    let mut sources = Sources::default();
    let mut statement = cache.prepare("SELECT thread FROM logs")?;
    let mut obsolete = statement
        .query_map([], |row| row.get::<_, ThreadKey>("thread"))?
        .collect::<rusqlite::Result<HashSet<_>>>()?;
    for rollout in read_rollouts(home)? {
        let key = Sha256::digest(&rollout.id).into();
        obsolete.remove(&key);
        if let Err(error) = index_log(cache, &rollout, &key) {
            if error.is::<rusqlite::Error>() {
                return Err(error);
            }
            // Do not return partial results from an unreadable or malformed rollout.
            cache.execute("DELETE FROM logs WHERE thread=?", [key])?;
            sources.skipped += 1;
            continue;
        }
        if !rollout.archived && active == Some(rollout.id.as_str()) {
            sources.current = Some(key);
            if let (Some(account), Some(user)) = (rollout.account, rollout.user) {
                if !account.is_empty() && !user.is_empty() {
                    sources.account = Some(owner_key(&account, &user)?);
                }
            }
        }
    }
    for key in obsolete {
        cache.execute("DELETE FROM logs WHERE thread=?", [key])?;
    }
    Ok(sources)
}

struct SavedLog {
    device: u64,
    inode: u64,
    modified: i64,
    size: u64,
    offset: u64,
    boundary: [u8; 32],
}

fn index_log(cache: &Connection, rollout: &Rollout, key: &ThreadKey) -> Result<()> {
    let mut file = File::open(rollout.path.as_ref().context("missing rollout path")?)?;
    let stat = file.metadata()?;
    ensure!(stat.is_file(), "not a regular rollout file");
    let modified = stat.mtime() * 1_000_000_000 + stat.mtime_nsec();
    let saved = cache
        .query_row("SELECT * FROM logs WHERE thread=?", [key], |row| {
            Ok(SavedLog {
                device: row.get("device")?,
                inode: row.get("inode")?,
                modified: row.get("modified")?,
                size: row.get("size")?,
                offset: row.get("offset")?,
                boundary: row.get("boundary")?,
            })
        })
        .optional()?;
    let mut offset = 0;
    if let Some(previous) =
        saved.filter(|data| data.device == stat.dev() && data.inode == stat.ino())
    {
        if previous.modified == modified && previous.size == stat.len() {
            return Ok(());
        }
        if stat.len() > previous.size
            && read_boundary(&mut file, previous.offset)? == previous.boundary
        {
            offset = previous.offset;
        }
    }
    if offset == 0 {
        cache.execute("DELETE FROM logs WHERE thread=?", [key])?;
        cache.execute("INSERT INTO logs(thread) VALUES (?)", [key])?;
    }
    file.seek(SeekFrom::Start(offset))?;
    let mut log = BufReader::with_capacity(READ_CHUNK_BYTES, file);
    let mut chunk = Vec::with_capacity(READ_CHUNK_BYTES);
    while let Some((position, record)) = next_measurement(&mut log, &mut chunk, &mut offset)? {
        let owner = &record["payload"]["thread_id"];
        if owner.is_null() || owner == &rollout.id {
            insert_measurement(cache, key, &record, position)?;
        }
    }
    let boundary = read_boundary(log.get_mut(), offset)?;
    cache.execute(
        "UPDATE logs SET device=?, inode=?, modified=?, size=?, offset=?, boundary=? WHERE thread=?",
        params![stat.dev(), stat.ino(), modified, stat.len(), offset, boundary, key],
    )?;
    Ok(())
}

// Ignore large images and tool results in bounded chunks. Advance the saved position
// only after a newline. Keep enough bytes to recognize a marker split across chunks.
fn next_measurement(
    log: &mut BufReader<File>,
    chunk: &mut Vec<u8>,
    offset: &mut u64,
) -> Result<Option<(u64, Value)>> {
    let overlap = MARKERS.iter().map(|marker| marker.len()).max().unwrap() - 1;
    loop {
        let start = *offset;
        chunk.clear();
        let mut size = 0;
        let mut matched = false;
        loop {
            let read = log
                .by_ref()
                .take(READ_CHUNK_BYTES as u64)
                .read_until(b'\n', chunk)?;
            if read == 0 {
                return Ok(None);
            }
            size += read;
            matched = matched
                || MARKERS
                    .iter()
                    .any(|marker| memmem::find(chunk, marker).is_some());
            if chunk.ends_with(b"\n") {
                break;
            }
            let keep = overlap.min(chunk.len());
            let tail_start = chunk.len() - keep;
            chunk.copy_within(tail_start.., 0);
            chunk.truncate(keep);
        }
        *offset += size as u64;
        if !matched {
            continue;
        }
        if size > chunk.len() {
            log.seek(SeekFrom::Start(start))?;
            chunk.resize(size, 0);
            log.read_exact(chunk)?;
        }
        return Ok(Some((start, serde_json::from_slice(chunk)?)));
    }
}

fn insert_measurement(
    cache: &Connection,
    thread: &ThreadKey,
    record: &Value,
    offset: u64,
) -> Result<()> {
    let payload = &record["payload"];
    if record["type"] == "token_usage_record" {
        let usage = &payload["usage"];
        let Some(inputs) = usage["input_tokens"].as_i64().filter(|count| *count >= 0) else {
            return Ok(());
        };
        let Some(outputs) = usage["output_tokens"].as_i64().filter(|count| *count >= 0) else {
            return Ok(());
        };
        let Some(response) = payload["response_id"].as_str().filter(|id| !id.is_empty()) else {
            return Ok(());
        };
        let model = payload["model"]
            .as_str()
            .filter(|value| !value.is_empty())
            .unwrap_or("未知模型");
        cache
            .prepare_cached("INSERT OR IGNORE INTO requests VALUES (?, ?, ?, ?, ?, ?, ?)")?
            .execute(params![
                thread,
                &Sha256::digest(response)[..],
                timestamp_ms(record)?.div_euclid(1000),
                model,
                inputs,
                outputs,
                cached_input(usage)
            ])?;
    } else if record["type"] == "event_msg" {
        if payload["type"] == "item_completed" && payload["item"]["type"] == "AgentMessage" {
            if let Some(sample) = message_sample(payload) {
                // Offsets distinguish separate messages when no replay identifier is available.
                let message = match payload["item"]["id"].as_str().filter(|id| !id.is_empty()) {
                    Some(id) => SqlValue::Blob(Sha256::digest(id).to_vec()),
                    None => SqlValue::Integer(offset.try_into()?),
                };
                cache
                    .prepare_cached("INSERT OR IGNORE INTO messages VALUES (?, ?, ?, ?, ?)")?
                    .execute(params![
                        thread,
                        message,
                        sample.at.div_euclid(1000),
                        sample.output,
                        sample.duration_ms
                    ])?;
            }
        }
        for quota in quota_samples(record)? {
            cache
                .prepare_cached("INSERT OR REPLACE INTO quotas VALUES (?, ?, ?, ?, ?)")?
                .execute(params![
                    thread,
                    quota.at,
                    quota.minutes,
                    quota.resets_at.filter(|reset| *reset > 0),
                    100.0 - quota.used_percent
                ])?;
        }
    }
    Ok(())
}
