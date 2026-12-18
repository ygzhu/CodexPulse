//! Aggregate local main conversations for a single dashboard refresh.
pub(crate) mod analytics;
mod cache;

use crate::{Source, Storage};
use anyhow::Result;
use cache::{Sources, ThreadKey};
use chrono::{Local, TimeZone};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::BTreeSet;

const MAX_QUOTA_POINTS: usize = 60;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct QuotaPoint {
    at_ms: i64,
    remaining: f64,
}

fn quota_trend(
    cache: &Connection,
    thread: &ThreadKey,
    minutes: i64,
    resets: Option<i64>,
) -> Result<Vec<QuotaPoint>> {
    let Some(reset) = resets else {
        return Ok(Vec::new());
    };
    let mut query = cache.prepare(
        "SELECT at, remaining FROM quotas
         WHERE thread=? AND minutes=? AND resets=? ORDER BY at",
    )?;
    let points = query
        .query_map(params![thread, minutes, reset], |row| {
            Ok(QuotaPoint {
                at_ms: row.get("at")?,
                remaining: row.get("remaining")?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if points.len() <= MAX_QUOTA_POINTS {
        return Ok(points);
    }

    // The chart suppresses forecasts after a recovery. Preserve that pair when sampling.
    let mut indices = BTreeSet::new();
    if let Some(index) = points
        .windows(2)
        .position(|pair| pair[1].remaining > pair[0].remaining)
    {
        indices.insert(index);
        indices.insert(index + 1);
    }
    let slots = MAX_QUOTA_POINTS - indices.len();
    let step = (points.len() - 1) as f64 / (slots - 1) as f64;
    for position in 0..slots {
        indices.insert((position as f64 * step).round_ties_even() as usize);
    }
    Ok(points
        .into_iter()
        .enumerate()
        .filter_map(|(index, point)| indices.contains(&index).then_some(point))
        .collect())
}

struct Reading {
    thread: ThreadKey,
    at: i64,
}

fn add_quotas(
    cache: &Connection,
    sources: Sources,
    scope: &Source,
    result: &mut Value,
) -> Result<()> {
    // All windows must belong to the same snapshot. Never combine accounts.
    let latest = cache
        .query_row(
            "SELECT thread, at FROM quotas WHERE thread = ?1 OR ?2
             ORDER BY thread = ?1 DESC, at DESC LIMIT 1",
            params![sources.current, matches!(scope, Source::Local)],
            |row| {
                Ok(Reading {
                    thread: row.get("thread")?,
                    at: row.get("at")?,
                })
            },
        )
        .optional()?;
    result["skipped"] = json!(sources.skipped);
    result["account"] = Value::Null;
    result["quotas"] = json!([]);
    let Some(reading) = latest else {
        result["source"] = json!("none");
        return Ok(());
    };
    if sources.current == Some(reading.thread) && sources.account.is_some() {
        result["source"] = json!("current");
        result["account"] = json!(sources.account);
    } else {
        result["source"] = json!("local");
    }
    let mut query = cache.prepare(
        "SELECT minutes, resets, remaining FROM quotas
         WHERE thread=? AND at=? ORDER BY minutes",
    )?;
    let mut rows = query.query(params![reading.thread, reading.at])?;
    let mut windows = Vec::new();
    while let Some(row) = rows.next()? {
        let minutes = row.get("minutes")?;
        let reset = row.get("resets")?;
        let remaining: f64 = row.get("remaining")?;
        let samples = quota_trend(cache, &reading.thread, minutes, reset)?;
        windows.push(json!({
            "at": reading.at.div_euclid(1000),
            "minutes": minutes,
            "resetsAt": reset,
            "remaining": remaining,
            "samples": samples
        }));
    }
    result["quotas"] = Value::Array(windows);
    Ok(())
}

fn summarize(cache: &Connection, days: i64, now: i64, source: &Source) -> Result<Value> {
    // Apply calendar offsets before converting local midnight to UTC, including DST changes.
    let start: i64 = if days == 0 {
        0
    } else {
        cache.query_row(
            "SELECT CAST(strftime('%s', ?1, 'unixepoch', 'localtime', 'start of day', ?2, 'utc') AS INTEGER)",
            params![now, format!("{} days", 1 - days)],
            |row| row.get(0),
        )?
    };
    let mut result = cache.query_row(
        "SELECT count(distinct thread) AS sessions, count(*) AS requests, coalesce(sum(input),0) AS input,
                coalesce(sum(output),0) AS output,
                coalesce(sum(CASE WHEN cached IS NOT NULL THEN input END),0) AS cacheInput,
                coalesce(sum(cached),0) AS cached
         FROM requests WHERE at BETWEEN ? AND ?",
        [start, now],
        |row| {
            Ok(json!({
                "sessions": row.get::<_, i64>("sessions")?,
                "requests": row.get::<_, i64>("requests")?,
                "input": row.get::<_, i64>("input")?,
                "output": row.get::<_, i64>("output")?,
                "cacheInput": row.get::<_, i64>("cacheInput")?,
                "cached": row.get::<_, i64>("cached")?
            }))
        },
    )?;
    // For hourly buckets subtract the local minutes and seconds from the original instant
    // to distinguish repeated hours at the end of daylight saving time.
    let mut buckets = cache.prepare(
        "SELECT CASE ?3
            WHEN 1 THEN at - 60 * strftime('%M', at, 'unixepoch', 'localtime') - at % 60
            WHEN 0 THEN CAST(strftime('%s', at, 'unixepoch', 'localtime', 'start of month', 'utc') AS INTEGER)
            ELSE CAST(strftime('%s', at, 'unixepoch', 'localtime', 'start of day', 'utc') AS INTEGER)
         END AS start, sum(input) AS input, sum(output) AS output, sum(cached) AS cached
         FROM requests WHERE at BETWEEN ?1 AND ?2 GROUP BY start ORDER BY start"
    )?;
    let series = buckets
        .query_map([start, now, days], |row| {
            let start = row.get::<_, i64>("start")?;
            let mut bucket = json!({
                "at": start,
                "input": row.get::<_, i64>("input")?,
                "output": row.get::<_, i64>("output")?,
                "cached": row.get::<_, Option<i64>>("cached")?
            });
            if matches!(source, Source::Remote) {
                if let Some(date) = Local.timestamp_opt(start, 0).single() {
                    bucket["utcOffsetSeconds"] = json!(date.offset().local_minus_utc());
                }
            }
            Ok(bucket)
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut models = cache.prepare(
        "SELECT model, sum(input + output) AS tokens FROM requests
         WHERE at BETWEEN ? AND ? GROUP BY model ORDER BY tokens DESC, model",
    )?;
    let shares = models
        .query_map([start, now], |row| {
            Ok(json!({
                "name": row.get::<_, String>("model")?,
                "tokens": row.get::<_, i64>("tokens")?
            }))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let speed: Option<f64> = cache.query_row(
        "SELECT total(output) * 1000 / sum(duration) FROM messages WHERE at BETWEEN ? AND ?",
        [start, now],
        |row| row.get(0),
    )?;
    result["speed"] = json!(speed);
    result["buckets"] = Value::Array(series);
    result["models"] = Value::Array(shares);
    Ok(result)
}

pub fn snapshot(storage: &Storage, request: &Value) -> Result<Value> {
    let Some(days @ (0 | 1 | 7 | 30)) = request["days"].as_i64() else {
        return Ok(json!({"error": "不支持此统计范围。"}));
    };
    let thread = match &request["thread"] {
        Value::Null => None,
        Value::String(id) => Some(id.as_str()),
        _ => return Ok(json!({"error": "无效的会话 ID。"})),
    };
    let now = Local::now().timestamp();
    let mut cache = cache::open(&storage.cache)?;
    let transaction = cache.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let sources = cache::refresh(&transaction, &storage.index, thread)?;
    let mut result = summarize(&transaction, days, now, &storage.source)?;
    add_quotas(&transaction, sources, &storage.source, &mut result)?;
    transaction.commit()?;
    Ok(result)
}
