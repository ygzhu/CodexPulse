"""Shared log measurements for the composer and the menu bar."""

from datetime import datetime


MILLISECONDS_PER_SECOND = 1000
# Single-chunk messages can report 1 ms for the entire response.
MIN_SPEED_SAMPLE_MS = 250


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


def cached_input(usage):
    inputs = usage.get("input_tokens")
    cached = usage.get("cached_input_tokens")
    if type(inputs) is not int or inputs <= 0:
        return None
    if type(cached) is not int or not 0 <= cached <= inputs:
        return None
    return cached


def message_sample(payload):
    tokens = payload.get("content_token_count")
    started = payload.get("started_at_ms")
    completed = payload.get("completed_at_ms")
    if any(type(value) is not int or value < 0 for value in (tokens, started, completed)):
        return None
    duration = completed - started
    if duration < MIN_SPEED_SAMPLE_MS:
        return None
    return {
        "at": completed,
        "value": tokens * MILLISECONDS_PER_SECOND / duration,
        "output": tokens,
        "durationMs": duration,
    }
