#!/usr/bin/env python3
"""Zero-dependency Stdio-to-HTTP MCP bridge for PaperBase 2TB NAS Database.

Allows OpenAI Codex Desktop / CLI, Claude Code, Cursor, or any stdio MCP host to
query and enrich the 2TB NAS SQLite + FTS5 PaperBase database 24/7 (even when
the PaperBase GUI app is closed).

Auto-discovers connection settings from:
1. Environment variables (`PAPERBASE_MCP_URL`, `PAPERBASE_LAN_URL`, `PAPERBASE_PUBLIC_URL`, `PAPERBASE_TOKEN`)
2. Local PaperBase `settings.json` (via `%APPDATA%/PaperBase/home.txt` or `~/Library/Application Support/...` or `G:/Tools/PaperBase/library/settings.json`)
3. `~/.config/paperbase-nas/token` (when run directly on Linux NAS)
"""

from __future__ import annotations

import json
import os
import pathlib
import sys
import urllib.error
import urllib.request
from typing import Any


def _discover_config() -> tuple[str, str, str]:
    """Returns `(lan_base_url, public_base_url, bearer_token)`."""
    lan = (
        os.environ.get("PAPERBASE_LAN_URL", "").strip()
        or os.environ.get("PAPERBASE_NAS_LAN_URL", "").strip()
    )
    pub = (
        os.environ.get("PAPERBASE_PUBLIC_URL", "").strip()
        or os.environ.get("PAPERBASE_NAS_PUBLIC_URL", "").strip()
    )
    direct = os.environ.get("PAPERBASE_MCP_URL", "").strip()
    if direct:
        base = direct.removesuffix("/mcp").removesuffix("/")
        lan = lan or base
    tok = (
        os.environ.get("PAPERBASE_TOKEN", "").strip()
        or os.environ.get("PAPERBASE_NAS_TOKEN", "").strip()
    )

    if tok and (lan or pub):
        return lan, pub, tok

    # Check PaperBase desktop `home.txt` pointer -> `<library>/settings.json`
    candidates: list[pathlib.Path] = []
    appdata = os.environ.get("APPDATA", "")
    if appdata:
        for hp in pathlib.Path(appdata).rglob("home.txt"):
            if "paper" in str(hp).lower():
                try:
                    lib_dir = pathlib.Path(hp.read_text(encoding="utf-8").strip())
                    candidates.append(lib_dir / "settings.json")
                except Exception:
                    pass
    home = pathlib.Path.home()
    candidates.extend(
        [
            pathlib.Path(r"G:\Tools\PaperBase\library\settings.json"),
            home / "PaperBase" / "settings.json",
            home / "Library" / "Application Support" / "com.paperbase.app" / "settings.json",
        ]
    )
    for sf in candidates:
        if sf.is_file():
            try:
                data = json.loads(sf.read_text(encoding="utf-8"))
                lan = lan or str(data.get("nasLanUrl", "")).strip()
                pub = pub or str(data.get("nasPublicUrl", "")).strip()
                tok = tok or str(data.get("nasToken", "")).strip()
                if tok and (lan or pub):
                    return lan.rstrip("/"), pub.rstrip("/"), tok
            except Exception:
                pass

    # Fallback on NAS host itself
    nas_tok_file = home / ".config" / "paperbase-nas" / "token"
    if nas_tok_file.is_file():
        tok = tok or nas_tok_file.read_text(encoding="utf-8").strip()
        lan = lan or "http://127.0.0.1:7424"
    return lan.rstrip("/"), pub.rstrip("/"), tok


class _BridgeSession:
    def __init__(self) -> None:
        self.lan_url, self.pub_url, self.token = _discover_config()
        self._active_base: str | None = None

    def _resolve_base(self) -> str:
        if self._active_base:
            return self._active_base
        if self.lan_url:
            try:
                req = urllib.request.Request(f"{self.lan_url}/api/v1/ping")
                with urllib.request.urlopen(req, timeout=0.9) as r:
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
        raise RuntimeError(
            "未找到 PaperBase NAS 连接配置，请在 PaperBase「工具 → NAS 云同步与缓存」中开启同步或设置环境变量 PAPERBASE_PUBLIC_URL / PAPERBASE_TOKEN"
        )

    def forward_rpc(self, msg: Any) -> Any:
        if not self.token:
            req_id = msg.get("id") if isinstance(msg, dict) else None
            if req_id is None:
                return None
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32001, "message": "缺少 PaperBase NAS 同步令牌"},
            }

        body = json.dumps(msg, ensure_ascii=False).encode("utf-8")
        last_err: Exception | None = None
        for attempt in range(2):
            try:
                base = self._resolve_base()
                req = urllib.request.Request(
                    f"{base}/mcp",
                    data=body,
                    method="POST",
                    headers={
                        "Authorization": f"Bearer {self.token}",
                        "Content-Type": "application/json; charset=utf-8",
                        "X-PaperBase-Device": "Codex-MCP",
                    },
                )
                with urllib.request.urlopen(req, timeout=60) as resp:
                    if resp.status == 202:
                        return None
                    raw = resp.read().decode("utf-8")
                    return json.loads(raw) if raw.strip() else None
            except urllib.error.HTTPError as e:
                err_body = e.read().decode("utf-8", "replace")
                try:
                    return json.loads(err_body)
                except Exception:
                    last_err = RuntimeError(f"HTTP {e.code}: {err_body[:200]}")
                    break
            except Exception as e:
                last_err = e
                self._active_base = None  # Re-probe LAN vs Public VPS on retry
                if attempt == 1:
                    break

        req_id = msg.get("id") if isinstance(msg, dict) else None
        if req_id is None:
            return None
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "error": {"code": -32603, "message": f"无法连接 PaperBase NAS MCP 服务: {last_err}"},
        }


def main() -> int:
    # Ensure UTF-8 line-buffered stdio on Windows & POSIX
    if hasattr(sys.stdin, "reconfigure"):
        sys.stdin.reconfigure(encoding="utf-8")
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", line_buffering=True)

    session = _BridgeSession()
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            parsed = json.loads(line)
        except json.JSONDecodeError:
            err = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Invalid JSON"}}
            sys.stdout.write(json.dumps(err, ensure_ascii=False) + "\n")
            sys.stdout.flush()
            continue

        reply = session.forward_rpc(parsed)
        if reply is not None:
            sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
            sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
