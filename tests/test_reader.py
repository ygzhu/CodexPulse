"""Exercise the local metrics protocol with a synthetic index and rollout."""

import json
import os
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path

RESOURCES = Path(__file__).resolve().parents[1] / ".build/Codex Pulse.app/Contents/Resources"
CORE = RESOURCES / "bin/pulse-core"


class PackagedReader:
    def __init__(self, home):
        self.process = subprocess.Popen(
            [CORE, "reader"], env={**os.environ, "HOME": str(home.parent)},
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )

    def metrics(self, thread, *, details=True, speed_details=False):
        request = {
            "metrics": True, "thread": thread, "details": details,
            "speedDetails": speed_details,
        }
        print(json.dumps(request), file=self.process.stdin, flush=True)
        return json.loads(self.process.stdout.readline())

    def close(self):
        self.process.stdin.close()
        self.process.stdout.close()
        self.process.wait(timeout=5)
        if self.process.returncode != 0:
            raise RuntimeError(f"Reader exited with {self.process.returncode}")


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


def model_request(response_id, usage, *, model="sample-model"):
    return {
        "type": "token_usage_record",
        "timestamp": SAMPLE_TIME.isoformat(),
        "payload": {"response_id": response_id, "usage": usage, "model": model},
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
    def start_reader(self):
        worker = PackagedReader(self.home)
        self.addCleanup(worker.close)
        return worker

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.home = Path(scratch.name) / ".codex"
        self.home.mkdir()
        self.log = self.home / "rollout.jsonl"
        self.reader = self.start_reader()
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

    def test_empty_token_info_preserves_the_measured_window(self):
        self.append(usage_event(self.usage))
        measured = self.reader.metrics(THREAD_ID)
        self.append({"type": "event_msg", "payload": {"type": "token_count", "info": {}}})
        self.assertEqual(self.reader.metrics(THREAD_ID), measured)

    def test_same_size_log_rewrite_discards_stale_message_counts(self):
        padding = {"type": "response_item", "payload": message("unchanged " * 100)}
        self.append({"type": "response_item", "payload": message("hello")}, padding, usage_event(self.usage))
        original = self.reader.metrics(THREAD_ID)
        original_stat = self.log.stat()
        self.log.write_text(self.log.read_text().replace("hello", "a b c"))
        os.utime(self.log, (original_stat.st_atime, original_stat.st_mtime + 1))
        updated = self.reader.metrics(THREAD_ID)
        self.assertNotEqual(updated["categories"]["messages"], original["categories"]["messages"])
        self.assertEqual(updated, self.start_reader().metrics(THREAD_ID))

    def test_host_queries_local_thread_through_rust_child(self):
        self.append(usage_event(self.usage))
        query = Path(__file__).with_name("query.mjs")
        host_module = RESOURCES / "host" / "integrate.mjs"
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
            {"type": "response_item", "payload": {
                "type": "function_call", "call_id": "private-call-id",
                "namespace": "private_namespace", "name": "private_lookup", "arguments": "{}",
            }},
            {"type": "response_item", "payload": {
                "type": "function_call_output", "call_id": "private-call-id", "output": "Private result",
            }},
            usage_event(self.usage),
        )
        requests = [
            {"title": "Example"},
            {"metrics": True, "title": "Example"},
            {"metrics": True, "thread": THREAD_ID, "details": True},
        ]
        result = subprocess.run(
            [CORE, "reader"],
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
        for private_text in ("private-call-id", "private_namespace", "private_lookup", "Private result"):
            self.assertNotIn(private_text, result.stdout)
        for category in ("calls", "results"):
            self.assertGreater(selected["categories"][category], 0)
            self.assertEqual(selected["breakdown"][category]["unclassified"], selected["categories"][category])

    def test_breakdown_groups_messages_and_pairs_out_of_order_tool_outputs(self):
        # Expected token counts below were captured with v0.5.0 o200k_base.
        question = "Can you check the patch?"
        answer = "The patch applies cleanly."
        patch_result = "Applied"
        check_result = "All checks passed."
        self.append(
            {"type": "response_item", "payload": message(question)},
            {"type": "response_item", "payload": {
                "type": "agent_message", "content": [{"type": "output_text", "text": answer}],
            }},
            {"type": "response_item", "payload": {
                "type": "function_call", "call_id": "check", "name": "exec_command", "arguments": "{}",
            }},
            {"type": "response_item", "payload": {
                "type": "custom_tool_call", "call_id": "patch", "name": "apply_patch", "input": "patch",
            }},
            {"type": "response_item", "payload": {
                "type": "custom_tool_call_output", "call_id": "patch", "output": patch_result,
            }},
            {"type": "response_item", "payload": {
                "type": "function_call_output", "call_id": "check", "output": check_result,
            }},
            usage_event(self.usage),
        )
        snapshot = self.reader.metrics(THREAD_ID)
        breakdown = snapshot["breakdown"]
        self.assertEqual(breakdown["messages"]["user"], 6)
        self.assertEqual(breakdown["messages"]["assistant"], 6)
        self.assertEqual(breakdown["calls"]["exec_command"], 3)
        self.assertEqual(breakdown["results"]["exec_command"], 4)
        self.assertEqual(breakdown["results"]["apply_patch"], 1)
        for category in ("messages", "calls", "results"):
            self.assertEqual(sum(breakdown[category].values()), snapshot["categories"][category])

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
        self.assertIsNone(current["sessionCache"])
        self.assertEqual(current["categories"]["results"], 0)
        self.assertGreater(current["categories"]["agents"], 0)
        self.assertEqual(sum(current["breakdown"].get("results", {}).values()), 0)
        self.assertIsNone(current["contextDelta"])

        next_usage = {"input_tokens": 10200, "output_tokens": 100, "total_tokens": 10300}
        self.append({"type": "token_usage_record", "payload": {"usage": next_usage}}, usage_event(next_usage))
        updated = self.reader.metrics(THREAD_ID)
        self.assertEqual(updated["categories"]["results"], 2)
        self.assertEqual(self.reader.metrics(THREAD_ID), updated)
        self.assertEqual(updated["breakdown"]["results"]["unclassified"], 2)
        self.assertEqual(updated["contextDelta"], next_usage["total_tokens"] - self.usage["total_tokens"])

    def test_late_details_follow_the_measured_request_across_summary_refreshes(self):
        self.append({"type": "response_item", "payload": message("Summary")},
                    model_request("first", self.usage), usage_event(self.usage))
        summary = self.reader.metrics(THREAD_ID, details=False)
        self.assertEqual(summary["categories"], {})
        self.assertEqual(summary["used"], self.usage["total_tokens"])
        self.append({"type": "response_item", "payload": message("Tool output")})
        self.assertEqual(self.reader.metrics(THREAD_ID, details=False), summary)
        self.assertEqual(self.reader.metrics(THREAD_ID)["categories"]["messages"], 1)
        self.append(model_request("second", self.usage), usage_event(self.usage))
        self.assertEqual(self.reader.metrics(THREAD_ID, details=False)["breakdown"], {})
        updated = self.reader.metrics(THREAD_ID)
        self.assertEqual(updated["categories"]["messages"], 3)
        self.assertEqual(self.reader.metrics(THREAD_ID), updated)

    def test_repeated_usage_preserves_pending_request_before_tool_output(self):
        previous = usage_event({"total_tokens": self.usage["input_tokens"]})
        self.append(
            previous,
            {"type": "token_usage_record", "payload": {"usage": self.usage}},
            {"type": "response_item", "payload": {
                "type": "function_call_output", "output": "Only used on the next call",
            }},
            previous,
            usage_event(self.usage),
        )
        snapshot = self.reader.metrics(THREAD_ID)
        self.assertEqual(snapshot["contextDelta"], self.usage["output_tokens"])
        self.assertEqual(snapshot["categories"]["results"], 0)

    def test_delta_ignores_repeated_usage_but_resets_for_a_new_capacity(self):
        smaller_usage = {"total_tokens": self.usage["input_tokens"]}
        smaller = usage_event(smaller_usage)
        self.append(usage_event(self.usage), smaller, smaller)
        self.assertEqual(self.reader.metrics(THREAD_ID)["contextDelta"], -self.usage["output_tokens"])

        self.append({"type": "token_usage_record", "payload": {"usage": smaller_usage}}, smaller)
        self.assertEqual(self.reader.metrics(THREAD_ID)["contextDelta"], 0)

        resized = usage_event(self.usage)
        resized["payload"]["info"]["model_context_window"] *= 2
        self.append(resized)
        self.assertIsNone(self.reader.metrics(THREAD_ID)["contextDelta"])

    def test_speed_estimate_is_on_demand_and_never_enters_measured_statistics(self):
        untokenized = completed_message(tokens=None, duration=500)
        untokenized["payload"]["item"]["content"] = [{"type": "Text", "text": "Hello world"}]
        self.append(untokenized)
        summary = self.reader.metrics(THREAD_ID, details=False)
        self.assertIsNone(summary["speed"])
        detail = self.reader.metrics(THREAD_ID, details=False, speed_details=True)
        self.assertTrue(detail["speedEstimated"])
        self.assertEqual(detail["speed"], 4.0)
        self.assertEqual(detail["speeds"], [])
        self.assertIsNone(detail["averageSpeed"])
        self.assertIsNone(detail["peakSpeed"])
        self.assertNotIn("Hello world", json.dumps(detail))
        self.assertEqual(self.reader.metrics(THREAD_ID, details=False), summary)

        self.append(completed_message(tokens=10, duration=500))
        measured = self.reader.metrics(THREAD_ID, details=False, speed_details=True)
        self.assertEqual(measured["speed"], 20.0)
        self.assertNotIn("speedEstimated", measured)
        self.assertEqual(measured["averageSpeed"], 20.0)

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
        self.assertEqual(current["speeds"], [
            {"at": SAMPLE_MS + 250, "value": 40, "output": 10, "durationMs": 250},
        ])

    def test_speed_deduplicates_only_valid_messages_with_an_id(self):
        incomplete = completed_message(duration=0)
        incomplete["payload"]["item"]["id"] = "first-message"
        first = completed_message(tokens=60, duration=1000)
        first["payload"]["item"]["id"] = "first-message"
        anonymous = completed_message(tokens=80, start=SAMPLE_MS + 1000, duration=2000)
        self.append(incomplete, first, first, anonymous, anonymous)
        snapshot = self.reader.metrics(THREAD_ID)
        self.assertEqual(len(snapshot["speeds"]), 3)
        self.assertAlmostEqual(snapshot["averageSpeed"], (60 + 80 + 80) / (1 + 2 + 2))

    def test_unusable_cache_records_do_not_count_as_cache_misses(self):
        self.append(
            model_request("missing-cache", {"input_tokens": 1024}),
            model_request("empty", {"input_tokens": 0, "cached_input_tokens": 0}),
            model_request("invalid-input", {"input_tokens": True, "cached_input_tokens": 0}),
            model_request("invalid-cache", {"input_tokens": 1024, "cached_input_tokens": False}),
            model_request("negative", {"input_tokens": 1024, "cached_input_tokens": -1}),
            model_request("over-limit", {"input_tokens": 1024, "cached_input_tokens": 2048}),
        )
        snapshot = self.reader.metrics(THREAD_ID)
        self.assertIsNone(snapshot["sessionCache"])
        self.assertEqual(snapshot["hits"], [])

    def test_session_cache_spans_model_changes_and_outlives_the_chart(self):
        initial_input = self.usage["input_tokens"]
        fully_cached = model_request("fully-cached", {**self.usage, "cached_input_tokens": initial_input})
        self.append(fully_cached, fully_cached)
        recent_requests = 14
        usage = {"input_tokens": 2048, "cached_input_tokens": 1024}
        for index in range(recent_requests):
            self.append(model_request(f"follow-up-{index}", usage, model="second-model"))
        snapshot = self.reader.metrics(THREAD_ID)
        self.assertEqual(snapshot["model"], "second-model")
        self.assertEqual(snapshot["hits"], [
            {"at": SAMPLE_MS, "value": 50, "input": 2048, "cached": 1024}
        ] * recent_requests)
        self.assertEqual(snapshot["sessionCache"], {
            "input": initial_input + recent_requests * 2048,
            "cached": initial_input + recent_requests * 1024,
        })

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
        self.assertIsNone(updated["contextDelta"])
        self.assertIsNone(updated["lastCompactedAt"])
        self.assertEqual(updated["breakdown"]["messages"]["user"], 4)
        for field in ("input", "output", "cached"):
            self.assertIsNone(updated[field])
        self.assertEqual(updated["categories"]["messages"], 4)
        self.assertEqual(self.start_reader().metrics(THREAD_ID), updated)
        self.append(usage_event({"total_tokens": 600}))
        window_only = self.reader.metrics(THREAD_ID)
        self.assertEqual(window_only["used"], 600)
        for field in ("input", "output", "cached"):
            self.assertIsNone(window_only[field])

    def test_switching_threads_keeps_breakdowns_and_compactions_separate(self):
        other_id = "00000000-0000-4000-8000-000000000002"
        other_log = self.home / "other.jsonl"
        with closing(sqlite3.connect(self.home / "state_5.sqlite")) as database:
            database.execute(
                "INSERT INTO threads (id, rollout_path, archived, thread_source) VALUES (?, ?, 0, 'user')",
                (other_id, str(other_log)),
            )
            database.commit()
        other_log.write_text(json.dumps(usage_event(self.usage)) + "\n")
        self.append({"type": "compacted", "payload": {}}, usage_event(self.usage))
        self.assertEqual(self.reader.metrics(THREAD_ID)["compactionCount"], 1)
        self.append({
            "type": "compacted",
            "timestamp": SAMPLE_TIME.isoformat(),
            "payload": {"replacement_history": [message("Keep this summary")]},
        })
        waiting = self.reader.metrics(THREAD_ID)
        self.assertEqual(waiting["compactionCount"], 2)
        self.assertEqual(waiting["lastCompactedAt"], SAMPLE_MS)
        self.append(usage_event(self.usage))
        original = self.reader.metrics(THREAD_ID)
        other = self.reader.metrics(other_id)
        self.assertEqual(other["compactionCount"], 0)
        self.assertIsNone(other["lastCompactedAt"])
        self.assertIsNone(other["contextDelta"])
        self.assertEqual(other["categories"]["messages"], 0)
        self.assertEqual(sum(other["breakdown"].get("messages", {}).values()), 0)
        self.assertEqual(self.reader.metrics(THREAD_ID), original)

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
        self.assertEqual(waiting["hits"], [
            {"at": SAMPLE_MS, "value": 0, "input": self.usage["input_tokens"], "cached": 0},
        ])
        self.assertEqual(waiting["sessionCache"], {"input": self.usage["input_tokens"], "cached": 0})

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
        self.assertEqual(measured["categories"]["messages"], 1)
        self.assertEqual(measured, self.start_reader().metrics(THREAD_ID))

    def test_new_chat_uses_last_complete_quota_before_partial_tail(self):
        sample = usage_event(self.usage)
        primary = {"window_minutes": 300, "used_percent": 25}
        sample["payload"]["rate_limits"] = {"primary": primary}
        self.append(sample)
        primary["used_percent"] = 30
        self.append(sample, {"type": "response_item", "payload": message("padding" * 20000)})
        with self.log.open("a") as log:
            log.write('{"type": "event_msg", "payload": {"rate_limits":')
        self.assertEqual(self.reader.metrics(None)["quotas"][0]["usedPercent"], 30)
        self.log.write_text('{"rate_limits": invalid}\n' + self.log.read_text())
        self.assertEqual(self.reader.metrics(None)["quotas"][0]["usedPercent"], 30)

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
