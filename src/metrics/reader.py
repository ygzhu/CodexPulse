"""Summarize local Codex usage for the active composer over JSON Lines."""

import json
import mmap
import os
import sqlite3
import sys
from collections import deque
from contextlib import closing
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from tokenizer import count_tokens


CATEGORIES = ("instructions", "agents", "skills", "tools", "messages", "calls", "results")
MILLISECONDS_PER_SECOND = 1000
TREND_SAMPLES = 14
# Single-chunk messages can report 1 ms for the entire response.
MIN_SPEED_SAMPLE_MS = 250


def matching_records_backwards(log, marker):
    # Search complete records without decoding unrelated large tool results.
    if not os.fstat(log.fileno()).st_size:
        return
    with mmap.mmap(log.fileno(), 0, access=mmap.ACCESS_READ) as data:
        end = data.rfind(b"\n")
        while end > 0:
            start = data.rfind(b"\n", 0, end) + 1
            if data.find(marker, start, end) != -1:
                yield start, json.loads(data[start:end])
            end = start - 1


def latest_window_offset(log):
    for offset, record in matching_records_backwards(log, b'"compacted"'):
        if record["type"] == "compacted":
            return offset
    return 0


def timestamp_ms(record):
    timestamp = datetime.fromisoformat(record["timestamp"].replace("Z", "+00:00"))
    return round(timestamp.timestamp() * MILLISECONDS_PER_SECOND)


def quota_sample(record):
    if record["type"] != "event_msg" or record["payload"]["type"] != "token_count":
        return []
    limits = record["payload"].get("rate_limits")
    if not limits or limits.get("limit_id") not in (None, "codex"):
        return []
    samples = []
    for key in ("primary", "secondary"):
        window = limits.get(key)
        if not window:
            continue
        minutes = window.get("window_minutes")
        used = window.get("used_percent")
        if type(minutes) is not int or minutes <= 0:
            continue
        if type(used) not in (float, int) or not 0 <= used <= 100:
            continue
        samples.append({
            "minutes": minutes,
            "usedPercent": used,
            "resetsAt": window.get("resets_at"),
            "at": timestamp_ms(record),
        })
    return samples


def latest_local_quotas(database):
    # A newer thread can still be waiting for its first response.
    query = """
        SELECT rollout_path, updated_at_ms FROM threads
        WHERE thread_source = 'user' AND archived = 0
        ORDER BY updated_at_ms DESC
    """
    latest = []
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as connection:
        for path, updated in connection.execute(query):
            if latest and updated is not None and updated < latest[0]["at"]:
                break
            try:
                with open(path, "rb") as log:
                    for _, record in matching_records_backwards(log, b'"rate_limits"'):
                        samples = quota_sample(record)
                        if samples:
                            if not latest or latest[0]["at"] < samples[0]["at"]:
                                latest = samples
                            break
            except FileNotFoundError:
                continue  # Removed rollouts can remain in the index.
    return latest


def message_category(role, text):
    if role == "user":
        if text.startswith("# AGENTS.md instructions"):
            return "agents"
        if text.startswith("<environment_context>"):
            return "instructions"
    if role in ("developer", "system"):
        if text.startswith("<skills_instructions>"):
            return "skills"
        if text.startswith("<tools>"):
            return "tools"
        return "instructions"
    return "messages"


def count_item(totals, item):
    kind = item["type"]
    if kind in ("message", "agent_message"):
        for part in item["content"]:
            text = part.get("text")
            if text:
                category = message_category(item.get("role"), text)
                totals[category] += count_tokens(text)
    elif kind == "additional_tools":
        definitions = json.dumps(item["tools"], ensure_ascii=False, separators=(",", ":"))
        totals["tools"] += count_tokens(definitions)
    elif kind in ("function_call", "custom_tool_call"):
        for field in ("namespace", "name", "arguments", "input"):
            if item.get(field):
                totals["calls"] += count_tokens(item[field])
    elif kind in ("function_call_output", "custom_tool_call_output"):
        output = item["output"]
        if isinstance(output, str):
            totals["results"] += count_tokens(output)
        else:
            for part in output:
                if part.get("text"):
                    totals["results"] += count_tokens(part["text"])


class SessionMetrics:
    """Keep whole-session counters independent from window compaction."""

    def __init__(self):
        self.turn_ids = set()
        self.response_ids = set()
        self.total_tokens = None
        self.message_tokens = 0
        self.message_time_ms = 0
        self.peak = None
        self.speeds = deque(maxlen=TREND_SAMPLES)
        self.hits = deque(maxlen=TREND_SAMPLES)
        self.ttft_ms = None
        self.quotas = []

    def consume(self, record):
        payload = record["payload"]
        if record["type"] == "token_usage_record":
            self.record_request(record)
            return
        if record["type"] != "event_msg":
            return
        event = payload["type"]
        if event == "task_started" and payload.get("turn_id"):
            self.turn_ids.add(payload["turn_id"])
        elif event == "task_complete":
            self.ttft_ms = payload.get("time_to_first_token_ms")
        elif event == "item_completed" and payload.get("item", {}).get("type") == "AgentMessage":
            self.record_message(payload)
        elif event == "token_count":
            self.quotas = quota_sample(record) or self.quotas
            # Older sessions have no per-request records. Never add two
            # cumulative counters or mix the compaction accounting methods.
            if not self.response_ids and payload.get("info"):
                cumulative = payload["info"].get("total_token_usage") or {}
                self.total_tokens = cumulative.get("total_tokens")

    def record_request(self, record):
        payload = record["payload"]
        response_id = payload.get("response_id")
        if not response_id or response_id in self.response_ids:
            return
        self.response_ids.add(response_id)
        cumulative = payload.get("thread_token_usage") or {}
        self.total_tokens = cumulative.get("total_tokens")
        usage = payload["usage"]
        inputs = usage.get("input_tokens")
        cached = usage.get("cached_input_tokens")
        if inputs and cached is not None and 0 <= cached <= inputs:
            self.hits.append({"at": timestamp_ms(record), "value": cached * 100 / inputs})

    def record_message(self, payload):
        tokens = payload.get("content_token_count")
        started = payload.get("started_at_ms")
        completed = payload.get("completed_at_ms")
        if any(type(value) is not int or value < 0 for value in (tokens, started, completed)):
            return
        duration = completed - started
        if duration < MIN_SPEED_SAMPLE_MS:
            return
        speed = tokens * MILLISECONDS_PER_SECOND / duration
        self.message_tokens += tokens
        self.message_time_ms += duration
        if self.peak is None or speed > self.peak:
            self.peak = speed
        self.speeds.append({"at": completed, "value": speed})

    def summary(self):
        average = None
        if self.message_time_ms:
            average = self.message_tokens * MILLISECONDS_PER_SECOND / self.message_time_ms
        return {
            "turns": len(self.turn_ids) or None,
            "steps": len(self.response_ids) or None,
            "totalTokens": self.total_tokens,
            "speed": self.speeds[-1]["value"] if self.speeds else None,
            "averageSpeed": average,
            "peakSpeed": self.peak,
            "ttftMs": self.ttft_ms,
            "speeds": sorted(self.speeds, key=lambda sample: sample["at"]),
            "hits": sorted(self.hits, key=lambda sample: sample["at"]),
            "quotas": self.quotas,
        }


class Window:
    def __init__(self):
        self.totals = dict.fromkeys(CATEGORIES, 0)
        self.compacted = False
        self.model = None
        self.measurement = None
        self.recorded_usage = None
        self.recorded_totals = None

    def consume(self, record):
        kind = record["type"]
        payload = record["payload"]
        if kind == "compacted":
            self.compacted = True
            self.measurement = None
            self.recorded_usage = None
            self.recorded_totals = None
            self.totals = dict.fromkeys(CATEGORIES, 0)
            for item in payload.get("replacement_history") or []:
                count_item(self.totals, item)
        elif kind == "turn_context":
            self.model = payload.get("model")
        elif kind == "response_item":
            count_item(self.totals, payload)
        elif kind == "token_usage_record":
            # Tool results often arrive between this record and its token_count.
            # Those results become model input only on the following call.
            self.recorded_usage = payload["usage"]
            self.recorded_totals = self.totals.copy()
            self.model = payload.get("model") or self.model
        elif kind == "event_msg" and payload.get("type") == "token_count":
            if payload.get("info"):
                self.record_measurement(record["timestamp"], payload["info"])

    def record_measurement(self, timestamp, info):
        usage = info["last_token_usage"]
        limit = info.get("model_context_window")
        if not limit or limit < 0:
            self.measurement = None
            return
        totals = self.recorded_totals if usage == self.recorded_usage else self.totals.copy()
        # Some compaction records only give the replacement context size.
        inputs = usage.get("input_tokens")
        outputs = usage.get("output_tokens")
        cached = usage.get("cached_input_tokens")
        if inputs is None or outputs is None or inputs + outputs != usage["total_tokens"]:
            inputs = outputs = cached = None
        self.measurement = {
            "model": self.model,
            "timestamp": timestamp,
            "used": usage["total_tokens"],
            "limit": limit,
            "input": inputs,
            "cached": cached,
            "output": outputs,
            "categories": totals,
        }


class SessionReader:
    def __init__(self, home):
        self.database = home / "state_5.sqlite"
        self.file_id = None
        self.offset = 0
        self.window = Window()
        self.history = None

    def read_updates(self, path):
        with open(path, "rb") as log:
            stat = os.fstat(log.fileno())
            identity = (stat.st_dev, stat.st_ino)
            if identity != self.file_id or stat.st_size < self.offset:
                window_start = latest_window_offset(log)
                history = SessionMetrics()
                # Count earlier requests without tokenizing earlier windows.
                while log.tell() < window_start:
                    history.consume(json.loads(log.readline()))
                self.history = history
                self.offset = window_start
                self.file_id = identity
                self.window = Window()
            log.seek(self.offset)
            for line in log:
                if not line.endswith(b"\n"):
                    break  # Codex is still writing this record.
                record = json.loads(line)
                self.window.consume(record)
                self.history.consume(record)
                self.offset += len(line)
        return self.window.measurement

    def metrics(self, thread):
        if thread is None:
            return {"quotas": latest_local_quotas(self.database)}
        if not isinstance(thread, str) or not thread:
            return {"error": "会话 ID 无效。"}
        query = """
            SELECT rollout_path, model FROM threads
            WHERE id = ? AND thread_source = 'user' AND archived = 0
        """
        with closing(sqlite3.connect(self.database.as_uri() + "?mode=ro", uri=True)) as connection:
            selected = connection.execute(query, (thread,)).fetchone()
        if selected is None:
            return {"error": "未找到对应的本地主会话。"}
        path, model = selected
        measurement = self.read_updates(path) or {}
        return {
            **self.history.summary(),
            "selected": thread,
            "model": measurement.get("model") or self.window.model or model,
            "timestamp": measurement.get("timestamp"),
            "used": measurement.get("used"),
            "limit": measurement.get("limit"),
            "input": measurement.get("input"),
            "cached": measurement.get("cached"),
            "output": measurement.get("output"),
            "categories": measurement.get("categories", {}),
            "compacted": self.window.compacted,
        }


def main():
    reader = SessionReader(Path.home() / ".codex")
    for line in sys.stdin:
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or request.get("metrics") is not True or "thread" not in request:
                result = {"error": "无效的统计请求。"}
            else:
                result = reader.metrics(request["thread"])
        except sqlite3.Error:
            result = {"error": "无法读取 Codex 会话索引，请检查本机会话数据库。"}
        except OSError:
            result = {"error": "无法读取所选会话的本地日志。"}
        except (ValueError, KeyError, TypeError, AttributeError):
            # Keep request text and log contents out of the response.
            result = {"error": "无法解析统计请求或本地会话记录。"}
        print(json.dumps(result, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
