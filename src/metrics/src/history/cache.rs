//! Incremental history cache. Keep the v0.5.0 tables and byte keys readable by older apps.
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
const MARKERS: [&[u8]; 4] = [
    br#""token_usage_record""#,
    br#""AgentMessage""#,
    br#""rate_limits""#,
    br#""task_complete""#,
];

pub type ThreadKey = [u8; 32];

#[derive(Default)]
pub struct Sources {
    pub current: Option<ThreadKey>,
    pub account: Option<String>,
    pub skipped: usize,
}

pub fn open(directory: &Path) -> Result<Connection> {
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(directory)?;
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
        CREATE TABLE IF NOT EXISTS turn_models (
            thread BLOB REFERENCES logs ON DELETE CASCADE, turn BLOB, model TEXT,
            PRIMARY KEY(thread, turn)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS message_turns (
            thread BLOB REFERENCES logs ON DELETE CASCADE, message BLOB, turn BLOB,
            PRIMARY KEY(thread, message)
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS turn_latencies (
            thread BLOB REFERENCES logs ON DELETE CASCADE, turn BLOB, at INTEGER, ttft INTEGER,
            PRIMARY KEY(thread, turn)
        ) WITHOUT ROWID;
        CREATE VIEW IF NOT EXISTS analysis_samples AS
            SELECT m.thread, m.message AS sample, m.at, t.model, m.output, m.duration, NULL AS ttft
            FROM messages m
            LEFT JOIN message_turns link USING (thread, message)
            LEFT JOIN turn_models t ON t.thread=m.thread AND t.turn=link.turn
            UNION ALL
            SELECT l.thread, l.turn, l.at, t.model, NULL, NULL, l.ttft
            FROM turn_latencies l LEFT JOIN turn_models t USING (thread, turn);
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

fn read_rollouts(index_path: &Path) -> Result<Vec<Rollout>> {
    let index = Connection::open_with_flags(index_path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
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

pub fn refresh(cache: &Connection, index_path: &Path, active: Option<&str>) -> Result<Sources> {
    // Earlier indexes did not track turns. Rebuild once inside the caller’s refresh
    // transaction so the offset and the new measurements are committed together.
    let version: i64 = cache.pragma_query_value(None, "user_version", |row| row.get(0))?;
    if version == 0 {
        cache.execute_batch("DELETE FROM logs; PRAGMA user_version = 1;")?;
    }
    let mut sources = Sources::default();
    let mut statement = cache.prepare("SELECT thread FROM logs")?;
    let mut obsolete = statement
        .query_map([], |row| row.get::<_, ThreadKey>("thread"))?
        .collect::<rusqlite::Result<HashSet<_>>>()?;
    for rollout in read_rollouts(index_path)? {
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

fn turn_key(payload: &Value) -> Option<[u8; 32]> {
    let turn = payload["turn_id"].as_str().filter(|id| !id.is_empty())?;
    Some(Sha256::digest(turn).into())
}

fn insert_latency(cache: &Connection, thread: &ThreadKey, record: &Value) -> Result<()> {
    let payload = &record["payload"];
    let Some(turn) = turn_key(payload) else {
        return Ok(());
    };
    let Some(latency) = payload["time_to_first_token_ms"]
        .as_i64()
        .filter(|ms| *ms >= 0)
    else {
        return Ok(());
    };
    let completion = payload["completed_at"]
        .as_i64()
        .or_else(|| timestamp_ms(record).ok().map(|ms| ms.div_euclid(1000)));
    let Some(at) = completion.filter(|at| *at >= 0) else {
        return Ok(());
    };
    cache
        .prepare_cached("INSERT OR IGNORE INTO turn_latencies VALUES (?, ?, ?, ?)")?
        .execute(params![thread, turn, at, latency])?;
    Ok(())
}

fn insert_request(cache: &Connection, thread: &ThreadKey, record: &Value) -> Result<()> {
    let payload = &record["payload"];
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
    let model = payload["model"].as_str().filter(|value| !value.is_empty());
    let inserted = cache
        .prepare_cached("INSERT OR IGNORE INTO requests VALUES (?, ?, ?, ?, ?, ?, ?)")?
        .execute(params![
            thread,
            &Sha256::digest(response)[..],
            timestamp_ms(record)?.div_euclid(1000),
            model.unwrap_or("未知模型"),
            inputs,
            outputs,
            cached_input(usage)
        ])?;
    if inserted == 0 {
        return Ok(());
    }
    if let Some(turn) = turn_key(payload) {
        // A missing or conflicting model makes this turn unattributable. A later
        // request cannot resolve the ambiguity, so NULL stays NULL.
        cache
            .prepare_cached(
                "INSERT INTO turn_models VALUES (?, ?, ?)
             ON CONFLICT(thread, turn) DO UPDATE SET model=NULL
             WHERE turn_models.model IS NOT excluded.model",
            )?
            .execute(params![thread, turn, model])?;
    }
    Ok(())
}

fn insert_message(
    cache: &Connection,
    thread: &ThreadKey,
    payload: &Value,
    offset: u64,
) -> Result<()> {
    let Some(sample) = message_sample(payload) else {
        return Ok(());
    };
    // Offsets distinguish separate messages when no replay identifier is available.
    let message = match payload["item"]["id"].as_str().filter(|id| !id.is_empty()) {
        Some(id) => SqlValue::Blob(Sha256::digest(id).to_vec()),
        None => SqlValue::Integer(offset.try_into()?),
    };
    let inserted = cache
        .prepare_cached("INSERT OR IGNORE INTO messages VALUES (?, ?, ?, ?, ?)")?
        .execute(params![
            thread,
            message,
            sample.at.div_euclid(1000),
            sample.output,
            sample.duration_ms
        ])?;
    if inserted == 0 {
        return Ok(());
    }
    if let Some(turn) = turn_key(payload) {
        cache
            .prepare_cached("INSERT INTO message_turns VALUES (?, ?, ?)")?
            .execute(params![thread, message, turn])?;
    }
    Ok(())
}

fn insert_measurement(
    cache: &Connection,
    thread: &ThreadKey,
    record: &Value,
    offset: u64,
) -> Result<()> {
    if record["type"] == "token_usage_record" {
        return insert_request(cache, thread, record);
    }
    if record["type"] != "event_msg" {
        return Ok(());
    }
    let payload = &record["payload"];
    if payload["type"] == "task_complete" {
        return insert_latency(cache, thread, record);
    }
    if payload["type"] == "item_completed" && payload["item"]["type"] == "AgentMessage" {
        return insert_message(cache, thread, payload, offset);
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
    Ok(())
}
