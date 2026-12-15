"""Read local user rollouts incrementally and report aggregate menu-bar statistics."""

import hashlib
import json
import os
import sqlite3
import sys
from contextlib import closing
from datetime import datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from samples import MILLISECONDS_PER_SECOND, cached_input, message_sample, quota_sample, timestamp_ms


MAX_QUOTA_POINTS = 60
BOUNDARY_BYTES = 512
READ_CHUNK_BYTES = 64 * 1024
MEASUREMENT_MARKERS = (b'"token_usage_record"', b'"AgentMessage"', b'"rate_limits"')
MARKER_OVERLAP = max(map(len, MEASUREMENT_MARKERS)) - 1
SCHEMA = """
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
"""


def digest(value):
    return hashlib.sha256(value.encode()).digest()


def insert_measurement(cache, thread, record, offset):
    payload = record["payload"]
    if record["type"] == "token_usage_record":
        usage = payload["usage"]
        inputs = usage.get("input_tokens")
        outputs = usage.get("output_tokens")
        response = payload.get("response_id")
        if not response or any(type(count) is not int or count < 0 for count in (inputs, outputs)):
            return
        cache.execute(
            "INSERT OR IGNORE INTO requests VALUES (?, ?, ?, ?, ?, ?, ?)",
            (thread, digest(response), timestamp_ms(record) // MILLISECONDS_PER_SECOND,
             payload.get("model") or "未知模型", inputs, outputs, cached_input(usage)),
        )
    elif record["type"] == "event_msg":
        if payload["type"] == "item_completed" and payload["item"]["type"] == "AgentMessage":
            sample = message_sample(payload)
            if sample:
                message = payload["item"].get("id")
                # Anonymous messages have no replay identity. Their offsets distinguish equal samples.
                key = digest(message) if message else offset
                cache.execute(
                    "INSERT OR IGNORE INTO messages VALUES (?, ?, ?, ?, ?)",
                    (thread, key, sample["at"] // MILLISECONDS_PER_SECOND,
                     sample["output"], sample["durationMs"]),
                )
        for quota in quota_sample(record):
            resets = quota["resetsAt"]
            if type(resets) is not int or resets <= 0:
                resets = None
            cache.execute(
                "INSERT OR REPLACE INTO quotas VALUES (?, ?, ?, ?, ?)",
                (thread, quota["at"], quota["minutes"], resets, 100 - quota["usedPercent"]),
            )


def boundary_digest(log, offset):
    # A rollout may be truncated and regrown between two refreshes on the same inode.
    start = max(0, offset - BOUNDARY_BYTES)
    log.seek(start)
    return hashlib.sha256(log.read(offset - start)).digest()


def read_measurements(log):
    # Images and tool results can occupy many MB on a single line. Reassemble only
    # lines containing a measurement, keeping enough bytes for a split marker.
    while True:
        start = log.tell()
        chunk = log.readline(READ_CHUNK_BYTES)
        if not chunk:
            return
        matched = any(marker in chunk for marker in MEASUREMENT_MARKERS)
        while not chunk.endswith(b"\n"):
            tail = chunk[-MARKER_OVERLAP:]
            chunk = log.readline(READ_CHUNK_BYTES)
            if not chunk:
                log.seek(start)
                return
            if not matched:
                region = tail + chunk
                matched = any(marker in region for marker in MEASUREMENT_MARKERS)
        if matched:
            size = log.tell() - start
            if size > len(chunk):
                log.seek(start)
                chunk = log.read(size)
            yield start, json.loads(chunk)


def index_log(cache, log, thread_id, thread):
    stat = os.fstat(log.fileno())
    saved = cache.execute("SELECT * FROM logs WHERE thread = ?", (thread,)).fetchone()
    offset = 0
    if saved and saved["device"] == stat.st_dev and saved["inode"] == stat.st_ino:
        if saved["size"] == stat.st_size and saved["modified"] == stat.st_mtime_ns:
            return
        if stat.st_size > saved["size"] and boundary_digest(log, saved["offset"]) == saved["boundary"]:
            offset = saved["offset"]
    if not offset:
        cache.execute("DELETE FROM logs WHERE thread = ?", (thread,))
        cache.execute("INSERT INTO logs(thread) VALUES (?)", (thread,))
    log.seek(offset)
    for position, record in read_measurements(log):
        if record["type"] not in ("token_usage_record", "event_msg"):
            continue
        if record["payload"].get("thread_id") in (None, thread_id):
            insert_measurement(cache, thread, record, position)
    offset = log.tell()
    cache.execute(
        """UPDATE logs SET device=?, inode=?, modified=?, size=?, offset=?, boundary=?
           WHERE thread=?""",
        (stat.st_dev, stat.st_ino, stat.st_mtime_ns, stat.st_size, offset,
         boundary_digest(log, offset), thread),
    )


def refresh_index(cache, database, active_thread):
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as index:
        index.row_factory = sqlite3.Row
        fields = {column["name"] for column in index.execute("PRAGMA table_info(threads)")}
        has_owner = {"creator_account_id", "creator_user_id"} <= fields
        if has_owner:
            query = """SELECT id, rollout_path, archived, creator_account_id, creator_user_id
                       FROM threads WHERE thread_source = 'user'"""
        else:
            query = "SELECT id, rollout_path, archived FROM threads WHERE thread_source = 'user'"
        threads = index.execute(query).fetchall()

    skipped = 0
    current = None
    account = None
    obsolete = {row["thread"] for row in cache.execute("SELECT thread FROM logs")}
    for row in threads:
        thread = digest(row["id"])
        try:
            with open(row["rollout_path"], "rb") as log:
                index_log(cache, log, row["id"], thread)
        except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
            cache.execute("DELETE FROM logs WHERE thread = ?", (thread,))
            skipped += 1
            continue
        obsolete.discard(thread)
        if row["id"] == active_thread and not row["archived"]:
            current = thread
            if has_owner and row["creator_account_id"] and row["creator_user_id"]:
                owner = [row["creator_account_id"], row["creator_user_id"]]
                account = digest(json.dumps(owner)).hex()
    cache.executemany("DELETE FROM logs WHERE thread = ?", ((thread,) for thread in obsolete))
    return current, account, skipped


def quota_trend(cache, thread, minutes, resets):
    if not resets:
        return []
    rows = cache.execute(
        """SELECT at, remaining FROM quotas
           WHERE thread=? AND minutes=? AND resets=? ORDER BY at""",
        (thread, minutes, resets),
    )
    points = [{"atMs": row["at"], "remaining": row["remaining"]} for row in rows]
    if len(points) <= MAX_QUOTA_POINTS:
        return points

    # Preserve an increase if one occurred. The chart uses it to suppress forecasts.
    indices = set()
    for index in range(1, len(points)):
        if points[index]["remaining"] > points[index - 1]["remaining"]:
            indices.update((index - 1, index))
            break
    slots = MAX_QUOTA_POINTS - len(indices)
    step = (len(points) - 1) / (slots - 1)
    indices.update(round(index * step) for index in range(slots))
    return [points[index] for index in sorted(indices)]


def quota_history(cache, current, account):
    # Take all windows from one snapshot, even when another account has a newer reading.
    latest = cache.execute(
        """SELECT thread, at FROM quotas ORDER BY thread = ? DESC, at DESC LIMIT 1""",
        (current,),
    ).fetchone()
    if latest is None:
        return {"source": "none", "account": None, "quotas": []}
    thread = latest["thread"]
    verified = thread == current and account is not None
    quotas = []
    for window in cache.execute(
        """SELECT minutes, resets, remaining FROM quotas
           WHERE thread=? AND at=? ORDER BY minutes""",
        (thread, latest["at"]),
    ):
        resets = window["resets"]
        quotas.append({
            "at": latest["at"] // MILLISECONDS_PER_SECOND,
            "minutes": window["minutes"],
            "resetsAt": resets,
            "remaining": window["remaining"],
            "samples": quota_trend(cache, thread, window["minutes"], resets),
        })
    return {"source": "current" if verified else "local",
            "account": account if verified else None, "quotas": quotas}


def summarize(cache, days, now):
    today = now.replace(hour=0, minute=0, second=0, microsecond=0)
    start = int((today - timedelta(days=days - 1)).timestamp()) if days else 0
    period = (start, int(now.timestamp()))

    def bucket_start(at):
        date = datetime.fromtimestamp(at).replace(minute=0, second=0, microsecond=0)
        if days != 1:
            date = date.replace(hour=0)
        if days == 0:
            date = date.replace(day=1)
        return int(date.timestamp())

    cache.create_function("bucket", 1, bucket_start)
    totals = cache.execute(
        """SELECT count(distinct thread) AS sessions, total(input) AS input, total(output) AS output,
                  total(CASE WHEN cached IS NOT NULL THEN input END) AS cacheInput, total(cached) AS cached
           FROM requests WHERE at BETWEEN ? AND ?""", period,
    ).fetchone()
    buckets = cache.execute(
        """SELECT bucket(at) AS start, sum(input) AS input, sum(output) AS output, sum(cached) AS cached
           FROM requests WHERE at BETWEEN ? AND ? GROUP BY start ORDER BY start""", period,
    )
    models = cache.execute(
        """SELECT model AS name, sum(input + output) AS tokens FROM requests
           WHERE at BETWEEN ? AND ? GROUP BY model ORDER BY tokens DESC, model""", period,
    )
    speed = cache.execute(
        """SELECT total(output) * ? / sum(duration) AS speed FROM messages WHERE at BETWEEN ? AND ?""",
        (MILLISECONDS_PER_SECOND, *period),
    ).fetchone()
    result = {key: int(totals[key]) for key in totals.keys()}
    result["speed"] = speed["speed"]
    result["buckets"] = [
        {"at": row["start"], "input": row["input"], "output": row["output"], "cached": row["cached"]}
        for row in buckets
    ]
    result["models"] = [dict(row) for row in models]
    return result


def snapshot(home, request, now):
    days = request["days"]
    thread = request.get("thread")
    if type(days) is not int or days not in (0, 1, 7, 30):
        return {"error": "不支持此统计范围。"}
    if thread is not None and not isinstance(thread, str):
        return {"error": "无效的会话 ID。"}
    directory = home / "Library/Caches/io.github.ygzhu.codex-pulse"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    database = home / ".codex/state_5.sqlite"
    with closing(sqlite3.connect(directory / "history.sqlite")) as cache:
        cache.row_factory = sqlite3.Row
        cache.executescript(SCHEMA)
        with cache:
            cache.execute("BEGIN IMMEDIATE")
            current, account, skipped = refresh_index(cache, database, thread)
            result = summarize(cache, days, now)
            result.update(quota_history(cache, current, account))
            result["skipped"] = skipped
            return result


if __name__ == "__main__":
    try:
        output = snapshot(Path.home(), json.loads(sys.stdin.readline()), datetime.now())
    except (OSError, sqlite3.Error):
        output = {"error": "无法读取本地会话索引或统计缓存。"}
    except (ValueError, TypeError, KeyError, OverflowError):
        output = {"error": "无法解析本地统计记录。"}
    print(json.dumps(output, ensure_ascii=False))
