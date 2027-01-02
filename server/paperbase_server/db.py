"""Normalized SQLite WAL + FTS5 database for PaperBase on Linux ext4 NAS SSD.

Stores per-paper metadata, PDF SHA-256 digests, per-page extracted full text,
structured knowledge points, concepts/claims/ties, highlights (PaperBase &
Lumina PDF), persistent Q&A records, and monotonic per-paper & global change
history (`seq`) for O(1) multi-device delta sync.
"""

from __future__ import annotations

import hashlib
import json
import os
import pathlib
import re
import sqlite3
import threading
import time
from datetime import datetime, timezone
from typing import Any


from .prompts import (
    DEFAULT_CODEX_MODELS,
    DEFAULT_EFFORT,
    DEFAULT_MODEL,
    DEFAULT_SUMMARY_SPEC,
    default_agent_config,
    merge_presets,
    render_analysis_prompt,
    resolve_preset_template,
)


def now_iso() -> str:
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(128 * 1024):
            h.update(chunk)
    return h.hexdigest()


_PAGE_SPLIT_RE = re.compile(r"^===\s*第\s*(\d+)\s*页\s*===\s*$", re.MULTILINE)


def split_extracted_pages(raw_text: str) -> list[tuple[int, str]]:
    """Parses `index/text/<id>.txt` (`=== 第 N 页 ===` blocks) into `(page_num, text)`."""
    matches = list(_PAGE_SPLIT_RE.finditer(raw_text))
    if not matches:
        clean = raw_text.strip()
        return [(1, clean)] if clean else []
    pages: list[tuple[int, str]] = []
    for idx, m in enumerate(matches):
        page_num = int(m.group(1))
        start = m.end()
        end = matches[idx + 1].start() if idx + 1 < len(matches) else len(raw_text)
        body = raw_text[start:end].strip()
        pages.append((page_num, body))
    return pages


class PaperBaseDB:
    """Thread-safe SQLite WAL database backed by a single serialized writer lock
    and per-thread read/write connections."""

    def __init__(self, db_path: pathlib.Path, library_root: pathlib.Path) -> None:
        self.db_path = db_path
        self.library_root = library_root
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.library_root.mkdir(parents=True, exist_ok=True)
        (self.library_root / "papers").mkdir(parents=True, exist_ok=True)
        (self.library_root / "index" / "text").mkdir(parents=True, exist_ok=True)
        (self.library_root / "index" / "inbox" / "done").mkdir(parents=True, exist_ok=True)
        self._write_lock = threading.RLock()
        self._local = threading.local()
        self._fts_tokenizer = "trigram"
        self._listeners: list[Any] = []
        self._agent_listeners: list[Any] = []
        self._listeners_lock = threading.Lock()
        self._init_schema()

    def add_change_listener(self, cb: Any) -> None:
        with self._listeners_lock:
            self._listeners.append(cb)

    def remove_change_listener(self, cb: Any) -> None:
        with self._listeners_lock:
            if cb in self._listeners:
                self._listeners.remove(cb)

    def add_agent_listener(self, cb: Any) -> None:
        with self._listeners_lock:
            self._agent_listeners.append(cb)

    def remove_agent_listener(self, cb: Any) -> None:
        with self._listeners_lock:
            if cb in self._agent_listeners:
                self._agent_listeners.remove(cb)

    def _notify_listeners(self, seq: int) -> None:
        with self._listeners_lock:
            targets = list(self._listeners)
        for cb in targets:
            try:
                cb(seq)
            except Exception:
                pass

    def _notify_agent_listeners(self, payload: dict[str, Any]) -> None:
        with self._listeners_lock:
            targets = list(self._agent_listeners)
        for cb in targets:
            try:
                cb(payload)
            except Exception:
                pass

    def _conn(self) -> sqlite3.Connection:
        conn: sqlite3.Connection | None = getattr(self._local, "conn", None)
        if conn is None:
            conn = sqlite3.connect(
                str(self.db_path),
                timeout=30.0,
                check_same_thread=False,
            )
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA synchronous=NORMAL;")
            conn.execute("PRAGMA foreign_keys=ON;")
            conn.execute("PRAGMA temp_store=MEMORY;")
            conn.execute("PRAGMA cache_size=-32000;")
            self._local.conn = conn
        return conn

    def close_thread_conn(self) -> None:
        conn: sqlite3.Connection | None = getattr(self._local, "conn", None)
        if conn is not None:
            conn.close()
            self._local.conn = None

    def _init_schema(self) -> None:
        with self._write_lock:
            conn = self._conn()
            # Probe FTS5 trigram support (SQLite 3.34+); fall back to unicode61.
            try:
                conn.execute(
                    "CREATE VIRTUAL TABLE IF NOT EXISTS _fts_probe USING fts5(x, tokenize='trigram');"
                )
                conn.execute("DROP TABLE IF EXISTS _fts_probe;")
                self._fts_tokenizer = "trigram"
            except sqlite3.OperationalError:
                self._fts_tokenizer = "unicode61"

            tok = self._fts_tokenizer
            conn.executescript(
                f"""
                CREATE TABLE IF NOT EXISTS meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS collections (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    color INTEGER NOT NULL DEFAULT 0,
                    note TEXT NOT NULL DEFAULT '',
                    updated_at TEXT NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 1
                );

                CREATE TABLE IF NOT EXISTS papers (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    authors_json TEXT NOT NULL DEFAULT '[]',
                    year INTEGER,
                    venue TEXT NOT NULL DEFAULT '',
                    kind TEXT NOT NULL DEFAULT 'article',
                    doi TEXT NOT NULL DEFAULT '',
                    arxiv TEXT NOT NULL DEFAULT '',
                    volume TEXT NOT NULL DEFAULT '',
                    issue TEXT NOT NULL DEFAULT '',
                    pages_range TEXT NOT NULL DEFAULT '',
                    abstract TEXT NOT NULL DEFAULT '',
                    summary TEXT NOT NULL DEFAULT '',
                    note TEXT NOT NULL DEFAULT '',
                    tags_json TEXT NOT NULL DEFAULT '[]',
                    collections_json TEXT NOT NULL DEFAULT '[]',
                    starred INTEGER NOT NULL DEFAULT 0,
                    reading TEXT NOT NULL DEFAULT 'unread',
                    progress REAL NOT NULL DEFAULT 0.0,
                    last_page INTEGER NOT NULL DEFAULT 1,
                    last_spot REAL NOT NULL DEFAULT 0.0,
                    pages INTEGER NOT NULL DEFAULT 0,
                    file_rel TEXT NOT NULL DEFAULT '',
                    bytes INTEGER NOT NULL DEFAULT 0,
                    sha256 TEXT NOT NULL DEFAULT '',
                    duplicate_of TEXT NOT NULL DEFAULT '',
                    mentions_json TEXT NOT NULL DEFAULT '[]',
                    state TEXT NOT NULL DEFAULT 'waiting',
                    state_note TEXT NOT NULL DEFAULT '',
                    added_at TEXT NOT NULL,
                    opened_at TEXT,
                    updated_at TEXT NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 1
                );

                CREATE TABLE IF NOT EXISTS paper_pages (
                    paper_id TEXT NOT NULL,
                    page_num INTEGER NOT NULL,
                    char_count INTEGER NOT NULL DEFAULT 0,
                    sha256 TEXT NOT NULL DEFAULT '',
                    text TEXT NOT NULL,
                    PRIMARY KEY (paper_id, page_num)
                );

                CREATE VIRTUAL TABLE IF NOT EXISTS paper_pages_fts USING fts5(
                    paper_id UNINDEXED,
                    page_num UNINDEXED,
                    text,
                    tokenize='{tok}'
                );

                CREATE TABLE IF NOT EXISTS knowledge_items (
                    id TEXT PRIMARY KEY,
                    paper_id TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    text TEXT NOT NULL,
                    quote TEXT NOT NULL,
                    page INTEGER NOT NULL DEFAULT 1,
                    section TEXT NOT NULL DEFAULT '',
                    concepts_json TEXT NOT NULL DEFAULT '[]',
                    updated_at TEXT NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 1
                );
                CREATE INDEX IF NOT EXISTS idx_knowledge_paper ON knowledge_items(paper_id, deleted);

                CREATE VIRTUAL TABLE IF NOT EXISTS knowledge_fts USING fts5(
                    item_id UNINDEXED,
                    paper_id UNINDEXED,
                    text,
                    quote,
                    section,
                    tokenize='{tok}'
                );

                CREATE TABLE IF NOT EXISTS concepts (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    english TEXT NOT NULL DEFAULT '',
                    definition TEXT NOT NULL DEFAULT '',
                    aliases_json TEXT NOT NULL DEFAULT '[]',
                    updated_at TEXT NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1
                );

                CREATE TABLE IF NOT EXISTS concept_links (
                    from_id TEXT NOT NULL,
                    to_id TEXT NOT NULL,
                    label TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1,
                    PRIMARY KEY (from_id, to_id, label)
                );

                CREATE TABLE IF NOT EXISTS claims (
                    id TEXT PRIMARY KEY,
                    text TEXT NOT NULL,
                    topic TEXT NOT NULL DEFAULT '',
                    evidence_json TEXT NOT NULL DEFAULT '[]',
                    updated_at TEXT NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1
                );

                CREATE TABLE IF NOT EXISTS paper_ties (
                    from_id TEXT NOT NULL,
                    to_id TEXT NOT NULL,
                    note TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    revision INTEGER NOT NULL DEFAULT 1,
                    PRIMARY KEY (from_id, to_id)
                );

                CREATE TABLE IF NOT EXISTS highlights (
                    id TEXT PRIMARY KEY,
                    paper_id TEXT NOT NULL,
                    page INTEGER NOT NULL DEFAULT 1,
                    quote TEXT NOT NULL,
                    at_offset INTEGER,
                    color INTEGER NOT NULL DEFAULT 0,
                    note TEXT NOT NULL DEFAULT '',
                    source TEXT NOT NULL DEFAULT 'paperbase',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 1
                );
                CREATE INDEX IF NOT EXISTS idx_highlights_paper ON highlights(paper_id, deleted);

                CREATE TABLE IF NOT EXISTS qa_records (
                    id TEXT PRIMARY KEY,
                    paper_id TEXT NOT NULL,
                    question TEXT NOT NULL,
                    answer TEXT NOT NULL,
                    passages_json TEXT NOT NULL DEFAULT '[]',
                    actor TEXT NOT NULL DEFAULT 'local',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 1
                );
                CREATE INDEX IF NOT EXISTS idx_qa_paper ON qa_records(paper_id, deleted, created_at);

                CREATE TABLE IF NOT EXISTS reviews (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    manuscript_id TEXT NOT NULL,
                    agent TEXT NOT NULL DEFAULT '',
                    scope_json TEXT NOT NULL DEFAULT '[]',
                    checks_json TEXT NOT NULL DEFAULT '[]',
                    status TEXT NOT NULL DEFAULT 'done',
                    step INTEGER NOT NULL DEFAULT 0,
                    findings_json TEXT NOT NULL DEFAULT '[]',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    revision INTEGER NOT NULL DEFAULT 1
                );

                CREATE TABLE IF NOT EXISTS notebook (
                    id TEXT PRIMARY KEY,
                    revision TEXT NOT NULL,
                    seq INTEGER NOT NULL UNIQUE,
                    data_json TEXT
                );

                CREATE TABLE IF NOT EXISTS agent_workers (
                    worker_id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    hostname TEXT NOT NULL DEFAULT '',
                    agent_kind TEXT NOT NULL DEFAULT 'codex',
                    codex_version TEXT NOT NULL DEFAULT '',
                    models_json TEXT NOT NULL DEFAULT '[]',
                    default_model TEXT NOT NULL DEFAULT '',
                    default_effort TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT 'idle',
                    current_job_id TEXT NOT NULL DEFAULT '',
                    last_seen_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS analysis_jobs (
                    id TEXT PRIMARY KEY,
                    paper_ids_json TEXT NOT NULL DEFAULT '[]',
                    paper_titles_json TEXT NOT NULL DEFAULT '[]',
                    mode TEXT NOT NULL DEFAULT 'deep_full',
                    model TEXT NOT NULL DEFAULT '',
                    effort TEXT NOT NULL DEFAULT '',
                    prompt_template TEXT NOT NULL DEFAULT '',
                    extra_instructions TEXT NOT NULL DEFAULT '',
                    summary_spec TEXT NOT NULL DEFAULT '',
                    rendered_prompt TEXT NOT NULL DEFAULT '',
                    status TEXT NOT NULL DEFAULT 'queued',
                    cancel_requested INTEGER NOT NULL DEFAULT 0,
                    progress_phase TEXT NOT NULL DEFAULT '',
                    log_tail TEXT NOT NULL DEFAULT '',
                    result_summary TEXT NOT NULL DEFAULT '',
                    error TEXT NOT NULL DEFAULT '',
                    worker_id TEXT NOT NULL DEFAULT '',
                    worker_name TEXT NOT NULL DEFAULT '',
                    requested_by TEXT NOT NULL DEFAULT '',
                    codex_thread_id TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL,
                    started_at TEXT NOT NULL DEFAULT '',
                    finished_at TEXT NOT NULL DEFAULT '',
                    updated_at TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_analysis_jobs_status ON analysis_jobs(status, created_at);
                CREATE INDEX IF NOT EXISTS idx_analysis_jobs_created ON analysis_jobs(created_at DESC);

                CREATE TABLE IF NOT EXISTS paper_history (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    paper_id TEXT NOT NULL DEFAULT '',
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    action TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    actor TEXT NOT NULL DEFAULT 'system',
                    payload_json TEXT NOT NULL DEFAULT '{{}}',
                    created_at TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_history_paper ON paper_history(paper_id, seq DESC);
                CREATE INDEX IF NOT EXISTS idx_history_entity ON paper_history(entity_type, seq);
                """
            )
            conn.commit()

    def latest_seq(self) -> int:
        row = self._conn().execute("SELECT COALESCE(MAX(seq), 0) AS s FROM paper_history").fetchone()
        return int(row["s"]) if row else 0

    def _record_event(
        self,
        conn: sqlite3.Connection,
        *,
        paper_id: str,
        entity_type: str,
        entity_id: str,
        action: str,
        summary: str,
        actor: str = "nas",
        payload: dict[str, Any] | None = None,
        ts: str | None = None,
    ) -> int:
        cur = conn.execute(
            """
            INSERT INTO paper_history (
                paper_id, entity_type, entity_id, action, summary, actor, payload_json, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                paper_id,
                entity_type,
                entity_id,
                action,
                summary,
                actor,
                json.dumps(payload or {}, ensure_ascii=False),
                ts or now_iso(),
            ),
        )
        return int(cur.lastrowid or 0)

    def pdf_path_for(self, file_rel: str) -> pathlib.Path | None:
        if not file_rel or file_rel.startswith("asset:"):
            return None
        candidate = pathlib.Path(file_rel)
        if not candidate.is_absolute():
            candidate = (self.library_root / file_rel.replace("\\", "/")).resolve()
        return candidate

    def bootstrap_from_library(self) -> dict[str, int]:
        """Imports existing `library.json`, `index/knowledge.json`, `index/qa_history.json`,
        `papers/*.pdf` (computing missing SHA-256 digests), and `index/text/*.txt`
        into SQLite if the database is empty or files were updated on disk."""
        with self._write_lock:
            conn = self._conn()
            already = conn.execute("SELECT value FROM meta WHERE key='bootstrapped'").fetchone()
            if already and already["value"] == "1":
                return self.stats()

            ts = now_iso()
            lib_file = self.library_root / "library.json"
            know_file = self.library_root / "index" / "knowledge.json"
            qa_file = self.library_root / "index" / "qa_history.json"

            papers_imported = 0
            pdfs_hashed = 0
            pages_indexed = 0
            items_imported = 0

            if lib_file.is_file():
                lib_data = json.loads(lib_file.read_text(encoding="utf-8"))
                for col in lib_data.get("collections", []):
                    if col.get("demo"):
                        continue
                    cid = str(col.get("id", "")).strip()
                    if not cid:
                        continue
                    rev = self._record_event(
                        conn,
                        paper_id="",
                        entity_type="collection",
                        entity_id=cid,
                        action="import",
                        summary=f"导入合集「{col.get('name', cid)}」",
                        actor="migration",
                        ts=ts,
                    )
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO collections (id, name, color, note, updated_at, deleted, revision)
                        VALUES (?, ?, ?, ?, ?, 0, ?)
                        """,
                        (
                            cid,
                            str(col.get("name", "")),
                            int(col.get("color", 0)),
                            str(col.get("note", "")),
                            ts,
                            rev,
                        ),
                    )

                for p in lib_data.get("papers", []):
                    if p.get("demo"):
                        continue
                    pid = str(p.get("id", "")).strip()
                    if not pid:
                        continue
                    file_rel = str(p.get("file", "")).replace("\\", "/")
                    digest = str(p.get("digest", "")).strip()
                    size_bytes = int(p.get("bytes", 0) or 0)
                    pdf_path = self.pdf_path_for(file_rel)
                    if pdf_path and pdf_path.is_file():
                        actual_size = pdf_path.stat().st_size
                        if not digest or size_bytes != actual_size:
                            digest = sha256_file(pdf_path)
                            pdfs_hashed += 1
                        size_bytes = actual_size

                    # Index per-page extracted text if available
                    txt_path = self.library_root / "index" / "text" / f"{pid}.txt"
                    page_count = int(p.get("pages", 0) or 0)
                    if txt_path.is_file():
                        raw_txt = txt_path.read_text(encoding="utf-8", errors="replace")
                        parsed_pages = split_extracted_pages(raw_txt)
                        if parsed_pages and page_count <= 0:
                            page_count = len(parsed_pages)
                        conn.execute("DELETE FROM paper_pages WHERE paper_id=?", (pid,))
                        conn.execute("DELETE FROM paper_pages_fts WHERE paper_id=?", (pid,))
                        for pnum, pbody in parsed_pages:
                            psha = hashlib.sha256(pbody.encode("utf-8")).hexdigest()
                            conn.execute(
                                """
                                INSERT OR REPLACE INTO paper_pages (paper_id, page_num, char_count, sha256, text)
                                VALUES (?, ?, ?, ?, ?)
                                """,
                                (pid, pnum, len(pbody), psha, pbody),
                            )
                            conn.execute(
                                "INSERT INTO paper_pages_fts (paper_id, page_num, text) VALUES (?, ?, ?)",
                                (pid, pnum, pbody),
                            )
                            pages_indexed += 1

                    added_at = str(p.get("addedAt") or ts)
                    rev = self._record_event(
                        conn,
                        paper_id=pid,
                        entity_type="paper",
                        entity_id=pid,
                        action="import",
                        summary=f"迁入文献《{p.get('title', pid)}》（{page_count} 页）",
                        actor="migration",
                        ts=added_at,
                    )
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO papers (
                            id, title, authors_json, year, venue, kind, doi, arxiv,
                            volume, issue, pages_range, abstract, summary, note,
                            tags_json, collections_json, starred, reading, progress,
                            last_page, last_spot, pages, file_rel, bytes, sha256,
                            duplicate_of, mentions_json, state, state_note,
                            added_at, opened_at, updated_at, deleted, revision
                        ) VALUES (
                            ?, ?, ?, ?, ?, ?, ?, ?,
                            ?, ?, ?, ?, ?, ?,
                            ?, ?, ?, ?, ?,
                            ?, ?, ?, ?, ?, ?,
                            ?, ?, ?, ?,
                            ?, ?, ?, 0, ?
                        )
                        """,
                        (
                            pid,
                            str(p.get("title", "")),
                            json.dumps(p.get("authors", []), ensure_ascii=False),
                            int(p["year"]) if p.get("year") is not None else None,
                            str(p.get("venue", "")),
                            str(p.get("kind", "article")),
                            str(p.get("doi", "")),
                            str(p.get("arxiv", "")),
                            str(p.get("volume", "")),
                            str(p.get("issue", "")),
                            str(p.get("pagesRange", "")),
                            str(p.get("abstract", "")),
                            str(p.get("summary", "")),
                            str(p.get("note", "")),
                            json.dumps(p.get("tags", []), ensure_ascii=False),
                            json.dumps(p.get("collections", []), ensure_ascii=False),
                            1 if p.get("starred") else 0,
                            str(p.get("reading", "unread")),
                            float(p.get("progress", 0.0) or 0.0),
                            int(p.get("lastPage", 1) or 1),
                            float(p.get("lastSpot", 0.0) or 0.0),
                            page_count,
                            file_rel,
                            size_bytes,
                            digest,
                            str(p.get("duplicateOf", "")),
                            json.dumps(p.get("mentions", []), ensure_ascii=False),
                            str(p.get("state", "waiting")),
                            str(p.get("stateNote", "")),
                            added_at,
                            p.get("openedAt"),
                            ts,
                            rev,
                        ),
                    )
                    papers_imported += 1

                for h in lib_data.get("highlights", []):
                    if h.get("demo"):
                        continue
                    hid = str(h.get("id", "")).strip()
                    pid = str(h.get("paperId", "")).strip()
                    if not hid or not pid:
                        continue
                    created = str(h.get("createdAt") or ts)
                    source = "lumina" if hid.startswith("lumina-") else "paperbase"
                    rev = self._record_event(
                        conn,
                        paper_id=pid,
                        entity_type="highlight",
                        entity_id=hid,
                        action="annotate",
                        summary=f"第 {h.get('page', 1)} 页批注：{str(h.get('note') or h.get('quote', ''))[:48]}",
                        actor=source,
                        ts=created,
                    )
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO highlights (
                            id, paper_id, page, quote, at_offset, color, note,
                            source, created_at, updated_at, deleted, revision
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                        """,
                        (
                            hid,
                            pid,
                            int(h.get("page", 1) or 1),
                            str(h.get("quote", "")),
                            int(h["at"]) if h.get("at") is not None else None,
                            int(h.get("color", 0) or 0),
                            str(h.get("note", "")),
                            source,
                            created,
                            ts,
                            rev,
                        ),
                    )

                for r in lib_data.get("reviews", []):
                    if r.get("demo"):
                        continue
                    rid = str(r.get("id", "")).strip()
                    if not rid:
                        continue
                    created = str(r.get("createdAt") or ts)
                    ms_id = str(r.get("manuscriptId", ""))
                    rev = self._record_event(
                        conn,
                        paper_id=ms_id,
                        entity_type="review",
                        entity_id=rid,
                        action="create",
                        summary=f"审阅报告：{r.get('title', rid)}",
                        actor=str(r.get("agent") or "migration"),
                        ts=created,
                    )
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO reviews (
                            id, title, manuscript_id, agent, scope_json, checks_json,
                            status, step, findings_json, created_at, updated_at, deleted, revision
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                        """,
                        (
                            rid,
                            str(r.get("title", "")),
                            ms_id,
                            str(r.get("agent", "")),
                            json.dumps(r.get("scope", []), ensure_ascii=False),
                            json.dumps(r.get("checks", []), ensure_ascii=False),
                            str(r.get("status", "done")),
                            int(r.get("step", 0) or 0),
                            json.dumps(r.get("findings", []), ensure_ascii=False),
                            created,
                            ts,
                            rev,
                        ),
                    )

            if know_file.is_file():
                kdata = json.loads(know_file.read_text(encoding="utf-8"))
                items_by_paper: dict[str, int] = {}
                for item in kdata.get("items", []):
                    iid = str(item.get("id", "")).strip()
                    pid = str(item.get("paperId", "")).strip()
                    if not iid or not pid:
                        continue
                    items_by_paper[pid] = items_by_paper.get(pid, 0) + 1
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO knowledge_items (
                            id, paper_id, kind, text, quote, page, section,
                            concepts_json, updated_at, deleted, revision
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 1)
                        """,
                        (
                            iid,
                            pid,
                            str(item.get("kind", "result")),
                            str(item.get("text", "")),
                            str(item.get("quote", "")),
                            int(item.get("page", 1) or 1),
                            str(item.get("section", "")),
                            json.dumps(item.get("concepts", []), ensure_ascii=False),
                            ts,
                        ),
                    )
                    conn.execute(
                        "INSERT INTO knowledge_fts (item_id, paper_id, text, quote, section) VALUES (?, ?, ?, ?, ?)",
                        (
                            iid,
                            pid,
                            str(item.get("text", "")),
                            str(item.get("quote", "")),
                            str(item.get("section", "")),
                        ),
                    )
                    items_imported += 1

                for pid, cnt in items_by_paper.items():
                    self._record_event(
                        conn,
                        paper_id=pid,
                        entity_type="knowledge",
                        entity_id=pid,
                        action="index",
                        summary=f"已建立 {cnt} 条原文锚定知识点索引",
                        actor="migration",
                        ts=ts,
                    )

                for c in kdata.get("concepts", []):
                    cid = str(c.get("id", "")).strip()
                    if not cid:
                        continue
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO concepts (id, name, english, definition, aliases_json, updated_at, revision)
                        VALUES (?, ?, ?, ?, ?, ?, 1)
                        """,
                        (
                            cid,
                            str(c.get("name", "")),
                            str(c.get("english", "")),
                            str(c.get("definition", "")),
                            json.dumps(c.get("aliases", []), ensure_ascii=False),
                            ts,
                        ),
                    )

                for link in kdata.get("links", []):
                    f_id = str(link.get("from", "")).strip()
                    t_id = str(link.get("to", "")).strip()
                    lbl = str(link.get("label", "")).strip()
                    if f_id and t_id and lbl:
                        conn.execute(
                            """
                            INSERT OR REPLACE INTO concept_links (from_id, to_id, label, updated_at, revision)
                            VALUES (?, ?, ?, ?, 1)
                            """,
                            (f_id, t_id, lbl, ts),
                        )

                for cl in kdata.get("claims", []):
                    clid = str(cl.get("id", "")).strip()
                    if not clid:
                        continue
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO claims (id, text, topic, evidence_json, updated_at, revision)
                        VALUES (?, ?, ?, ?, ?, 1)
                        """,
                        (
                            clid,
                            str(cl.get("text", "")),
                            str(cl.get("topic", "")),
                            json.dumps(cl.get("evidence", []), ensure_ascii=False),
                            ts,
                        ),
                    )

                for tie in kdata.get("ties", []):
                    f_id = str(tie.get("from", "")).strip()
                    t_id = str(tie.get("to", "")).strip()
                    if f_id and t_id:
                        conn.execute(
                            """
                            INSERT OR REPLACE INTO paper_ties (from_id, to_id, note, updated_at, revision)
                            VALUES (?, ?, ?, ?, 1)
                            """,
                            (f_id, t_id, str(tie.get("note", "")), ts),
                        )

            if qa_file.is_file():
                try:
                    qdata = json.loads(qa_file.read_text(encoding="utf-8"))
                    for q in qdata.get("records", []):
                        qid = str(q.get("id", "")).strip()
                        pid = str(q.get("paperId", "")).strip()
                        if not qid or not pid:
                            continue
                        created = str(q.get("createdAt") or ts)
                        rev = self._record_event(
                            conn,
                            paper_id=pid,
                            entity_type="qa",
                            entity_id=qid,
                            action="ask",
                            summary=f"问答：{str(q.get('question', ''))[:48]}",
                            actor=str(q.get("actor", "user")),
                            ts=created,
                        )
                        conn.execute(
                            """
                            INSERT OR REPLACE INTO qa_records (
                                id, paper_id, question, answer, passages_json,
                                actor, created_at, updated_at, deleted, revision
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                            """,
                            (
                                qid,
                                pid,
                                str(q.get("question", "")),
                                str(q.get("answer", "")),
                                json.dumps(q.get("passages", []), ensure_ascii=False),
                                str(q.get("actor", "user")),
                                created,
                                ts,
                                rev,
                            ),
                        )
                except Exception:
                    pass

            conn.execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('bootstrapped', '1')")
            conn.commit()
            if pdfs_hashed > 0:
                self._export_library_json(conn)
            return self.stats()

    def stats(self) -> dict[str, int]:
        conn = self._conn()
        def count(sql: str) -> int:
            row = conn.execute(sql).fetchone()
            return int(row[0]) if row else 0

        return {
            "latest_seq": self.latest_seq(),
            "papers": count("SELECT COUNT(*) FROM papers WHERE deleted=0"),
            "pdfs": count("SELECT COUNT(*) FROM papers WHERE deleted=0 AND file_rel != '' AND bytes > 0"),
            "pages_indexed": count("SELECT COUNT(*) FROM paper_pages"),
            "collections": count("SELECT COUNT(*) FROM collections WHERE deleted=0"),
            "knowledge_items": count("SELECT COUNT(*) FROM knowledge_items WHERE deleted=0"),
            "concepts": count("SELECT COUNT(*) FROM concepts"),
            "claims": count("SELECT COUNT(*) FROM claims"),
            "highlights": count("SELECT COUNT(*) FROM highlights WHERE deleted=0"),
            "qa_records": count("SELECT COUNT(*) FROM qa_records WHERE deleted=0"),
            "reviews": count("SELECT COUNT(*) FROM reviews WHERE deleted=0"),
            "notebook_seq": count("SELECT COALESCE(MAX(seq),0) FROM notebook"),
            "history_events": count("SELECT COUNT(*) FROM paper_history"),
            "queued_jobs": count("SELECT COUNT(*) FROM analysis_jobs WHERE status='queued'"),
            "running_jobs": count("SELECT COUNT(*) FROM analysis_jobs WHERE status='running'"),
        }

    # ------------------------------------------------------------------ serialization

    @staticmethod
    def _paper_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
        out: dict[str, Any] = {
            "id": row["id"],
            "title": row["title"],
            "authors": json.loads(row["authors_json"]),
            "venue": row["venue"],
            "kind": row["kind"],
            "doi": row["doi"],
            "arxiv": row["arxiv"],
            "volume": row["volume"],
            "issue": row["issue"],
            "pagesRange": row["pages_range"],
            "abstract": row["abstract"],
            "summary": row["summary"],
            "note": row["note"],
            "tags": json.loads(row["tags_json"]),
            "collections": json.loads(row["collections_json"]),
            "starred": bool(row["starred"]),
            "reading": row["reading"],
            "progress": row["progress"],
            "lastPage": row["last_page"],
            "lastSpot": row["last_spot"],
            "pages": row["pages"],
            "file": row["file_rel"],
            "bytes": row["bytes"],
            "digest": row["sha256"],
            "duplicateOf": row["duplicate_of"],
            "mentions": json.loads(row["mentions_json"]),
            "state": row["state"],
            "stateNote": row["state_note"],
            "addedAt": row["added_at"],
            "updatedAt": row["updated_at"],
            "revision": row["revision"],
        }
        if row["year"] is not None:
            out["year"] = row["year"]
        if row["opened_at"]:
            out["openedAt"] = row["opened_at"]
        return out

    @staticmethod
    def _highlight_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
        out: dict[str, Any] = {
            "id": row["id"],
            "paperId": row["paper_id"],
            "page": row["page"],
            "quote": row["quote"],
            "color": row["color"],
            "note": row["note"],
            "source": row["source"],
            "createdAt": row["created_at"],
            "updatedAt": row["updated_at"],
            "revision": row["revision"],
            "demo": False,
        }
        if row["at_offset"] is not None:
            out["at"] = row["at_offset"]
        return out

    @staticmethod
    def _qa_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"],
            "paperId": row["paper_id"],
            "question": row["question"],
            "answer": row["answer"],
            "passages": json.loads(row["passages_json"]),
            "actor": row["actor"],
            "createdAt": row["created_at"],
            "updatedAt": row["updated_at"],
            "revision": row["revision"],
        }

    @staticmethod
    def _review_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"],
            "title": row["title"],
            "manuscriptId": row["manuscript_id"],
            "agent": row["agent"],
            "scope": json.loads(row["scope_json"]),
            "checks": json.loads(row["checks_json"]),
            "status": row["status"],
            "step": row["step"],
            "findings": json.loads(row["findings_json"]),
            "createdAt": row["created_at"],
            "updatedAt": row["updated_at"],
            "revision": row["revision"],
            "demo": False,
        }

    @staticmethod
    def _item_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"],
            "paperId": row["paper_id"],
            "kind": row["kind"],
            "text": row["text"],
            "quote": row["quote"],
            "page": row["page"],
            "section": row["section"],
            "concepts": json.loads(row["concepts_json"]),
        }

    @staticmethod
    def _history_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "seq": row["seq"],
            "paperId": row["paper_id"],
            "entityType": row["entity_type"],
            "entityId": row["entity_id"],
            "action": row["action"],
            "summary": row["summary"],
            "actor": row["actor"],
            "createdAt": row["created_at"],
        }

    # ------------------------------------------------------------------ streaming & sync reads

    def iter_bootstrap_ndjson(self):
        """Yields progressive NDJSON lines so clients stream library metadata,
        annotations, Q&A records, and knowledge items without buffering one giant payload."""
        conn = self._conn()
        seq = self.latest_seq()
        cols = [
            {
                "id": r["id"],
                "name": r["name"],
                "color": r["color"],
                "note": r["note"],
                "demo": False,
            }
            for r in conn.execute("SELECT * FROM collections WHERE deleted=0 ORDER BY rowid")
        ]
        yield json.dumps({"type": "header", "seq": seq, "collections": cols}, ensure_ascii=False) + "\n"

        for r in conn.execute("SELECT * FROM papers WHERE deleted=0 ORDER BY added_at DESC"):
            yield json.dumps({"type": "paper", "data": self._paper_row_to_dict(r)}, ensure_ascii=False) + "\n"

        for r in conn.execute("SELECT * FROM highlights WHERE deleted=0 ORDER BY created_at"):
            yield json.dumps({"type": "highlight", "data": self._highlight_row_to_dict(r)}, ensure_ascii=False) + "\n"

        for r in conn.execute("SELECT * FROM qa_records WHERE deleted=0 ORDER BY created_at"):
            yield json.dumps({"type": "qa", "data": self._qa_row_to_dict(r)}, ensure_ascii=False) + "\n"

        for r in conn.execute("SELECT * FROM reviews WHERE deleted=0 ORDER BY created_at DESC"):
            yield json.dumps({"type": "review", "data": self._review_row_to_dict(r)}, ensure_ascii=False) + "\n"

        for r in conn.execute("SELECT * FROM concepts ORDER BY id"):
            yield json.dumps(
                {
                    "type": "concept",
                    "data": {
                        "id": r["id"],
                        "name": r["name"],
                        "english": r["english"],
                        "definition": r["definition"],
                        "aliases": json.loads(r["aliases_json"]),
                    },
                },
                ensure_ascii=False,
            ) + "\n"

        for r in conn.execute("SELECT * FROM concept_links"):
            yield json.dumps(
                {"type": "link", "data": {"from": r["from_id"], "to": r["to_id"], "label": r["label"]}},
                ensure_ascii=False,
            ) + "\n"

        for r in conn.execute("SELECT * FROM claims ORDER BY id"):
            yield json.dumps(
                {
                    "type": "claim",
                    "data": {
                        "id": r["id"],
                        "text": r["text"],
                        "topic": r["topic"],
                        "evidence": json.loads(r["evidence_json"]),
                    },
                },
                ensure_ascii=False,
            ) + "\n"

        for r in conn.execute("SELECT * FROM paper_ties"):
            yield json.dumps(
                {"type": "tie", "data": {"from": r["from_id"], "to": r["to_id"], "note": r["note"]}},
                ensure_ascii=False,
            ) + "\n"

        for r in conn.execute("SELECT * FROM knowledge_items WHERE deleted=0 ORDER BY id"):
            yield json.dumps({"type": "item", "data": self._item_row_to_dict(r)}, ensure_ascii=False) + "\n"

        yield json.dumps({"type": "done", "seq": seq}, ensure_ascii=False) + "\n"

    def changes_since(self, since_seq: int, limit: int = 300) -> dict[str, Any]:
        """Returns compact incremental delta changes strictly after `since_seq`."""
        conn = self._conn()
        latest = self.latest_seq()
        if since_seq >= latest:
            return {
                "since": since_seq,
                "cursor": latest,
                "has_more": False,
                "papers": [],
                "deleted_papers": [],
                "collections": [],
                "deleted_collections": [],
                "highlights": [],
                "deleted_highlights": [],
                "qa_records": [],
                "deleted_qa_records": [],
                "reviews": [],
                "deleted_reviews": [],
                "knowledge_changed_papers": [],
                "knowledge_bundle": None,
                "history": [],
            }

        events = conn.execute(
            "SELECT * FROM paper_history WHERE seq > ? ORDER BY seq ASC LIMIT ?",
            (since_seq, max(1, min(limit, 1000))),
        ).fetchall()
        if not events:
            return {
                "since": since_seq,
                "cursor": latest,
                "has_more": False,
                "papers": [],
                "deleted_papers": [],
                "collections": [],
                "deleted_collections": [],
                "highlights": [],
                "deleted_highlights": [],
                "qa_records": [],
                "deleted_qa_records": [],
                "reviews": [],
                "deleted_reviews": [],
                "knowledge_changed_papers": [],
                "knowledge_bundle": None,
                "history": [],
            }

        cursor = int(events[-1]["seq"])
        has_more = cursor < latest

        paper_ids: set[str] = set()
        col_ids: set[str] = set()
        hl_ids: set[str] = set()
        qa_ids: set[str] = set()
        rev_ids: set[str] = set()
        know_papers: set[str] = set()

        for ev in events:
            et = ev["entity_type"]
            eid = ev["entity_id"]
            if et in ("paper", "pdf"):
                paper_ids.add(eid)
            elif et == "collection":
                col_ids.add(eid)
            elif et == "highlight":
                hl_ids.add(eid)
            elif et == "qa":
                qa_ids.add(eid)
            elif et == "review":
                rev_ids.add(eid)
            elif et == "knowledge":
                know_papers.add(ev["paper_id"] or eid)
                if ev["paper_id"]:
                    paper_ids.add(ev["paper_id"])
            elif et == "agent_job":
                if ev["paper_id"]:
                    paper_ids.add(ev["paper_id"])

        papers_up, papers_del = [], []
        for pid in paper_ids:
            row = conn.execute("SELECT * FROM papers WHERE id=?", (pid,)).fetchone()
            if row:
                if row["deleted"]:
                    papers_del.append(pid)
                else:
                    papers_up.append(self._paper_row_to_dict(row))

        cols_up, cols_del = [], []
        for cid in col_ids:
            row = conn.execute("SELECT * FROM collections WHERE id=?", (cid,)).fetchone()
            if row:
                if row["deleted"]:
                    cols_del.append(cid)
                else:
                    cols_up.append(
                        {"id": row["id"], "name": row["name"], "color": row["color"], "note": row["note"], "demo": False}
                    )

        hl_up, hl_del = [], []
        for hid in hl_ids:
            row = conn.execute("SELECT * FROM highlights WHERE id=?", (hid,)).fetchone()
            if row:
                if row["deleted"]:
                    hl_del.append(hid)
                else:
                    hl_up.append(self._highlight_row_to_dict(row))

        qa_up, qa_del = [], []
        for qid in qa_ids:
            row = conn.execute("SELECT * FROM qa_records WHERE id=?", (qid,)).fetchone()
            if row:
                if row["deleted"]:
                    qa_del.append(qid)
                else:
                    qa_up.append(self._qa_row_to_dict(row))

        rev_up, rev_del = [], []
        for rid in rev_ids:
            row = conn.execute("SELECT * FROM reviews WHERE id=?", (rid,)).fetchone()
            if row:
                if row["deleted"]:
                    rev_del.append(rid)
                else:
                    rev_up.append(self._review_row_to_dict(row))

        knowledge_bundle = None
        if know_papers:
            knowledge_bundle = self._read_knowledge_dict(conn)

        return {
            "since": since_seq,
            "cursor": cursor,
            "has_more": has_more,
            "papers": papers_up,
            "deleted_papers": papers_del,
            "collections": cols_up,
            "deleted_collections": cols_del,
            "highlights": hl_up,
            "deleted_highlights": hl_del,
            "qa_records": qa_up,
            "deleted_qa_records": qa_del,
            "reviews": rev_up,
            "deleted_reviews": rev_del,
            "knowledge_changed_papers": sorted(know_papers),
            "knowledge_bundle": knowledge_bundle,
            "history": [self._history_row_to_dict(ev) for ev in events],
        }

    # ------------------------------------------------------------------ per-paper dossier, pages, search, Q&A & history

    def get_paper_row(self, paper_id: str) -> sqlite3.Row | None:
        return self._conn().execute(
            "SELECT * FROM papers WHERE id=? AND deleted=0", (paper_id,)
        ).fetchone()

    def get_paper_dossier(self, paper_id: str) -> dict[str, Any] | None:
        conn = self._conn()
        prow = conn.execute("SELECT * FROM papers WHERE id=? AND deleted=0", (paper_id,)).fetchone()
        if not prow:
            return None
        items = [
            self._item_row_to_dict(r)
            for r in conn.execute(
                "SELECT * FROM knowledge_items WHERE paper_id=? AND deleted=0 ORDER BY page, id",
                (paper_id,),
            )
        ]
        highlights = [
            self._highlight_row_to_dict(r)
            for r in conn.execute(
                "SELECT * FROM highlights WHERE paper_id=? AND deleted=0 ORDER BY page, created_at",
                (paper_id,),
            )
        ]
        qa = [
            self._qa_row_to_dict(r)
            for r in conn.execute(
                "SELECT * FROM qa_records WHERE paper_id=? AND deleted=0 ORDER BY created_at DESC",
                (paper_id,),
            )
        ]
        history = [
            self._history_row_to_dict(r)
            for r in conn.execute(
                "SELECT * FROM paper_history WHERE paper_id=? ORDER BY seq DESC LIMIT 100",
                (paper_id,),
            )
        ]
        page_Meta = [
            {"page": r["page_num"], "chars": r["char_count"], "sha256": r["sha256"]}
            for r in conn.execute(
                "SELECT page_num, char_count, sha256 FROM paper_pages WHERE paper_id=? ORDER BY page_num",
                (paper_id,),
            )
        ]
        return {
            "paper": self._paper_row_to_dict(prow),
            "knowledge_items": items,
            "highlights": highlights,
            "qa_records": qa,
            "history": history,
            "indexed_pages": page_Meta,
        }

    def get_paper_page_text(self, paper_id: str, page_num: int) -> dict[str, Any] | None:
        row = self._conn().execute(
            "SELECT * FROM paper_pages WHERE paper_id=? AND page_num=?",
            (paper_id, page_num),
        ).fetchone()
        if not row:
            return None
        return {
            "paper_id": row["paper_id"],
            "page": row["page_num"],
            "char_count": row["char_count"],
            "sha256": row["sha256"],
            "text": row["text"],
        }

    def get_paper_full_text(self, paper_id: str) -> dict[str, Any] | None:
        rows = self._conn().execute(
            "SELECT page_num, text FROM paper_pages WHERE paper_id=? ORDER BY page_num ASC",
            (paper_id,),
        ).fetchall()
        if not rows:
            return None
        formatted = (
            "\n\n".join(
                f"=== 第 {int(r['page_num'])} 页 ===\n{str(r['text'] or '').rstrip()}"
                for r in rows
            )
            + "\n"
        )
        return {
            "paper_id": paper_id,
            "pages": len(rows),
            "char_count": len(formatted),
            "text": formatted,
        }

    def get_paper_history(self, paper_id: str, limit: int = 100) -> list[dict[str, Any]]:
        conn = self._conn()
        if paper_id:
            rows = conn.execute(
                "SELECT * FROM paper_history WHERE paper_id=? ORDER BY seq DESC LIMIT ?",
                (paper_id, max(1, min(limit, 500))),
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT * FROM paper_history ORDER BY seq DESC LIMIT ?",
                (max(1, min(limit, 500)),),
            ).fetchall()
        return [self._history_row_to_dict(r) for r in rows]

    def get_paper_qa(self, paper_id: str) -> list[dict[str, Any]]:
        conn = self._conn()
        if paper_id:
            rows = conn.execute(
                "SELECT * FROM qa_records WHERE paper_id=? AND deleted=0 ORDER BY created_at ASC",
                (paper_id,),
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT * FROM qa_records WHERE deleted=0 ORDER BY created_at DESC LIMIT 200"
            ).fetchall()
        return [self._qa_row_to_dict(r) for r in rows]

    def search_fts(self, query: str, paper_id: str = "", limit: int = 20) -> dict[str, Any]:
        clean = query.strip()
        if not clean:
            return {"query": query, "knowledge_hits": [], "page_hits": []}
        conn = self._conn()
        lim = max(1, min(limit, 50))
        safe_q = '"' + clean.replace('"', '""') + '"'

        k_hits: list[dict[str, Any]] = []
        p_hits: list[dict[str, Any]] = []
        try:
            if paper_id:
                k_rows = conn.execute(
                    """
                    SELECT k.* FROM knowledge_fts f
                    JOIN knowledge_items k ON k.id = f.item_id
                    WHERE knowledge_fts MATCH ? AND k.paper_id = ? AND k.deleted = 0
                    ORDER BY rank LIMIT ?
                    """,
                    (safe_q, paper_id, lim),
                ).fetchall()
                p_rows = conn.execute(
                    """
                    SELECT paper_id, page_num, snippet(paper_pages_fts, 2, '«', '»', '…', 36) AS snip
                    FROM paper_pages_fts
                    WHERE paper_pages_fts MATCH ? AND paper_id = ?
                    ORDER BY rank LIMIT ?
                    """,
                    (safe_q, paper_id, lim),
                ).fetchall()
            else:
                k_rows = conn.execute(
                    """
                    SELECT k.* FROM knowledge_fts f
                    JOIN knowledge_items k ON k.id = f.item_id
                    WHERE knowledge_fts MATCH ? AND k.deleted = 0
                    ORDER BY rank LIMIT ?
                    """,
                    (safe_q, lim),
                ).fetchall()
                p_rows = conn.execute(
                    """
                    SELECT paper_id, page_num, snippet(paper_pages_fts, 2, '«', '»', '…', 36) AS snip
                    FROM paper_pages_fts
                    WHERE paper_pages_fts MATCH ?
                    ORDER BY rank LIMIT ?
                    """,
                    (safe_q, lim),
                ).fetchall()
            k_hits = [self._item_row_to_dict(r) for r in k_rows]
            p_hits = [
                {"paperId": r["paper_id"], "page": int(r["page_num"]), "snippet": r["snip"]}
                for r in p_rows
            ]
        except sqlite3.OperationalError:
            pass

        # Substring fallback for very short (<3 char) CJK queries under trigram tokenizer
        if not k_hits and not p_hits:
            like = f"%{clean}%"
            if paper_id:
                k_rows = conn.execute(
                    "SELECT * FROM knowledge_items WHERE paper_id=? AND deleted=0 AND (text LIKE ? OR quote LIKE ?) LIMIT ?",
                    (paper_id, like, like, lim),
                ).fetchall()
            else:
                k_rows = conn.execute(
                    "SELECT * FROM knowledge_items WHERE deleted=0 AND (text LIKE ? OR quote LIKE ?) LIMIT ?",
                    (like, like, lim),
                ).fetchall()
            k_hits = [self._item_row_to_dict(r) for r in k_rows]

        return {"query": clean, "knowledge_hits": k_hits, "page_hits": p_hits}

    # ------------------------------------------------------------------ mutations & bidirectional sync

    def sync_notebook(self, payload: dict[str, Any], actor: str) -> dict[str, Any]:
        """Sync notebook entries independently from papers, preserving tombstones.

        A retry uses the same revision. Stale writers receive the canonical
        version so the client can keep their unsent edit as a separate copy.
        Private note contents never go into the shared paper history.
        """
        since = payload.get("since", 0)
        changes = payload.get("changes", [])
        if type(since) is not int or since < 0 or since >= 2**63 or not isinstance(changes, list):
            raise ValueError("笔记同步参数无效")
        requested: set[str] = set()
        updated = 0
        with self._write_lock, self._conn() as conn:
            for change in changes:
                if not isinstance(change, dict) or "data" not in change:
                    raise ValueError("笔记变更缺少内容")
                nid = change.get("id")
                revision = change.get("revision")
                base = change.get("base", "")
                data = change["data"]
                if (not all(isinstance(x, str) and re.fullmatch(r"[a-zA-Z0-9._-]{1,160}", x)
                            for x in (nid, revision)) or nid in requested or not isinstance(base, str)):
                    raise ValueError("笔记编号或版本无效")
                if data is not None and (
                    not isinstance(data, dict) or data.get("id") != nid
                    or not isinstance(data.get("title"), str) or not isinstance(data.get("body"), str)
                    or not isinstance(data.get("sources"), list)
                    or any(not isinstance(s, dict) or not isinstance(s.get("paperId"), str)
                           or type(s.get("number")) is not int or s["number"] < 1 for s in data["sources"])
                ):
                    raise ValueError("笔记正文或引用格式无效")
                requested.add(nid)
                row = conn.execute("SELECT revision FROM notebook WHERE id=?", (nid,)).fetchone()
                current = row["revision"] if row else ""
                if revision == current or current != base:
                    continue
                updated = self._record_event(
                    conn, paper_id="", entity_type="memo", entity_id=nid,
                    action="delete" if data is None else "update",
                    summary="删除随记" if data is None else "更新随记", actor=actor,
                )
                conn.execute(
                    "INSERT OR REPLACE INTO notebook(id, revision, seq, data_json) VALUES (?,?,?,?)",
                    (nid, revision, updated, None if data is None else json.dumps(data, ensure_ascii=False)),
                )
            cursor = conn.execute("SELECT COALESCE(MAX(seq),0) FROM notebook").fetchone()[0]
            if since > cursor:
                since = 0
            rows = {row["id"]: row for row in conn.execute(
                "SELECT * FROM notebook WHERE seq > ? ORDER BY seq", (since,)
            )}
            for nid in requested - rows.keys():
                row = conn.execute("SELECT * FROM notebook WHERE id=?", (nid,)).fetchone()
                if row is None:
                    raise ValueError("服务器缺少笔记的基础版本，请检查同步目标")
                rows[nid] = row
            entries = [
                {"id": row["id"], "revision": row["revision"],
                 "data": json.loads(row["data_json"]) if row["data_json"] else None}
                for row in rows.values()
            ]
        if updated:
            self._notify_listeners(updated)
        return {"ok": True, "cursor": cursor, "entries": entries}

    def apply_push(self, payload: dict[str, Any], actor: str = "device") -> dict[str, Any]:
        """Applies batched client mutations atomically in SQLite, records
        per-paper history entries, mirrors `library.json` & `qa_history.json`,
        and wakes SSE listeners."""
        with self._write_lock:
            conn = self._conn()
            ts = now_iso()
            touched_lib = False
            touched_qa = False
            last_seq = self.latest_seq()

            for col in payload.get("collections", []):
                cid = str(col.get("id", "")).strip()
                if not cid or col.get("demo"):
                    continue
                last_seq = self._record_event(
                    conn,
                    paper_id="",
                    entity_type="collection",
                    entity_id=cid,
                    action="update",
                    summary=f"更新合集「{col.get('name', cid)}」",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    """
                    INSERT INTO collections (id, name, color, note, updated_at, deleted, revision)
                    VALUES (?, ?, ?, ?, ?, 0, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        name=excluded.name,
                        color=excluded.color,
                        note=excluded.note,
                        updated_at=excluded.updated_at,
                        deleted=0,
                        revision=excluded.revision
                    """,
                    (
                        cid,
                        str(col.get("name", "")),
                        int(col.get("color", 0) or 0),
                        str(col.get("note", "")),
                        ts,
                        last_seq,
                    ),
                )
                touched_lib = True

            for cid in payload.get("deleted_collections", []):
                cid = str(cid).strip()
                if not cid:
                    continue
                last_seq = self._record_event(
                    conn,
                    paper_id="",
                    entity_type="collection",
                    entity_id=cid,
                    action="delete",
                    summary=f"删除合集 {cid}",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    "UPDATE collections SET deleted=1, updated_at=?, revision=? WHERE id=?",
                    (ts, last_seq, cid),
                )
                touched_lib = True

            for p in payload.get("papers", []):
                pid = str(p.get("id", "")).strip()
                if not pid or p.get("demo"):
                    continue
                existing = conn.execute("SELECT * FROM papers WHERE id=?", (pid,)).fetchone()
                action = "create" if existing is None or existing["deleted"] else "update"
                summary = self._describe_paper_change(existing, p)
                last_seq = self._record_event(
                    conn,
                    paper_id=pid,
                    entity_type="paper",
                    entity_id=pid,
                    action=action,
                    summary=summary,
                    actor=actor,
                    ts=ts,
                )
                file_rel = str(p.get("file") or (existing["file_rel"] if existing else f"papers/{pid}.pdf")).replace("\\", "/")
                digest = str(p.get("digest") or (existing["sha256"] if existing else ""))
                size_bytes = int(p.get("bytes") or (existing["bytes"] if existing else 0))
                conn.execute(
                    """
                    INSERT OR REPLACE INTO papers (
                        id, title, authors_json, year, venue, kind, doi, arxiv,
                        volume, issue, pages_range, abstract, summary, note,
                        tags_json, collections_json, starred, reading, progress,
                        last_page, last_spot, pages, file_rel, bytes, sha256,
                        duplicate_of, mentions_json, state, state_note,
                        added_at, opened_at, updated_at, deleted, revision
                    ) VALUES (
                        ?, ?, ?, ?, ?, ?, ?, ?,
                        ?, ?, ?, ?, ?, ?,
                        ?, ?, ?, ?, ?,
                        ?, ?, ?, ?, ?, ?,
                        ?, ?, ?, ?,
                        ?, ?, ?, 0, ?
                    )
                    """,
                    (
                        pid,
                        str(p.get("title", "")),
                        json.dumps(p.get("authors", []), ensure_ascii=False),
                        int(p["year"]) if p.get("year") is not None else None,
                        str(p.get("venue", "")),
                        str(p.get("kind", "article")),
                        str(p.get("doi", "")),
                        str(p.get("arxiv", "")),
                        str(p.get("volume", "")),
                        str(p.get("issue", "")),
                        str(p.get("pagesRange", "")),
                        str(p.get("abstract", "")),
                        str(p.get("summary", "")),
                        str(p.get("note", "")),
                        json.dumps(p.get("tags", []), ensure_ascii=False),
                        json.dumps(p.get("collections", []), ensure_ascii=False),
                        1 if p.get("starred") else 0,
                        str(p.get("reading", "unread")),
                        float(p.get("progress", 0.0) or 0.0),
                        int(p.get("lastPage", 1) or 1),
                        float(p.get("lastSpot", 0.0) or 0.0),
                        int(p.get("pages") or (existing["pages"] if existing else 0)),
                        file_rel,
                        size_bytes,
                        digest,
                        str(p.get("duplicateOf", "")),
                        json.dumps(p.get("mentions", []), ensure_ascii=False),
                        str(p.get("state", "waiting")),
                        str(p.get("stateNote", "")),
                        str(p.get("addedAt") or (existing["added_at"] if existing else ts)),
                        p.get("openedAt") or (existing["opened_at"] if existing else None),
                        ts,
                        last_seq,
                    ),
                )
                touched_lib = True

            for pid in payload.get("deleted_papers", []):
                pid = str(pid).strip()
                if not pid:
                    continue
                last_seq = self._record_event(
                    conn,
                    paper_id=pid,
                    entity_type="paper",
                    entity_id=pid,
                    action="delete",
                    summary=f"移出文献 {pid}",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    "UPDATE papers SET deleted=1, updated_at=?, revision=? WHERE id=?",
                    (ts, last_seq, pid),
                )
                touched_lib = True

            for h in payload.get("highlights", []):
                hid = str(h.get("id", "")).strip()
                pid = str(h.get("paperId", "")).strip()
                if not hid or not pid or h.get("demo"):
                    continue
                source = str(h.get("source") or ("lumina" if hid.startswith("lumina-") else "paperbase"))
                last_seq = self._record_event(
                    conn,
                    paper_id=pid,
                    entity_type="highlight",
                    entity_id=hid,
                    action="annotate",
                    summary=f"第 {h.get('page', 1)} 页划线/批注：{str(h.get('note') or h.get('quote', ''))[:44]}",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    """
                    INSERT OR REPLACE INTO highlights (
                        id, paper_id, page, quote, at_offset, color, note,
                        source, created_at, updated_at, deleted, revision
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """,
                    (
                        hid,
                        pid,
                        int(h.get("page", 1) or 1),
                        str(h.get("quote", "")),
                        int(h["at"]) if h.get("at") is not None else None,
                        int(h.get("color", 0) or 0),
                        str(h.get("note", "")),
                        source,
                        str(h.get("createdAt") or ts),
                        ts,
                        last_seq,
                    ),
                )
                touched_lib = True

            for hid in payload.get("deleted_highlights", []):
                hid = str(hid).strip()
                if not hid:
                    continue
                hrow = conn.execute("SELECT paper_id FROM highlights WHERE id=?", (hid,)).fetchone()
                pid = str(hrow["paper_id"]) if hrow else ""
                last_seq = self._record_event(
                    conn,
                    paper_id=pid,
                    entity_type="highlight",
                    entity_id=hid,
                    action="delete",
                    summary="删除了一条划线批注",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    "UPDATE highlights SET deleted=1, updated_at=?, revision=? WHERE id=?",
                    (ts, last_seq, hid),
                )
                touched_lib = True

            for q in payload.get("qa_records", []):
                qid = str(q.get("id", "")).strip()
                pid = str(q.get("paperId", "")).strip()
                if not qid or not pid:
                    continue
                last_seq = self._record_event(
                    conn,
                    paper_id=pid,
                    entity_type="qa",
                    entity_id=qid,
                    action="ask",
                    summary=f"问答记录：{str(q.get('question', ''))[:48]}",
                    actor=str(q.get("actor") or actor),
                    ts=ts,
                )
                conn.execute(
                    """
                    INSERT OR REPLACE INTO qa_records (
                        id, paper_id, question, answer, passages_json,
                        actor, created_at, updated_at, deleted, revision
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """,
                    (
                        qid,
                        pid,
                        str(q.get("question", "")),
                        str(q.get("answer", "")),
                        json.dumps(q.get("passages", []), ensure_ascii=False),
                        str(q.get("actor") or actor),
                        str(q.get("createdAt") or ts),
                        ts,
                        last_seq,
                    ),
                )
                touched_qa = True

            for qid in payload.get("deleted_qa_records", []):
                qid = str(qid).strip()
                if not qid:
                    continue
                qrow = conn.execute("SELECT paper_id FROM qa_records WHERE id=?", (qid,)).fetchone()
                pid = str(qrow["paper_id"]) if qrow else ""
                last_seq = self._record_event(
                    conn,
                    paper_id=pid,
                    entity_type="qa",
                    entity_id=qid,
                    action="delete",
                    summary="删除了一条问答记录",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    "UPDATE qa_records SET deleted=1, updated_at=?, revision=? WHERE id=?",
                    (ts, last_seq, qid),
                )
                touched_qa = True

            for r in payload.get("reviews", []):
                rid = str(r.get("id", "")).strip()
                if not rid or r.get("demo"):
                    continue
                ms_id = str(r.get("manuscriptId", ""))
                last_seq = self._record_event(
                    conn,
                    paper_id=ms_id,
                    entity_type="review",
                    entity_id=rid,
                    action="update",
                    summary=f"更新审阅：{r.get('title', rid)}",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    """
                    INSERT OR REPLACE INTO reviews (
                        id, title, manuscript_id, agent, scope_json, checks_json,
                        status, step, findings_json, created_at, updated_at, deleted, revision
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """,
                    (
                        rid,
                        str(r.get("title", "")),
                        ms_id,
                        str(r.get("agent", "")),
                        json.dumps(r.get("scope", []), ensure_ascii=False),
                        json.dumps(r.get("checks", []), ensure_ascii=False),
                        str(r.get("status", "done")),
                        int(r.get("step", 0) or 0),
                        json.dumps(r.get("findings", []), ensure_ascii=False),
                        str(r.get("createdAt") or ts),
                        ts,
                        last_seq,
                    ),
                )
                touched_lib = True

            for rid in payload.get("deleted_reviews", []):
                rid = str(rid).strip()
                if not rid:
                    continue
                rrow = conn.execute("SELECT manuscript_id FROM reviews WHERE id=?", (rid,)).fetchone()
                ms_id = str(rrow["manuscript_id"]) if rrow else ""
                last_seq = self._record_event(
                    conn,
                    paper_id=ms_id,
                    entity_type="review",
                    entity_id=rid,
                    action="delete",
                    summary="删除了审阅记录",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    "UPDATE reviews SET deleted=1, updated_at=?, revision=? WHERE id=?",
                    (ts, last_seq, rid),
                )
                touched_lib = True

            for pt in payload.get("paper_texts", []):
                pid = str(pt.get("paperId") or pt.get("paper_id") or "").strip()
                raw_txt = str(pt.get("text") or pt.get("rawText") or "")
                if not pid or not raw_txt.strip():
                    continue
                parsed_pages = split_extracted_pages(raw_txt)
                if not parsed_pages:
                    continue
                conn.execute("DELETE FROM paper_pages WHERE paper_id=?", (pid,))
                conn.execute("DELETE FROM paper_pages_fts WHERE paper_id=?", (pid,))
                for pnum, pbody in parsed_pages:
                    psha = hashlib.sha256(pbody.encode("utf-8")).hexdigest()
                    conn.execute(
                        "INSERT INTO paper_pages (paper_id, page_num, char_count, sha256, text) VALUES (?, ?, ?, ?, ?)",
                        (pid, pnum, len(pbody), psha, pbody),
                    )
                    conn.execute(
                        "INSERT INTO paper_pages_fts (paper_id, page_num, text) VALUES (?, ?, ?)",
                        (pid, pnum, pbody),
                    )
                txt_out = self.library_root / "index" / "text" / f"{pid}.txt"
                txt_out.parent.mkdir(parents=True, exist_ok=True)
                txt_out.write_text(
                    "\n\n".join(f"=== 第 {n} 页 ===\n{body}" for n, body in parsed_pages),
                    encoding="utf-8",
                )
                last_seq = self._record_event(
                    conn,
                    paper_id=pid,
                    entity_type="paper",
                    entity_id=pid,
                    action="index_text",
                    summary=f"更新全文分页索引（共 {len(parsed_pages)} 页）",
                    actor=actor,
                    ts=ts,
                )
                conn.execute(
                    "UPDATE papers SET pages=?, updated_at=?, revision=? WHERE id=?",
                    (len(parsed_pages), ts, last_seq, pid),
                )
                touched_lib = True

            conn.commit()
            if touched_lib:
                self._export_library_json(conn)
            if touched_qa:
                self._export_qa_json(conn)

        self._notify_listeners(last_seq)
        return {"ok": True, "seq": last_seq}

    @staticmethod
    def _describe_paper_change(existing: sqlite3.Row | None, incoming: dict[str, Any]) -> str:
        title = str(incoming.get("title") or (existing["title"] if existing else incoming.get("id", "")))
        if existing is None or existing["deleted"]:
            return f"新增文献《{title[:42]}》"
        changes: list[str] = []
        if str(incoming.get("note", "")) != existing["note"]:
            changes.append("修改了笔记")
        if int(1 if incoming.get("starred") else 0) != int(existing["starred"]):
            changes.append("星标" if incoming.get("starred") else "取消星标")
        if int(incoming.get("lastPage", 1) or 1) != int(existing["last_page"]):
            changes.append(f"读到第 {incoming.get('lastPage', 1)} 页")
        if str(incoming.get("reading", "unread")) != existing["reading"]:
            changes.append(f"状态改为 {incoming.get('reading')}")
        return "、".join(changes) if changes else f"更新题录《{title[:36]}》"

    def record_uploaded_pdf(
        self,
        paper_id: str,
        dest_rel: str,
        size_bytes: int,
        digest: str,
        pages_text: list[tuple[int, str]] | None = None,
        actor: str = "device",
    ) -> dict[str, Any]:
        """Updates a paper's PDF SHA-256 digest & byte count after streaming upload
        (e.g. new PDF import or Lumina PDF annotation save), bumping `seq` so
        other devices know a newer version is available."""
        with self._write_lock:
            conn = self._conn()
            ts = now_iso()
            existing = conn.execute("SELECT * FROM papers WHERE id=?", (paper_id,)).fetchone()
            last_seq = self._record_event(
                conn,
                paper_id=paper_id,
                entity_type="pdf",
                entity_id=paper_id,
                action="upload_pdf",
                summary=f"更新 PDF 原文（{round(size_bytes / 1024, 1)} KB, sha256:{digest[:10]}…）",
                actor=actor,
                payload={"bytes": size_bytes, "sha256": digest},
                ts=ts,
            )
            page_count = len(pages_text) if pages_text else (int(existing["pages"]) if existing else 0)
            if existing:
                conn.execute(
                    """
                    UPDATE papers
                    SET file_rel=?, bytes=?, sha256=?, pages=CASE WHEN ?>0 THEN ? ELSE pages END,
                        updated_at=?, deleted=0, revision=?
                    WHERE id=?
                    """,
                    (dest_rel, size_bytes, digest, page_count, page_count, ts, last_seq, paper_id),
                )
            else:
                conn.execute(
                    """
                    INSERT INTO papers (
                        id, title, file_rel, bytes, sha256, pages, added_at, updated_at, deleted, revision
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """,
                    (paper_id, paper_id, dest_rel, size_bytes, digest, page_count, ts, ts, last_seq),
                )

            if pages_text:
                conn.execute("DELETE FROM paper_pages WHERE paper_id=?", (paper_id,))
                conn.execute("DELETE FROM paper_pages_fts WHERE paper_id=?", (paper_id,))
                for pnum, pbody in pages_text:
                    psha = hashlib.sha256(pbody.encode("utf-8")).hexdigest()
                    conn.execute(
                        "INSERT INTO paper_pages (paper_id, page_num, char_count, sha256, text) VALUES (?, ?, ?, ?, ?)",
                        (paper_id, pnum, len(pbody), psha, pbody),
                    )
                    conn.execute(
                        "INSERT INTO paper_pages_fts (paper_id, page_num, text) VALUES (?, ?, ?)",
                        (paper_id, pnum, pbody),
                    )
                txt_out = self.library_root / "index" / "text" / f"{paper_id}.txt"
                txt_out.parent.mkdir(parents=True, exist_ok=True)
                txt_out.write_text(
                    "\n\n".join(f"=== 第 {n} 页 ===\n{body}" for n, body in pages_text),
                    encoding="utf-8",
                )

            conn.commit()
            self._export_library_json(conn)

        self._notify_listeners(last_seq)
        return {"ok": True, "paper_id": paper_id, "bytes": size_bytes, "digest": digest, "seq": last_seq}

    def answer_and_save_qa(
        self,
        paper_id: str,
        question: str,
        *,
        qa_id: str = "",
        provided_answer: str = "",
        provided_passages: list[dict[str, Any]] | None = None,
        actor: str = "user",
    ) -> dict[str, Any]:
        """Answers a question against a paper's indexed knowledge items & per-page
        FTS5 text (or saves an externally provided answer) and records it in
        `qa_records` and `paper_history`."""
        q_clean = question.strip()
        if not q_clean:
            raise ValueError("问题不能为空")

        if provided_answer.strip():
            answer = provided_answer.strip()
            passages = provided_passages or []
        else:
            hits = self.search_fts(q_clean, paper_id=paper_id, limit=5)
            passages = []
            parts = []
            for idx, item in enumerate(hits["knowledge_hits"][:4], 1):
                parts.append(f"{item['text']} [{idx}]")
                passages.append(
                    {
                        "paperId": paper_id,
                        "page": item["page"],
                        "section": item.get("section", ""),
                        "quote": item["quote"],
                    }
                )
            if not parts and hits["page_hits"]:
                for idx, ph in enumerate(hits["page_hits"][:4], 1):
                    clean_snip = ph["snippet"].replace("«", "").replace("»", "").strip()
                    parts.append(f"第 {ph['page']} 页原文片段：{clean_snip} [{idx}]")
                    passages.append(
                        {
                            "paperId": paper_id,
                            "page": ph["page"],
                            "section": "",
                            "quote": clean_snip,
                        }
                    )
            if not parts:
                # Fallback: top knowledge items for broad summary questions ("主要结果", "方法", "局限")
                conn = self._conn()
                wanted_kind = None
                if any(w in q_clean for w in ("方法", "怎么", "实验", "method")):
                    wanted_kind = "method"
                elif any(w in q_clean for w in ("局限", "不足", "缺点", "limitation")):
                    wanted_kind = "limitation"
                elif any(w in q_clean for w in ("数据", "规模", "样本", "data")):
                    wanted_kind = "data"
                elif any(w in q_clean for w in ("结果", "结论", "贡献", "主要", "result")):
                    wanted_kind = "result"
                sql = "SELECT * FROM knowledge_items WHERE paper_id=? AND deleted=0"
                params: list[Any] = [paper_id]
                if wanted_kind:
                    sql += " AND kind=?"
                    params.append(wanted_kind)
                sql += " ORDER BY page LIMIT 4"
                rows = conn.execute(sql, params).fetchall()
                for idx, r in enumerate(rows, 1):
                    parts.append(f"{r['text']} [{idx}]")
                    passages.append(
                        {
                            "paperId": paper_id,
                            "page": r["page"],
                            "section": r["section"],
                            "quote": r["quote"],
                        }
                    )
            answer = (
                "\n\n".join(parts)
                if parts
                else "这篇文献目前已索引的知识点与原文中没有找到直接对应的依据。"
            )

        rec_id = qa_id.strip() or f"qa-{int(time.time() * 1000):x}"
        ts = now_iso()
        with self._write_lock:
            conn = self._conn()
            last_seq = self._record_event(
                conn,
                paper_id=paper_id,
                entity_type="qa",
                entity_id=rec_id,
                action="ask",
                summary=f"提问：{q_clean[:48]}",
                actor=actor,
                ts=ts,
            )
            conn.execute(
                """
                INSERT OR REPLACE INTO qa_records (
                    id, paper_id, question, answer, passages_json,
                    actor, created_at, updated_at, deleted, revision
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                """,
                (
                    rec_id,
                    paper_id,
                    q_clean,
                    answer,
                    json.dumps(passages, ensure_ascii=False),
                    actor,
                    ts,
                    ts,
                    last_seq,
                ),
            )
            conn.commit()
            self._export_qa_json(conn)

        self._notify_listeners(last_seq)
        return {
            "id": rec_id,
            "paperId": paper_id,
            "question": q_clean,
            "answer": answer,
            "passages": passages,
            "actor": actor,
            "createdAt": ts,
            "updatedAt": ts,
            "revision": last_seq,
        }

    def ingest_inbox_files(self) -> int:
        """Consumes any external-Agent `.json` payloads dropped into
        `<library>/index/inbox/*.json`, updating knowledge, Q&A, or reviews."""
        inbox = self.library_root / "index" / "inbox"
        if not inbox.is_dir():
            return 0
        files = sorted(p for p in inbox.iterdir() if p.is_file() and p.suffix.lower() == ".json")
        if not files:
            return 0

        applied = 0
        last_seq = 0
        with self._write_lock:
            conn = self._conn()
            ts = now_iso()
            for f in files:
                try:
                    payload = json.loads(f.read_text(encoding="utf-8"))
                except Exception:
                    continue
                if not isinstance(payload, dict):
                    continue

                paper_batches = list(payload.get("papers", []))
                if payload.get("paper_id") and ("items" in payload or "summary" in payload):
                    paper_batches.append(payload)

                for pb in paper_batches:
                    pid = str(pb.get("paper_id") or pb.get("paperId") or "").strip()
                    if not pid:
                        continue
                    conn.execute("UPDATE knowledge_items SET deleted=1 WHERE paper_id=?", (pid,))
                    conn.execute("DELETE FROM knowledge_fts WHERE paper_id=?", (pid,))
                    items = pb.get("items", [])
                    for idx, item in enumerate(items, 1):
                        iid = str(item.get("id") or f"{pid}#{idx}")
                        text_val = str(item.get("text", "")).strip()
                        quote_val = str(item.get("quote", "")).strip()
                        if not text_val or not quote_val:
                            continue
                        conn.execute(
                            """
                            INSERT OR REPLACE INTO knowledge_items (
                                id, paper_id, kind, text, quote, page, section,
                                concepts_json, updated_at, deleted, revision
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 1)
                            """,
                            (
                                iid,
                                pid,
                                str(item.get("kind", "result")),
                                text_val,
                                quote_val,
                                int(item.get("page", 1) or 1),
                                str(item.get("section", "")),
                                json.dumps(item.get("concepts", []), ensure_ascii=False),
                                ts,
                            ),
                        )
                        conn.execute(
                            "INSERT INTO knowledge_fts (item_id, paper_id, text, quote, section) VALUES (?, ?, ?, ?, ?)",
                            (iid, pid, text_val, quote_val, str(item.get("section", ""))),
                        )
                    for c in pb.get("concepts", []):
                        if isinstance(c, dict) and c.get("id") and c.get("name"):
                            conn.execute(
                                """
                                INSERT OR REPLACE INTO concepts (id, name, english, definition, aliases_json, updated_at, revision)
                                VALUES (?, ?, ?, ?, ?, ?, 1)
                                """,
                                (
                                    str(c["id"]),
                                    str(c["name"]),
                                    str(c.get("english", "")),
                                    str(c.get("definition", "")),
                                    json.dumps(c.get("aliases", []), ensure_ascii=False),
                                    ts,
                                ),
                            )
                    last_seq = self._record_event(
                        conn,
                        paper_id=pid,
                        entity_type="knowledge",
                        entity_id=pid,
                        action="extract",
                        summary=f"外部 Agent 更新了 {len(items)} 条知识点",
                        actor=str(payload.get("agent", "agent")),
                        ts=ts,
                    )
                    summary_txt = str(pb.get("summary", "")).strip()
                    conn.execute(
                        """
                        UPDATE papers
                        SET state='ready', state_note='',
                            summary=CASE WHEN ?!='' THEN ? ELSE summary END,
                            updated_at=?, revision=?
                        WHERE id=?
                        """,
                        (summary_txt, summary_txt, ts, last_seq, pid),
                    )
                    applied += 1

                for qa in payload.get("qa_records", []):
                    pid = str(qa.get("paper_id") or qa.get("paperId") or "").strip()
                    q_txt = str(qa.get("question", "")).strip()
                    a_txt = str(qa.get("answer", "")).strip()
                    if pid and q_txt and a_txt:
                        qid = str(qa.get("id") or f"qa-{int(time.time() * 1000):x}")
                        last_seq = self._record_event(
                            conn,
                            paper_id=pid,
                            entity_type="qa",
                            entity_id=qid,
                            action="ask",
                            summary=f"外部 Agent 问答归档：{q_txt[:42]}",
                            actor=str(qa.get("actor") or payload.get("agent") or "agent"),
                            ts=ts,
                        )
                        conn.execute(
                            """
                            INSERT OR REPLACE INTO qa_records (
                                id, paper_id, question, answer, passages_json,
                                actor, created_at, updated_at, deleted, revision
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                            """,
                            (
                                qid,
                                pid,
                                q_txt,
                                a_txt,
                                json.dumps(qa.get("passages", []), ensure_ascii=False),
                                str(qa.get("actor") or payload.get("agent") or "agent"),
                                ts,
                                ts,
                                last_seq,
                            ),
                        )
                        applied += 1

                done_dir = inbox / "done"
                done_dir.mkdir(parents=True, exist_ok=True)
                stamp = int(time.time() * 1000)
                os.replace(f, done_dir / f"{f.stem}-{stamp}.json")

            if applied > 0:
                conn.commit()
                self._export_library_json(conn)
                self._export_knowledge_json(conn)
                self._export_qa_json(conn)

        if applied > 0 and last_seq > 0:
            self._notify_listeners(last_seq)
        return applied

    # ------------------------------------------------------------------ JSON file mirroring on NAS

    def _read_knowledge_dict(self, conn: sqlite3.Connection) -> dict[str, Any]:
        return {
            "items": [
                self._item_row_to_dict(r)
                for r in conn.execute("SELECT * FROM knowledge_items WHERE deleted=0 ORDER BY id")
            ],
            "concepts": [
                {
                    "id": r["id"],
                    "name": r["name"],
                    "english": r["english"],
                    "definition": r["definition"],
                    "aliases": json.loads(r["aliases_json"]),
                }
                for r in conn.execute("SELECT * FROM concepts ORDER BY id")
            ],
            "links": [
                {"from": r["from_id"], "to": r["to_id"], "label": r["label"]}
                for r in conn.execute("SELECT * FROM concept_links")
            ],
            "claims": [
                {
                    "id": r["id"],
                    "text": r["text"],
                    "topic": r["topic"],
                    "evidence": json.loads(r["evidence_json"]),
                }
                for r in conn.execute("SELECT * FROM claims ORDER BY id")
            ],
            "ties": [
                {"from": r["from_id"], "to": r["to_id"], "note": r["note"]}
                for r in conn.execute("SELECT * FROM paper_ties")
            ],
        }

    def _export_library_json(self, conn: sqlite3.Connection) -> None:
        lib_file = self.library_root / "library.json"
        existing_keys = []
        if lib_file.is_file():
            try:
                existing_keys = json.loads(lib_file.read_text(encoding="utf-8")).get("keys", [])
            except Exception:
                pass
        data = {
            "papers": [
                self._paper_row_to_dict(r)
                for r in conn.execute("SELECT * FROM papers WHERE deleted=0 ORDER BY added_at DESC")
            ],
            "collections": [
                {"id": r["id"], "name": r["name"], "color": r["color"], "note": r["note"], "demo": False}
                for r in conn.execute("SELECT * FROM collections WHERE deleted=0 ORDER BY rowid")
            ],
            "highlights": [
                self._highlight_row_to_dict(r)
                for r in conn.execute("SELECT * FROM highlights WHERE deleted=0 ORDER BY created_at")
            ],
            "reviews": [
                self._review_row_to_dict(r)
                for r in conn.execute("SELECT * FROM reviews WHERE deleted=0 ORDER BY created_at DESC")
            ],
            "keys": existing_keys,
        }
        self._atomic_write_json(lib_file, data)

    def _export_knowledge_json(self, conn: sqlite3.Connection) -> None:
        know_file = self.library_root / "index" / "knowledge.json"
        kdict = self._read_knowledge_dict(conn)
        # Preserve PaperBase's line-oriented JSON format so external Agents can grep line-by-line!
        lines = ["{"]
        keys = ["items", "concepts", "links", "claims", "ties"]
        for k_idx, k in enumerate(keys):
            arr = kdict[k]
            comma = "," if k_idx + 1 < len(keys) else ""
            if not arr:
                lines.append(f' "{k}": []{comma}')
            else:
                lines.append(f' "{k}": [')
                for r_idx, row in enumerate(arr):
                    rc = "," if r_idx + 1 < len(arr) else ""
                    lines.append("  " + json.dumps(row, ensure_ascii=False) + rc)
                lines.append(f" ]{comma}")
        lines.append("}")
        tmp = know_file.with_suffix(".json.tmp")
        tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
        os.replace(tmp, know_file)

    def _export_qa_json(self, conn: sqlite3.Connection) -> None:
        qa_file = self.library_root / "index" / "qa_history.json"
        data = {
            "records": [
                self._qa_row_to_dict(r)
                for r in conn.execute("SELECT * FROM qa_records WHERE deleted=0 ORDER BY created_at ASC")
            ]
        }
        self._atomic_write_json(qa_file, data)

    @staticmethod
    def _atomic_write_json(target: pathlib.Path, data: dict[str, Any]) -> None:
        target.parent.mkdir(parents=True, exist_ok=True)
        tmp = target.with_suffix(target.suffix + ".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=1), encoding="utf-8")
        os.replace(tmp, target)

    # ------------------------------------------------------------------ Remote Agent Config, Workers & Jobs

    @staticmethod
    def _parse_iso_ts(raw: str) -> float:
        try:
            return datetime.fromisoformat(raw).timestamp()
        except Exception:
            return 0.0

    def get_agent_config(self) -> dict[str, Any]:
        """Returns global synced prompt & execution config, presets, and available models."""
        cfg = default_agent_config()
        row = self._conn().execute(
            "SELECT value FROM meta WHERE key='agent_config_json'"
        ).fetchone()
        if row and row["value"]:
            try:
                saved = json.loads(row["value"])
                if isinstance(saved, dict):
                    for key in (
                        "default_model",
                        "default_effort",
                        "active_preset_id",
                        "summary_spec",
                        "prompt_template",
                        "custom_presets",
                        "updated_at",
                    ):
                        if key in saved and saved[key] is not None:
                            cfg[key] = saved[key]
            except Exception:
                pass
        if not str(cfg.get("default_model", "")).strip():
            cfg["default_model"] = DEFAULT_MODEL
        if not str(cfg.get("default_effort", "")).strip():
            cfg["default_effort"] = DEFAULT_EFFORT
        if not str(cfg.get("summary_spec", "")).strip():
            cfg["summary_spec"] = DEFAULT_SUMMARY_SPEC
        presets = merge_presets(cfg)
        if not str(cfg.get("prompt_template", "")).strip():
            cfg["prompt_template"] = resolve_preset_template(cfg, str(cfg.get("active_preset_id", "deep_full")))

        workers = self.list_workers()
        live_models: list[dict[str, Any]] = []
        for w in workers:
            if w["online"] and w.get("models"):
                live_models = w["models"]
                break
        if not live_models:
            for w in workers:
                if w.get("models"):
                    live_models = w["models"]
                    break
        if not live_models:
            live_models = [dict(m) for m in DEFAULT_CODEX_MODELS]

        return {
            **cfg,
            "presets": presets,
            "models": live_models,
            "workers": workers,
        }

    def update_agent_config(self, payload: dict[str, Any], *, actor: str = "device") -> dict[str, Any]:
        ts = now_iso()
        with self._write_lock:
            conn = self._conn()
            if payload.get("reset_defaults"):
                cfg = default_agent_config()
                cfg["updated_at"] = ts
            else:
                current = self.get_agent_config()
                cfg = {
                    "default_model": current["default_model"],
                    "default_effort": current["default_effort"],
                    "active_preset_id": current["active_preset_id"],
                    "summary_spec": current["summary_spec"],
                    "prompt_template": current["prompt_template"],
                    "custom_presets": current.get("custom_presets", []),
                    "updated_at": ts,
                }
                if isinstance(payload.get("default_model"), str) and payload["default_model"].strip():
                    cfg["default_model"] = payload["default_model"].strip()[:80]
                if isinstance(payload.get("default_effort"), str) and payload["default_effort"].strip():
                    cfg["default_effort"] = payload["default_effort"].strip().lower()[:32]
                if isinstance(payload.get("active_preset_id"), str) and payload["active_preset_id"].strip():
                    cfg["active_preset_id"] = payload["active_preset_id"].strip()[:64]
                if isinstance(payload.get("summary_spec"), str):
                    cfg["summary_spec"] = payload["summary_spec"].strip() or DEFAULT_SUMMARY_SPEC
                if isinstance(payload.get("prompt_template"), str):
                    cfg["prompt_template"] = payload["prompt_template"].strip()
                if isinstance(payload.get("custom_presets"), list):
                    cleaned: list[dict[str, Any]] = []
                    seen: set[str] = set()
                    for raw in payload["custom_presets"]:
                        if not isinstance(raw, dict):
                            continue
                        pid = str(raw.get("id", "")).strip()[:64]
                        name = str(raw.get("name", "")).strip()[:64]
                        tmpl = str(raw.get("template", "")).strip()
                        if not pid or not name or not tmpl or pid in seen:
                            continue
                        seen.add(pid)
                        cleaned.append(
                            {
                                "id": pid,
                                "name": name,
                                "description": str(raw.get("description", "")).strip()[:160],
                                "template": tmpl,
                            }
                        )
                    cfg["custom_presets"] = cleaned
                if not cfg["prompt_template"]:
                    cfg["prompt_template"] = resolve_preset_template(cfg, cfg["active_preset_id"])

            conn.execute(
                "INSERT OR REPLACE INTO meta (key, value) VALUES ('agent_config_json', ?)",
                (json.dumps(cfg, ensure_ascii=False),),
            )
            conn.commit()
        self._notify_agent_listeners({"action": "config_updated", "actor": actor, "updated_at": ts})
        return self.get_agent_config()

    def list_workers(self, online_window_sec: float = 50.0) -> list[dict[str, Any]]:
        now_ts = time.time()
        rows = self._conn().execute(
            "SELECT * FROM agent_workers ORDER BY last_seen_at DESC"
        ).fetchall()
        out: list[dict[str, Any]] = []
        for r in rows:
            age = max(0.0, now_ts - self._parse_iso_ts(str(r["last_seen_at"])))
            online = age <= online_window_sec
            try:
                models = json.loads(r["models_json"] or "[]")
            except Exception:
                models = []
            out.append(
                {
                    "worker_id": r["worker_id"],
                    "name": r["name"],
                    "hostname": r["hostname"],
                    "agent_kind": r["agent_kind"],
                    "codex_version": r["codex_version"],
                    "models": models if isinstance(models, list) else [],
                    "default_model": r["default_model"],
                    "default_effort": r["default_effort"],
                    "status": r["status"] if online else "offline",
                    "current_job_id": r["current_job_id"] if online else "",
                    "online": online,
                    "age_sec": round(age, 1),
                    "last_seen_at": r["last_seen_at"],
                }
            )
        return out

    def heartbeat_worker(self, payload: dict[str, Any]) -> dict[str, Any]:
        worker_id = str(payload.get("worker_id", "")).strip()[:80]
        if not worker_id:
            raise ValueError("缺少 worker_id")
        name = str(payload.get("name", "")).strip()[:80] or worker_id
        hostname = str(payload.get("hostname", "")).strip()[:80]
        agent_kind = str(payload.get("agent_kind", "codex")).strip()[:32] or "codex"
        codex_version = str(payload.get("codex_version", "")).strip()[:80]
        models = payload.get("models")
        models_json = json.dumps(models, ensure_ascii=False) if isinstance(models, list) else "[]"
        default_model = str(payload.get("default_model", "")).strip()[:80]
        default_effort = str(payload.get("default_effort", "")).strip()[:32]
        status = str(payload.get("status", "idle")).strip()[:24] or "idle"
        current_job_id = str(payload.get("current_job_id", "")).strip()[:80]
        ts = now_iso()

        with self._write_lock:
            conn = self._conn()
            prev = conn.execute(
                "SELECT models_json, status FROM agent_workers WHERE worker_id=?",
                (worker_id,),
            ).fetchone()
            if models is None and prev is not None:
                models_json = prev["models_json"]
            conn.execute(
                """
                INSERT INTO agent_workers (
                    worker_id, name, hostname, agent_kind, codex_version, models_json,
                    default_model, default_effort, status, current_job_id, last_seen_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(worker_id) DO UPDATE SET
                    name=excluded.name,
                    hostname=excluded.hostname,
                    agent_kind=excluded.agent_kind,
                    codex_version=CASE WHEN excluded.codex_version!='' THEN excluded.codex_version ELSE agent_workers.codex_version END,
                    models_json=CASE WHEN excluded.models_json!='[]' THEN excluded.models_json ELSE agent_workers.models_json END,
                    default_model=CASE WHEN excluded.default_model!='' THEN excluded.default_model ELSE agent_workers.default_model END,
                    default_effort=CASE WHEN excluded.default_effort!='' THEN excluded.default_effort ELSE agent_workers.default_effort END,
                    status=excluded.status,
                    current_job_id=excluded.current_job_id,
                    last_seen_at=excluded.last_seen_at,
                    updated_at=excluded.updated_at
                """,
                (
                    worker_id,
                    name,
                    hostname,
                    agent_kind,
                    codex_version,
                    models_json,
                    default_model,
                    default_effort,
                    status,
                    current_job_id,
                    ts,
                    ts,
                ),
            )
            # If worker reports idle (e.g., restarted after crash), fail orphaned running jobs owned by it
            if status == "idle" and not current_job_id:
                conn.execute(
                    """
                    UPDATE analysis_jobs
                    SET status='failed', error='执行节点已重启，任务被中断，请点击重试',
                        progress_phase='执行中断', finished_at=?, updated_at=?
                    WHERE worker_id=? AND status='running'
                    """,
                    (ts, ts, worker_id),
                )

            pending_count = int(
                conn.execute("SELECT COUNT(*) FROM analysis_jobs WHERE status='queued'").fetchone()[0]
            )
            cancel_requested = False
            if current_job_id:
                jrow = conn.execute(
                    "SELECT cancel_requested, status FROM analysis_jobs WHERE id=?",
                    (current_job_id,),
                ).fetchone()
                if jrow and (bool(jrow["cancel_requested"]) or jrow["status"] == "canceled"):
                    cancel_requested = True
            conn.commit()
            status_changed = prev is None or prev["status"] != status

        if status_changed:
            self._notify_agent_listeners({"action": "worker_status", "worker_id": worker_id, "status": status})
        return {
            "ok": True,
            "worker_id": worker_id,
            "pending_count": pending_count,
            "cancel_requested": cancel_requested,
            "server_time": ts,
        }

    @staticmethod
    def _job_row_to_dict(row: sqlite3.Row, *, include_heavy: bool = True) -> dict[str, Any]:
        return {
            "id": row["id"],
            "paper_ids": json.loads(row["paper_ids_json"] or "[]"),
            "paper_titles": json.loads(row["paper_titles_json"] or "[]"),
            "mode": row["mode"],
            "model": row["model"],
            "effort": row["effort"],
            "prompt_template": row["prompt_template"] if include_heavy else "",
            "extra_instructions": row["extra_instructions"],
            "summary_spec": row["summary_spec"] if include_heavy else "",
            "rendered_prompt": row["rendered_prompt"] if include_heavy else "",
            "status": row["status"],
            "cancel_requested": bool(row["cancel_requested"]),
            "progress_phase": row["progress_phase"],
            "log_tail": row["log_tail"] if include_heavy else "",
            "result_summary": row["result_summary"],
            "error": row["error"],
            "worker_id": row["worker_id"],
            "worker_name": row["worker_name"],
            "requested_by": row["requested_by"],
            "codex_thread_id": row["codex_thread_id"],
            "created_at": row["created_at"],
            "started_at": row["started_at"],
            "finished_at": row["finished_at"],
            "updated_at": row["updated_at"],
        }

    def _reap_stale_running_jobs(self, *, stale_job_sec: float = 600.0, worker_offline_sec: float = 120.0) -> int:
        """Marks orphaned `running` jobs as failed if their worker went offline
        abruptly (e.g. PC powered off) and no progress arrived for > stale_job_sec."""
        now_ts = time.time()
        reaped = 0
        ts = now_iso()
        with self._write_lock:
            conn = self._conn()
            running_rows = conn.execute(
                "SELECT id, worker_id, updated_at FROM analysis_jobs WHERE status='running'"
            ).fetchall()
            if not running_rows:
                return 0
            worker_seen = {
                r["worker_id"]: self._parse_iso_ts(str(r["last_seen_at"]))
                for r in conn.execute("SELECT worker_id, last_seen_at FROM agent_workers").fetchall()
            }
            for r in running_rows:
                job_age = max(0.0, now_ts - self._parse_iso_ts(str(r["updated_at"])))
                wid = str(r["worker_id"] or "")
                worker_age = max(0.0, now_ts - worker_seen.get(wid, 0.0)) if wid else stale_job_sec + 1.0
                if job_age > stale_job_sec and worker_age > worker_offline_sec:
                    conn.execute(
                        """
                        UPDATE analysis_jobs
                        SET status='failed',
                            progress_phase='执行节点离线超时',
                            error='电脑执行节点长时间无响应或已关机，任务已自动中止，请重新执行',
                            finished_at=?, updated_at=?
                        WHERE id=? AND status='running'
                        """,
                        (ts, ts, r["id"]),
                    )
                    reaped += 1
            if reaped > 0:
                conn.commit()
        if reaped > 0:
            self._notify_agent_listeners({"action": "jobs_reaped", "count": reaped})
        return reaped

    def create_analysis_job(self, payload: dict[str, Any], *, actor: str = "device") -> dict[str, Any]:
        raw_ids = payload.get("paper_ids")
        if raw_ids is None and payload.get("paper_id"):
            raw_ids = [payload["paper_id"]]
        if not isinstance(raw_ids, list):
            raise ValueError("paper_ids 必须是非空数组")
        paper_ids = list(dict.fromkeys(str(pid).strip() for pid in raw_ids if str(pid).strip()))
        if not paper_ids:
            raise ValueError("请至少选择一篇文献")
        if len(paper_ids) > 50:
            raise ValueError("单次任务最多包含 50 篇文献")

        cfg = self.get_agent_config()
        mode = str(payload.get("mode") or payload.get("preset_id") or cfg["active_preset_id"]).strip()[:64]
        model = str(payload.get("model") or cfg["default_model"]).strip()[:80] or DEFAULT_MODEL
        effort = str(payload.get("effort") or cfg["default_effort"]).strip().lower()[:32] or DEFAULT_EFFORT
        summary_spec = str(payload.get("summary_spec") or cfg["summary_spec"]).strip() or DEFAULT_SUMMARY_SPEC
        extra_instructions = str(payload.get("extra_instructions") or "").strip()

        custom_prompt = str(payload.get("custom_prompt") or "").strip()
        if custom_prompt:
            prompt_template = custom_prompt
        elif payload.get("prompt_template") is not None and str(payload.get("prompt_template")).strip():
            prompt_template = str(payload["prompt_template"]).strip()
        elif mode == cfg.get("active_preset_id") and str(cfg.get("prompt_template", "")).strip():
            prompt_template = str(cfg["prompt_template"]).strip()
        else:
            prompt_template = resolve_preset_template(cfg, mode)

        ts = now_iso()
        job_id = f"job_{int(time.time() * 1000):x}_{os.urandom(3).hex()}"

        with self._write_lock:
            conn = self._conn()
            papers_meta: list[dict[str, Any]] = []
            titles: list[str] = []
            for pid in paper_ids:
                row = conn.execute(
                    """
                    SELECT p.*,
                           (SELECT COUNT(*) FROM paper_pages pg WHERE pg.paper_id=p.id) AS pg_cnt
                    FROM papers p WHERE p.id=? AND p.deleted=0
                    """,
                    (pid,),
                ).fetchone()
                if row is None:
                    raise ValueError(f"NAS 数据库中未找到文献 {pid}，请先同步后再发起解析")
                if row["kind"] == "manuscript":
                    raise ValueError(f"文献 {pid} 是待审稿件，不进入知识抽取队列")
                titles.append(str(row["title"] or pid))
                papers_meta.append(
                    {
                        "id": row["id"],
                        "title": row["title"],
                        "authors": json.loads(row["authors_json"] or "[]"),
                        "year": row["year"],
                        "venue": row["venue"],
                        "pages": row["pages"],
                        "indexed_pages": row["pg_cnt"],
                    }
                )

            rendered = render_analysis_prompt(
                papers=papers_meta,
                template=prompt_template,
                summary_spec=summary_spec,
                extra_instructions=extra_instructions,
            )

            workers = self.list_workers()
            any_online = any(w["online"] for w in workers)
            init_phase = "已入队，等待电脑执行节点接单" if any_online else "已入队（电脑执行节点离线，开机后自动执行）"

            conn.execute(
                """
                INSERT INTO analysis_jobs (
                    id, paper_ids_json, paper_titles_json, mode, model, effort,
                    prompt_template, extra_instructions, summary_spec, rendered_prompt,
                    status, cancel_requested, progress_phase, log_tail, result_summary,
                    error, worker_id, worker_name, requested_by, codex_thread_id,
                    created_at, started_at, finished_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued', 0, ?, '', '', '', '', '', ?, '', ?, '', '', ?)
                """,
                (
                    job_id,
                    json.dumps(paper_ids, ensure_ascii=False),
                    json.dumps(titles, ensure_ascii=False),
                    mode,
                    model,
                    effort,
                    prompt_template,
                    extra_instructions,
                    summary_spec,
                    rendered,
                    init_phase,
                    actor,
                    ts,
                    ts,
                ),
            )
            conn.commit()
            created = self._job_row_to_dict(
                conn.execute("SELECT * FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
            )

        self._notify_agent_listeners({"action": "job_queued", "job_id": job_id, "paper_ids": paper_ids})
        return created

    def list_analysis_jobs(
        self,
        *,
        limit: int = 50,
        status: str = "",
        paper_id: str = "",
        include_heavy: bool = False,
    ) -> list[dict[str, Any]]:
        self._reap_stale_running_jobs()
        lim = max(1, min(int(limit), 200))
        conn = self._conn()
        sql = "SELECT * FROM analysis_jobs"
        params: list[Any] = []
        where: list[str] = []
        if status.strip():
            where.append("status=?")
            params.append(status.strip())
        if where:
            sql += " WHERE " + " AND ".join(where)
        sql += " ORDER BY created_at DESC LIMIT ?"
        params.append(lim if not paper_id.strip() else max(lim * 4, 200))
        rows = conn.execute(sql, params).fetchall()
        jobs = [self._job_row_to_dict(r, include_heavy=include_heavy) for r in rows]
        pid_filter = paper_id.strip()
        if pid_filter:
            jobs = [j for j in jobs if pid_filter in j["paper_ids"]][:lim]
        return jobs

    def get_analysis_job(self, job_id: str) -> dict[str, Any] | None:
        row = self._conn().execute("SELECT * FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
        return self._job_row_to_dict(row) if row else None

    def claim_next_analysis_job(self, *, worker_id: str, worker_name: str = "") -> dict[str, Any] | None:
        self._reap_stale_running_jobs()
        wid = worker_id.strip()[:80]
        if not wid:
            raise ValueError("缺少 worker_id")
        wname = worker_name.strip()[:80] or wid
        ts = now_iso()
        claimed: dict[str, Any] | None = None
        with self._write_lock:
            conn = self._conn()
            row = conn.execute(
                """
                SELECT id FROM analysis_jobs
                WHERE status='queued' AND cancel_requested=0
                ORDER BY created_at ASC
                LIMIT 1
                """
            ).fetchone()
            if row is not None:
                jid = row["id"]
                cur = conn.execute(
                    """
                    UPDATE analysis_jobs
                    SET status='running', worker_id=?, worker_name=?,
                        progress_phase='已接单，正在启动 Codex…',
                        started_at=?, updated_at=?
                    WHERE id=? AND status='queued'
                    """,
                    (wid, wname, ts, ts, jid),
                )
                if cur.rowcount > 0:
                    conn.execute(
                        """
                        UPDATE agent_workers
                        SET status='busy', current_job_id=?, last_seen_at=?, updated_at=?
                        WHERE worker_id=?
                        """,
                        (jid, ts, ts, wid),
                    )
                    conn.commit()
                    claimed = self._job_row_to_dict(
                        conn.execute("SELECT * FROM analysis_jobs WHERE id=?", (jid,)).fetchone()
                    )
        if claimed is not None:
            self._notify_agent_listeners(
                {"action": "job_started", "job_id": claimed["id"], "worker_id": wid}
            )
        return claimed

    def update_analysis_job_progress(
        self,
        job_id: str,
        *,
        progress_phase: str = "",
        log_append: str = "",
        codex_thread_id: str = "",
    ) -> dict[str, Any]:
        ts = now_iso()
        phase_changed = False
        with self._write_lock:
            conn = self._conn()
            row = conn.execute("SELECT * FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
            if row is None:
                raise ValueError(f"未找到任务 {job_id}")
            new_phase = progress_phase.strip()[:160] if progress_phase.strip() else row["progress_phase"]
            phase_changed = new_phase != row["progress_phase"]
            new_log = row["log_tail"] or ""
            if log_append:
                new_log = (new_log + log_append)[-32768:]
            new_tid = codex_thread_id.strip()[:120] or row["codex_thread_id"]
            conn.execute(
                """
                UPDATE analysis_jobs
                SET progress_phase=?, log_tail=?, codex_thread_id=?, updated_at=?
                WHERE id=?
                """,
                (new_phase, new_log, new_tid, ts, job_id),
            )
            if row["worker_id"]:
                conn.execute(
                    "UPDATE agent_workers SET last_seen_at=?, updated_at=? WHERE worker_id=?",
                    (ts, ts, row["worker_id"]),
                )
            conn.commit()
            cancel_req = bool(row["cancel_requested"]) or row["status"] == "canceled"

        if phase_changed or log_append:
            self._notify_agent_listeners(
                {"action": "job_progress", "job_id": job_id, "progress_phase": new_phase}
            )
        return {"ok": True, "job_id": job_id, "cancel_requested": cancel_req}

    def complete_analysis_job(
        self,
        job_id: str,
        *,
        status: str,
        result_summary: str = "",
        error: str = "",
        log_append: str = "",
        codex_thread_id: str = "",
    ) -> dict[str, Any]:
        final_status = status.strip().lower()
        if final_status not in ("done", "failed", "canceled"):
            raise ValueError("status 必须是 done、failed 或 canceled")
        ts = now_iso()
        last_seq = 0
        with self._write_lock:
            conn = self._conn()
            row = conn.execute("SELECT * FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
            if row is None:
                raise ValueError(f"未找到任务 {job_id}")
            new_log = row["log_tail"] or ""
            if log_append:
                new_log = (new_log + log_append)[-32768:]
            new_tid = codex_thread_id.strip()[:120] or row["codex_thread_id"]
            phase = {
                "done": "解析完成并已同步至 NAS",
                "failed": "解析失败",
                "canceled": "已取消",
            }[final_status]
            conn.execute(
                """
                UPDATE analysis_jobs
                SET status=?, progress_phase=?, result_summary=?, error=?,
                    log_tail=?, codex_thread_id=?, finished_at=?, updated_at=?
                WHERE id=?
                """,
                (
                    final_status,
                    phase,
                    result_summary.strip()[:8000],
                    error.strip()[:4000],
                    new_log,
                    new_tid,
                    ts,
                    ts,
                    job_id,
                ),
            )
            if row["worker_id"]:
                conn.execute(
                    """
                    UPDATE agent_workers
                    SET status='idle', current_job_id='', last_seen_at=?, updated_at=?
                    WHERE worker_id=? AND current_job_id=?
                    """,
                    (ts, ts, row["worker_id"], job_id),
                )
            if final_status == "done":
                paper_ids = json.loads(row["paper_ids_json"] or "[]")
                for pid in paper_ids:
                    last_seq = self._record_event(
                        conn,
                        paper_id=pid,
                        entity_type="agent_job",
                        entity_id=job_id,
                        action="analyze",
                        summary=f"远程 Codex ({row['model']}/{row['effort']}) 解析完成",
                        actor=row["worker_name"] or "Codex-Worker",
                        ts=ts,
                    )
            conn.commit()
            updated = self._job_row_to_dict(
                conn.execute("SELECT * FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
            )

        if last_seq > 0:
            self._notify_listeners(last_seq)
        self._notify_agent_listeners(
            {"action": "job_finished", "job_id": job_id, "status": final_status}
        )
        return updated

    def cancel_analysis_job(self, job_id: str, *, actor: str = "device") -> dict[str, Any]:
        ts = now_iso()
        with self._write_lock:
            conn = self._conn()
            row = conn.execute("SELECT * FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
            if row is None:
                raise ValueError(f"未找到任务 {job_id}")
            if row["status"] == "queued":
                conn.execute(
                    """
                    UPDATE analysis_jobs
                    SET status='canceled', cancel_requested=1, progress_phase='已取消',
                        finished_at=?, updated_at=?
                    WHERE id=?
                    """,
                    (ts, ts, job_id),
                )
            elif row["status"] == "running":
                conn.execute(
                    """
                    UPDATE analysis_jobs
                    SET cancel_requested=1, progress_phase='正在请求执行节点中止…', updated_at=?
                    WHERE id=?
                    """,
                    (ts, job_id),
                )
            conn.commit()
            updated = self._job_row_to_dict(
                conn.execute("SELECT * FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
            )
        self._notify_agent_listeners({"action": "job_canceled", "job_id": job_id, "actor": actor})
        return updated

    def retry_analysis_job(
        self,
        job_id: str,
        *,
        overrides: dict[str, Any] | None = None,
        actor: str = "device",
    ) -> dict[str, Any]:
        old = self.get_analysis_job(job_id)
        if old is None:
            raise ValueError(f"未找到任务 {job_id}")
        ov = overrides or {}
        next_mode = str(ov.get("preset_id") or ov.get("mode") or old["mode"]).strip()
        explicit_prompt = str(ov.get("custom_prompt") or ov.get("prompt_template") or "").strip()
        carry_old_template = not explicit_prompt and next_mode == old["mode"]
        return self.create_analysis_job(
            {
                "paper_ids": old["paper_ids"],
                "mode": next_mode,
                "model": ov.get("model") or old["model"],
                "effort": ov.get("effort") or old["effort"],
                **(
                    {"custom_prompt": explicit_prompt}
                    if explicit_prompt
                    else (
                        {"prompt_template": old["prompt_template"]}
                        if carry_old_template
                        else {}
                    )
                ),
                "extra_instructions": (
                    ov["extra_instructions"]
                    if "extra_instructions" in ov
                    else old["extra_instructions"]
                ),
                "summary_spec": ov.get("summary_spec") or old["summary_spec"],
            },
            actor=actor,
        )

    def delete_analysis_job(self, job_id: str) -> bool:
        with self._write_lock:
            conn = self._conn()
            row = conn.execute("SELECT status FROM analysis_jobs WHERE id=?", (job_id,)).fetchone()
            if row is None:
                return False
            if row["status"] == "running":
                raise ValueError("运行中的任务请先取消再删除")
            conn.execute("DELETE FROM analysis_jobs WHERE id=?", (job_id,))
            conn.commit()
        self._notify_agent_listeners({"action": "job_deleted", "job_id": job_id})
        return True

    def clear_finished_analysis_jobs(self, *, status: str = "") -> int:
        clean_status = status.strip().lower()
        terminal = ("done", "failed", "canceled")
        if clean_status and clean_status not in terminal:
            raise ValueError("仅允许清理已结束的任务（done / failed / canceled）")
        with self._write_lock:
            conn = self._conn()
            if clean_status:
                cur = conn.execute(
                    "DELETE FROM analysis_jobs WHERE status=?",
                    (clean_status,),
                )
            else:
                cur = conn.execute(
                    "DELETE FROM analysis_jobs WHERE status IN ('done', 'failed', 'canceled')"
                )
            deleted = int(cur.rowcount or 0)
            conn.commit()
        if deleted > 0:
            self._notify_agent_listeners({"action": "jobs_cleared", "deleted": deleted})
        return deleted
