"""CLI entrypoint for PaperBase NAS server (`python3 -m paperbase_server`)."""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import secrets
import signal
import sys

from .api import PaperBaseHTTPServer
from .db import PaperBaseDB


def _load_or_create_token(token_arg: str, token_file: str) -> str:
    if token_arg.strip():
        return token_arg.strip()
    env_tok = os.environ.get("PAPERBASE_TOKEN", "").strip()
    if env_tok:
        return env_tok
    if token_file:
        p = pathlib.Path(token_file).expanduser()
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
    raise SystemExit("必须提供 --token-file、--token 或环境变量 PAPERBASE_TOKEN")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="PaperBase NAS SQLite + Streaming Sync Server")
    parser.add_argument("--host", default="0.0.0.0", help="监听地址 (默认: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=7424, help="监听端口 (默认: 7424)")
    parser.add_argument(
        "--db-path",
        required=True,
        help="SQLite WAL 数据库路径（必须位于 Linux 本地 ext4 分区，切勿跨 SMB 并发打开）",
    )
    parser.add_argument(
        "--library-root",
        required=True,
        help="PaperBase 论文库根目录（包含 library.json、papers/、index/）",
    )
    parser.add_argument("--token", default="", help="Bearer 鉴权令牌")
    parser.add_argument("--token-file", default="", help="Bearer 鉴权令牌文件路径（不存在则自动生成）")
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

    db_path = pathlib.Path(args.db_path).expanduser().resolve()
    library_root = pathlib.Path(args.library_root).expanduser().resolve()

    db = PaperBaseDB(db_path=db_path, library_root=library_root)
    stats = db.bootstrap_from_library()
    db.ingest_inbox_files()
    stats = db.stats()

    if args.bootstrap_only:
        print(json.dumps({"ok": True, "db_path": str(db_path), "stats": stats}, ensure_ascii=False, indent=2))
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

    print(
        f"[paperbase-nas] 启动完成 http://{args.host}:{args.port} | "
        f"papers={stats['papers']} pdfs={stats['pdfs']} pages={stats['pages_indexed']} "
        f"knowledge={stats['knowledge_items']} seq={stats['latest_seq']}",
        flush=True,
    )
    try:
        httpd.serve_forever()
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
