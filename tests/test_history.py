"""Exercise the menu history reader with isolated synthetic rollouts."""

import hashlib
import json
import os
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import closing
from datetime import datetime, timedelta
from pathlib import Path


CORE = Path(__file__).resolve().parents[1] / ".build/Codex Pulse.app/Contents/Resources/bin/pulse-core"
READ_CHUNK_BYTES = 64 * 1024
NOW = datetime.now().astimezone().replace(microsecond=0)


def local_days_ago(days):
    local = NOW.replace(tzinfo=None) - timedelta(days=days)
    return local.astimezone()


def request(at, response, *, inputs=2000, outputs=300, cached=1500, model="example"):
    return {
        "timestamp": at.isoformat(),
        "type": "token_usage_record",
        "payload": {
            "response_id": response, "model": model,
            "usage": {"input_tokens": inputs, "output_tokens": outputs, "cached_input_tokens": cached},
        },
    }


def message(identifier, output, duration):
    return {
        "type": "event_msg",
        "payload": {
            "type": "item_completed", "item": {"type": "AgentMessage", "id": identifier},
            "started_at_ms": int(NOW.timestamp()) * 1000 - duration,
            "completed_at_ms": int(NOW.timestamp()) * 1000, "content_token_count": output,
        },
    }


def quota(at, reset, used):
    return {
        "timestamp": at.isoformat(),
        "type": "event_msg",
        "payload": {
            "type": "token_count", "rate_limits": {
                "primary": {"window_minutes": 300, "resets_at": reset, "used_percent": used},
            },
        },
    }


def append(log, *events):
    with log.open("a") as stream:
        for event in events:
            print(json.dumps(event), file=stream)


class HistoryTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.home = Path(scratch.name)
        self.database = self.home / ".codex/state_5.sqlite"
        self.database.parent.mkdir()
        self.log = self.database.parent / "private-path.jsonl"
        self.other = self.database.parent / "other.jsonl"
        self.other.touch()
        with closing(sqlite3.connect(self.database)) as index:
            index.execute("""CREATE TABLE threads (
                id, rollout_path, archived, thread_source, creator_account_id, creator_user_id
            )""")
            index.executemany("INSERT INTO threads VALUES (?, ?, ?, ?, ?, ?)", [
                ("private-thread", str(self.log), 0, "user", "private-account", "private-user"),
                ("archive", str(self.other), 1, "user", "another-account", "another-user"),
                ("review", str(self.log), 0, "guardian_review", None, None),
            ])
            index.commit()

    def snapshot(self, days=1, thread="private-thread"):
        result = subprocess.run(
            [CORE, "history"], input=json.dumps({"days": days, "thread": thread}) + "\n",
            env={**os.environ, "HOME": str(self.home)}, text=True, capture_output=True, check=True,
        )
        data = json.loads(result.stdout)
        self.assertNotIn("error", data)
        return data

    def test_model_samples_follow_turns_and_late_conflicts(self):
        completed_at = int(NOW.timestamp())
        turn = "private-turn"
        reply = message("private-message", output=120, duration=2000)
        reply["payload"]["turn_id"] = turn
        completion = {
            "type": "event_msg",
            "payload": {
                "type": "task_complete", "turn_id": turn, "completed_at": completed_at,
                "time_to_first_token_ms": 940, "last_agent_message": "private-body",
            },
        }
        first = request(NOW, "private-response", model="first")
        first["payload"]["turn_id"] = turn
        second = request(NOW, "other-response", model="second")
        second["payload"]["turn_id"] = turn
        # A replayed completion should count once. The same turn ID in another
        # conversation must not affect which model produced these measurements.
        append(self.log, reply, completion, completion)
        append(self.other, second)
        self.assertEqual(self.snapshot()["speed"], 60)

        def analysis():
            start = completed_at
            end = start + 1
            query = {
                "previousStart": start - 1, "start": start, "end": end,
                "boundaries": [start, end], "salt": hashlib.sha256(b"example").hexdigest(),
            }
            result = subprocess.run(
                [CORE, "analysis"], input=json.dumps(query) + "\n",
                text=True, capture_output=True, check=True, env={**os.environ, "HOME": str(self.home)},
            )
            self.assertNotIn("private-", result.stdout)
            data = json.loads(result.stdout)
            self.assertNotIn("error", data)
            self.assertEqual(data["current"]["samples"], 1)
            self.assertEqual(data["current"]["speed"], 60)
            self.assertEqual(data["current"]["ttftSamples"], 1)
            self.assertEqual(data["current"]["ttftMs"], 940)
            return {model["name"]: model["totals"] for model in data["models"]}

        append(self.log, first, reply)
        models = analysis()
        self.assertEqual(models["first"]["speed"], 60)
        self.assertEqual(models["first"]["ttftMs"], 940)
        self.assertIsNone(models["second"]["speed"])
        self.assertIsNone(models["second"]["ttftMs"])

        append(self.log, second)
        for totals in analysis().values():
            self.assertIsNone(totals["speed"])
            self.assertIsNone(totals["ttftMs"])
        cache = self.home / "Library/Caches/io.github.ygzhu.codex-pulse/history.sqlite"
        self.assertNotIn(b"private-", cache.read_bytes())

    def test_remote_reader_uses_custom_root_and_never_borrows_another_quota(self):
        reset = int((NOW + timedelta(hours=1)).timestamp())
        append(self.other, quota(NOW, reset, 95))
        append(self.log, request(NOW, "response"))
        remote_home = self.home / "remote"
        env = {**os.environ, "HOME": str(remote_home), "TZ": "Asia/Shanghai"}
        metrics = {"metrics": True, "thread": None}
        history = {"history": True, "thread": "private-thread", "days": 0}
        for root in (self.database.parent, self.home / "other codex root"):
            if not root.exists():
                root.mkdir()
                (root / self.database.name).write_bytes(self.database.read_bytes())
            result = subprocess.run(
                [CORE, "remote-reader"], env={**env, "CODEX_HOME": str(root)},
                input=json.dumps(metrics) + "\n" + json.dumps(history) + "\n",
                text=True, capture_output=True, check=True, timeout=10,
            )
            handshake, current, dashboard = result.stdout.splitlines()
            self.assertEqual(handshake, "PULSE/1 ready")
            self.assertEqual(json.loads(current), {"quotas": []})
            data = json.loads(dashboard)
            self.assertEqual(data["source"], "none")
            self.assertEqual(data["quotas"], [])
            self.assertEqual(data["input"], 2000)
            self.assertEqual(data["buckets"][0]["utcOffsetSeconds"], 8 * 3600)
        cache = remote_home / ".cache/codex-pulse"
        self.assertEqual(len(list(cache.glob("*/history.sqlite"))), 2)

    def test_ranges_use_request_time_and_valid_samples_across_user_threads(self):
        first = request(NOW, "initial")
        copied = request(NOW, "copied")
        copied["payload"]["thread_id"] = "elsewhere"
        completed = message("first", 100, 1000)
        append(self.log, first, first, copied, completed, completed, message("next", 120, 3000),
               message("fast", 100, 1), request(local_days_ago(6), "week"),
               request(local_days_ago(29), "month"), request(local_days_ago(45), "older"))
        append(self.other, request(NOW, "archived", model="second", inputs=1000, cached=None))
        current = self.snapshot()
        self.assertEqual(current["sessions"], 2)
        self.assertEqual(current["requests"], 2)
        self.assertEqual(self.snapshot(7)["requests"], 3)
        self.assertEqual(current["cacheInput"], 2000)
        self.assertEqual(current["cached"], 1500)
        self.assertEqual(current["speed"], 55)
        self.assertEqual(current["buckets"], [{
            "at": int(NOW.replace(minute=0, second=0).timestamp()), "input": 3000, "output": 600, "cached": 1500,
        }])
        self.assertEqual(current["models"], [
            {"name": "example", "tokens": 2300}, {"name": "second", "tokens": 1300},
        ])
        self.assertEqual(self.snapshot(7)["input"], 5000)
        self.assertEqual(self.snapshot(30)["input"], 7000)
        full = self.snapshot(0)
        self.assertEqual(full["input"], 9000)
        expected_months = {}
        for age, inputs in [(0, 3000), (6, 2000), (29, 2000), (45, 2000)]:
            local = local_days_ago(age).replace(tzinfo=None)
            month = int(local.replace(day=1, hour=0, minute=0, second=0).timestamp())
            expected_months[month] = expected_months.get(month, 0) + inputs
        self.assertEqual([(row["at"], row["input"]) for row in full["buckets"]], sorted(expected_months.items()))

    def test_updates_only_complete_lines_and_discards_unavailable_logs(self):
        append(self.log, request(NOW, "first"))
        partial = json.dumps(request(NOW, "second", cached=0))
        with self.log.open("a") as stream:
            stream.write(partial)
        self.assertEqual(self.snapshot()["input"], 2000)
        with self.log.open("a") as stream:
            stream.write("\n")
        updated = self.snapshot()
        self.assertEqual(updated["input"], 4000)
        self.assertEqual(self.snapshot(), updated)
        self.log.write_text("")
        append(self.log, request(NOW, "replacement", inputs=1024, cached=None))
        self.assertEqual(self.snapshot()["input"], 1024)
        self.assertIsNone(self.snapshot()["buckets"][0]["cached"])
        self.log.unlink()
        missing = self.snapshot()
        self.assertEqual(missing["sessions"], 0)
        self.assertEqual(missing["skipped"], 1)
        self.assertIsNone(missing["speed"])

    def test_large_lines_and_markers_across_read_boundaries(self):
        padding = "x" * (2 * READ_CHUNK_BYTES)
        append(self.log, {"type": "response_item", "payload": {"image": padding}})
        record = json.dumps(request(NOW, "split-record"))
        split_at = record.index("token_usage_record") + len("token")
        with self.log.open("a") as stream:
            stream.write(" " * (READ_CHUNK_BYTES - split_at) + record + "\n")
        self.assertEqual(self.snapshot()["input"], 2000)

    def test_downsampling_retains_quota_recovery_for_forecast(self):
        reset = int((NOW + timedelta(hours=1)).timestamp())
        # A short increase in available quota invalidates a linear forecast.
        append(self.log, quota(NOW - timedelta(minutes=90), reset, 1),
               quota(NOW - timedelta(minutes=89), reset, 0))
        for minute in range(2, 90):
            append(self.log, quota(NOW - timedelta(minutes=90 - minute), reset, minute))
        points = self.snapshot()["quotas"][0]["samples"]
        self.assertTrue(any(before["remaining"] < after["remaining"]
                            for before, after in zip(points, points[1:])))

    def test_recovery_between_samples_in_the_same_second_blocks_forecast(self):
        reset = int((NOW + timedelta(hours=1)).timestamp())
        middle = NOW - timedelta(minutes=10)
        append(self.log, quota(NOW - timedelta(minutes=20), reset, 10),
               quota(middle, reset, 35), quota(middle + timedelta(milliseconds=500), reset, 25),
               quota(NOW, reset, 40))
        points = self.snapshot()["quotas"][0]["samples"]
        self.assertEqual([point["remaining"] for point in points], [90, 65, 75, 60])

    def test_quota_uses_one_source_and_current_reset_independent_of_period(self):
        reset = int((NOW + timedelta(hours=1)).timestamp())
        append(self.other, quota(NOW, reset, 95))
        append(self.log, quota(NOW - timedelta(hours=5), reset - 300 * 60, 100))
        for minutes in range(90, 0, -1):
            append(self.log, quota(NOW - timedelta(minutes=minutes), reset, 90 - minutes))
        current = self.snapshot()
        self.assertEqual(current["source"], "current")
        self.assertTrue(current["account"])
        # Existing notification reservations use the v0.5.0 owner hash.
        owner = json.dumps(["private-account", "private-user"]).encode()
        self.assertEqual(current["account"], hashlib.sha256(owner).hexdigest())
        self.assertEqual(self.snapshot(0)["quotas"], current["quotas"])
        points = current["quotas"][0]["samples"]
        self.assertLessEqual(len(points), 60)
        self.assertEqual(points[0]["remaining"], 100)
        self.assertEqual(points[-1]["remaining"], 11)
        local = self.snapshot(thread=None)
        self.assertEqual(local["source"], "local")
        self.assertIsNone(local["account"])
        self.assertEqual(local["quotas"][0]["remaining"], 5)
        with closing(sqlite3.connect(self.database)) as index:
            index.execute("UPDATE threads SET creator_user_id = NULL")
            index.commit()
        self.assertIsNone(self.snapshot()["account"])
        self.assertEqual(self.snapshot()["source"], "local")

    def test_cli_omits_sensitive_fields_and_removes_deleted_threads(self):
        now = datetime.now().astimezone().replace(microsecond=0)
        append(self.log, request(now, "private-response"), quota(now, None, 25), {
            "type": "response_item", "payload": {"text": "private-message"},
        })
        result = subprocess.run(
            [CORE, "history"], input='{"days":1}\n',
            text=True, capture_output=True, check=True, env={**os.environ, "HOME": str(self.home)},
        )
        self.assertEqual(json.loads(result.stdout)["input"], 2000)
        self.assertNotIn("private-", result.stdout)
        cache = self.home / "Library/Caches/io.github.ygzhu.codex-pulse/history.sqlite"
        self.assertNotIn(b"private-", cache.read_bytes())
        with closing(sqlite3.connect(self.database)) as index:
            index.execute("DELETE FROM threads WHERE id='private-thread'")
            index.commit()
        after = self.snapshot()
        self.assertEqual(after["input"], 0)
        self.assertEqual(after["source"], "none")
