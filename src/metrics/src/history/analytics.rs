//! The source first groups readings by thread, bucket and model. A second
//! query requests individual records only for threads seen on multiple hosts.
#[cfg(target_os = "macos")]
mod merge;
mod projects;
#[cfg(target_os = "macos")]
pub(crate) use merge::collect;

use super::cache;
use crate::Storage;
use anyhow::{ensure, Context, Result};
use hmac::{Hmac, Mac};
use rusqlite::{types::ValueRef, TransactionBehavior};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::Sha256;
use std::collections::{BTreeMap, HashSet};

type SigningKey = Hmac<Sha256>;

fn digest(salt: &SigningKey, fields: &[&[u8]]) -> String {
    let mut mac = salt.clone();
    for field in fields {
        mac.update(field);
    }
    format!("{:x}", mac.finalize().into_bytes())
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Range {
    start: i64,
    end: i64,
    previous_start: i64,
    previous_end: Option<i64>,
    boundaries: Vec<i64>,
    salt: String,
}

impl Range {
    fn check(&self) -> Result<()> {
        ensure!(self.previous_start < self.start && self.start < self.end);
        if let Some(last) = self.previous_end {
            ensure!(last >= self.previous_start && last <= self.start);
        }
        ensure!(self.boundaries.len() <= 371);
        ensure!(self.boundaries.first() == Some(&self.start));
        ensure!(self.boundaries.last() == Some(&self.end));
        ensure!(self.boundaries.windows(2).all(|pair| pair[0] < pair[1]));
        ensure!(self.salt.len() == 64 && self.salt.bytes().all(|b| b.is_ascii_hexdigit()));
        Ok(())
    }

    fn bucket(&self, at: i64) -> Option<i64> {
        if (self.previous_start..self.previous_end.unwrap_or(self.start)).contains(&at) {
            return Some(self.previous_start);
        }
        if !(self.start..self.end).contains(&at) {
            return None;
        }
        let next = self.boundaries.partition_point(|&edge| edge <= at);
        Some(self.boundaries[next - 1])
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
struct Project {
    key: String,
    name: String,
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, PartialEq, Eq)]
struct Counts {
    requests: u64,
    input: u64,
    output: u64,
    cache_input: u64,
    cached: u64,
    samples: u64,
    generated: u64,
    duration: u64,
    turns: u64,
    latency: u64,
}

impl Counts {
    fn add(&mut self, extra: &Counts) -> Result<()> {
        fn sum(left: u64, right: u64) -> Result<u64> {
            let total = left.checked_add(right).context("usage overflow")?;
            ensure!(total <= i64::MAX as u64);
            Ok(total)
        }
        self.requests = sum(self.requests, extra.requests)?;
        self.input = sum(self.input, extra.input)?;
        self.output = sum(self.output, extra.output)?;
        sum(self.input, self.output)?;
        self.cache_input = sum(self.cache_input, extra.cache_input)?;
        self.cached = sum(self.cached, extra.cached)?;
        self.samples = sum(self.samples, extra.samples)?;
        self.generated = sum(self.generated, extra.generated)?;
        self.duration = sum(self.duration, extra.duration)?;
        self.turns = sum(self.turns, extra.turns)?;
        self.latency = sum(self.latency, extra.latency)?;
        Ok(())
    }
}

#[derive(Serialize, Deserialize, Debug)]
struct Reading {
    thread: String,
    project: Option<Project>,
    model: Option<String>,
    at: i64,
    key: Option<String>,
    counts: Counts,
}

#[derive(Serialize, Deserialize, Default)]
struct Page {
    offset: usize,
    revision: String,
    rows: Vec<Reading>,
    more: bool,
    skipped: usize,
}

#[derive(Deserialize)]
struct Query {
    range: Range,
    overlap: HashSet<String>,
    offset: usize,
}

// Leave room for the response envelope below the SSH transport's 1 MiB cap.
const PAGE_BYTES: usize = 900 * 1024;

impl Page {
    fn push(&mut self, value: Reading, bytes: &mut usize) -> Result<()> {
        let size = serde_json::to_vec(&value)?.len() + 1;
        ensure!(size <= PAGE_BYTES);
        if *bytes + size > PAGE_BYTES {
            self.more = true;
        } else {
            *bytes += size;
            self.rows.push(value);
        }
        Ok(())
    }
}

fn record_key(
    salt: &SigningKey,
    thread: &cache::ThreadKey,
    kind: &str,
    id: ValueRef<'_>,
) -> Result<String> {
    match id {
        ValueRef::Blob(hash) => Ok(digest(salt, &[kind.as_bytes(), thread, hash])),
        // Legacy completions without a message ID use the source log's byte
        // offset. Only unchanged copies can be matched by this fallback.
        ValueRef::Integer(offset) => Ok(digest(
            salt,
            &[kind.as_bytes(), thread, &offset.to_be_bytes()],
        )),
        _ => anyhow::bail!("missing sample ID"),
    }
}

#[derive(PartialEq, Eq, PartialOrd, Ord)]
struct Group {
    thread: cache::ThreadKey,
    at: i64,
    model: Option<String>,
}

// Multiple pages must come from the same indexed files and project map.
// Hash only local index metadata under this refresh's ephemeral key.
fn page_for_snapshot(
    offset: usize,
    cache: &rusqlite::Connection,
    salt: &SigningKey,
    threads: &std::collections::HashMap<cache::ThreadKey, projects::Thread>,
) -> Result<Page> {
    let mut indexed = 0;
    let mut mac = salt.clone();
    mac.update(b"revision");
    let mut statement =
        cache.prepare("SELECT thread, offset, boundary, modified FROM logs ORDER BY thread")?;
    let mut rows = statement.query([])?;
    while let Some(row) = rows.next()? {
        let key: cache::ThreadKey = row.get("thread")?;
        let Some(owner) = threads.get(&key) else {
            continue;
        };
        indexed += 1;
        mac.update(&key);
        mac.update(&row.get::<_, i64>("offset")?.to_be_bytes());
        mac.update(row.get_ref("boundary")?.as_blob()?);
        mac.update(&row.get::<_, i64>("modified")?.to_be_bytes());
        mac.update(&serde_json::to_vec(&owner.project)?);
    }
    Ok(Page {
        offset,
        revision: format!("{:x}", mac.finalize().into_bytes()),
        // The shared history cache also indexes local mirrors of remote
        // threads. Count unavailable logs only among this source's threads.
        skipped: threads.len() - indexed,
        ..Page::default()
    })
}

pub(crate) fn read_source(storage: &Storage, query: &Value) -> Result<Value> {
    let Query {
        range,
        overlap,
        mut offset,
    } = serde_json::from_value(query.clone())?;
    range.check()?;
    let salt = SigningKey::new_from_slice(range.salt.as_bytes())?;
    let mut cache = cache::open(&storage.cache)?;
    if overlap.is_empty() && offset == 0 {
        let transaction = cache.transaction_with_behavior(TransactionBehavior::Immediate)?;
        cache::refresh(&transaction, &storage.index, None)?;
        transaction.commit()?;
    }
    let threads = projects::threads(storage, &salt)?;
    let snapshot = cache.transaction()?;
    let mut page = page_for_snapshot(offset, &snapshot, &salt, &threads)?;
    let mut summary = BTreeMap::<Group, Counts>::new();
    let mut bytes = 0;
    let mut statement = snapshot.prepare(
        "SELECT thread, response AS id, at, model, input, output, cached, NULL AS duration, NULL AS ttft
         FROM requests WHERE at >= ?1 AND at < ?2
         UNION ALL
         SELECT thread, sample, at, model, NULL, output, NULL, duration, ttft
         FROM analysis_samples WHERE at >= ?1 AND at < ?2
         ORDER BY thread, id, duration, ttft"
    )?;
    let mut rows = statement.query([range.previous_start, range.end])?;
    while let Some(row) = rows.next()? {
        let thread: cache::ThreadKey = row.get("thread")?;
        let Some(owner) = threads.get(&thread) else {
            continue;
        };
        let at = row.get("at")?;
        let Some(bucket) = range.bucket(at) else {
            continue;
        };
        if !overlap.is_empty() {
            if !overlap.contains(&owner.key) {
                continue;
            }
            if offset > 0 {
                offset -= 1;
                continue;
            }
        }
        let mut counts = Counts::default();
        let kind = if let Some(input) = row.get::<_, Option<u64>>("input")? {
            counts.requests = 1;
            counts.input = input;
            counts.output = row.get("output")?;
            if let Some(cached) = row.get("cached")? {
                counts.cached = cached;
                counts.cache_input = input;
            }
            "request"
        } else if let Some(duration) = row.get("duration")? {
            counts.samples = 1;
            counts.duration = duration;
            counts.generated = row.get("output")?;
            "message"
        } else {
            counts.turns = 1;
            counts.latency = row.get("ttft")?;
            "turn"
        };
        let model: Option<String> = row.get("model")?;
        if overlap.is_empty() {
            let group = Group {
                thread,
                at: bucket,
                model,
            };
            summary.entry(group).or_default().add(&counts)?;
        } else {
            let key = record_key(&salt, &thread, kind, row.get_ref("id")?)?;
            page.push(
                Reading {
                    thread: owner.key.clone(),
                    project: owner.project.clone(),
                    at,
                    model,
                    key: Some(key),
                    counts,
                },
                &mut bytes,
            )?;
            if page.more {
                break;
            }
        }
    }
    for (group, counts) in summary.into_iter().skip(offset) {
        let owner = &threads[&group.thread];
        page.push(
            Reading {
                thread: owner.key.clone(),
                project: owner.project.clone(),
                at: group.at,
                model: group.model,
                key: None,
                counts,
            },
            &mut bytes,
        )?;
        if page.more {
            break;
        }
    }
    Ok(serde_json::to_value(page)?)
}

#[cfg(all(test, target_os = "macos"))]
mod tests;
