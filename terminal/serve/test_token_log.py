"""Tests for serve.token_log and server-side token usage persistence."""
from __future__ import annotations

import json
import sqlite3
import tempfile
import unittest
import urllib.request
from pathlib import Path

from serve import token_log
from serve.frontend import ChatTemplate
from serve.server import ByteTokenizer, MockEngine, Service, serve

ROOT = Path(__file__).resolve().parents[1]


class TokenLogUnitTests(unittest.TestCase):
    def test_classify_client(self):
        self.assertEqual(
            token_log.classify_client({"ip": "127.0.0.1", "cmdline": r"C:\Users\toma\AppData\Local\hermes\python.exe"}),
            ("Hermes Agent", "local"),
        )
        self.assertEqual(
            token_log.classify_client({"ip": "127.0.0.1", "origin": "http://127.0.0.1:8080", "user_agent": "Mozilla/5.0"}),
            ("Strata Web UI", "local"),
        )
        self.assertEqual(
            token_log.classify_client({"ip": "192.168.0.55", "user_agent": "python-requests/2.32"}),
            ("LAN Python/API (192.168.0.55)", "lan"),
        )
        self.assertEqual(
            token_log.classify_client({"ip": "127.0.0.1", "x_title": "My App"}),
            ("My App", "local"),
        )

    def test_record_and_deduplicate(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "sub" / "token_usage.db"
            token_log.record_token_event(
                db,
                {
                    "request_id": "req1",
                    "ts_epoch": 1797772000.0,
                    "model": "test-model",
                    "prompt_tokens": 120,
                    "reused_tokens": 40,
                    "output_tokens": 30,
                    "duration_s": 1.2,
                    "decode_tok_s": 25.0,
                    "finish": "stop",
                },
            )
            # Upsert same request_id with client attribution
            token_log.record_token_event(
                db,
                {
                    "request_id": "req1",
                    "ts_epoch": 1797772001.0,
                    "model": "test-model",
                    "prompt_tokens": 120,
                    "reused_tokens": 40,
                    "output_tokens": 30,
                    "client_info": {
                        "ip": "127.0.0.1",
                        "path": "/v1/chat/completions",
                        "cmdline": "hermes_cli",
                        "user_agent": "OpenAI/Python",
                    },
                },
            )
            conn = sqlite3.connect(str(db))
            try:
                rows = conn.execute(
                    "SELECT request_id, model, client_label, source, ip, path, prompt_tokens, reused_tokens, output_tokens FROM token_events"
                ).fetchall()
            finally:
                conn.close()
            self.assertEqual(
                rows,
                [("req1", "test-model", "Hermes Agent", "local", "127.0.0.1", "/v1/chat/completions", 120, 40, 30)],
            )

    def test_legacy_migration_and_power_persistence(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "legacy.db"
            conn = sqlite3.connect(str(db))
            try:
                conn.execute(
                    """CREATE TABLE token_events (
                        request_id TEXT PRIMARY KEY,
                        ts_epoch REAL NOT NULL,
                        model TEXT NOT NULL DEFAULT '',
                        client_label TEXT NOT NULL DEFAULT '',
                        source TEXT NOT NULL DEFAULT '',
                        ip TEXT NOT NULL DEFAULT '',
                        path TEXT NOT NULL DEFAULT '',
                        prompt_tokens INTEGER NOT NULL DEFAULT 0,
                        reused_tokens INTEGER NOT NULL DEFAULT 0,
                        output_tokens INTEGER NOT NULL DEFAULT 0,
                        duration_s REAL,
                        decode_tok_s REAL,
                        finish TEXT NOT NULL DEFAULT ''
                    )"""
                )
                conn.execute(
                    "INSERT INTO token_events VALUES ('old1', 1797771000.0, 'old-m', '', '', '', '', 50, 0, 10, 1.0, 10.0, 'stop')"
                )
                conn.commit()
            finally:
                conn.close()

            token_log.record_token_event(
                db,
                {
                    "request_id": "new1",
                    "ts_epoch": 1797772000.0,
                    "model": "new-m",
                    "prompt_tokens": 200,
                    "output_tokens": 50,
                    "gpu_energy_wh": 0.25,
                    "gpu_power_w": 225.0,
                },
            )
            # Subsequent write without power must preserve existing energy/power
            token_log.record_token_event(
                db,
                {
                    "request_id": "new1",
                    "ts_epoch": 1797772001.0,
                    "model": "new-m",
                    "prompt_tokens": 200,
                    "output_tokens": 50,
                    "client_label": "Hermes Agent",
                },
            )
            conn = sqlite3.connect(str(db))
            try:
                rows = conn.execute(
                    "SELECT request_id, client_label, gpu_energy_wh, gpu_power_w FROM token_events ORDER BY request_id"
                ).fetchall()
            finally:
                conn.close()
            self.assertEqual(rows[0], ("new1", "Hermes Agent", 0.25, 225.0))
            self.assertEqual(rows[1], ("old1", "", None, None))

    def test_telemetry_total_energy_hw_and_fallback(self):
        from serve.telemetry import Telemetry
        import threading

        class _HwGpu:
            def __init__(self, val):
                self._val = val

            def energy_j(self):
                return self._val

        t = Telemetry.__new__(Telemetry)
        t.lock = threading.Lock()
        t.gpus = [(0, _HwGpu(100.0)), (1, _HwGpu(50.5))]
        t._energy_j = 0.0
        t._energy_prev = None
        self.assertAlmostEqual(t.total_energy_j(), 150.5, places=4)

        class _NoHwGpu:
            pass

        t.gpus = [(0, _NoHwGpu())]
        self.assertIsNone(t.total_energy_j())
        t._energy_prev = (1.0, 200.0)
        t._energy_j = 123.4
        self.assertAlmostEqual(t.total_energy_j(), 123.4, places=4)


class TokenLogHttpTests(unittest.TestCase):
    def _post_chat(self, base: str, content: str, extra_headers: dict | None = None) -> tuple[int, dict]:
        req = urllib.request.Request(
            base + "/v1/chat/completions",
            headers={"Content-Type": "application/json", **(extra_headers or {})},
            data=json.dumps({"messages": [{"role": "user", "content": content}], "max_tokens": 64}).encode(),
        )
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read().decode())

    def test_disabled_by_default(self):
        tok = ByteTokenizer()
        svc = Service(MockEngine(tok, "ok", max_context=4096), tok, ChatTemplate(ROOT / "serve/chat_template.jinja"))
        self.assertIsNone(svc.token_db_path)

    def test_writes_completed_request_to_sqlite(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "token_usage.db"
            tok = ByteTokenizer()
            svc = Service(MockEngine(tok, "Hello world.", max_context=4096), tok, ChatTemplate(ROOT / "serve/chat_template.jinja"))
            svc.token_db_path = db
            httpd = serve(svc, port=0)
            base = f"http://127.0.0.1:{httpd.server_address[1]}"
            try:
                status, reply = self._post_chat(base, "Hi!", extra_headers={"X-Title": "TestClient"})
                self.assertEqual(status, 200)
                usage = reply["usage"]
            finally:
                httpd.shutdown()
                httpd.server_close()

            conn = sqlite3.connect(str(db))
            try:
                rows = conn.execute(
                    "SELECT model, client_label, source, path, prompt_tokens, output_tokens, finish FROM token_events"
                ).fetchall()
            finally:
                conn.close()
            self.assertEqual(len(rows), 1)
            model, client_label, source, path, pt, ot, finish = rows[0]
            self.assertEqual(model, svc.model)
            self.assertEqual(client_label, "TestClient")
            self.assertEqual(source, "local")
            self.assertEqual(path, "/v1/chat/completions")
            self.assertEqual(pt, usage["prompt_tokens"])
            self.assertEqual(ot, usage["completion_tokens"])
            self.assertEqual(finish, "stop")

    def test_records_gpu_energy_from_telemetry_to_metrics_and_sqlite(self):
        class _FakeTel:
            def __init__(self):
                self._calls = 0

            def total_energy_j(self):
                self._calls += 1
                # Request start: 1000 J, end: 1360 J -> 360 J = 0.1 Wh
                return 1000.0 if self._calls == 1 else 1360.0

            def current_power_w(self):
                return 250.0

            def snapshot(self):
                return {"now": {"gpu_power": 250.0}, "history": {}, "static": {}}

        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "token_usage.db"
            tok = ByteTokenizer()
            svc = Service(MockEngine(tok, "Hello world.", max_context=4096), tok, ChatTemplate(ROOT / "serve/chat_template.jinja"))
            svc.token_db_path = db
            svc.telemetry = _FakeTel()
            httpd = serve(svc, port=0)
            base = f"http://127.0.0.1:{httpd.server_address[1]}"
            try:
                status, _ = self._post_chat(base, "Hi!", extra_headers={"X-Title": "PowerClient"})
                self.assertEqual(status, 200)
                with urllib.request.urlopen(base + "/metrics?requests=all", timeout=10) as r:
                    metrics = json.loads(r.read().decode())
            finally:
                httpd.shutdown()
                httpd.server_close()

            self.assertEqual(len(metrics["requests"]), 1)
            rec = metrics["requests"][0]
            self.assertAlmostEqual(rec["gpu_energy_wh"], 0.1, places=5)
            self.assertIsNotNone(rec["gpu_power_w"])
            self.assertGreater(rec["gpu_power_w"], 0.0)

            conn = sqlite3.connect(str(db))
            try:
                row = conn.execute("SELECT gpu_energy_wh, gpu_power_w FROM token_events").fetchone()
            finally:
                conn.close()
            self.assertAlmostEqual(row[0], 0.1, places=5)
            self.assertAlmostEqual(row[1], rec["gpu_power_w"], places=3)


if __name__ == "__main__":
    unittest.main()
