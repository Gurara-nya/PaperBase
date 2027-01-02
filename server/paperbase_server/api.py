"""HTTP/1.1 streaming & on-demand sync server for PaperBase NAS.

Supports:
- Progressive NDJSON bootstrap (`GET /api/v1/stream/bootstrap`)
- Cursor-based incremental delta sync (`GET /api/v1/changes?since=<seq>`)
- Live Server-Sent Events push (`GET /api/v1/events`)
- True HTTP Byte-Range PDF streaming (`206 Partial Content`, `64 KiB` chunks)
  with SHA-256 `ETag` conditional validation (`304 Not Modified`) and `?force=1`
- Streaming atomic PDF upload (`PUT /api/v1/papers/<id>/pdf`)
- On-demand per-paper dossier, single-page extracted text, persistent Q&A,
  chronological history, and SQLite FTS5 search.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import pathlib
import queue
import re
import shutil
import subprocess
import threading
import time
import urllib.parse
import uuid
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

from . import __version__
from .db import PaperBaseDB, split_extracted_pages
from .mcp import PaperBaseMcpHandler

_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,120}$")
_RANGE_RE = re.compile(r"^bytes=(\d*)-(\d*)$")
_PDF_CHUNK_BYTES = 64 * 1024
_MAX_UPLOAD_BYTES = 512 * 1024 * 1024  # 512 MiB


class AuthRateLimiter:
    """Sliding-window brute-force guard for Bearer token checks."""

    def __init__(self, max_failures: int = 10, window_sec: float = 300.0) -> None:
        self.max_failures = max_failures
        self.window_sec = window_sec
        self._lock = threading.Lock()
        self._failures: dict[str, list[float]] = {}

    def is_blocked(self, ip: str) -> bool:
        now = time.monotonic()
        with self._lock:
            entries = [t for t in self._failures.get(ip, []) if now - t < self.window_sec]
            if entries:
                self._failures[ip] = entries
            else:
                self._failures.pop(ip, None)
            return len(entries) >= self.max_failures

    def record_failure(self, ip: str) -> None:
        now = time.monotonic()
        with self._lock:
            entries = [t for t in self._failures.get(ip, []) if now - t < self.window_sec]
            entries.append(now)
            self._failures[ip] = entries

    def clear(self, ip: str) -> None:
        with self._lock:
            self._failures.pop(ip, None)


class PaperBaseHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        server_address: tuple[str, int],
        db: PaperBaseDB,
        auth_token: str,
        watch_inbox_sec: float = 3.0,
    ) -> None:
        self.db = db
        self.mcp = PaperBaseMcpHandler(db)
        self.auth_token = auth_token.strip()
        if not self.auth_token:
            raise ValueError("auth_token must not be empty")
        self.limiter = AuthRateLimiter()
        self.shutting_down = threading.Event()
        super().__init__(server_address, PaperBaseRequestHandler)
        self._watcher_thread: threading.Thread | None = None
        if watch_inbox_sec > 0:
            self._watcher_thread = threading.Thread(
                target=self._inbox_loop,
                args=(watch_inbox_sec,),
                name="paperbase-inbox-watcher",
                daemon=True,
            )
            self._watcher_thread.start()

    def _inbox_loop(self, interval: float) -> None:
        try:
            while not self.shutting_down.wait(interval):
                try:
                    self.db.ingest_inbox_files()
                except Exception:
                    pass
        finally:
            self.db.close_thread_conn()

    def process_request_thread(self, request: Any, client_address: Any) -> None:
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.db.close_thread_conn()

    def server_close(self) -> None:
        self.shutting_down.set()
        super().server_close()


class PaperBaseRequestHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = f"PaperBaseNAS/{__version__}"

    @property
    def app_server(self) -> PaperBaseHTTPServer:
        return self.server  # type: ignore[return-value]

    def log_message(self, fmt: str, *args: Any) -> None:
        # Avoid logging query strings or sensitive headers; log method, path & status cleanly.
        msg = fmt % args
        print(f"[paperbase-nas] {self.client_ip()} {msg}", flush=True)

    def client_ip(self) -> str:
        peer = str(self.client_address[0])
        if peer in ("127.0.0.1", "::1"):
            xff = self.headers.get("X-Forwarded-For", "")
            if xff:
                return xff.split(",")[0].strip()
        return peer

    def device_actor(self) -> str:
        raw = self.headers.get("X-PaperBase-Device", "").strip()
        if not raw:
            return "device"
        try:
            decoded = urllib.parse.unquote(raw)
        except Exception:
            decoded = raw
        return decoded[:48] or "device"

    # ------------------------------------------------------------------ helpers

    def _add_common_headers(self) -> None:
        self.send_header("X-PaperBase-Protocol", "1")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header(
            "Access-Control-Allow-Headers",
            "Authorization, Content-Type, Range, If-None-Match, If-Range, X-PaperBase-Device, X-Expected-Sha256",
        )
        self.send_header("Access-Control-Allow-Methods", "GET, HEAD, POST, PUT, DELETE, OPTIONS")
        self.send_header(
            "Access-Control-Expose-Headers",
            "ETag, Content-Length, Content-Range, Accept-Ranges, X-PaperBase-Protocol, X-PaperBase-Sha256",
        )

    def _send_json(self, status: int, data: Any, extra_headers: dict[str, str] | None = None) -> None:
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self._add_common_headers()
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _check_auth(self) -> bool:
        ip = self.client_ip()
        limiter = self.app_server.limiter
        if limiter.is_blocked(ip):
            self._send_json(
                HTTPStatus.TOO_MANY_REQUESTS,
                {"ok": False, "error": "鉴权失败次数过多，请 5 分钟后再试"},
            )
            return False

        auth = self.headers.get("Authorization", "")
        token = ""
        if auth.lower().startswith("bearer "):
            token = auth[7:].strip()

        expected = self.app_server.auth_token
        if not token or not hmac.compare_digest(token.encode("utf-8"), expected.encode("utf-8")):
            limiter.record_failure(ip)
            self._send_json(
                HTTPStatus.UNAUTHORIZED,
                {"ok": False, "error": "需要有效的 NAS 同步令牌 (Bearer Token)"},
                extra_headers={"WWW-Authenticate": 'Bearer realm="PaperBase-NAS"'},
            )
            return False

        limiter.clear(ip)
        return True

    def _read_json_body(self, max_bytes: int = 16 * 1024 * 1024) -> dict[str, Any] | None:
        raw = self._read_body_bytes(max_bytes=max_bytes)
        if raw is None:
            return None
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": f"无效的 JSON 请求体: {exc}"})
            return None
        if not isinstance(parsed, dict):
            self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "JSON 顶层必须是对象"})
            return None
        return parsed

    def _read_body_bytes(self, max_bytes: int) -> bytes | None:
        te = self.headers.get("Transfer-Encoding", "").lower()
        if "chunked" in te:
            chunks: list[bytes] = []
            total = 0
            while True:
                line = self.rfile.readline(65536)
                if not line:
                    break
                size_str = line.split(b";", 1)[0].strip()
                try:
                    chunk_len = int(size_str, 16)
                except ValueError:
                    self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的 chunked 编码"})
                    return None
                if chunk_len == 0:
                    # Consume trailing CRLF / headers
                    while True:
                        tail = self.rfile.readline(65536)
                        if not tail or tail in (b"\r\n", b"\n"):
                            break
                    break
                total += chunk_len
                if total > max_bytes:
                    self._send_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"ok": False, "error": "请求体超出上限"})
                    return None
                data = self.rfile.read(chunk_len)
                chunks.append(data)
                self.rfile.readline(16)  # trailing CRLF
            return b"".join(chunks)

        length_hdr = self.headers.get("Content-Length")
        if length_hdr is None:
            return b""
        try:
            length = int(length_hdr)
        except ValueError:
            self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的 Content-Length"})
            return None
        if length < 0 or length > max_bytes:
            self._send_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"ok": False, "error": "请求体大小超出限制"})
            return None
        return self.rfile.read(length) if length > 0 else b""

    # ------------------------------------------------------------------ HTTP verbs

    def do_OPTIONS(self) -> None:
        self.send_response(HTTPStatus.NO_CONTENT)
        self._add_common_headers()
        self.send_header("Allow", "GET, HEAD, POST, PUT, DELETE, OPTIONS")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_DELETE(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path.rstrip("/") or "/"
        if path in ("/mcp", "/api/v1/mcp"):
            self.send_response(HTTPStatus.NO_CONTENT)
            self._add_common_headers()
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if not self._check_auth():
            return
        if path == "/api/v1/agent/jobs":
            qs = urllib.parse.parse_qs(parsed.query)
            status_f = qs.get("status", [""])[0]
            try:
                deleted = self.app_server.db.clear_finished_analysis_jobs(status=status_f)
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
                return
            self._send_json(HTTPStatus.OK, {"ok": True, "deleted": deleted})
            return
        m = re.match(r"^/api/v1/agent/jobs/([^/]+)$", path)
        if m:
            job_id = urllib.parse.unquote(m.group(1))
            if not _SAFE_ID_RE.match(job_id):
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的任务 ID"})
                return
            try:
                removed = self.app_server.db.delete_analysis_job(job_id)
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
                return
            if not removed:
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未找到该任务"})
            else:
                self._send_json(HTTPStatus.OK, {"ok": True, "deleted": job_id})
            return
        self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": f"未知接口: {path}"})

    def do_HEAD(self) -> None:
        self._dispatch_get_or_head()

    def do_GET(self) -> None:
        self._dispatch_get_or_head()

    def _dispatch_get_or_head(self) -> None:
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path.rstrip("/") or "/"
        qs = urllib.parse.parse_qs(parsed.query)

        if path == "/api/v1/ping":
            self._send_json(
                HTTPStatus.OK,
                {
                    "ok": True,
                    "service": "paperbase-nas",
                    "version": __version__,
                    "protocol": 1,
                },
            )
            return

        if path in ("/mcp", "/api/v1/mcp"):
            self.send_response(HTTPStatus.METHOD_NOT_ALLOWED)
            self._add_common_headers()
            self.send_header("Allow", "POST, DELETE, OPTIONS")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if not self._check_auth():
            return

        db = self.app_server.db

        if path == "/api/v1/overview":
            self._send_json(HTTPStatus.OK, {"ok": True, "version": __version__, "stats": db.stats()})
            return

        if path == "/api/v1/stream/bootstrap":
            self._handle_stream_bootstrap()
            return

        if path == "/api/v1/changes":
            try:
                since = int(qs.get("since", ["0"])[0])
                limit = int(qs.get("limit", ["300"])[0])
            except ValueError:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的游标参数"})
                return
            self._send_json(HTTPStatus.OK, db.changes_since(since, limit=limit))
            return

        if path == "/api/v1/events":
            self._handle_sse_events()
            return

        if path == "/api/v1/search":
            q = qs.get("q", [""])[0]
            paper_id = qs.get("paper_id", [""])[0]
            try:
                limit = int(qs.get("limit", ["20"])[0])
            except ValueError:
                limit = 20
            self._send_json(HTTPStatus.OK, db.search_fts(q, paper_id=paper_id, limit=limit))
            return

        if path == "/api/v1/history":
            try:
                limit = int(qs.get("limit", ["100"])[0])
            except ValueError:
                limit = 100
            self._send_json(HTTPStatus.OK, {"history": db.get_paper_history("", limit=limit)})
            return

        if path == "/api/v1/agent/config":
            self._send_json(HTTPStatus.OK, {"ok": True, "config": db.get_agent_config()})
            return

        if path == "/api/v1/agent/workers":
            self._send_json(HTTPStatus.OK, {"ok": True, "workers": db.list_workers()})
            return

        if path == "/api/v1/agent/jobs":
            try:
                limit = int(qs.get("limit", ["50"])[0])
            except ValueError:
                limit = 50
            status_f = qs.get("status", [""])[0]
            paper_f = qs.get("paper_id", [""])[0]
            include_heavy = qs.get("include_logs", ["0"])[0] in ("1", "true", "yes")
            self._send_json(
                HTTPStatus.OK,
                {
                    "ok": True,
                    "jobs": db.list_analysis_jobs(
                        limit=limit,
                        status=status_f,
                        paper_id=paper_f,
                        include_heavy=include_heavy,
                    ),
                    "workers": db.list_workers(),
                },
            )
            return

        jm = re.match(r"^/api/v1/agent/jobs/([^/]+)$", path)
        if jm:
            job_id = urllib.parse.unquote(jm.group(1))
            if not _SAFE_ID_RE.match(job_id):
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的任务 ID"})
                return
            job = db.get_analysis_job(job_id)
            if job is None:
                self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未找到该分析任务"})
            else:
                self._send_json(HTTPStatus.OK, {"ok": True, "job": job})
            return

        # Per-paper routes: /api/v1/papers/<id>[/...]
        m = re.match(r"^/api/v1/papers/([^/]+)(?:/(.*))?$", path)
        if m:
            paper_id = urllib.parse.unquote(m.group(1))
            sub = m.group(2) or ""
            if not _SAFE_ID_RE.match(paper_id):
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的文献 ID"})
                return

            if sub in ("", "dossier"):
                dossier = db.get_paper_dossier(paper_id)
                if dossier is None:
                    self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未找到该文献"})
                else:
                    self._send_json(HTTPStatus.OK, dossier)
                return

            if sub == "pdf":
                force = qs.get("force", ["0"])[0] in ("1", "true", "yes")
                self._handle_stream_pdf(paper_id, force=force)
                return

            if sub == "history":
                try:
                    limit = int(qs.get("limit", ["100"])[0])
                except ValueError:
                    limit = 100
                self._send_json(
                    HTTPStatus.OK,
                    {"paperId": paper_id, "history": db.get_paper_history(paper_id, limit=limit)},
                )
                return

            if sub == "qa":
                self._send_json(
                    HTTPStatus.OK,
                    {"paperId": paper_id, "records": db.get_paper_qa(paper_id)},
                )
                return

            if sub == "text":
                full_text = db.get_paper_full_text(paper_id)
                if full_text is None:
                    self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未找到该文献全文文本索引"})
                else:
                    self._send_json(HTTPStatus.OK, full_text)
                return

            pm = re.match(r"^pages/(\d+)$", sub)
            if pm:
                page_num = int(pm.group(1))
                page_data = db.get_paper_page_text(paper_id, page_num)
                if page_data is None:
                    self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未找到该页文本索引"})
                else:
                    self._send_json(HTTPStatus.OK, page_data)
                return

        self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": f"未知接口: {path}"})

    def do_POST(self) -> None:
        if not self._check_auth():
            return
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path.rstrip("/") or "/"
        db = self.app_server.db

        if path in ("/mcp", "/api/v1/mcp"):
            raw = self._read_body_bytes(max_bytes=16 * 1024 * 1024)
            if raw is None:
                return
            try:
                rpc_msg = json.loads(raw.decode("utf-8"))
            except Exception as exc:
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": f"JSON 解析错误: {exc}"}},
                )
                return
            reply = self.app_server.mcp.handle_payload(rpc_msg, actor=self.device_actor())
            if reply is None:
                self.send_response(HTTPStatus.ACCEPTED)
                self._add_common_headers()
                self.send_header("Content-Length", "0")
                self.end_headers()
            else:
                self._send_json(HTTPStatus.OK, reply)
            return

        if path == "/api/v1/notebook/sync":
            payload = self._read_json_body(max_bytes=32 * 1024 * 1024)
            if payload is None:
                return
            try:
                res = db.sync_notebook(payload, actor=self.device_actor())
            except ValueError as error:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(error)})
                return
            self._send_json(HTTPStatus.OK, res)
            return

        if path == "/api/v1/sync/push":
            payload = self._read_json_body(max_bytes=32 * 1024 * 1024)
            if payload is None:
                return
            res = db.apply_push(payload, actor=self.device_actor())
            self._send_json(HTTPStatus.OK, res)
            return

        if path == "/api/v1/inbox/poll":
            count = db.ingest_inbox_files()
            self._send_json(HTTPStatus.OK, {"ok": True, "ingested": count, "seq": db.latest_seq()})
            return

        if path == "/api/v1/agent/config":
            payload = self._read_json_body(max_bytes=2 * 1024 * 1024)
            if payload is None:
                return
            try:
                cfg = db.update_agent_config(payload, actor=self.device_actor())
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
                return
            self._send_json(HTTPStatus.OK, {"ok": True, "config": cfg})
            return

        if path == "/api/v1/agent/workers/heartbeat":
            payload = self._read_json_body(max_bytes=2 * 1024 * 1024)
            if payload is None:
                return
            try:
                res = db.heartbeat_worker(payload)
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
                return
            self._send_json(HTTPStatus.OK, res)
            return

        if path == "/api/v1/agent/jobs":
            payload = self._read_json_body(max_bytes=4 * 1024 * 1024)
            if payload is None:
                return
            try:
                job = db.create_analysis_job(payload, actor=self.device_actor())
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
                return
            self._send_json(HTTPStatus.OK, {"ok": True, "job": job})
            return

        if path == "/api/v1/agent/jobs/claim":
            payload = self._read_json_body(max_bytes=512 * 1024)
            if payload is None:
                return
            try:
                claimed = db.claim_next_analysis_job(
                    worker_id=str(payload.get("worker_id", "")),
                    worker_name=str(payload.get("worker_name", "")),
                )
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
                return
            self._send_json(HTTPStatus.OK, {"ok": True, "job": claimed})
            return

        jm = re.match(r"^/api/v1/agent/jobs/([^/]+)/(progress|complete|cancel|retry)$", path)
        if jm:
            job_id = urllib.parse.unquote(jm.group(1))
            action = jm.group(2)
            if not _SAFE_ID_RE.match(job_id):
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的任务 ID"})
                return
            payload = self._read_json_body(max_bytes=4 * 1024 * 1024)
            if payload is None:
                return
            try:
                if action == "progress":
                    res = db.update_analysis_job_progress(
                        job_id,
                        progress_phase=str(payload.get("progress_phase", "")),
                        log_append=str(payload.get("log_append", "")),
                        codex_thread_id=str(payload.get("codex_thread_id", "")),
                    )
                    self._send_json(HTTPStatus.OK, res)
                elif action == "complete":
                    job = db.complete_analysis_job(
                        job_id,
                        status=str(payload.get("status", "done")),
                        result_summary=str(payload.get("result_summary", "")),
                        error=str(payload.get("error", "")),
                        log_append=str(payload.get("log_append", "")),
                        codex_thread_id=str(payload.get("codex_thread_id", "")),
                    )
                    self._send_json(HTTPStatus.OK, {"ok": True, "job": job})
                elif action == "cancel":
                    job = db.cancel_analysis_job(job_id, actor=self.device_actor())
                    self._send_json(HTTPStatus.OK, {"ok": True, "job": job})
                else:
                    job = db.retry_analysis_job(job_id, overrides=payload, actor=self.device_actor())
                    self._send_json(HTTPStatus.OK, {"ok": True, "job": job})
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
            return

        m = re.match(r"^/api/v1/papers/([^/]+)/qa$", path)
        if m:
            paper_id = urllib.parse.unquote(m.group(1))
            if not _SAFE_ID_RE.match(paper_id):
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的文献 ID"})
                return
            payload = self._read_json_body(max_bytes=2 * 1024 * 1024)
            if payload is None:
                return
            question = str(payload.get("question", "")).strip()
            if not question:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "问题不能为空"})
                return
            rec = db.answer_and_save_qa(
                paper_id,
                question,
                qa_id=str(payload.get("id", "")),
                provided_answer=str(payload.get("answer", "")),
                provided_passages=payload.get("passages") if isinstance(payload.get("passages"), list) else None,
                actor=str(payload.get("actor") or self.device_actor()),
            )
            self._send_json(HTTPStatus.OK, {"ok": True, "record": rec})
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": f"未知接口: {path}"})

    def do_PUT(self) -> None:
        if not self._check_auth():
            return
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path.rstrip("/") or "/"

        if path == "/api/v1/agent/config":
            payload = self._read_json_body(max_bytes=2 * 1024 * 1024)
            if payload is None:
                return
            try:
                cfg = self.app_server.db.update_agent_config(payload, actor=self.device_actor())
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
                return
            self._send_json(HTTPStatus.OK, {"ok": True, "config": cfg})
            return

        m = re.match(r"^/api/v1/papers/([^/]+)/pdf$", path)
        if m:
            paper_id = urllib.parse.unquote(m.group(1))
            if not _SAFE_ID_RE.match(paper_id):
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的文献 ID"})
                return
            self._handle_upload_pdf(paper_id)
            return

        mt = re.match(r"^/api/v1/papers/([^/]+)/text$", path)
        if mt:
            paper_id = urllib.parse.unquote(mt.group(1))
            if not _SAFE_ID_RE.match(paper_id):
                self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": "无效的文献 ID"})
                return
            raw = self._read_body_bytes(max_bytes=32 * 1024 * 1024)
            if raw is None:
                return
            text_val = raw.decode("utf-8", errors="replace")
            res = self.app_server.db.apply_push(
                {"paper_texts": [{"paperId": paper_id, "text": text_val}]},
                actor=self.device_actor(),
            )
            self._send_json(HTTPStatus.OK, res)
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": f"未知接口: {path}"})

    # ------------------------------------------------------------------ streaming handlers

    def _handle_stream_bootstrap(self) -> None:
        """Streams all library metadata, highlights, Q&A records, and knowledge items
        as progressive HTTP/1.1 chunked NDJSON (`application/x-ndjson`)."""
        self.send_response(HTTPStatus.OK)
        self._add_common_headers()
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Cache-Control", "no-store, no-transform")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()

        if self.command == "HEAD":
            return

        batch: list[str] = []
        batch_bytes = 0

        def write_chunk(payload: bytes) -> None:
            if not payload:
                return
            header = f"{len(payload):x}\r\n".encode("ascii")
            self.wfile.write(header)
            self.wfile.write(payload)
            self.wfile.write(b"\r\n")
            self.wfile.flush()

        try:
            for line in self.app_server.db.iter_bootstrap_ndjson():
                batch.append(line)
                batch_bytes += len(line)
                if len(batch) >= 32 or batch_bytes >= 16384:
                    write_chunk("".join(batch).encode("utf-8"))
                    batch.clear()
                    batch_bytes = 0
            if batch:
                write_chunk("".join(batch).encode("utf-8"))
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True

    def _handle_sse_events(self) -> None:
        """Long-lived Server-Sent Events push stream (`text/event-stream`)."""
        db = self.app_server.db
        self.close_connection = True
        self.send_response(HTTPStatus.OK)
        self._add_common_headers()
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache, no-transform")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Connection", "close")
        self.end_headers()

        if self.command == "HEAD":
            return

        ev_queue: queue.Queue[tuple[str, Any]] = queue.Queue()

        def listener(seq: int) -> None:
            ev_queue.put(("change", {"seq": seq}))

        def agent_listener(payload: dict[str, Any]) -> None:
            ev_queue.put(("agent", payload))

        db.add_change_listener(listener)
        db.add_agent_listener(agent_listener)
        try:
            init_msg = f'event: connected\ndata: {{"seq": {db.latest_seq()}}}\n\n'.encode("utf-8")
            self.wfile.write(init_msg)
            self.wfile.flush()
            while not self.app_server.shutting_down.is_set():
                try:
                    ev_type, ev_data = ev_queue.get(timeout=20.0)
                    msg = f"event: {ev_type}\ndata: {json.dumps(ev_data, ensure_ascii=False)}\n\n".encode("utf-8")
                    self.wfile.write(msg)
                    self.wfile.flush()
                except queue.Empty:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            db.remove_change_listener(listener)
            db.remove_agent_listener(agent_listener)

    def _handle_stream_pdf(self, paper_id: str, *, force: bool) -> None:
        """Streams PDF bytes on demand with RFC 9110 `Range: bytes=start-end`
        (`206 Partial Content`) and `ETag` (`304 Not Modified`)."""
        db = self.app_server.db
        row = db.get_paper_row(paper_id)
        if row is None:
            self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "未找到该文献记录"})
            return

        pdf_path = db.pdf_path_for(str(row["file_rel"]))
        if pdf_path is None or not pdf_path.is_file():
            self._send_json(HTTPStatus.NOT_FOUND, {"ok": False, "error": "NAS 上不存在该 PDF 原文文件"})
            return

        stat = pdf_path.stat()
        total_size = stat.st_size
        sha256_hex = str(row["sha256"] or "")
        if not sha256_hex or int(row["bytes"] or 0) != total_size:
            # File changed externally on NAS filesystem; recompute & refresh DB record
            from .db import sha256_file

            sha256_hex = sha256_file(pdf_path)
            db.record_uploaded_pdf(
                paper_id,
                str(row["file_rel"]),
                total_size,
                sha256_hex,
                actor="nas-fs",
            )

        etag = f'"{sha256_hex}"'

        # Conditional cache validation (skipped when ?force=1)
        if not force:
            inm = self.headers.get("If-None-Match", "")
            if inm:
                candidates = [t.strip().removeprefix("W/") for t in inm.split(",")]
                if "*" in candidates or etag in candidates or sha256_hex in candidates:
                    self.send_response(HTTPStatus.NOT_MODIFIED)
                    self._add_common_headers()
                    self.send_header("ETag", etag)
                    self.send_header("X-PaperBase-Sha256", sha256_hex)
                    self.send_header("Accept-Ranges", "bytes")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return

        range_hdr = self.headers.get("Range", "").strip()
        if_range = self.headers.get("If-Range", "").strip()
        if if_range and if_range.removeprefix("W/").strip('"') != sha256_hex:
            # Underlying PDF changed since client cached partial blocks: return full 200 stream
            range_hdr = ""

        start = 0
        end = max(0, total_size - 1)
        status = HTTPStatus.OK

        if range_hdr and total_size > 0:
            rm = _RANGE_RE.match(range_hdr)
            if not rm or (not rm.group(1) and not rm.group(2)):
                self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                self._add_common_headers()
                self.send_header("Content-Range", f"bytes */{total_size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            g1, g2 = rm.group(1), rm.group(2)
            if g1 and g2:
                start = int(g1)
                end = min(int(g2), total_size - 1)
            elif g1:
                start = int(g1)
                end = total_size - 1
            else:
                suffix_len = int(g2)
                if suffix_len <= 0:
                    self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                    self._add_common_headers()
                    self.send_header("Content-Range", f"bytes */{total_size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                start = max(0, total_size - suffix_len)
                end = total_size - 1

            if start >= total_size or start > end:
                self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                self._add_common_headers()
                self.send_header("Content-Range", f"bytes */{total_size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return

            status = HTTPStatus.PARTIAL_CONTENT

        content_len = 0 if total_size == 0 else (end - start + 1)

        self.send_response(status)
        self._add_common_headers()
        self.send_header("Content-Type", "application/pdf")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", etag)
        self.send_header("X-PaperBase-Sha256", sha256_hex)
        self.send_header("Cache-Control", "private, max-age=0, must-revalidate")
        self.send_header("X-Accel-Buffering", "no")
        if status == HTTPStatus.PARTIAL_CONTENT:
            self.send_header("Content-Range", f"bytes {start}-{end}/{total_size}")
        self.send_header("Content-Length", str(content_len))
        self.end_headers()

        if self.command == "HEAD" or content_len == 0:
            return

        remaining = content_len
        try:
            with pdf_path.open("rb") as f:
                f.seek(start)
                while remaining > 0:
                    chunk = f.read(min(_PDF_CHUNK_BYTES, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True

    def _handle_upload_pdf(self, paper_id: str) -> None:
        """Streams an incoming PDF upload in 64 KiB chunks to disk, verifies
        SHA-256, atomically replaces `papers/<id>.pdf`, and updates SQLite."""
        db = self.app_server.db
        papers_dir = db.library_root / "papers"
        papers_dir.mkdir(parents=True, exist_ok=True)
        tmp_path = papers_dir / f".upload-{paper_id}-{uuid.uuid4().hex}.tmp"
        dest_path = papers_dir / f"{paper_id}.pdf"
        expected_sha = self.headers.get("X-Expected-Sha256", "").strip().lower()

        hasher = hashlib.sha256()
        total_bytes = 0

        try:
            te = self.headers.get("Transfer-Encoding", "").lower()
            with tmp_path.open("wb") as out:
                if "chunked" in te:
                    while True:
                        line = self.rfile.readline(65536)
                        if not line:
                            break
                        chunk_len = int(line.split(b";", 1)[0].strip(), 16)
                        if chunk_len == 0:
                            while True:
                                tail = self.rfile.readline(65536)
                                if not tail or tail in (b"\r\n", b"\n"):
                                    break
                            break
                        total_bytes += chunk_len
                        if total_bytes > _MAX_UPLOAD_BYTES:
                            raise OverflowError("PDF 文件超过 512 MiB 上限")
                        rem = chunk_len
                        while rem > 0:
                            buf = self.rfile.read(min(_PDF_CHUNK_BYTES, rem))
                            if not buf:
                                raise EOFError("上传流意外中断")
                            hasher.update(buf)
                            out.write(buf)
                            rem -= len(buf)
                        self.rfile.readline(16)
                else:
                    length_hdr = self.headers.get("Content-Length")
                    if length_hdr is None:
                        self._send_json(HTTPStatus.LENGTH_REQUIRED, {"ok": False, "error": "缺少 Content-Length"})
                        return
                    rem = int(length_hdr)
                    if rem <= 0 or rem > _MAX_UPLOAD_BYTES:
                        raise OverflowError("无效的 PDF 文件大小")
                    while rem > 0:
                        buf = self.rfile.read(min(_PDF_CHUNK_BYTES, rem))
                        if not buf:
                            raise EOFError("上传流意外中断")
                        hasher.update(buf)
                        out.write(buf)
                        total_bytes += len(buf)
                        rem -= len(buf)

            digest = hasher.hexdigest()
            if expected_sha and expected_sha != digest:
                tmp_path.unlink(missing_ok=True)
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"ok": False, "error": f"SHA-256 校验不一致 (expected {expected_sha}, got {digest})"},
                )
                return

            os.replace(tmp_path, dest_path)
            pages_text = _try_extract_pages_with_pdftotext(dest_path)
            res = db.record_uploaded_pdf(
                paper_id,
                f"papers/{paper_id}.pdf",
                total_bytes,
                digest,
                pages_text=pages_text,
                actor=self.device_actor(),
            )
            self._send_json(HTTPStatus.OK, res)
        except OverflowError as exc:
            tmp_path.unlink(missing_ok=True)
            self._send_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"ok": False, "error": str(exc)})
        except Exception as exc:
            tmp_path.unlink(missing_ok=True)
            self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": f"上传失败: {exc}"})


def _try_extract_pages_with_pdftotext(pdf_path: pathlib.Path) -> list[tuple[int, str]] | None:
    """If `pdftotext` (poppler-utils) is available on Linux NAS, extracts
    per-page text automatically on upload (`\\f` form-feed separated)."""
    exe = shutil.which("pdftotext")
    if not exe:
        return None
    try:
        proc = subprocess.run(
            [exe, "-enc", "UTF-8", str(pdf_path), "-"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=30,
            check=False,
        )
        if proc.returncode != 0 or not proc.stdout:
            return None
        raw_pages = proc.stdout.split("\f")
        # pdftotext appends a trailing form-feed after the last page
        if raw_pages and not raw_pages[-1].strip():
            raw_pages.pop()
        if not raw_pages:
            return None
        return [(idx + 1, body.strip()) for idx, body in enumerate(raw_pages)]
    except Exception:
        return None
