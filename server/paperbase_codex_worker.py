#!/usr/bin/env python3
"""24/7 background Windows/macOS/Linux worker daemon that connects to the
PaperBase NAS server, advertises live Codex capabilities & models, claims
remote analysis jobs triggered from Android/iOS/Desktop clients, executes local
`codex exec --json` with PaperBase MCP, streams live progress/logs back to NAS,
and handles remote cancellation cleanly.

Zero third-party dependencies (Python 3.11+ standard library only).
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import platform
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from paperbase_mcp_stdio import _discover_config  # noqa: E402
from paperbase_server.prompts import (  # noqa: E402
    DEFAULT_CODEX_MODELS,
    DEFAULT_EFFORT,
    DEFAULT_MODEL,
)


_LOG_FILE_LOCK = threading.Lock()
_LOG_FILE_PATH: pathlib.Path | None = None
_LOG_MAX_BYTES = 5 * 1024 * 1024


def _ts() -> str:
    return time.strftime("%H:%M:%S")


def _configure_log_file(path_str: str) -> None:
    global _LOG_FILE_PATH
    clean = path_str.strip()
    if not clean:
        _LOG_FILE_PATH = None
        return
    p = pathlib.Path(clean).expanduser()
    p.parent.mkdir(parents=True, exist_ok=True)
    _LOG_FILE_PATH = p


def _log(msg: str) -> None:
    line = f"[{time.strftime('%Y-%m-%d %H:%M:%S')}] [codex-worker] {msg}"
    stream = sys.stdout
    if stream is not None:
        try:
            print(line, flush=True)
        except UnicodeEncodeError:
            enc = getattr(stream, "encoding", None) or "utf-8"
            safe = line.encode(enc, errors="replace").decode(enc, errors="replace")
            print(safe, flush=True)
        except Exception:
            pass
    if _LOG_FILE_PATH is not None:
        with _LOG_FILE_LOCK:
            try:
                if _LOG_FILE_PATH.is_file() and _LOG_FILE_PATH.stat().st_size >= _LOG_MAX_BYTES:
                    backup = _LOG_FILE_PATH.with_suffix(_LOG_FILE_PATH.suffix + ".1")
                    os.replace(_LOG_FILE_PATH, backup)
                with _LOG_FILE_PATH.open("a", encoding="utf-8") as fh:
                    fh.write(line + "\n")
            except Exception:
                pass


def find_codex_exe() -> str | None:
    """Finds the newest runnable `codex` binary across Windows, macOS & Linux."""
    env_p = os.environ.get("CODEX_CLI_PATH", "").strip()
    if env_p and pathlib.Path(env_p).is_file():
        return str(pathlib.Path(env_p))

    which_p = shutil.which("codex") or shutil.which("codex.exe")
    if which_p:
        return which_p

    if platform.system() == "Windows":
        try:
            creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
            proc = subprocess.run(
                [
                    "powershell.exe",
                    "-NoProfile",
                    "-Command",
                    "(Get-AppxPackage OpenAI.Codex | Sort-Object Version -Descending | Select-Object -First 1).InstallLocation",
                ],
                capture_output=True,
                text=True,
                timeout=12,
                creationflags=creationflags,
                check=False,
            )
            install_loc = proc.stdout.strip()
            if install_loc:
                cand = pathlib.Path(install_loc) / "app" / "resources" / "codex.exe"
                if cand.is_file():
                    return str(cand)
        except Exception:
            pass
    elif platform.system() == "Darwin":
        for cand in (
            pathlib.Path("/Applications/Codex.app/Contents/Resources/codex"),
            pathlib.Path.home() / "Applications" / "Codex.app" / "Contents" / "Resources" / "codex",
        ):
            if cand.is_file():
                return str(cand)
    return None


def probe_codex_version(codex_exe: str) -> str:
    try:
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0) if platform.system() == "Windows" else 0
        proc = subprocess.run(
            [codex_exe, "--version"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=10,
            creationflags=creationflags,
            check=False,
        )
        out = (proc.stdout or proc.stderr or "").strip().splitlines()
        return out[0].strip() if out else ""
    except Exception:
        return ""


def probe_live_codex_models(codex_exe: str) -> list[dict[str, Any]]:
    """Queries `codex app-server` `model/list` JSON-RPC over stdio to discover
    the real models & reasoning efforts available to the signed-in Codex account."""
    try:
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0) if platform.system() == "Windows" else 0
        proc = subprocess.Popen(
            [codex_exe, "app-server"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
            errors="replace",
            creationflags=creationflags,
        )
        assert proc.stdin is not None and proc.stdout is not None
        try:
            init_req = {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"clientInfo": {"name": "paperbase-worker", "version": "0.12.0"}},
            }
            proc.stdin.write(json.dumps(init_req) + "\n")
            proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "initialized", "params": {}}) + "\n")
            proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 2, "method": "model/list", "params": {}}) + "\n")
            proc.stdin.flush()

            deadline = time.monotonic() + 12.0
            models_raw: list[dict[str, Any]] = []
            while time.monotonic() < deadline:
                line = proc.stdout.readline()
                if not line:
                    break
                line = line.strip()
                if not line:
                    continue
                try:
                    msg = json.loads(line)
                except Exception:
                    continue
                if msg.get("id") == 2 and isinstance(msg.get("result"), dict):
                    data = msg["result"].get("data") or msg["result"].get("models") or []
                    if isinstance(data, list):
                        models_raw = data
                    break

            normalized: list[dict[str, Any]] = []
            for m in models_raw:
                if not isinstance(m, dict):
                    continue
                mid = str(m.get("id") or m.get("model") or "").strip()
                if not mid:
                    continue
                efforts_raw = m.get("supportedReasoningEfforts") or []
                efforts: list[str] = []
                for e in efforts_raw:
                    if isinstance(e, str):
                        efforts.append(e)
                    elif isinstance(e, dict) and e.get("reasoningEffort"):
                        efforts.append(str(e["reasoningEffort"]))
                if not efforts:
                    efforts = ["low", "medium", "high", "xhigh", "max"]
                normalized.append(
                    {
                        "id": mid,
                        "displayName": str(m.get("displayName") or mid),
                        "description": str(m.get("description") or ""),
                        "defaultReasoningEffort": str(m.get("defaultReasoningEffort") or "high"),
                        "supportedReasoningEfforts": efforts,
                    }
                )
            if normalized:
                return normalized
        finally:
            try:
                proc.terminate()
                proc.wait(timeout=3)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                if stream is not None:
                    try:
                        stream.close()
                    except Exception:
                        pass
    except Exception as exc:
        _log(f"model/list 探测回退到内置列表: {exc}")
    return [dict(m) for m in DEFAULT_CODEX_MODELS]


class NasWorkerClient:
    """Resilient HTTP client targeting LAN NAS first with automatic public VPS fallback."""

    def __init__(self, lan_url: str, pub_url: str, token: str, worker_name: str) -> None:
        self.lan_url = lan_url.rstrip("/")
        self.pub_url = pub_url.rstrip("/")
        self.token = token.strip()
        self.worker_name = worker_name
        self._active_base: str | None = None
        self._lock = threading.Lock()

    def resolve_base(self, force: bool = False) -> str:
        with self._lock:
            if self._active_base and not force:
                return self._active_base
            if self.lan_url:
                try:
                    req = urllib.request.Request(f"{self.lan_url}/api/v1/ping")
                    with urllib.request.urlopen(req, timeout=1.2) as r:
                        if r.status == 200:
                            self._active_base = self.lan_url
                            return self.lan_url
                except Exception:
                    pass
            if self.pub_url:
                self._active_base = self.pub_url
                return self.pub_url
            if self.lan_url:
                self._active_base = self.lan_url
                return self.lan_url
            raise RuntimeError("未配置 NAS 连接地址或令牌")

    def invalidate(self) -> None:
        with self._lock:
            self._active_base = None

    def post_json(self, path: str, payload: dict[str, Any], timeout: float = 20.0) -> dict[str, Any]:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        last_err: Exception | None = None
        for attempt in range(2):
            try:
                base = self.resolve_base(force=(attempt > 0))
                req = urllib.request.Request(
                    f"{base}{path}",
                    data=body,
                    method="POST",
                    headers={
                        "Authorization": f"Bearer {self.token}",
                        "Content-Type": "application/json; charset=utf-8",
                        "X-PaperBase-Device": urllib.parse.quote(self.worker_name),
                    },
                )
                with urllib.request.urlopen(req, timeout=timeout) as resp:
                    raw = resp.read().decode("utf-8", errors="replace")
                    return json.loads(raw) if raw.strip() else {"ok": True}
            except urllib.error.HTTPError as exc:
                err_txt = exc.read().decode("utf-8", errors="replace")
                raise RuntimeError(f"HTTP {exc.code}: {err_txt[:300]}") from exc
            except Exception as exc:
                last_err = exc
                self.invalidate()
        raise RuntimeError(f"请求 {path} 失败: {last_err}")

    def open_sse(self) -> Any:
        base = self.resolve_base()
        req = urllib.request.Request(
            f"{base}/api/v1/events",
            method="GET",
            headers={
                "Authorization": f"Bearer {self.token}",
                "Accept": "text/event-stream",
                "X-PaperBase-Device": urllib.parse.quote(self.worker_name),
            },
        )
        return urllib.request.urlopen(req, timeout=35)


_MCP_WRITE_TOOLS = frozenset(
    {
        "save_paper_knowledge",
        "update_paper_note",
        "add_note",
        "submit_review",
        "rebuild_knowledge_graph",
    }
)


def _describe_mcp_tool_start(tool: str, args: dict[str, Any]) -> str:
    pid = str(args.get("paper_id", "")).strip()
    suffix = f" ({pid})" if pid else ""
    if tool == "get_paper":
        return f"正在读取文献档案{suffix}…"
    if tool in ("read_paper_pages", "open_passage"):
        sp = args.get("start_page") or args.get("page") or 1
        ep = args.get("end_page") or sp
        rng = f"第 {sp} 页" if sp == ep else f"第 {sp}–{ep} 页"
        return f"正在精读原文 {rng}{suffix}…"
    if tool == "save_paper_knowledge":
        items = args.get("items")
        cnt = len(items) if isinstance(items, list) else 0
        return f"正在写回四要素概括、导读与 {cnt} 条知识点{suffix}…"
    if tool in ("update_paper_note", "add_note"):
        return f"正在更新四要素概括与导读笔记{suffix}…"
    if tool in ("search_evidence", "find_similar", "get_claim"):
        return "正在检索全库关联文献与科学论断…"
    if tool == "audit_library_gaps":
        return "正在扫描文库缺口…"
    if tool == "rebuild_knowledge_graph":
        return "正在重构跨论文知识图谱…"
    return f"正在调用 {tool}{suffix}…"


def _terminate_process_tree(proc: subprocess.Popen[Any]) -> None:
    if proc.poll() is not None:
        return
    if platform.system() == "Windows":
        try:
            subprocess.run(
                ["taskkill", "/F", "/T", "/PID", str(proc.pid)],
                capture_output=True,
                timeout=8,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                check=False,
            )
            return
        except Exception:
            pass
    try:
        proc.terminate()
        proc.wait(timeout=5)
    except Exception:
        try:
            proc.kill()
        except Exception:
            pass


class PaperBaseCodexWorker:
    def __init__(
        self,
        *,
        client: NasWorkerClient,
        codex_exe: str,
        workdir: pathlib.Path,
        worker_id: str,
        worker_name: str,
        poll_interval: float = 5.0,
        heartbeat_interval: float = 15.0,
        job_timeout_sec: float = 1800.0,
    ) -> None:
        self.client = client
        self.codex_exe = codex_exe
        self.workdir = workdir
        self.worker_id = worker_id
        self.worker_name = worker_name
        self.hostname = socket.gethostname()
        self.poll_interval = poll_interval
        self.heartbeat_interval = heartbeat_interval
        self.job_timeout_sec = job_timeout_sec

        self.codex_version = probe_codex_version(codex_exe)
        self.models = probe_live_codex_models(codex_exe)
        self._last_model_refresh = time.monotonic()

        self.stop_event = threading.Event()
        self.wake_event = threading.Event()
        self.cancel_event = threading.Event()
        self._state_lock = threading.Lock()
        self._current_job_id = ""
        self._status = "idle"
        self._sse_connected = False

    def refresh_codex_exe(self) -> str:
        """Re-discovers the newest Codex CLI binary if a Windows Store / MSIX or
        macOS app update replaced the old version directory while the daemon ran."""
        cur = self.codex_exe.strip()
        if cur and (pathlib.Path(cur).is_file() or shutil.which(cur)):
            return cur
        found = find_codex_exe()
        if found and found != cur:
            old = cur or "<empty>"
            self.codex_exe = found
            self.codex_version = probe_codex_version(found)
            _log(f"检测到 Codex CLI 路径已更新: {old} -> {found} ({self.codex_version})")
            return found
        return cur

    def _set_state(self, status: str, job_id: str = "") -> None:
        with self._state_lock:
            self._status = status
            self._current_job_id = job_id

    def _get_state(self) -> tuple[str, str]:
        with self._state_lock:
            return self._status, self._current_job_id

    def send_heartbeat(self, include_models: bool = False) -> dict[str, Any] | None:
        status, job_id = self._get_state()
        payload: dict[str, Any] = {
            "worker_id": self.worker_id,
            "name": self.worker_name,
            "hostname": self.hostname,
            "agent_kind": "codex",
            "codex_version": self.codex_version,
            "default_model": DEFAULT_MODEL,
            "default_effort": DEFAULT_EFFORT,
            "status": status,
            "current_job_id": job_id,
        }
        if include_models:
            payload["models"] = self.models
        try:
            res = self.client.post_json("/api/v1/agent/workers/heartbeat", payload, timeout=12.0)
            if res.get("cancel_requested") and job_id:
                self.cancel_event.set()
            if int(res.get("pending_count", 0) or 0) > 0 and status == "idle":
                self.wake_event.set()
            return res
        except Exception as exc:
            _log(f"心跳失败（将在下次重试）: {exc}")
            return None

    def _heartbeat_loop(self) -> None:
        first = True
        while not self.stop_event.is_set():
            now = time.monotonic()
            refresh_models = first or (now - self._last_model_refresh >= 1800.0)
            if refresh_models and not first:
                status, _ = self._get_state()
                if status == "idle":
                    exe = self.refresh_codex_exe()
                    self.models = probe_live_codex_models(exe)
                    self._last_model_refresh = now
                else:
                    refresh_models = False
            self.send_heartbeat(include_models=refresh_models)
            first = False
            self.stop_event.wait(self.heartbeat_interval)

    def _sse_loop(self) -> None:
        while not self.stop_event.is_set():
            resp = None
            try:
                resp = self.client.open_sse()
                self._sse_connected = True
                event_name = ""
                for raw_bytes in resp:
                    if self.stop_event.is_set():
                        break
                    line = raw_bytes.decode("utf-8", errors="replace").strip()
                    if not line:
                        event_name = ""
                        continue
                    if line.startswith("event:"):
                        event_name = line[6:].strip()
                    elif line.startswith("data:") and event_name == "agent":
                        try:
                            data = json.loads(line[5:].strip())
                        except Exception:
                            continue
                        action = str(data.get("action", ""))
                        if action == "job_queued":
                            self.wake_event.set()
                        elif action == "job_canceled":
                            _, cur_id = self._get_state()
                            if cur_id and data.get("job_id") == cur_id:
                                self.cancel_event.set()
            except Exception:
                self._sse_connected = False
                self.client.invalidate()
            finally:
                self._sse_connected = False
                if resp is not None:
                    try:
                        resp.close()
                    except Exception:
                        pass
            self.stop_event.wait(4.0)

    def execute_job(self, job: dict[str, Any]) -> None:
        job_id = str(job["id"])
        model = str(job.get("model") or DEFAULT_MODEL).strip() or DEFAULT_MODEL
        effort = str(job.get("effort") or DEFAULT_EFFORT).strip() or DEFAULT_EFFORT
        prompt = str(job.get("rendered_prompt") or "").strip()
        papers = job.get("paper_ids") or []

        self.cancel_event.clear()
        self._set_state("busy", job_id)
        active_exe = self.refresh_codex_exe()
        _log(f"开始执行任务 {job_id} | papers={papers} | model={model} | effort={effort}")

        cmd = [
            active_exe,
            "exec",
            "--json",
            "--model",
            model,
            "--effort",
            effort,
            "--dangerously-bypass-approvals-and-sandbox",
            "--skip-git-repo-check",
            "--cd",
            str(self.workdir),
            "-",
        ]

        log_buf: list[str] = []
        log_lock = threading.Lock()
        state_box: dict[str, str] = {
            "phase": f"正在启动 Codex ({model} · {effort})…",
            "thread_id": "",
            "final_answer": "",
            "last_error": "",
        }

        def push_log(line: str, phase: str | None = None) -> None:
            with log_lock:
                log_buf.append(f"[{_ts()}] {line}\n")
                if phase:
                    state_box["phase"] = phase

        def flush_progress(force: bool = False) -> bool:
            with log_lock:
                chunk = "".join(log_buf)
                log_buf.clear()
                phase = state_box["phase"]
                tid = state_box["thread_id"]
            if not force and not chunk:
                return False
            try:
                res = self.client.post_json(
                    f"/api/v1/agent/jobs/{job_id}/progress",
                    {
                        "progress_phase": phase,
                        "log_append": chunk,
                        "codex_thread_id": tid,
                    },
                    timeout=12.0,
                )
                if res.get("cancel_requested"):
                    self.cancel_event.set()
                    return True
            except Exception as exc:
                _log(f"上报进度失败 ({job_id}): {exc}")
            return False

        push_log(f"接单成功 · 目标文献: {', '.join(papers)} · 模型: {model} · 思考等级: {effort}")
        flush_progress(force=True)

        child_env = os.environ.copy()
        child_env["PYTHONUTF8"] = "1"
        if self.client.lan_url:
            child_env["PAPERBASE_LAN_URL"] = self.client.lan_url
            child_env["PAPERBASE_NAS_LAN_URL"] = self.client.lan_url
        if self.client.pub_url:
            child_env["PAPERBASE_PUBLIC_URL"] = self.client.pub_url
            child_env["PAPERBASE_NAS_PUBLIC_URL"] = self.client.pub_url
        if self.client.token:
            child_env["PAPERBASE_TOKEN"] = self.client.token
            child_env["PAPERBASE_NAS_TOKEN"] = self.client.token

        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0) if platform.system() == "Windows" else 0
        try:
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
                errors="replace",
                cwd=str(self.workdir),
                env=child_env,
                creationflags=creationflags,
            )
        except Exception as exc:
            err_msg = f"无法启动 Codex 可执行文件 ({self.codex_exe}): {exc}"
            _log(err_msg)
            self._finish_job(job_id, status="failed", error=err_msg)
            return

        # Feed prompt via UTF-8 stdin cleanly (avoids Windows 32KB argv limit)
        assert proc.stdin is not None and proc.stdout is not None and proc.stderr is not None
        try:
            proc.stdin.write(prompt)
            proc.stdin.close()
        except Exception as exc:
            _terminate_process_tree(proc)
            self._finish_job(job_id, status="failed", error=f"写入提示词失败: {exc}")
            return

        stderr_lines: list[str] = []

        def _drain_stderr() -> None:
            for line in proc.stderr:  # type: ignore[union-attr]
                clean = line.strip()
                if not clean:
                    continue
                stderr_lines.append(clean)
                if "ERROR" in clean or "error" in clean.lower():
                    push_log(f"[stderr] {clean[:280]}")

        err_thread = threading.Thread(target=_drain_stderr, daemon=True)
        err_thread.start()

        # Monitor cancellation & periodic progress flush
        started_mono = time.monotonic()
        timed_out = False

        def _watchdog() -> None:
            nonlocal timed_out
            last_keepalive = time.monotonic()
            while proc.poll() is None:
                if self.stop_event.is_set() or self.cancel_event.is_set():
                    push_log("收到取消指令，正在中止 Codex 进程…", phase="正在中止…")
                    flush_progress(force=True)
                    _terminate_process_tree(proc)
                    return
                now_m = time.monotonic()
                if now_m - started_mono > self.job_timeout_sec:
                    timed_out = True
                    push_log(f"任务超过 {int(self.job_timeout_sec)} 秒上限，已超时中止", phase="执行超时")
                    flush_progress(force=True)
                    _terminate_process_tree(proc)
                    return
                force_ping = (now_m - last_keepalive) >= 20.0
                if force_ping:
                    last_keepalive = now_m
                flush_progress(force=force_ping)
                time.sleep(1.5)

        wd_thread = threading.Thread(target=_watchdog, daemon=True)
        wd_thread.start()

        # Parse Codex JSONL stream line by line
        mcp_write_ok = False
        mcp_write_errors: list[str] = []
        for raw_line in proc.stdout:
            line = raw_line.strip()
            if not line:
                continue
            try:
                ev = json.loads(line)
            except json.JSONDecodeError:
                push_log(line[:300])
                continue
            if not isinstance(ev, dict):
                continue

            etype = str(ev.get("type", ""))
            if etype == "thread.started":
                tid = str(ev.get("thread_id", "")).strip()
                if tid:
                    with log_lock:
                        state_box["thread_id"] = tid
                    push_log(f"Codex 会话已启动: {tid}", phase="Codex 正在思考与准备调用文库…")
                    flush_progress(force=True)
            elif etype == "item.started":
                item = ev.get("item") if isinstance(ev.get("item"), dict) else {}
                if item.get("type") == "mcp_tool_call":
                    tool = str(item.get("tool", ""))
                    args = item.get("arguments") if isinstance(item.get("arguments"), dict) else {}
                    phase = _describe_mcp_tool_start(tool, args)
                    push_log(f"▶ MCP {tool}({json.dumps(args, ensure_ascii=False)[:180]})", phase=phase)
                    flush_progress(force=True)
            elif etype == "item.completed":
                item = ev.get("item") if isinstance(ev.get("item"), dict) else {}
                itype = str(item.get("type", ""))
                if itype == "mcp_tool_call":
                    tool = str(item.get("tool", ""))
                    err = item.get("error")
                    res_obj = item.get("result") if isinstance(item.get("result"), dict) else {}
                    sc = (
                        res_obj.get("structured_content")
                        if isinstance(res_obj.get("structured_content"), dict)
                        else (
                            res_obj.get("structuredContent")
                            if isinstance(res_obj.get("structuredContent"), dict)
                            else {}
                        )
                    )
                    tool_is_error = bool(err) or bool(res_obj.get("isError")) or bool(res_obj.get("is_error"))
                    if not tool_is_error and isinstance(sc, dict) and sc.get("error"):
                        tool_is_error = True
                        err = sc.get("error")
                    if tool_is_error:
                        emsg = (
                            err.get("message")
                            if isinstance(err, dict)
                            else (str(err) if err else "MCP 工具返回错误")
                        )
                        if tool in _MCP_WRITE_TOOLS:
                            mcp_write_errors.append(f"{tool}: {emsg[:240]}")
                        push_log(f"✗ MCP {tool} 失败: {emsg[:240]}")
                    else:
                        if tool in _MCP_WRITE_TOOLS:
                            mcp_write_ok = True
                        summary_hint = ""
                        if isinstance(sc, dict):
                            if "verified_items" in sc:
                                rej = len(sc.get("rejected_items") or [])
                                summary_hint = f"（核验通过 {sc['verified_items']} 条，剔除 {rej} 条）"
                            elif "total_indexed_pages" in sc:
                                summary_hint = f"（共 {sc['total_indexed_pages']} 页）"
                        push_log(f"✓ MCP {tool} 完成{summary_hint}")
                elif itype == "agent_message":
                    text = str(item.get("text", "")).strip()
                    if text:
                        with log_lock:
                            state_box["final_answer"] = text
                        push_log(f"💬 {text[:400]}")
            elif etype == "turn.completed":
                usage = ev.get("usage") if isinstance(ev.get("usage"), dict) else {}
                in_tok = usage.get("input_tokens", 0)
                out_tok = usage.get("output_tokens", 0)
                push_log(f"回合结束 · input={in_tok} tokens, output={out_tok} tokens")
            elif etype in ("error", "turn.failed"):
                err_txt = str(ev.get("message") or ev.get("error") or ev)[:400]
                with log_lock:
                    state_box["last_error"] = err_txt
                push_log(f"⚠ {err_txt}")

        rc = proc.wait()
        err_thread.join(timeout=3)
        wd_thread.join(timeout=3)
        for stream in (proc.stdin, proc.stdout, proc.stderr):
            if stream is not None:
                try:
                    stream.close()
                except Exception:
                    pass

        with log_lock:
            tail_chunk = "".join(log_buf)
            log_buf.clear()
            final_answer = state_box["final_answer"]
            last_error = state_box["last_error"]
            tid = state_box["thread_id"]

        if self.cancel_event.is_set() or self.stop_event.is_set():
            _log(f"任务 {job_id} 已取消")
            self._finish_job(
                job_id,
                status="canceled",
                result_summary=final_answer,
                log_append=tail_chunk,
                codex_thread_id=tid,
            )
        elif timed_out:
            _log(f"任务 {job_id} 超时")
            self._finish_job(
                job_id,
                status="failed",
                error=f"执行超过 {int(self.job_timeout_sec)} 秒被中止",
                result_summary=final_answer,
                log_append=tail_chunk,
                codex_thread_id=tid,
            )
        elif rc == 0 and not mcp_write_ok:
            no_write_err = (
                f"MCP 写回失败（{mcp_write_errors[-1]}）"
                if mcp_write_errors
                else "Codex 会话已结束，但未调用 save_paper_knowledge / update_paper_note 写回任何结果（请检查 ~/.codex/config.toml 的 paperbase MCP 配置或查看日志）"
            )
            _log(f"任务 {job_id} 未写回数据: {no_write_err}")
            self._finish_job(
                job_id,
                status="failed",
                error=no_write_err,
                result_summary=final_answer,
                log_append=tail_chunk,
                codex_thread_id=tid,
            )
        elif rc == 0:
            _log(f"任务 {job_id} 完成 (thread={tid})")
            self._finish_job(
                job_id,
                status="done",
                result_summary=final_answer or "Codex 已完成解析并写回 NAS 知识库。",
                log_append=tail_chunk,
                codex_thread_id=tid,
            )
        else:
            err_detail = last_error or ("\n".join(stderr_lines[-6:]) if stderr_lines else f"Codex 退出码 {rc}")
            _log(f"任务 {job_id} 失败: {err_detail[:200]}")
            self._finish_job(
                job_id,
                status="failed",
                error=err_detail,
                result_summary=final_answer,
                log_append=tail_chunk,
                codex_thread_id=tid,
            )

    def _finish_job(
        self,
        job_id: str,
        *,
        status: str,
        result_summary: str = "",
        error: str = "",
        log_append: str = "",
        codex_thread_id: str = "",
    ) -> None:
        try:
            self.client.post_json(
                f"/api/v1/agent/jobs/{job_id}/complete",
                {
                    "status": status,
                    "result_summary": result_summary,
                    "error": error,
                    "log_append": log_append,
                    "codex_thread_id": codex_thread_id,
                },
                timeout=20.0,
            )
        except Exception as exc:
            _log(f"回传任务完成状态失败 ({job_id}): {exc}")
        finally:
            self._set_state("idle", "")
            self.send_heartbeat(include_models=False)

    def run_forever(self, *, once: bool = False) -> int:
        _log(
            f"启动 PaperBase Codex Worker | id={self.worker_id} | codex={self.codex_version or self.codex_exe} | "
            f"models={len(self.models)} | workdir={self.workdir}"
        )
        hb_thread = threading.Thread(target=self._heartbeat_loop, name="worker-heartbeat", daemon=True)
        sse_thread = threading.Thread(target=self._sse_loop, name="worker-sse", daemon=True)
        hb_thread.start()
        if not once:
            sse_thread.start()

        try:
            while not self.stop_event.is_set():
                self.wake_event.clear()
                try:
                    res = self.client.post_json(
                        "/api/v1/agent/jobs/claim",
                        {"worker_id": self.worker_id, "worker_name": self.worker_name},
                        timeout=15.0,
                    )
                    job = res.get("job")
                except Exception as exc:
                    _log(f"轮询领单失败（稍后重试）: {exc}")
                    job = None

                if isinstance(job, dict) and job.get("id"):
                    self.execute_job(job)
                    if once:
                        return 0
                    continue

                if once:
                    _log("当前无排队任务 (--once 退出)")
                    return 0
                wait_sec = (
                    max(self.poll_interval, 25.0)
                    if self._sse_connected and self.poll_interval >= 5.0
                    else self.poll_interval
                )
                self.wake_event.wait(timeout=wait_sec)
        finally:
            self.stop_event.set()
            self._set_state("offline", "")
        return 0


def _acquire_single_instance_lock(lock_path: pathlib.Path) -> bool:
    """Best-effort PID lock to avoid running duplicate workers on the same PC."""
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    if lock_path.is_file():
        try:
            old_pid = int(lock_path.read_text(encoding="utf-8").strip())
            if old_pid > 0 and old_pid != os.getpid():
                if platform.system() == "Windows":
                    proc = subprocess.run(
                        ["tasklist", "/FI", f"PID eq {old_pid}", "/NH"],
                        capture_output=True,
                        text=True,
                        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                        check=False,
                    )
                    if str(old_pid) in proc.stdout and "python" in proc.stdout.lower():
                        return False
                else:
                    os.kill(old_pid, 0)
                    return False
        except Exception:
            pass
    lock_path.write_text(str(os.getpid()), encoding="utf-8")
    return True


def main(argv: list[str] | None = None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace", line_buffering=True)
    if hasattr(sys.stderr, "reconfigure"):
        sys.stderr.reconfigure(encoding="utf-8", errors="replace", line_buffering=True)

    parser = argparse.ArgumentParser(description="PaperBase Local Codex Remote-Job Worker")
    parser.add_argument("--worker-id", default="", help="执行节点唯一 ID")
    parser.add_argument("--worker-name", default="", help="显示在手机/桌面端的节点名称")
    parser.add_argument("--workdir", default=str(SCRIPT_DIR.parent), help="Codex 工作目录")
    parser.add_argument("--codex-exe", default="", help="手动指定 codex 可执行文件路径")
    parser.add_argument("--poll-interval", type=float, default=5.0)
    parser.add_argument("--heartbeat-interval", type=float, default=15.0)
    parser.add_argument("--job-timeout", type=float, default=1800.0)
    parser.add_argument("--log-file", default="", help="UTF-8 日志文件路径（超过 5MB 自动轮转）")
    parser.add_argument("--once", action="store_true", help="领取并执行最多一个任务后退出")
    parser.add_argument("--no-lock", action="store_true", help="跳过单实例锁检查")
    args = parser.parse_args(argv)
    _configure_log_file(args.log_file)

    lan_url, pub_url, token = _discover_config()
    if not token or not (lan_url or pub_url):
        _log("错误：未找到 PaperBase NAS 连接配置（请先在 PaperBase 开启 NAS 同步或设置环境变量）。")
        return 2

    codex_exe = args.codex_exe.strip() or find_codex_exe()
    if not codex_exe:
        _log("错误：未在本机找到 Codex 可执行文件（可通过 --codex-exe 或 CODEX_CLI_PATH 指定）。")
        return 3

    host = socket.gethostname()
    worker_id = args.worker_id.strip() or f"{host.lower()}-codex"
    worker_name = args.worker_name.strip() or f"{host} · Codex"

    lock_path = pathlib.Path.home() / ".paperbase-codex-worker.pid"
    if not args.no_lock and not _acquire_single_instance_lock(lock_path):
        _log("已有另一个 PaperBase Codex Worker 实例在运行，退出。")
        return 0

    client = NasWorkerClient(lan_url, pub_url, token, worker_name)
    worker = PaperBaseCodexWorker(
        client=client,
        codex_exe=codex_exe,
        workdir=pathlib.Path(args.workdir).resolve(),
        worker_id=worker_id,
        worker_name=worker_name,
        poll_interval=args.poll_interval,
        heartbeat_interval=args.heartbeat_interval,
        job_timeout_sec=args.job_timeout,
    )

    def _on_signal(signum: int, _frame: object) -> None:
        _log(f"收到退出信号 {signum}，正在停止…")
        worker.stop_event.set()
        worker.wake_event.set()

    signal.signal(signal.SIGINT, _on_signal)
    if hasattr(signal, "SIGTERM"):
        signal.signal(signal.SIGTERM, _on_signal)

    try:
        return worker.run_forever(once=args.once)
    finally:
        if not args.no_lock:
            try:
                if lock_path.is_file() and lock_path.read_text(encoding="utf-8").strip() == str(os.getpid()):
                    lock_path.unlink(missing_ok=True)
            except Exception:
                pass


if __name__ == "__main__":
    raise SystemExit(main())
