use anyhow::{Context, Result};
use chrono::{DateTime, Local, NaiveDateTime, TimeZone};
use serde::Serialize;
use serde_json::Value;

const MIN_SPEED_SAMPLE_MS: i64 = 250;

pub fn timestamp_ms(record: &Value) -> Result<i64> {
    let text = record["timestamp"].as_str().context("missing timestamp")?;
    let micros = match DateTime::parse_from_rfc3339(text) {
        Ok(timestamp) => timestamp.timestamp_micros(),
        Err(_) => {
            let local = text.parse::<NaiveDateTime>()?;
            Local
                .from_local_datetime(&local)
                .earliest()
                .context("invalid local time")?
                .timestamp_micros()
        }
    };
    // Preserve the rounding used by the v0.5.0 cache.
    let seconds = micros as f64 / 1_000_000.0;
    Ok((seconds * 1_000.0).round_ties_even() as i64)
}

pub fn cached_input(usage: &Value) -> Option<i64> {
    let input = usage["input_tokens"].as_i64()?;
    let cached = usage["cached_input_tokens"].as_i64()?;
    (input > 0 && (0..=input).contains(&cached)).then_some(cached)
}

pub struct MessageSample {
    pub at: i64,
    pub output: i64,
    pub duration_ms: i64,
}

pub fn message_duration_ms(payload: &Value) -> Option<i64> {
    let started = payload["started_at_ms"].as_i64()?;
    let at = payload["completed_at_ms"].as_i64()?;
    if started < 0 || at < started {
        return None;
    }
    let duration_ms = at - started;
    (duration_ms >= MIN_SPEED_SAMPLE_MS).then_some(duration_ms)
}

pub fn message_sample(payload: &Value) -> Option<MessageSample> {
    Some(MessageSample {
        at: payload["completed_at_ms"].as_i64()?,
        output: payload["content_token_count"]
            .as_i64()
            .filter(|value| *value >= 0)?,
        duration_ms: message_duration_ms(payload)?,
    })
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QuotaSample {
    pub at: i64,
    pub minutes: i64,
    pub used_percent: f64,
    pub resets_at: Option<i64>,
}

pub fn quota_samples(record: &Value) -> Result<Vec<QuotaSample>> {
    let payload = &record["payload"];
    if record["type"] != "event_msg" || payload["type"] != "token_count" {
        return Ok(Vec::new());
    }
    let limits = &payload["rate_limits"];
    if !limits["limit_id"].is_null() && limits["limit_id"] != "codex" {
        return Ok(Vec::new());
    }
    let mut samples = Vec::new();
    for key in ["primary", "secondary"] {
        let window = &limits[key];
        let Some(minutes) = window["window_minutes"].as_i64() else {
            continue;
        };
        let Some(used_percent) = window["used_percent"].as_f64() else {
            continue;
        };
        if minutes > 0 && (0.0..=100.0).contains(&used_percent) {
            samples.push(QuotaSample {
                at: timestamp_ms(record)?,
                minutes,
                used_percent,
                resets_at: window["resets_at"].as_i64(),
            });
        }
    }
    Ok(samples)
}
