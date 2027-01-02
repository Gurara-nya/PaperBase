"""Comprehensive unit tests for PaperBase NAS SQLite DB & Streaming HTTP API."""

from __future__ import annotations

import hashlib
import http.client
import json
import pathlib
import tempfile
import threading
import unittest

from paperbase_server.api import PaperBaseHTTPServer
from paperbase_server.db import PaperBaseDB


class PaperBaseServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        root = pathlib.Path(self.tmp.name)
        self.db_path = root / "private-db" / "paperbase.sqlite3"
        self.lib_root = root / "library"
        (self.lib_root / "papers").mkdir(parents=True)
        (self.lib_root / "index" / "text").mkdir(parents=True)
        (self.lib_root / "index" / "inbox").mkdir(parents=True)

        # Create a 300 KB synthetic PDF to test 64 KB chunked HTTP Range streaming
        self.pdf_bytes = b"%PDF-1.7\n" + bytes((i * 31) % 251 for i in range(300 * 1024)) + b"\n%%EOF\n"
        self.pdf_sha = hashlib.sha256(self.pdf_bytes).hexdigest()
        (self.lib_root / "papers" / "p-cfd-01.pdf").write_bytes(self.pdf_bytes)

        (self.lib_root / "index" / "text" / "p-cfd-01.txt").write_text(
            "=== 第 1 页 ===\n微通道散热器在高热流密度电子冷却中具有极低热阻。\n\n"
            "=== 第 2 页 ===\n在雷诺数 Re = 450 时，树状分叉流道压降降低了 38.4%。\n",
            encoding="utf-8",
        )

        (self.lib_root / "library.json").write_text(
            json.dumps(
                {
                    "collections": [{"id": "c1", "name": "微流道散热", "color": 1, "note": ""}],
                    "papers": [
                        {
                            "id": "p-cfd-01",
                            "title": "Tree-shaped microchannel heat sink optimization",
                            "authors": ["Zhang, L.", "Wang, Q."],
                            "year": 2025,
                            "venue": "IJHMT",
                            "file": "papers/p-cfd-01.pdf",
                            "pages": 2,
                            "addedAt": "2026-01-10T10:00:00+08:00",
                        }
                    ],
                    "highlights": [
                        {
                            "id": "hl-1",
                            "paperId": "p-cfd-01",
                            "page": 2,
                            "quote": "树状分叉流道压降降低了 38.4%",
                            "color": 0,
                            "note": "关键压降数据",
                            "createdAt": "2026-01-10T10:05:00+08:00",
                        }
                    ],
                    "reviews": [],
                },
                ensure_ascii=False,
            ),
            encoding="utf-8",
        )

        (self.lib_root / "index" / "knowledge.json").write_text(
            json.dumps(
                {
                    "items": [
                        {
                            "id": "p-cfd-01#1",
                            "paperId": "p-cfd-01",
                            "kind": "result",
                            "text": "雷诺数 450 下树状分叉流道压降降低 38.4%。",
                            "quote": "在雷诺数 Re = 450 时，树状分叉流道压降降低了 38.4%。",
                            "page": 2,
                            "section": "3.2 Pressure drop",
                            "concepts": ["microchannel"],
                        }
                    ],
                    "concepts": [
                        {
                            "id": "microchannel",
                            "name": "微通道散热",
                            "english": "Microchannel cooling",
                            "definition": "微尺度流道液冷换热结构",
                            "aliases": ["微流道"],
                        }
                    ],
                    "links": [],
                    "claims": [],
                    "ties": [],
                },
                ensure_ascii=False,
            ),
            encoding="utf-8",
        )

        self.token = "pbs_test_secret_token_1234567890"
        self.db = PaperBaseDB(self.db_path, self.lib_root)
        self.db.bootstrap_from_library()

        self.server = PaperBaseHTTPServer(("127.0.0.1", 0), db=self.db, auth_token=self.token, watch_inbox_sec=0)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=3)
        self.db.close_thread_conn()
        self.tmp.cleanup()

    def _req(
        self,
        method: str,
        path: str,
        *,
        body: bytes | None = None,
        headers: dict[str, str] | None = None,
        authed: bool = True,
    ) -> tuple[http.client.HTTPResponse, bytes]:
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        hdrs = dict(headers or {})
        if authed:
            hdrs.setdefault("Authorization", f"Bearer {self.token}")
        conn.request(method, path, body=body, headers=hdrs)
        resp = conn.getresponse()
        data = resp.read()
        conn.close()
        return resp, data

    def test_notebook_sync_preserves_references_and_conflicting_edits(self) -> None:
        path = "/api/v1/notebook/sync"
        def exchange(changes, since=0):
            response, data = self._req("POST", path, body=json.dumps(
                {"changes": changes, "since": since}).encode())
            self.assertEqual(response.status, 200)
            return json.loads(data)

        response, _ = self._req("POST", path, body=b"{}", authed=False)
        self.assertEqual(response.status, 401)
        memo = {
            "id": "memo-1", "title": "试验摘记", "body": "再次检查数据 [1]",
            "sources": [{"paperId": "p-cfd-01", "page": 2, "at": 8,
                         "number": 1, "highlightId": "hl-1", "quote": "压降降低了 38.4%"}],
        }
        first = {"id": memo["id"], "base": "", "revision": "r-1", "data": memo}
        created = exchange([first])
        cursor = created["cursor"]
        self.assertGreater(cursor, 0)
        self.assertEqual(self.db.stats()["notebook_seq"], cursor)
        self.assertEqual(exchange([])["entries"][0]["data"], memo)
        self.assertEqual(exchange([first], cursor)["cursor"], cursor)
        self.assertEqual(exchange([], cursor)["entries"], [])
        second = dict(first, base="r-1", revision="r-2", data=dict(memo, body="复核完毕 [1]"))
        saved = exchange([second], cursor)
        stale = exchange([dict(first, base="r-1", revision="r-old", data=None)], cursor)
        self.assertEqual(saved, stale)
        self.assertEqual(stale["entries"][0]["data"]["body"], "复核完毕 [1]")
        self.assertNotIn("复核完毕", json.dumps(self.db.changes_since(cursor), ensure_ascii=False))
        self.db.close_thread_conn()
        self.assertEqual(exchange([], cursor), saved)
        removed = exchange([dict(first, base="r-2", revision="r-3", data=None)], cursor)
        self.assertIsNone(removed["entries"][0]["data"])
        self.assertEqual(exchange([first]), removed)
        restored = exchange([dict(first, base="r-3", revision="r-4")], removed["cursor"])
        self.assertEqual(restored["entries"][0]["data"], memo)

    def test_invalid_memo_batch_is_atomic(self) -> None:
        body = json.dumps({"changes": [
            {"id": "n", "revision": "v1", "data": {"id": "n", "title": "", "body": "abc", "sources": []}},
            {"id": "bad", "revision": "v1", "data": {"id": "wrong"}},
        ]}).encode()
        r, _ = self._req("POST", "/api/v1/notebook/sync", body=body)
        self.assertEqual(r.status, 400)
        self.assertEqual(self.db.stats()["notebook_seq"], 0)
        self.assertEqual(self.db.sync_notebook({}, actor="test")["entries"], [])

    def test_ping_and_auth_guard(self) -> None:
        resp, data = self._req("GET", "/api/v1/ping", authed=False)
        self.assertEqual(resp.status, 200)
        self.assertEqual(resp.getheader("X-PaperBase-Protocol"), "1")
        self.assertTrue(json.loads(data)["ok"])

        resp_unauth, _ = self._req("GET", "/api/v1/overview", authed=False)
        self.assertEqual(resp_unauth.status, 401)

        resp_ok, ov_raw = self._req("GET", "/api/v1/overview")
        self.assertEqual(resp_ok.status, 200)
        stats = json.loads(ov_raw)["stats"]
        self.assertEqual(stats["papers"], 1)
        self.assertEqual(stats["pdfs"], 1)
        self.assertEqual(stats["pages_indexed"], 2)
        self.assertEqual(stats["knowledge_items"], 1)

    def test_ndjson_progressive_bootstrap(self) -> None:
        resp, raw = self._req("GET", "/api/v1/stream/bootstrap")
        self.assertEqual(resp.status, 200)
        self.assertIn("application/x-ndjson", resp.getheader("Content-Type", ""))
        lines = [json.loads(line) for line in raw.decode("utf-8").splitlines() if line.strip()]
        types = [row["type"] for row in lines]
        self.assertEqual(types[0], "header")
        self.assertEqual(types[-1], "done")
        self.assertIn("paper", types)
        self.assertIn("highlight", types)
        self.assertIn("item", types)
        paper_row = next(r["data"] for r in lines if r["type"] == "paper")
        self.assertEqual(paper_row["digest"], self.pdf_sha)
        self.assertEqual(paper_row["bytes"], len(self.pdf_bytes))

    def test_pdf_http_range_206_etag_304_and_force_refresh(self) -> None:
        # 1. Partial byte range request (simulating pdfrx reading middle 80 KB block)
        resp_206, slice_bytes = self._req(
            "GET",
            "/api/v1/papers/p-cfd-01/pdf",
            headers={"Range": "bytes=100000-181919"},
        )
        self.assertEqual(resp_206.status, 206)
        self.assertEqual(len(slice_bytes), 81920)
        self.assertEqual(slice_bytes, self.pdf_bytes[100000:181920])
        self.assertEqual(resp_206.getheader("ETag"), f'"{self.pdf_sha}"')
        self.assertEqual(
            resp_206.getheader("Content-Range"),
            f"bytes 100000-181919/{len(self.pdf_bytes)}",
        )

        # 2. Conditional request when unchanged -> 304 Not Modified (0 bytes transferred!)
        resp_304, empty = self._req(
            "GET",
            "/api/v1/papers/p-cfd-01/pdf",
            headers={"If-None-Match": f'"{self.pdf_sha}"'},
        )
        self.assertEqual(resp_304.status, 304)
        self.assertEqual(len(empty), 0)

        # 3. Manual force refresh (?force=1) bypasses If-None-Match and streams full PDF
        resp_force, full = self._req(
            "GET",
            "/api/v1/papers/p-cfd-01/pdf?force=1",
            headers={"If-None-Match": f'"{self.pdf_sha}"'},
        )
        self.assertEqual(resp_force.status, 200)
        self.assertEqual(full, self.pdf_bytes)

    def test_on_demand_page_qa_history_and_delta_sync(self) -> None:
        _, ov_raw = self._req("GET", "/api/v1/overview")
        seq0 = json.loads(ov_raw)["stats"]["latest_seq"]

        # On-demand page 2 text without fetching PDF
        resp_pg, pg_raw = self._req("GET", "/api/v1/papers/p-cfd-01/pages/2")
        self.assertEqual(resp_pg.status, 200)
        self.assertIn("38.4%", json.loads(pg_raw)["text"])

        # Full extracted per-page text bundle for one-click offline pull
        resp_txt, txt_raw = self._req("GET", "/api/v1/papers/p-cfd-01/text")
        self.assertEqual(resp_txt.status, 200)
        txt_payload = json.loads(txt_raw)
        self.assertEqual(txt_payload["pages"], 2)
        self.assertIn("=== 第 1 页 ===", txt_payload["text"])
        self.assertIn("=== 第 2 页 ===", txt_payload["text"])
        self.assertIn("38.4%", txt_payload["text"])

        # Ask & persist a Q&A record on NAS
        resp_qa, qa_raw = self._req(
            "POST",
            "/api/v1/papers/p-cfd-01/qa",
            body=json.dumps({"question": "压降降低了多少"}, ensure_ascii=False).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-PaperBase-Device": "MacBook-Pro"},
        )
        self.assertEqual(resp_qa.status, 200)
        qa_rec = json.loads(qa_raw)["record"]
        self.assertIn("38.4%", qa_rec["answer"])
        self.assertEqual(qa_rec["actor"], "MacBook-Pro")

        # Push a highlight from Android phone
        resp_push, push_raw = self._req(
            "POST",
            "/api/v1/sync/push",
            body=json.dumps(
                {
                    "highlights": [
                        {
                            "id": "hl-phone-2",
                            "paperId": "p-cfd-01",
                            "page": 1,
                            "quote": "极低热阻",
                            "color": 2,
                            "note": "手机端批注",
                        }
                    ]
                },
                ensure_ascii=False,
            ).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-PaperBase-Device": "Android"},
        )
        self.assertEqual(resp_push.status, 200)
        new_seq = json.loads(push_raw)["seq"]
        self.assertGreater(new_seq, seq0)

        # Delta sync since seq0 returns both the Q&A record, the new highlight, and chronological history
        resp_chg, chg_raw = self._req("GET", f"/api/v1/changes?since={seq0}")
        self.assertEqual(resp_chg.status, 200)
        delta = json.loads(chg_raw)
        self.assertEqual(delta["cursor"], new_seq)
        self.assertEqual(len(delta["qa_records"]), 1)
        self.assertEqual(delta["qa_records"][0]["id"], qa_rec["id"])
        self.assertEqual(len(delta["highlights"]), 1)
        self.assertEqual(delta["highlights"][0]["id"], "hl-phone-2")
        self.assertGreaterEqual(len(delta["history"]), 2)

        # Paper dossier aggregates paper + knowledge + highlights + Q&A + history
        resp_dos, dos_raw = self._req("GET", "/api/v1/papers/p-cfd-01/dossier")
        self.assertEqual(resp_dos.status, 200)
        dossier = json.loads(dos_raw)
        self.assertEqual(len(dossier["knowledge_items"]), 1)
        self.assertEqual(len(dossier["highlights"]), 2)
        self.assertEqual(len(dossier["qa_records"]), 1)
        self.assertGreaterEqual(len(dossier["history"]), 3)

    def test_streaming_pdf_upload_updates_digest_and_notifies_delta(self) -> None:
        _, ov_raw = self._req("GET", "/api/v1/overview")
        seq0 = json.loads(ov_raw)["stats"]["latest_seq"]

        updated_pdf = self.pdf_bytes + b"\n%LuminaData-Annotation-Update\n"
        updated_sha = hashlib.sha256(updated_pdf).hexdigest()

        resp_put, put_raw = self._req(
            "PUT",
            "/api/v1/papers/p-cfd-01/pdf",
            body=updated_pdf,
            headers={
                "Content-Type": "application/pdf",
                "Content-Length": str(len(updated_pdf)),
                "X-Expected-Sha256": updated_sha,
                "X-PaperBase-Device": "Windows-PC",
            },
        )
        self.assertEqual(resp_put.status, 200)
        put_res = json.loads(put_raw)
        self.assertEqual(put_res["digest"], updated_sha)

        # Old cached ETag must no longer return 304!
        resp_check, fetched = self._req(
            "GET",
            "/api/v1/papers/p-cfd-01/pdf",
            headers={"If-None-Match": f'"{self.pdf_sha}"'},
        )
        self.assertEqual(resp_check.status, 200)
        self.assertEqual(fetched, updated_pdf)

        # Delta sync informs other devices that p-cfd-01 has a new digest
        _, chg_raw = self._req("GET", f"/api/v1/changes?since={seq0}")
        delta = json.loads(chg_raw)
        self.assertEqual(delta["papers"][0]["digest"], updated_sha)

    def test_mcp_audit_read_pages_and_verbatim_save_knowledge(self) -> None:
        def mcp_call(method: str, params: dict | None = None, req_id: int = 1) -> dict:
            resp, raw = self._req(
                "POST",
                "/mcp",
                body=json.dumps({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params or {}}).encode(
                    "utf-8"
                ),
                headers={"Content-Type": "application/json", "X-PaperBase-Device": "Codex"},
            )
            self.assertEqual(resp.status, 200)
            return json.loads(raw)

        # 1. initialize & tools/list
        init_res = mcp_call("initialize", {"protocolVersion": "2025-03-26"})["result"]
        self.assertEqual(init_res["serverInfo"]["name"], "paperbase-nas")
        tools_res = mcp_call("tools/list")["result"]["tools"]
        tool_names = {t["name"] for t in tools_res}
        self.assertIn("audit_library_gaps", tool_names)
        self.assertIn("read_paper_pages", tool_names)
        self.assertIn("save_paper_knowledge", tool_names)

        # 2. audit_library_gaps flags p-cfd-01 as shallow (only 1 item & 0 summary)
        gaps = mcp_call(
            "tools/call",
            {"name": "audit_library_gaps", "arguments": {"min_items": 5, "min_summary_chars": 60}},
        )["result"]["structuredContent"]
        self.assertEqual(gaps["counts"]["shallow_analysis_with_pdf"], 1)
        self.assertEqual(gaps["shallow_analysis_with_pdf"][0]["paper_id"], "p-cfd-01")

        # 3. read_paper_pages reads pages 1..2 directly from SQLite
        pages = mcp_call(
            "tools/call",
            {"name": "read_paper_pages", "arguments": {"paper_id": "p-cfd-01", "start_page": 1, "end_page": 2}},
        )["result"]["structuredContent"]
        self.assertEqual(pages["total_indexed_pages"], 2)
        self.assertIn("38.4%", pages["pages"][1]["text"])

        # 4. save_paper_knowledge verifies real quotes and rejects fabricated quotes!
        save_res = mcp_call(
            "tools/call",
            {
                "name": "save_paper_knowledge",
                "arguments": {
                    "paper_id": "p-cfd-01",
                    "summary": "针对高热流密度电子冷却问题，设计了树状分叉微通道散热器，在 Re = 450 工况下实现了极低热阻并使流道压降显著降低 38.4%。",
                    "note": "## 核心工作\n提出树状分叉微流道结构。\n\n## 定量结论\nRe=450 时压降降低 38.4%（第 2 页）。",
                    "items": [
                        {
                            "kind": "problem",
                            "text": "微通道散热器适用于高热流密度电子冷却并具备极低热阻。",
                            "quote": "微通道散热器在高热流密度电子冷却中具有极低热阻。",
                            "page": 1,
                            "section": "1. Introduction",
                        },
                        {
                            "kind": "result",
                            "text": "Re = 450 下树状分叉流道压降降低 38.4%。",
                            "quote": "在雷诺数 Re = 450 时，树状分叉流道压降降低了 38.4%。",
                            "page": 2,
                            "section": "3.2 Pressure drop",
                        },
                        {
                            "kind": "result",
                            "text": "伪造引句测试（应当被自动拦截剔除）",
                            "quote": "这句话在原文里根本不存在，用来验证防幻觉机制。",
                            "page": 2,
                        },
                    ],
                },
            },
        )["result"]["structuredContent"]
        self.assertEqual(save_res["status"], "saved")
        self.assertEqual(save_res["verified_items"], 2)
        self.assertEqual(len(save_res["rejected_items"]), 1)

        # Verify dossier now reflects the enriched summary, deep note, and 2 verified items
        _, dos_raw = self._req("GET", "/api/v1/papers/p-cfd-01/dossier")
        dossier = json.loads(dos_raw)
        self.assertIn("Re = 450", dossier["paper"]["summary"])
        self.assertIn("## 核心工作", dossier["paper"]["note"])
        self.assertEqual(len(dossier["knowledge_items"]), 2)

        # 5. rebuild_knowledge_graph replaces global ontology & verifies cross-paper claim quotes
        graph_res = mcp_call(
            "tools/call",
            {
                "name": "rebuild_knowledge_graph",
                "arguments": {
                    "replace_all": True,
                    "concepts": [
                        {
                            "id": "tree-microchannel",
                            "name": "树状分叉微通道",
                            "english": "Tree-shaped microchannel",
                            "definition": "仿生分叉液冷流道",
                        },
                        {
                            "id": "pressure-drop",
                            "name": "流道压降",
                            "english": "Pressure drop",
                            "definition": "冷却工质沿程与局部阻力损失",
                        },
                    ],
                    "links": [
                        {"from": "tree-microchannel", "to": "pressure-drop", "label": "显著降低"}
                    ],
                    "claims": [
                        {
                            "id": "claim-001",
                            "topic": "微通道阻力优化",
                            "text": "树状分叉微通道在中低雷诺数下可显著降低流动压降",
                            "evidence": [
                                {
                                    "paper_id": "p-cfd-01",
                                    "stance": "supports",
                                    "page": 2,
                                    "quote": "在雷诺数 Re = 450 时，树状分叉流道压降降低了 38.4%。",
                                    "note": "Re=450 实测/仿真结果",
                                },
                                {
                                    "paper_id": "p-cfd-01",
                                    "stance": "supports",
                                    "page": 2,
                                    "quote": "不存在的伪造论断证据句",
                                },
                            ],
                        }
                    ],
                },
            },
        )["result"]["structuredContent"]
        self.assertEqual(graph_res["status"], "rebuilt")
        self.assertEqual(graph_res["concepts_written"], 2)
        self.assertEqual(graph_res["links_written"], 1)
        self.assertEqual(graph_res["claims_written"], 1)
        self.assertEqual(graph_res["verified_evidence_count"], 1)
        self.assertEqual(len(graph_res["rejected_evidence"]), 1)

    def test_remote_agent_config_prompt_injection_worker_and_job_lifecycle(self) -> None:
        # 1. Fetch default agent config -> contains four-element summary spec & 4 presets
        resp, raw = self._req("GET", "/api/v1/agent/config")
        self.assertEqual(resp.status, 200)
        cfg = json.loads(raw)["config"]
        self.assertEqual(cfg["default_model"], "gpt-6.3-astra")
        self.assertEqual(cfg["default_effort"], "high")
        self.assertIn("研究目标", cfg["summary_spec"])
        self.assertIn("研究对象", cfg["summary_spec"])
        self.assertIn("研究方法", cfg["summary_spec"])
        self.assertIn("效果与结论", cfg["summary_spec"])
        self.assertGreaterEqual(len(cfg["presets"]), 4)

        # 2. Update config from mobile phone (custom summary spec, model, effort, custom preset)
        resp_upd, upd_raw = self._req(
            "PUT",
            "/api/v1/agent/config",
            body=json.dumps(
                {
                    "default_model": "gpt-6.2-sol",
                    "default_effort": "xhigh",
                    "summary_spec": "必须写清：目标、对象、方法、定量误差与边界。",
                    "custom_presets": [
                        {
                            "id": "my-cfd",
                            "name": "我的 CFD 专版",
                            "description": "强调无量纲数与网格独立性",
                            "template": "精读 {{paper_list}}。\n概括要求：{{summary_spec}}\n{{extra_instructions}}",
                        }
                    ],
                },
                ensure_ascii=False,
            ).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-PaperBase-Device": "Android"},
        )
        self.assertEqual(resp_upd.status, 200)
        new_cfg = json.loads(upd_raw)["config"]
        self.assertEqual(new_cfg["default_model"], "gpt-6.2-sol")
        self.assertEqual(new_cfg["default_effort"], "xhigh")
        self.assertTrue(any(p["id"] == "my-cfd" for p in new_cfg["presets"]))

        # 3. Worker sends heartbeat advertising live models
        resp_hb, hb_raw = self._req(
            "POST",
            "/api/v1/agent/workers/heartbeat",
            body=json.dumps(
                {
                    "worker_id": "win-pc-codex",
                    "name": "家里台式机 · Codex",
                    "hostname": "WIN-PC",
                    "codex_version": "codex-cli 0.180.0",
                    "status": "idle",
                    "models": [
                        {
                            "id": "gpt-6.3-astra",
                            "displayName": "GPT-6.3-Astra",
                            "defaultReasoningEffort": "high",
                            "supportedReasoningEfforts": ["low", "medium", "high", "xhigh", "max"],
                        }
                    ],
                },
                ensure_ascii=False,
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(resp_hb.status, 200)
        self.assertEqual(json.loads(hb_raw)["pending_count"], 0)

        # 4. Phone enqueues an analysis job with overridden model/effort + injected extra prompt
        resp_job, job_raw = self._req(
            "POST",
            "/api/v1/agent/jobs",
            body=json.dumps(
                {
                    "paper_ids": ["p-cfd-01"],
                    "preset_id": "my-cfd",
                    "model": "gpt-6.3-astra",
                    "effort": "max",
                    "extra_instructions": "重点核对 Re=450 压降下降百分比来源。",
                },
                ensure_ascii=False,
            ).encode("utf-8"),
            headers={"Content-Type": "application/json", "X-PaperBase-Device": "Android"},
        )
        self.assertEqual(resp_job.status, 200)
        job = json.loads(job_raw)["job"]
        jid = job["id"]
        self.assertEqual(job["status"], "queued")
        self.assertEqual(job["model"], "gpt-6.3-astra")
        self.assertEqual(job["effort"], "max")
        self.assertIn("p-cfd-01", job["rendered_prompt"])
        self.assertIn("重点核对 Re=450", job["rendered_prompt"])
        self.assertIn("目标、对象、方法、定量误差与边界", job["rendered_prompt"])

        # 5. Worker claims job atomically
        resp_claim, claim_raw = self._req(
            "POST",
            "/api/v1/agent/jobs/claim",
            body=json.dumps({"worker_id": "win-pc-codex", "worker_name": "家里台式机 · Codex"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(resp_claim.status, 200)
        claimed = json.loads(claim_raw)["job"]
        self.assertEqual(claimed["id"], jid)
        self.assertEqual(claimed["status"], "running")

        # Second claim while queue is empty returns null
        _, empty_claim = self._req(
            "POST",
            "/api/v1/agent/jobs/claim",
            body=json.dumps({"worker_id": "win-pc-codex"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertIsNone(json.loads(empty_claim)["job"])

        # 6. Worker streams progress + completes job
        resp_prog, prog_raw = self._req(
            "POST",
            f"/api/v1/agent/jobs/{jid}/progress",
            body=json.dumps(
                {
                    "progress_phase": "正在精读原文第 1–2 页…",
                    "log_append": "[11:20:01] ▶ MCP read_paper_pages\n",
                    "codex_thread_id": "01a2-test-thread",
                },
                ensure_ascii=False,
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(resp_prog.status, 200)
        self.assertFalse(json.loads(prog_raw)["cancel_requested"])

        resp_done, done_raw = self._req(
            "POST",
            f"/api/v1/agent/jobs/{jid}/complete",
            body=json.dumps(
                {
                    "status": "done",
                    "result_summary": "已完成 p-cfd-01 深度解析并更新四要素核心概括。",
                    "codex_thread_id": "01a2-test-thread",
                },
                ensure_ascii=False,
            ).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(resp_done.status, 200)
        done_job = json.loads(done_raw)["job"]
        self.assertEqual(done_job["status"], "done")
        self.assertEqual(done_job["codex_thread_id"], "01a2-test-thread")

        # 7. Cancel a queued job & retry it with different effort
        _, j2_raw = self._req(
            "POST",
            "/api/v1/agent/jobs",
            body=json.dumps({"paper_ids": ["p-cfd-01"], "model": "gpt-6-luna", "effort": "low"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        j2_id = json.loads(j2_raw)["job"]["id"]
        _, cancel_raw = self._req(
            "POST",
            f"/api/v1/agent/jobs/{j2_id}/cancel",
            body=b"{}",
            headers={"Content-Type": "application/json"},
        )
        self.assertEqual(json.loads(cancel_raw)["job"]["status"], "canceled")

        _, retry_raw = self._req(
            "POST",
            f"/api/v1/agent/jobs/{j2_id}/retry",
            body=json.dumps({"effort": "high", "preset_id": "summary_rewrite"}).encode("utf-8"),
            headers={"Content-Type": "application/json"},
        )
        retried = json.loads(retry_raw)["job"]
        self.assertEqual(retried["status"], "queued")
        self.assertEqual(retried["effort"], "high")
        self.assertEqual(retried["mode"], "summary_rewrite")
        self.assertIn("update_paper_note", retried["rendered_prompt"])
        self.assertNotEqual(retried["id"], j2_id)

        # 8. Compact list endpoint omits heavy log_tail & rendered_prompt by default (saves mobile bandwidth)
        _, compact_raw = self._req("GET", "/api/v1/agent/jobs?limit=10")
        compact_done = next(j for j in json.loads(compact_raw)["jobs"] if j["id"] == jid)
        self.assertEqual(compact_done["log_tail"], "")
        self.assertEqual(compact_done["rendered_prompt"], "")

        _, full_detail_raw = self._req("GET", f"/api/v1/agent/jobs/{jid}")
        full_done = json.loads(full_detail_raw)["job"]
        self.assertIn("read_paper_pages", full_done["log_tail"])
        self.assertIn("重点核对 Re=450", full_done["rendered_prompt"])

        # 9. Batch clear finished jobs removes done/canceled/failed while keeping queued/running jobs intact
        del_resp, del_raw = self._req("DELETE", "/api/v1/agent/jobs")
        self.assertEqual(del_resp.status, 200)
        self.assertEqual(json.loads(del_raw)["deleted"], 2)
        _, remaining_raw = self._req("GET", "/api/v1/agent/jobs?limit=10")
        remaining_ids = [j["id"] for j in json.loads(remaining_raw)["jobs"]]
        self.assertEqual(remaining_ids, [retried["id"]])

    def test_mobile_browser_lan_download_portal(self) -> None:
        # Unauthenticated root shows 401 HTML login form
        r_unauth, html_unauth = self._req("GET", "/", authed=False)
        self.assertEqual(r_unauth.status, 401)
        self.assertIn("PaperBase", html_unauth.decode("utf-8"))

        # Token pairing query redirects (302) and sets HttpOnly cookie
        r_pair, _ = self._req("GET", f"/?token={self.token}", authed=False)
        self.assertEqual(r_pair.status, 302)
        cookie_hdr = r_pair.getheader("Set-Cookie", "")
        self.assertIn("pb_lan_token=", cookie_hdr)
        self.assertIn("HttpOnly", cookie_hdr)
        cookie_pair = cookie_hdr.split(";", 1)[0]

        # Portal lists papers with direct PDF download buttons
        r_home, html_home = self._req(
            "GET",
            "/",
            headers={"Cookie": cookie_pair},
            authed=False,
        )
        self.assertEqual(r_home.status, 200)
        body_text = html_home.decode("utf-8")
        self.assertIn("Tree-shaped microchannel heat sink optimization", body_text)
        self.assertIn("/download/pdf/p-cfd-01.pdf", body_text)

        # Direct PDF download succeeds with cookie auth & attachment filename
        r_dl, dl_bytes = self._req(
            "GET",
            "/download/pdf/p-cfd-01.pdf",
            headers={"Cookie": cookie_pair},
            authed=False,
        )
        self.assertEqual(r_dl.status, 200)
        self.assertEqual(dl_bytes, self.pdf_bytes)
        self.assertIn("attachment;", r_dl.getheader("Content-Disposition", ""))


if __name__ == "__main__":
    unittest.main()
