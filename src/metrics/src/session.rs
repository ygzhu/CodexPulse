use crate::samples::{cached_input, message_sample, quota_samples, timestamp_ms, QuotaSample};
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::{HashSet, VecDeque};

const TREND_SAMPLES: usize = 14;
const MILLISECONDS_PER_SECOND: f64 = 1_000.0;

fn identifier(value: &Value) -> Option<&str> {
    value.as_str().filter(|name| !name.is_empty())
}

#[derive(Default)]
struct Trend {
    samples: VecDeque<Value>,
}

impl Trend {
    fn record(&mut self, sample: Value) {
        if self.samples.len() == TREND_SAMPLES {
            self.samples.pop_front();
        }
        self.samples.push_back(sample);
    }

    fn chronological(&self) -> Vec<&Value> {
        let mut samples: Vec<_> = self.samples.iter().collect();
        samples.sort_by_key(|sample| sample["at"].as_i64());
        samples
    }
}

#[derive(Default)]
pub struct Session {
    turn_ids: HashSet<String>,
    response_ids: HashSet<String>,
    measured_message_ids: HashSet<String>,
    compaction_count: usize,
    last_compacted_at: Option<i64>,
    total_tokens: Value,
    message_tokens: i64,
    message_time_ms: i64,
    cache_input: i64,
    cache_reused: i64,
    peak_speed: Option<f64>,
    speeds: Trend,
    hits: Trend,
    ttft_ms: Value,
    quotas: Vec<QuotaSample>,
}

impl Session {
    pub fn consume(&mut self, record: &Value) -> Result<bool> {
        let payload = &record["payload"];
        match record["type"].as_str() {
            Some("token_usage_record") => {
                if let Some(id) = identifier(&payload["response_id"]) {
                    if !self.response_ids.insert(id.to_owned()) {
                        return Ok(false);
                    }
                    self.record_request(record)?;
                }
            }
            Some("compacted") => {
                self.compaction_count += 1;
                self.last_compacted_at = if identifier(&record["timestamp"]).is_some() {
                    Some(timestamp_ms(record)?)
                } else {
                    None
                };
            }
            Some("event_msg") => match payload["type"].as_str() {
                Some("task_started") => {
                    if let Some(id) = identifier(&payload["turn_id"]) {
                        self.turn_ids.insert(id.to_owned());
                    }
                }
                Some("task_complete") => {
                    self.ttft_ms = payload["time_to_first_token_ms"].clone();
                }
                Some("item_completed") if payload["item"]["type"] == "AgentMessage" => {
                    self.record_message(payload);
                }
                Some("token_count") => {
                    let quotas = quota_samples(record)?;
                    if !quotas.is_empty() {
                        self.quotas = quotas;
                    }
                    let info = &payload["info"];
                    if self.response_ids.is_empty()
                        && info.as_object().is_some_and(|obj| !obj.is_empty())
                    {
                        self.total_tokens = info["total_token_usage"]["total_tokens"].clone();
                    }
                }
                _ => {}
            },
            _ => {}
        }
        Ok(true)
    }

    fn record_request(&mut self, record: &Value) -> Result<()> {
        let payload = &record["payload"];
        self.total_tokens = payload["thread_token_usage"]["total_tokens"].clone();
        let usage = &payload["usage"];
        let Some(cached) = cached_input(usage) else {
            return Ok(());
        };
        let input = usage["input_tokens"].as_i64().expect("validated input");
        self.hits.record(json!({
            "at": timestamp_ms(record)?,
            "value": cached as f64 * 100.0 / input as f64,
            "input": input,
            "cached": cached,
        }));
        self.cache_input += input;
        self.cache_reused += cached;
        Ok(())
    }

    fn record_message(&mut self, payload: &Value) {
        let Some(sample) = message_sample(payload) else {
            return;
        };
        if let Some(id) = identifier(&payload["item"]["id"]) {
            if !self.measured_message_ids.insert(id.to_owned()) {
                return;
            }
        }
        let speed = sample.output as f64 * MILLISECONDS_PER_SECOND / sample.duration_ms as f64;
        self.message_tokens += sample.output;
        self.message_time_ms += sample.duration_ms;
        self.peak_speed = Some(self.peak_speed.unwrap_or(0.0).max(speed));
        self.speeds.record(json!({
            "at": sample.at,
            "value": speed,
            "output": sample.output,
            "durationMs": sample.duration_ms,
        }));
    }

    pub fn summary(&self) -> Value {
        let average = (self.message_time_ms > 0).then(|| {
            self.message_tokens as f64 * MILLISECONDS_PER_SECOND / self.message_time_ms as f64
        });
        let cache = (self.cache_input > 0)
            .then(|| json!({"input": self.cache_input, "cached": self.cache_reused}));
        let latest_speed = self.speeds.samples.back().map(|sample| &sample["value"]);
        json!({
            "turns": (!self.turn_ids.is_empty()).then_some(self.turn_ids.len()),
            "steps": (!self.response_ids.is_empty()).then_some(self.response_ids.len()),
            "compactionCount": self.compaction_count,
            "lastCompactedAt": self.last_compacted_at,
            "totalTokens": self.total_tokens,
            "sessionCache": cache,
            "speed": latest_speed,
            "averageSpeed": average,
            "peakSpeed": self.peak_speed,
            "ttftMs": self.ttft_ms,
            "speeds": self.speeds.chronological(),
            "hits": self.hits.chronological(),
            "quotas": self.quotas,
        })
    }
}
