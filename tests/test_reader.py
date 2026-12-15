"""Exercise the local metrics protocol with a synthetic index and rollout."""

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path

import reader
from tokenizer import count_tokens


SAMPLE_TIME = datetime(2025, 1, 1, tzinfo=timezone.utc)
SAMPLE_MS = int(SAMPLE_TIME.timestamp() * 1000)
THREAD_ID = "00000000-0000-4000-8000-000000000001"


def message(text):
    return {"type": "message", "role": "user", "content": [{"type": "input_text", "text": text}]}


def usage_event(usage):
    return {
        "type": "event_msg",
        "timestamp": SAMPLE_TIME.isoformat(),
        "payload": {
            "type": "token_count",
            "info": {
                "model_context_window": 128000,
                "last_token_usage": usage,
                "total_token_usage": {"total_tokens": 25000},
            },
        },
    }


def completed_message(*, tokens=60, start=SAMPLE_MS, duration=1000):
    return {
        "type": "event_msg",
        "payload": {
            "type": "item_completed",
            "item": {"type": "AgentMessage", "phase": "commentary"},
            "content_token_count": tokens,
            "started_at_ms": start,
            "completed_at_ms": start + duration,
        },
    }


class ReaderTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.home = Path(scratch.name) / ".codex"
        self.home.mkdir()
        self.log = self.home / "rollout.jsonl"
        self.reader = reader.SessionReader(self.home)
        with closing(sqlite3.connect(self.home / "state_5.sqlite")) as database:
            database.execute("""
                CREATE TABLE threads (id, title, rollout_path, model,
                                      updated_at_ms, archived, thread_source)
            """)
            database.execute("""
                INSERT INTO threads VALUES
                    (:id, 'Example', :log, 'sample-model', :time, 0, 'user'),
                    ('review', 'Example', :log, 'sample-model', :time, 0, 'guardian_review'),
                    ('archived', 'Example', :log, 'sample-model', :time, 1, 'user')
            """, {"id": THREAD_ID, "log": str(self.log), "time": SAMPLE_MS})
            database.commit()
        self.usage = {
            "input_tokens": 10000,
            "cached_input_tokens": 0,
            "output_tokens": 100,
            "total_tokens": 10100,
        }

    def append(self, *records):
        with self.log.open("a") as log:
            for record in records:
                print(json.dumps(record), file=log)

    def test_host_queries_local_thread_through_python_child(self):
        self.append(usage_event(self.usage))
        query = Path(__file__).with_name("query.mjs")
        host_module = Path(reader.__file__).parent.parent / "host" / "integrate.mjs"
        result = subprocess.run(
            ["node", query, host_module, THREAD_ID],
            env={**os.environ, "HOME": str(self.home.parent)},
            capture_output=True,
            text=True,
            check=True,
            timeout=15,
        )
        snapshot = json.loads(result.stdout)
        self.assertEqual(snapshot["selected"], THREAD_ID)
        self.assertEqual(snapshot["used"], self.usage["total_tokens"])

    def test_json_lines_reject_title_lookup_and_never_echo_content(self):
        self.append(
            {"type": "response_item", "payload": message("Private example message")},
            usage_event(self.usage),
        )
        requests = [
            {"title": "Example"},
            {"metrics": True, "title": "Example"},
            {"metrics": True, "thread": THREAD_ID},
        ]
        result = subprocess.run(
            [sys.executable, "-I", "-B", reader.__file__],
            env={**os.environ, "HOME": str(self.home.parent)},
            input="".join(json.dumps(request) + "\n" for request in requests),
            capture_output=True,
            text=True,
            check=True,
        )
        old_request, missing_id, selected = map(json.loads, result.stdout.splitlines())
        self.assertEqual(set(old_request), {"error"})
        self.assertEqual(set(missing_id), {"error"})
        self.assertEqual(selected["selected"], THREAD_ID)
        self.assertEqual(selected["used"], self.usage["total_tokens"])
        self.assertNotIn("Private example message", result.stdout)
        self.assertNotIn(str(self.log), result.stdout)

    def test_measured_window_excludes_next_tool_result_until_next_call(self):
        output = "Tool output"
        self.append(
            {"type": "response_item", "payload": message("# AGENTS.md instructions\nUse Swift.")},
            {"type": "token_usage_record", "payload": {"usage": self.usage}},
            {"type": "response_item", "payload": {
                "type": "custom_tool_call_output",
                "output": [{"type": "input_text", "text": output}, {"type": "input_image", "image_url": "data:"}],
            }},
            usage_event(self.usage),
        )
        current = self.reader.metrics(THREAD_ID)
        self.assertEqual(current["used"], self.usage["total_tokens"])
        self.assertEqual(current["cached"], 0)
        self.assertEqual(current["categories"]["results"], 0)
        self.assertGreater(current["categories"]["agents"], 0)

        next_usage = {"input_tokens": 10200, "output_tokens": 100, "total_tokens": 10300}
        self.append({"type": "token_usage_record", "payload": {"usage": next_usage}}, usage_event(next_usage))
        updated = self.reader.metrics(THREAD_ID)
        self.assertEqual(updated["categories"]["results"], count_tokens(output))
        self.assertEqual(self.reader.metrics(THREAD_ID), updated)

    def test_speed_ignores_missing_timing_and_tool_calls(self):
        unmeasured = completed_message()
        del unmeasured["payload"]["content_token_count"]
        tool = completed_message()
        tool["payload"]["item"] = {"type": "ToolCall"}
        self.append(usage_event(self.usage), unmeasured, completed_message(duration=0), tool)
        self.assertIsNone(self.reader.metrics(THREAD_ID)["speed"])
        self.append(completed_message(tokens=10, duration=250), tool, unmeasured)
        current = self.reader.metrics(THREAD_ID)
        self.assertEqual(current["speed"], 40)
        self.assertEqual(current["speeds"], [{"at": SAMPLE_MS + 250, "value": 40}])

    def test_compaction_waits_for_complete_measurement_and_rebuilds_categories(self):
        self.append({"type": "response_item", "payload": message("old")}, usage_event(self.usage))
        self.assertFalse(self.reader.metrics(THREAD_ID)["compacted"])
        summary = "Continue with the summary"
        self.append({"type": "compacted", "payload": {"replacement_history": [message(summary)]}})
        self.assertIsNone(self.reader.metrics(THREAD_ID)["used"])
        replacement_usage = {"input_tokens": 0, "output_tokens": 0, "total_tokens": 500}
        with self.log.open("a") as log:
            log.write(json.dumps(usage_event(replacement_usage)))
        self.assertIsNone(self.reader.metrics(THREAD_ID)["used"])
        with self.log.open("a") as log:
            log.write("\n")
        updated = self.reader.metrics(THREAD_ID)
        self.assertTrue(updated["compacted"])
        self.assertEqual(updated["used"], 500)
        for field in ("input", "output", "cached"):
            self.assertIsNone(updated[field])
        self.assertEqual(updated["categories"]["messages"], count_tokens(summary))
        self.assertEqual(reader.SessionReader(self.home).metrics(THREAD_ID), updated)
        self.append(usage_event({"total_tokens": 600}))
        window_only = self.reader.metrics(THREAD_ID)
        self.assertEqual(window_only["used"], 600)
        for field in ("input", "output", "cached"):
            self.assertIsNone(window_only[field])

    def test_keep_history_across_compaction_and_deduplicate_requests(self):
        started = {"type": "event_msg", "payload": {"type": "task_started", "turn_id": "first"}}
        request = {
            "type": "token_usage_record",
            "timestamp": SAMPLE_TIME.isoformat(),
            "payload": {
                "response_id": "request-before-compaction",
                "usage": self.usage,
                "thread_token_usage": {"total_tokens": 30000},
            },
        }
        self.append(started, started, completed_message(), request, request, usage_event(self.usage))
        self.reader.metrics(THREAD_ID)
        self.append({"type": "compacted", "payload": {"replacement_history": [message("Summary")]}})
        waiting = self.reader.metrics(THREAD_ID)
        self.assertIsNone(waiting["used"])
        self.assertEqual(waiting["totalTokens"], 30000)
        self.assertEqual(waiting["steps"], 1)
        self.assertEqual(waiting["turns"], 1)
        self.assertEqual(waiting["hits"], [{"at": SAMPLE_MS, "value": 0}])

        self.append(
            completed_message(tokens=80, start=SAMPLE_MS + 1000, duration=2000),
            completed_message(tokens=10, start=SAMPLE_MS + 3000, duration=1),
            usage_event(self.usage),
            {"type": "event_msg", "payload": {"type": "task_complete", "time_to_first_token_ms": 500}},
        )
        measured = self.reader.metrics(THREAD_ID)
        self.assertEqual(measured["speed"], 40)
        self.assertAlmostEqual(measured["averageSpeed"], (60 + 80) / 3)
        self.assertEqual(measured["peakSpeed"], 60)
        self.assertEqual(measured["ttftMs"], 500)
        self.assertEqual(len(measured["speeds"]), 2)
        self.assertEqual(measured["categories"]["messages"], count_tokens("Summary"))
        self.assertEqual(measured, reader.SessionReader(self.home).metrics(THREAD_ID))

    def test_new_chat_exposes_only_quota_and_wrong_thread_never_gets_a_fallback(self):
        sample = usage_event(self.usage)
        reset = int(SAMPLE_TIME.timestamp()) + 5 * 3600
        sample["payload"]["rate_limits"] = {
            "limit_id": "codex",
            "primary": {"window_minutes": 300, "used_percent": 25.0, "resets_at": reset},
        }
        self.append(sample, usage_event(self.usage))
        quotas = [{"minutes": 300, "usedPercent": 25.0, "resetsAt": reset, "at": SAMPLE_MS}]
        self.assertEqual(self.reader.metrics(None), {"quotas": quotas})
        measured = self.reader.metrics(THREAD_ID)
        self.assertEqual(measured["quotas"], quotas)
        self.assertNotIn("threads", measured)
        self.assertNotIn("title", measured)
        for thread in ("review", "archived", "Example", "not-a-local-thread", ""):
            self.assertEqual(set(self.reader.metrics(thread)), {"error"})
