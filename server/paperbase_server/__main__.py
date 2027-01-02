"""CLI entrypoint for PaperBase NAS / Local LAN server (`python3 -m paperbase_server`)."""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import secrets
import signal
import socket
import sys

from .api import PaperBaseHTTPServer
from .db import PaperBaseDB


def _default_library_root() -> pathlib.Path:
    """Auto-detects the local PaperBase library directory when `--library-root` is omitted."""
    env_home = os.environ.get("PAPERBASE_HOME", "").strip()
    if env_home:
        return pathlib.Path(env_home).expanduser()

    home = pathlib.Path.home()
    pointer_candidates: list[pathlib.Path] = []
    appdata = os.environ.get("APPDATA", "").strip()
    if appdata:
        for hp in pathlib.Path(appdata).rglob("home.txt"):
            if "paper" in str(hp).lower():
                pointer_candidates.append(hp)
    for mac_or_linux in (
        home / "Library" / "Application Support",
        home / ".local" / "share",
    ):
        if mac_or_linux.is_dir():
            for hp in mac_or_linux.rglob("home.txt"):
                if "paper" in str(hp).lower():
                    pointer_candidates.append(hp)
    for hp in pointer_candidates:
        try:
            target = pathlib.Path(hp.read_text(encoding="utf-8").strip())
            if target.is_dir():
                return target
        except Exception:
            pass

    return home / "PaperBase"


def _discover_lan_ipv4s() -> list[str]:
    found: list[str] = []
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 80))
            primary = s.getsockname()[0]
            if primary and not primary.startswith("127.") and not primary.startswith("198.18."):
                found.append(primary)
    except Exception:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = str(info[4][0])
            if (
                ip
                and ip not in found
                and not ip.startswith("127.")
                and not ip.startswith("169.254.")
                and not ip.startswith("198.18.")
                and not ip.startswith("198.19.")
            ):
                found.append(ip)
    except Exception:
        pass
    return found


def _load_or_create_token(token_arg: str, token_file: str) -> str:
    if token_arg.strip():
        return token_arg.strip()
    env_tok = (
        os.environ.get("PAPERBASE_TOKEN", "").strip()
        or os.environ.get("PAPERBASE_NAS_TOKEN", "").strip()
    )
    if env_tok:
        return env_tok
    effective_file = token_file.strip() or str(
        pathlib.Path.home() / ".paperbase-server" / "token"
    )
    p = pathlib.Path(effective_file).expanduser()
    if p.is_file():
        tok = p.read_text(encoding="utf-8").strip()
        if tok:
            return tok
    p.parent.mkdir(parents=True, exist_ok=True)
    tok = "pbs_" + secrets.token_hex(24)
    p.write_text(tok + "\n", encoding="utf-8")
    try:
        os.chmod(p, 0o600)
    except OSError:
        pass
    return tok


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="PaperBase NAS / 本机局域网 SQLite + Streaming Sync Server"
    )
    parser.add_argument("--host", default="0.0.0.0", help="监听地址 (默认: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=7424, help="监听端口 (默认: 7424)")
    parser.add_argument(
        "--db-path",
        default="",
        help="SQLite WAL 数据库路径（默认 ~/.paperbase-server/paperbase.sqlite3，请置于本地磁盘而非跨 SMB 打开）",
    )
    parser.add_argument(
        "--library-root",
        default="",
        help="PaperBase 论文库根目录（默认自动读取本机 PaperBase 文库路径或 ~/PaperBase）",
    )
    parser.add_argument("--token", default="", help="Bearer 鉴权令牌")
    parser.add_argument(
        "--token-file",
        default="",
        help="Bearer 鉴权令牌文件路径（默认 ~/.paperbase-server/token，不存在则自动生成）",
    )
    parser.add_argument(
        "--bootstrap-only",
        action="store_true",
        help="仅执行论文库、PDF SHA-256 与知识库入库校验并打印统计，随后退出",
    )
    parser.add_argument(
        "--watch-inbox-sec",
        type=float,
        default=3.0,
        help="轮询 index/inbox/*.json 的秒数 (0 为禁用)",
    )
    args = parser.parse_args(argv)

    raw_db = args.db_path.strip() or str(
        pathlib.Path.home() / ".paperbase-server" / "paperbase.sqlite3"
    )
    db_path = pathlib.Path(raw_db).expanduser().resolve()
    library_root = (
        pathlib.Path(args.library_root).expanduser().resolve()
        if args.library_root.strip()
        else _default_library_root().resolve()
    )
    library_root.mkdir(parents=True, exist_ok=True)

    db = PaperBaseDB(db_path=db_path, library_root=library_root)
    stats = db.bootstrap_from_library()
    db.ingest_inbox_files()
    stats = db.stats()

    if args.bootstrap_only:
        print(
            json.dumps(
                {"ok": True, "db_path": str(db_path), "library_root": str(library_root), "stats": stats},
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    token = _load_or_create_token(args.token, args.token_file)
    httpd = PaperBaseHTTPServer(
        (args.host, args.port),
        db=db,
        auth_token=token,
        watch_inbox_sec=args.watch_inbox_sec,
    )

    def _shutdown(signum: int, _frame: object) -> None:
        print(f"[paperbase-nas] 收到信号 {signum}，正在优雅关闭...", flush=True)
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    import threading

    signal.signal(signal.SIGINT, _shutdown)
    if hasattr(signal, "SIGTERM"):
        signal.signal(signal.SIGTERM, _shutdown)

    lan_ips = _discover_lan_ipv4s()
    primary_host = lan_ips[0] if lan_ips else ("127.0.0.1" if args.host == "0.0.0.0" else args.host)
    primary_url = f"http://{primary_host}:{args.port}"
    connect_code = json.dumps(
        {
            "kind": "paperbase-nas-connect",
            "publicUrl": "",
            "lanUrl": primary_url,
            "token": token,
        },
        ensure_ascii=False,
    )
    print(
        f"[paperbase-nas] 启动完成 http://{args.host}:{args.port} | library={library_root} | "
        f"papers={stats['papers']} pdfs={stats['pdfs']} pages={stats['pages_indexed']} "
        f"knowledge={stats['knowledge_items']} seq={stats['latest_seq']}",
        flush=True,
    )
    print(f"[paperbase-nas] 手机/平板浏览器下载页: {primary_url}/?token={token}", flush=True)
    print(f"[paperbase-nas] 跨设备 App 连接码: {connect_code}", flush=True)
    try:
        httpd.serve_forever()
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
