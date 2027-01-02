"""End-to-end integration tests for `paperbase_codex_worker.py` against a live
`PaperBaseHTTPServer` using a lightweight mock Codex JSONL CLI script."""

from __future__ import annotations

import http.client
import json
import pathlib
import sys
import tempfile
import threading
import time
import unittest

import paperbase_codex_worker as worker_mod
from paperbase_server.api import PaperBaseHTTPServer
from paperbase_server.db import PaperBaseDB


class PaperBaseCodexWorkerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        root = pathlib.Path(self.tmp.name)
        self.db_path = root / "db" / "paperbase.sqlite3"
        self.lib_root = root / "library"
        (self.lib_root / "papers").mkdir(parents=True)
        (self.lib_root / "index" / "text").mkdir(parents=True)
        (self.lib_root / "index" / "inbox").mkdir(parents=True)

        (self.lib_root / "index" / "text" / "P01.txt").write_text(
            "=== 第 1 页 ===\nParaffin slab self-ignition study in hot air.\n",
            encoding="utf-8",
        )
        (self.lib_root / "library.json").write_text(
            json.dumps(
                {
                    "collections": [],
                    "papers": [
                        {
                            "id": "P01",
                            "title": "Paraffin slab self-ignition study",
                            "authors": ["Usanov, V."],
                            "year": 2026,
                            "venue": "Acta Astronautica",
                            "pages": 1,
                            "addedAt": "2026-02-01T10:00:00+08:00",
                        }
                    ],
                    "highlights": [],
                    "reviews": [],
                },
                ensure_ascii=False,
            ),
            encoding="utf-8",
        )

        self.token = "pbs_worker_test_token_987654"
        self.db = PaperBaseDB(self.db_path, self.lib_root)
        self.db.bootstrap_from_library()

        self.server = PaperBaseHTTPServer(("127.0.0.1", 0), db=self.db, auth_token=self.token, watch_inbox_sec=0)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

        # Write a small mock Codex CLI wrapper executable (batch on Windows, sh on POSIX)
        self.captured_args = root / "captured_args.json"
        self.captured_prompt = root / "captured_prompt.txt"
        mock_py = root / "mock_codex.py"
        mock_py.write_text(
            f"""import json, pathlib, sys, time
args = sys.argv[1:]
if '--version' in args:
    print('codex-cli 0.180.0-mock', flush=True)
    raise SystemExit(0)
if 'app-server' in args:
    for line in sys.stdin.buffer:
        msg = json.loads(line.decode('utf-8'))
        if msg.get('method') == 'model/list':
            print(json.dumps({{
                'jsonrpc': '2.0', 'id': msg['id'],
                'result': {{'data': [{{
                    'id': 'gpt-6.3-astra', 'displayName': 'GPT-6.3-Astra',
                    'defaultReasoningEffort': 'high',
                    'supportedReasoningEfforts': ['low', 'medium', 'high', 'xhigh', 'max']
                }}]}}
            }}), flush=True)
            raise SystemExit(0)
    raise SystemExit(0)

prompt = sys.stdin.buffer.read().decode('utf-8')
pathlib.Path({str(self.captured_args)!r}).write_text(json.dumps(args, ensure_ascii=False), encoding='utf-8')
pathlib.Path({str(self.captured_prompt)!r}).write_text(prompt, encoding='utf-8')

print(json.dumps({{'type': 'thread.started', 'thread_id': 'mock-thread-001'}}), flush=True)
print(json.dumps({{'type': 'item.started', 'item': {{
    'type': 'mcp_tool_call', 'server': 'paperbase', 'tool': 'read_paper_pages',
    'arguments': {{'paper_id': 'P01', 'start_page': 1, 'end_page': 1}}
}}}}), flush=True)
if 'SLEEP_FOR_CANCEL' in prompt:
    for _ in range(40):
        time.sleep(0.25)
if 'SKIP_MCP_WRITE' not in prompt:
    print(json.dumps({{'type': 'item.completed', 'item': {{
        'type': 'mcp_tool_call', 'server': 'paperbase', 'tool': 'save_paper_knowledge',
        'status': 'completed', 'result': {{'structured_content': {{'verified_items': 12, 'rejected_items': []}}}}
    }}}}), flush=True)
print(json.dumps({{'type': 'item.completed', 'item': {{
    'type': 'agent_message', 'phase': 'final_answer',
    'text': '已完成 P01 四要素核心概括与 12 条知识点写回。'
}}}}), flush=True)
print(json.dumps({{'type': 'turn.completed', 'usage': {{'input_tokens': 1200, 'output_tokens': 350}}}}), flush=True)
""",
            encoding="utf-8",
        )
        if sys.platform == "win32":
            self.mock_exe = root / "mock_codex.cmd"
            self.mock_exe.write_text(f'@"{sys.executable}" "{mock_py}" %*\r\n', encoding="utf-8")
        else:
            self.mock_exe = root / "mock_codex.sh"
            self.mock_exe.write_text(f'#!/bin/sh\nexec "{sys.executable}" "{mock_py}" "$@"\n', encoding="utf-8")
            self.mock_exe.chmod(0o755)

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=3)
        self.db.close_thread_conn()
        self.tmp.cleanup()

    def _req(self, method: str, path: str, payload: dict | None = None) -> dict:
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8") if payload is not None else None
        headers = {"Authorization": f"Bearer {self.token}"}
        if body is not None:
            headers["Content-Type"] = "application/json"
        conn.request(method, path, body=body, headers=headers)
        resp = conn.getresponse()
        raw = resp.read().decode("utf-8")
        conn.close()
        self.assertEqual(resp.status, 200, f"{method} {path} -> {resp.status}: {raw}")
        return json.loads(raw)

    def test_worker_claims_executes_streams_logs_and_completes_job(self) -> None:
        created = self._req(
            "POST",
            "/api/v1/agent/jobs",
            {
                "paper_ids": ["P01"],
                "preset_id": "deep_full",
                "model": "gpt-6.3-astra",
                "effort": "max",
                "extra_instructions": "重点写清自燃目标与尾缘机理。",
            },
        )["job"]
        jid = created["id"]

        client = worker_mod.NasWorkerClient(
            lan_url=f"http://127.0.0.1:{self.port}",
            pub_url="",
            token=self.token,
            worker_name="Test-PC",
        )
        worker = worker_mod.PaperBaseCodexWorker(
            client=client,
            codex_exe=str(self.mock_exe),
            workdir=self.lib_root,
            worker_id="test-pc-codex",
            worker_name="Test-PC · Codex",
            poll_interval=0.2,
            heartbeat_interval=5.0,
        )
        rc = worker.run_forever(once=True)
        self.assertEqual(rc, 0)

        # Verify CLI args passed model & effort properly and prompt included injected instructions
        cli_args = json.loads(self.captured_args.read_text(encoding="utf-8"))
        self.assertIn("gpt-6.3-astra", cli_args)
        self.assertIn("max", cli_args)
        sent_prompt = self.captured_prompt.read_text(encoding="utf-8")
        self.assertIn("重点写清自燃目标与尾缘机理", sent_prompt)
        self.assertIn("研究目标", sent_prompt)

        # Verify job state, thread ID, logs, and worker models on NAS
        finished = self._req("GET", f"/api/v1/agent/jobs/{jid}")["job"]
        self.assertEqual(finished["status"], "done")
        self.assertEqual(finished["codex_thread_id"], "mock-thread-001")
        self.assertIn("12 条知识点", finished["result_summary"])
        self.assertIn("read_paper_pages", finished["log_tail"])
        self.assertIn("核验通过 12 条", finished["log_tail"])

        cfg = self._req("GET", "/api/v1/agent/config")["config"]
        self.assertTrue(any(w["worker_id"] == "test-pc-codex" and w["online"] for w in cfg["workers"]))

    def test_worker_cancels_running_job_promptly(self) -> None:
        created = self._req(
            "POST",
            "/api/v1/agent/jobs",
            {
                "paper_ids": ["P01"],
                "model": "gpt-6.3-astra",
                "effort": "low",
                "extra_instructions": "SLEEP_FOR_CANCEL",
            },
        )["job"]
        jid = created["id"]

        client = worker_mod.NasWorkerClient(
            lan_url=f"http://127.0.0.1:{self.port}",
            pub_url="",
            token=self.token,
            worker_name="Test-PC",
        )
        worker = worker_mod.PaperBaseCodexWorker(
            client=client,
            codex_exe=str(self.mock_exe),
            workdir=self.lib_root,
            worker_id="test-pc-cancel",
            worker_name="Test-PC · Codex",
            poll_interval=0.2,
            heartbeat_interval=1.0,
        )
        t = threading.Thread(target=lambda: worker.run_forever(once=True), daemon=True)
        t.start()

        # Wait for running state then send cancel from "phone"
        for _ in range(30):
            cur = self._req("GET", f"/api/v1/agent/jobs/{jid}")["job"]
            if cur["status"] == "running":
                break
            time.sleep(0.2)
        self._req("POST", f"/api/v1/agent/jobs/{jid}/cancel", {})

        t.join(timeout=10)
        self.assertFalse(t.is_alive(), "Worker should terminate canceled Codex process promptly")
        final_job = self._req("GET", f"/api/v1/agent/jobs/{jid}")["job"]
        self.assertEqual(final_job["status"], "canceled")

    def test_worker_marks_job_failed_when_codex_exits_zero_without_mcp_write(self) -> None:
        created = self._req(
            "POST",
            "/api/v1/agent/jobs",
            {
                "paper_ids": ["P01"],
                "model": "gpt-6.3-astra",
                "effort": "medium",
                "extra_instructions": "SKIP_MCP_WRITE",
            },
        )["job"]
        jid = created["id"]

        client = worker_mod.NasWorkerClient(
            lan_url=f"http://127.0.0.1:{self.port}",
            pub_url="",
            token=self.token,
            worker_name="Test-PC",
        )
        worker = worker_mod.PaperBaseCodexWorker(
            client=client,
            codex_exe=str(self.mock_exe),
            workdir=self.lib_root,
            worker_id="test-pc-nowrite",
            worker_name="Test-PC · Codex",
            poll_interval=0.2,
            heartbeat_interval=5.0,
        )
        rc = worker.run_forever(once=True)
        self.assertEqual(rc, 0)

        finished = self._req("GET", f"/api/v1/agent/jobs/{jid}")["job"]
        self.assertEqual(finished["status"], "failed")
        self.assertIn("save_paper_knowledge", finished["error"])

    def test_worker_refreshes_stale_codex_exe_and_mcp_env_discovery(self) -> None:
        import os
        from unittest import mock
        import paperbase_mcp_stdio as mcp_stdio

        client = worker_mod.NasWorkerClient(
            lan_url=f"http://127.0.0.1:{self.port}",
            pub_url="",
            token=self.token,
            worker_name="Test-PC",
        )
        stale_path = str(self.lib_root / "WindowsApps" / "OpenAI.Codex_old" / "codex.exe")
        with mock.patch.object(worker_mod, "find_codex_exe", return_value=str(self.mock_exe)):
            worker = worker_mod.PaperBaseCodexWorker(
                client=client,
                codex_exe=stale_path,
                workdir=self.lib_root,
                worker_id="test-pc-refresh",
                worker_name="Test-PC · Codex",
            )
            resolved = worker.refresh_codex_exe()
            self.assertEqual(resolved, str(self.mock_exe))
            self.assertEqual(worker.codex_exe, str(self.mock_exe))

        with mock.patch.dict(
            os.environ,
            {
                "PAPERBASE_LAN_URL": "",
                "PAPERBASE_PUBLIC_URL": "",
                "PAPERBASE_TOKEN": "",
                "PAPERBASE_NAS_LAN_URL": "http://192.168.1.88:7424",
                "PAPERBASE_NAS_PUBLIC_URL": "https://relay.example.com:7424",
                "PAPERBASE_NAS_TOKEN": "pbs_legacy_env_tok",
            },
            clear=False,
        ):
            lan, pub, tok = mcp_stdio._discover_config()
            self.assertEqual(lan, "http://192.168.1.88:7424")
            self.assertEqual(pub, "https://relay.example.com:7424")
            self.assertEqual(tok, "pbs_legacy_env_tok")


if __name__ == "__main__":
    unittest.main()
