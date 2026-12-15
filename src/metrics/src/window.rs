use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::collections::HashMap;
use tiktoken_rs::CoreBPE;

const PUBLIC_TOOLS: &[&str] = &[
    "exec",
    "exec_command",
    "apply_patch",
    "write_stdin",
    "wait",
    "view_image",
    "list_mcp_resources",
    "spawn_agent",
    "shell_command",
    "shell",
    "update_plan",
    "js",
    "run",
    "send_message",
    "wait_agent",
];

fn category(role: &str, text: &str) -> &'static str {
    match role {
        "user" if text.starts_with("# AGENTS.md instructions") => "agents",
        "user" if text.starts_with("<environment_context>") => "instructions",
        "developer" | "system" if text.starts_with("<skills_instructions>") => "skills",
        "developer" | "system" if text.starts_with("<tools>") => "tools",
        "developer" | "system" => "instructions",
        _ => "messages",
    }
}

#[derive(Default)]
pub struct Content {
    totals: HashMap<&'static str, usize>,
    groups: HashMap<&'static str, HashMap<String, usize>>,
    pending: HashMap<String, String>,
}

impl Content {
    fn add(&mut self, encoder: &CoreBPE, kind: &'static str, group: Option<&str>, text: &str) {
        let tokens = encoder.count_ordinary(text);
        *self.totals.entry(kind).or_default() += tokens;
        if let Some(label) = group {
            *self
                .groups
                .entry(kind)
                .or_default()
                .entry(label.to_owned())
                .or_default() += tokens;
        }
    }

    pub fn consume(&mut self, item: &Value, encoder: &CoreBPE) -> Result<()> {
        let kind = item["type"].as_str().context("item without type")?;
        match kind {
            "message" | "agent_message" => {
                let role = item["role"].as_str().unwrap_or(if kind == "agent_message" {
                    "assistant"
                } else {
                    ""
                });
                let speaker = match role {
                    "user" | "assistant" => role,
                    _ => "unclassified",
                };
                for part in item["content"].as_array().context("missing content")? {
                    if let Some(text) = part["text"].as_str().filter(|text| !text.is_empty()) {
                        let label = category(role, text);
                        self.add(
                            encoder,
                            label,
                            (label == "messages").then_some(speaker),
                            text,
                        );
                    }
                }
            }
            "additional_tools" => self.add(
                encoder,
                "tools",
                None,
                &serde_json::to_string(&item["tools"])?,
            ),
            "function_call" | "custom_tool_call" => {
                let tool = item["name"]
                    .as_str()
                    .filter(|name| PUBLIC_TOOLS.contains(name))
                    .unwrap_or("unclassified");
                if let Some(key) = item["call_id"].as_str().filter(|key| !key.is_empty()) {
                    self.pending.insert(key.to_owned(), tool.to_owned());
                }
                for field in ["namespace", "name", "arguments", "input"] {
                    if let Some(text) = item[field].as_str().filter(|text| !text.is_empty()) {
                        self.add(encoder, "calls", Some(tool), text);
                    }
                }
            }
            "function_call_output" | "custom_tool_call_output" => {
                let label = item["call_id"]
                    .as_str()
                    .and_then(|key| self.pending.remove(key));
                let tool = Some(label.as_deref().unwrap_or("unclassified"));
                if let Some(text) = item["output"].as_str() {
                    self.add(encoder, "results", tool, text);
                } else {
                    for part in item["output"].as_array().context("missing output")? {
                        if let Some(text) = part["text"].as_str().filter(|text| !text.is_empty()) {
                            self.add(encoder, "results", tool, text);
                        }
                    }
                }
            }
            _ => {}
        }
        Ok(())
    }

    pub fn snapshot(&self) -> Value {
        let mut totals = self.totals.clone();
        let mut groups = self.groups.clone();
        for key in [
            "agents",
            "instructions",
            "tools",
            "skills",
            "calls",
            "messages",
            "results",
        ] {
            totals.entry(key).or_default();
        }
        for key in ["calls", "messages", "results"] {
            groups.entry(key).or_default();
        }
        json!({"categories":totals,"breakdown":groups})
    }
}

struct PendingRequest {
    usage: Value,
    end: u64,
}

#[derive(Default)]
pub struct Window {
    model: Value,
    previous_info: Value,
    pending: Option<PendingRequest>,
    measurement: Value,
    pub measured_end: u64,
}

impl Window {
    pub fn consume(&mut self, record: &Value, offset: u64) -> Result<()> {
        let payload = &record["payload"];
        match record["type"].as_str() {
            Some("turn_context") => self.model = payload["model"].clone(),
            Some("token_usage_record") => {
                self.pending = Some(PendingRequest {
                    usage: payload["usage"].clone(),
                    end: offset,
                });
                if payload["model"].is_string() {
                    self.model = payload["model"].clone();
                }
            }
            Some("event_msg") if payload["type"] == "token_count" => {
                let info = &payload["info"];
                if info.as_object().is_some_and(|value| !value.is_empty()) {
                    self.record_measurement(info, &record["timestamp"], offset)?;
                }
            }
            _ => {}
        }
        Ok(())
    }

    fn record_measurement(&mut self, info: &Value, timestamp: &Value, offset: u64) -> Result<()> {
        let usage = &info["last_token_usage"];
        // A tool result between a request and its measurement belongs to the next request.
        let matching = self
            .pending
            .as_ref()
            .filter(|request| request.usage == *usage);
        if matching.is_none() && *info == self.previous_info {
            return Ok(());
        }
        let end = matching.map_or(offset, |request| request.end);
        self.pending = None;
        let Some(limit) = info["model_context_window"]
            .as_i64()
            .filter(|limit| *limit > 0)
        else {
            self.previous_info = Value::Null;
            self.measurement = Value::Null;
            return Ok(());
        };
        let total = usage["total_tokens"]
            .as_i64()
            .context("missing token total")?;
        let previous = self.previous_info["last_token_usage"]["total_tokens"].as_i64();
        let delta = previous
            .filter(|_| self.previous_info["model_context_window"] == limit)
            .and_then(|before| total.checked_sub(before));
        self.previous_info = info.clone();
        self.measured_end = end;
        let inputs = usage["input_tokens"].as_i64();
        let outputs = usage["output_tokens"].as_i64();
        let split = inputs
            .zip(outputs)
            .is_some_and(|(input, output)| input.checked_add(output) == Some(total));
        self.measurement = json!({
            "model": self.model,
            "timestamp": timestamp,
            "used": total,
            "limit": limit,
            "contextDelta": delta,
            "input": inputs.filter(|_| split),
            "output": outputs.filter(|_| split),
            "cached": usage["cached_input_tokens"].as_i64().filter(|_| split)
        });
        Ok(())
    }

    pub fn has_measurement(&self) -> bool {
        !self.measurement.is_null()
    }

    pub fn fill_snapshot(&self, snapshot: &mut Value, database_model: Option<String>) {
        for key in [
            "timestamp",
            "used",
            "limit",
            "input",
            "output",
            "cached",
            "contextDelta",
        ] {
            snapshot[key] = self.measurement[key].clone();
        }
        snapshot["model"] = json!(self.measurement["model"]
            .as_str()
            .or_else(|| self.model.as_str())
            .or(database_model.as_deref()));
    }
}
