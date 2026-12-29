"""Native Model Context Protocol (MCP, Streamable HTTP 2025-03-26 / 2024-11-05)
handler backed directly by the PaperBase NAS SQLite WAL + FTS5 database.

Allows external AI agents (OpenAI Codex, Claude Code, Antigravity, Cursor) to:
1. Audit incomplete or shallowly analyzed papers (`audit_library_gaps`)
2. Search 3,719+ full-text pages & 1,674+ knowledge items (`search_evidence`, `find_similar`, `get_claim`)
3. Read full paper dossiers and arbitrary page ranges (`list_papers`, `get_paper`, `read_paper_pages`)
4. Write back / re-analyze rich summaries, structured deep-dive notes, verbatim-verified
   knowledge points, concepts, claims, and manuscript reviews (`save_paper_knowledge`,
   `update_paper_note`, `submit_review`) directly into SQLite with live multi-device SSE sync.
"""

from __future__ import annotations

import hashlib
import json
import re
import time
from typing import Any

from . import __version__
from .db import PaperBaseDB, now_iso

# ---------------------------------------------------------------------------
# Verbatim PDF page quote verification (port of Dart `quotes.dart`)
# ---------------------------------------------------------------------------

_JOINED_LIGATURES: dict[int, str] = {
    0x1B: "ff",
    0x1C: "fi",
    0x1D: "fl",
    0x1E: "ffi",
    0x1F: "ffl",
    0x8E: "fi",
    0x8F: "fl",
    0xA6: "fi",
    0xA7: "fl",
    0xA8: "ff",
    0xA9: "ffi",
    0xFB00: "ff",
    0xFB01: "fi",
    0xFB02: "fl",
    0xFB03: "ffi",
    0xFB04: "ffl",
    0xFB05: "st",
    0xFB06: "st",
    0x2018: "'",
    0x2019: "'",
    0x201C: '"',
    0x201D: '"',
}


def _is_dropped_char(code: int) -> bool:
    return (
        code <= 0x20
        or code in (0x2D, 0x80, 0xA0, 0xA1, 0xAD, 0x2028, 0x2029, 0x202F, 0x205F, 0x2212, 0x3000, 0xFEFF)
        or (0x2000 <= code <= 0x2015)
        or code >= 0xFFFE
    )


def _fold_text(source: str) -> tuple[str, list[int]]:
    chars: list[str] = []
    positions: list[int] = []
    for idx, ch in enumerate(source):
        code = ord(ch)
        joined = _JOINED_LIGATURES.get(code)
        if joined is None and _is_dropped_char(code):
            continue
        piece = joined if joined is not None else ch.lower()
        chars.append(piece)
        for _ in range(len(piece)):
            positions.append(idx)
    return "".join(chars), positions


def locate_quote_in_page(page_text: str, quote: str) -> tuple[int, int] | None:
    """Locates `quote` inside `page_text` ignoring PDF line-wraps, hyphenation,
    and font ligatures. Returns `(start, end)` character slice in `page_text`."""
    folded_page, pos_map = _fold_text(page_text)
    folded_quote, _ = _fold_text(quote)
    if not folded_quote:
        return None
    at = folded_page.find(folded_quote)
    if at >= 0:
        return pos_map[at], pos_map[at + len(folded_quote) - 1] + 1

    # Formula / symbol bridge fallback when both 28-char head & tail match on the same page
    edge = 28
    if len(folded_quote) < edge * 2:
        return None
    head = folded_page.find(folded_quote[:edge])
    if head < 0:
        return None
    tail = folded_page.find(folded_quote[-edge:], head + edge)
    if tail >= 0 and (tail + edge - head) < int(len(folded_quote) * 1.5):
        return pos_map[head], pos_map[tail + edge - 1] + 1
    return None


def verify_quote_across_pages(
    pages_by_num: dict[int, str],
    raw_quote: str,
    requested_page: int,
) -> tuple[int, str] | None:
    """Checks `requested_page`, then `requested_page ± 1`, then remaining pages.
    Returns `(verified_page_num, clean_quote)` if found, or `None` if fabricated."""
    clean = re.sub(r"\s+", " ", raw_quote).strip()
    if not clean:
        return None
    if not pages_by_num:
        # No extracted text layer available to check against; keep requested page
        return max(1, requested_page), clean

    search_order: list[int] = []
    for candidate in (requested_page, requested_page - 1, requested_page + 1):
        if candidate in pages_by_num and candidate not in search_order:
            search_order.append(candidate)
    for pnum in sorted(pages_by_num.keys()):
        if pnum not in search_order:
            search_order.append(pnum)

    for pnum in search_order:
        span = locate_quote_in_page(pages_by_num[pnum], clean)
        if span is not None:
            return pnum, clean
    return None


def _slugify_concept(cid: str, fallback_name: str) -> str:
    raw = (cid or fallback_name).strip().lower()
    slug = re.sub(r"[^a-z0-9\u4e00-\u9fff]+", "-", raw).strip("-")
    if not slug:
        return ""
    return slug if slug.startswith("k-") else f"k-{slug}"


# ---------------------------------------------------------------------------
# MCP Tool Schemas
# ---------------------------------------------------------------------------

MCP_TOOLS: list[dict[str, Any]] = [
    {
        "name": "audit_library_gaps",
        "description": (
            "扫描 PaperBase 数据库，找出：1) 尚未抽取知识点的论文；"
            "2) 总结(summary)、深度笔记(note)或知识点(knowledge_items)不够详细、需要 AI 补充重写的论文；"
            "3) 仅有题录尚未补齐 PDF 原文的记录。用于批量补全或深度重分析前的任务盘点。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "collection": {"type": "string", "description": "按合集 ID 或合集名称筛选（可选）"},
                "query": {"type": "string", "description": "按标题、作者或摘要关键词筛选（可选）"},
                "min_summary_chars": {
                    "type": "integer",
                    "description": "认为 summary 足够详细的最小字数阈值（默认 100）",
                },
                "min_note_chars": {
                    "type": "integer",
                    "description": "认为深度阅读笔记 note 足够详细的最小字数阈值（默认 380）",
                },
                "min_items": {
                    "type": "integer",
                    "description": "认为单篇知识点数量充足的最小条数阈值（默认 10）",
                },
                "limit": {"type": "integer", "description": "每类最多返回篇数（默认 40，上限 200）"},
            },
        },
    },
    {
        "name": "list_papers",
        "description": "列出或筛选论文题录、当前总结长度、笔记长度、知识点条数、页数与文件路径。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "collection": {"type": "string", "description": "合集 ID 或名称"},
                "state": {"type": "string", "description": "状态：ready / waiting / noFile / failed"},
                "tag": {"type": "string", "description": "标签名"},
                "query": {"type": "string", "description": "标题、作者或总结关键词"},
                "year_from": {"type": "integer"},
                "year_to": {"type": "integer"},
                "offset": {"type": "integer", "description": "分页起始偏移（默认 0）"},
                "limit": {"type": "integer", "description": "返回数量（默认 50，上限 200）"},
            },
        },
    },
    {
        "name": "get_paper",
        "description": "读取单篇论文的完整档案：题录、摘要、一句话总结、深度笔记、现有知识点、批注、问答记录与分页概况。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "paper_id": {"type": "string", "description": "论文 ID（如 F01、Z23 等）"},
            },
            "required": ["paper_id"],
        },
    },
    {
        "name": "read_paper_pages",
        "description": (
            "直接从 NAS 数据库按页码范围读取论文的逐页全文纯文本（无需下载解析 PDF），"
            "或在指定页定位某句 quote 的上下文。做深度总结与抽取知识点前请先调用此工具通读全文。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "paper_id": {"type": "string", "description": "论文 ID"},
                "start_page": {"type": "integer", "description": "起始物理页码（从 1 起算，默认 1）"},
                "end_page": {
                    "type": "integer",
                    "description": "结束物理页码（含，默认与 start_page 相同；一次最多读取 15 页，长文可分两次读完）",
                },
                "page": {"type": "integer", "description": "单页页码（兼容 open_passage 参数）"},
                "quote": {"type": "string", "description": "可选：在该页定位原句并核验是否存在"},
            },
            "required": ["paper_id"],
        },
    },
    {
        "name": "open_passage",
        "description": "读取某篇论文第 page 页原文或核验某句 quote 的前后文（read_paper_pages 的单页别名）。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "paper_id": {"type": "string"},
                "page": {"type": "integer"},
                "quote": {"type": "string"},
            },
            "required": ["paper_id"],
        },
    },
    {
        "name": "search_evidence",
        "description": "跨全库检索知识点（knowledge_fts）与全部 3,700+ 页论文原文（paper_pages_fts），返回带物理页码的原文证据与相关论断。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "检索词、物理量、方法或研究问题"},
                "paper_id": {"type": "string", "description": "可选：限定在单篇论文内检索"},
                "kinds": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "可选知识点类型过滤：problem, definition, method, data, result, limitation",
                },
                "limit": {"type": "integer", "description": "返回条数（默认 15，上限 50）"},
            },
            "required": ["query"],
        },
    },
    {
        "name": "find_similar",
        "description": "按 paper_id 或一段描述文本查找库内主题、概念或引用关系最相近的论文。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "paper_id": {"type": "string"},
                "text": {"type": "string"},
                "limit": {"type": "integer", "description": "默认 8"},
            },
        },
    },
    {
        "name": "get_claim",
        "description": "查询库内跨论文科学论断（claims）以及支持(supports)、限定(qualifies)或反驳(refutes)该论断的各篇论文原句证据。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "claim_id": {"type": "string"},
                "text": {"type": "string", "description": "按论断关键词或主题词搜索"},
            },
        },
    },
    {
        "name": "save_paper_knowledge",
        "description": (
            "将 AI 分析或重新深度补充后的论文总结(summary)、结构化深度笔记(note)、题录补全(metadata)、"
            "知识点(items)、概念(concepts)与跨篇论断(claims)直接写回 NAS SQLite 数据库并实时同步到所有设备。"
            "每条 item 的 quote 必须逐字复制自对应物理页原文（服务端会自动做逐字防幻觉校验并返回未通过项）。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "paper_id": {"type": "string", "description": "目标论文 ID"},
                "summary": {
                    "type": "string",
                    "description": (
                        "详实凝练的四要素中文核心概括（建议 150~260 字，逻辑连贯、不机械堆砌参数）："
                        "必须清楚交代 1) 研究目标/为什么（解决什么痛点或科学问题）、2) 研究对象/是什么、"
                        "3) 研究方法/怎么做（核心实验/模型与关键工况）、4) 效果与结论/怎么样（定量结果、机理与适用边界）"
                    ),
                },
                "note": {
                    "type": "string",
                    "description": (
                        "可选：结构化深度导读笔记（Markdown 格式，建议包含：核心问题与创新点、"
                        "控制方程/实验装置与工况范围、关键定量结果、模型假设与适用局限、重点图表页码）"
                    ),
                },
                "note_mode": {
                    "type": "string",
                    "enum": ["replace", "append", "keep"],
                    "description": "当提供 note 时的写入方式：replace（默认，用新深度笔记替换旧简短笔记）、append（追加）、keep（不改笔记）",
                },
                "metadata": {
                    "type": "object",
                    "description": "可选题录补全：{title, authors, year, venue, doi, arxiv, abstract, tags}",
                },
                "merge_items": {
                    "type": "boolean",
                    "description": "false（默认）表示用本次完整 items 替换该篇旧知识点；true 表示保留旧知识点并追加新条目",
                },
                "items": {
                    "type": "array",
                    "description": "原文锚定知识点列表（深度分析建议每篇 10~18 条，覆盖 problem/method/data/result/limitation）",
                    "items": {
                        "type": "object",
                        "properties": {
                            "kind": {
                                "type": "string",
                                "enum": ["problem", "definition", "method", "data", "result", "limitation"],
                            },
                            "text": {"type": "string", "description": "详实准确的中文知识点陈述（保留公式符号、工况条件与具体数值）"},
                            "quote": {"type": "string", "description": "从该页原文逐字照抄的 1~2 句原句（严禁改写或跨页拼接）"},
                            "page": {"type": "integer", "description": "PDF 物理页码（从 1 起算）"},
                            "section": {"type": "string", "description": "所在章节标题"},
                            "concepts": {"type": "array", "items": {"type": "string"}},
                        },
                        "required": ["kind", "text", "quote", "page"],
                    },
                },
                "concepts": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "id": {"type": "string"},
                            "name": {"type": "string"},
                            "english": {"type": "string"},
                            "definition": {"type": "string"},
                            "aliases": {"type": "array", "items": {"type": "string"}},
                        },
                        "required": ["name"],
                    },
                },
                "links": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "from": {"type": "string"},
                            "to": {"type": "string"},
                            "label": {"type": "string"},
                        },
                        "required": ["from", "to", "label"],
                    },
                },
                "claims": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "id": {"type": "string"},
                            "text": {"type": "string"},
                            "topic": {"type": "string"},
                            "evidence": {
                                "type": "array",
                                "items": {
                                    "type": "object",
                                    "properties": {
                                        "stance": {"type": "string", "enum": ["supports", "qualifies", "refutes"]},
                                        "note": {"type": "string"},
                                        "quote": {"type": "string"},
                                        "page": {"type": "integer"},
                                        "section": {"type": "string"},
                                    },
                                    "required": ["quote", "page"],
                                },
                            },
                        },
                        "required": ["text", "evidence"],
                    },
                },
                "ties": {
                    "type": "array",
                    "description": "本篇与库内其他论文的直接对比/承继/同试验关系：[{to, note}]",
                    "items": {
                        "type": "object",
                        "properties": {
                            "to": {"type": "string", "description": "关联目标论文 ID"},
                            "note": {"type": "string", "description": "两篇论文的具体物理/数据关联说明"},
                        },
                        "required": ["to", "note"],
                    },
                },
            },
            "required": ["paper_id"],
        },
    },
    {
        "name": "rebuild_knowledge_graph",
        "description": (
            "全局重构或批量更新跨论文知识图谱（概念本体 concepts、概念有向关系 links、"
            "跨论文科学论断 claims 及论文间关联 ties）。所有论断的 evidence 引句均会逐字对照各篇原文核验。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "replace_all": {
                    "type": "boolean",
                    "description": "true 表示清空旧的 concepts/links/claims/ties 并用本次重构结果原子替换；false 表示增量合并",
                },
                "concepts": {"type": "array", "items": {"type": "object"}},
                "links": {"type": "array", "items": {"type": "object"}},
                "claims": {"type": "array", "items": {"type": "object"}},
                "ties": {"type": "array", "items": {"type": "object"}},
            },
        },
    },
    {
        "name": "update_paper_note",
        "description": "单独更新或追加某篇论文的深度阅读笔记(note)、一句话总结(summary)或标签(tags)，实时同步到所有设备。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "paper_id": {"type": "string"},
                "note": {"type": "string", "description": "Markdown 格式的深度阅读笔记正文"},
                "mode": {
                    "type": "string",
                    "enum": ["replace", "append"],
                    "description": "replace（默认，整体更新笔记）或 append（在末尾追加）",
                },
                "summary": {"type": "string", "description": "可选：同时更新四要素核心概括（为什么/是什么/怎么做/怎么样，150~260字）"},
                "tags": {"type": "array", "items": {"type": "string"}, "description": "可选：要补充的标签"},
            },
            "required": ["paper_id", "note"],
        },
    },
    {
        "name": "add_note",
        "description": "update_paper_note 的兼容别名：将带页码依据的阅读笔记写入指定论文。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "paper_id": {"type": "string"},
                "text": {"type": "string"},
                "mode": {"type": "string", "enum": ["append", "replace"]},
                "passages": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {"page": {"type": "integer"}, "quote": {"type": "string"}},
                    },
                },
            },
            "required": ["paper_id", "text"],
        },
    },
    {
        "name": "submit_review",
        "description": "提交针对待审稿件的逐条审阅意见与库内对照证据，自动核验原句后同步至所有设备的「审阅」页。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "manuscript_id": {"type": "string"},
                "title": {"type": "string"},
                "findings": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "verdict": {
                                "type": "string",
                                "enum": ["contradicted", "inconsistent", "doubtful", "uncited", "supported"],
                            },
                            "severity": {"type": "string", "enum": ["major", "minor", "note"]},
                            "title": {"type": "string"},
                            "page": {"type": "integer"},
                            "section": {"type": "string"},
                            "quote": {"type": "string"},
                            "comment": {"type": "string"},
                            "suggestion": {"type": "string"},
                            "evidence": {"type": "array", "items": {"type": "object"}},
                        },
                        "required": ["title", "comment"],
                    },
                },
            },
            "required": ["findings"],
        },
    },
]


# ---------------------------------------------------------------------------
# MCP JSON-RPC Dispatcher
# ---------------------------------------------------------------------------


class PaperBaseMcpHandler:
    """Executes MCP JSON-RPC 2.0 requests directly against `PaperBaseDB`."""

    def __init__(self, db: PaperBaseDB, smb_library_hint: str = r"P:\PaperBase\library") -> None:
        self.db = db
        self.smb_hint = smb_library_hint

    def handle_payload(self, parsed: Any, actor: str = "codex-mcp") -> Any:
        if isinstance(parsed, list):
            replies = []
            for item in parsed:
                if isinstance(item, dict):
                    res = self._handle_one(item, actor=actor)
                    if res is not None:
                        replies.append(res)
            return replies or None
        if isinstance(parsed, dict):
            return self._handle_one(parsed, actor=actor)
        return self._rpc_error(None, -32600, "无效的 JSON-RPC 请求")

    def _handle_one(self, msg: dict[str, Any], actor: str) -> dict[str, Any] | None:
        has_id = "id" in msg
        req_id = msg.get("id")
        method = str(msg.get("method", ""))
        params = msg.get("params") if isinstance(msg.get("params"), dict) else {}

        # JSON-RPC notifications (e.g. `notifications/initialized`) have no `id`
        if not has_id:
            return None

        if method == "initialize":
            requested = str(params.get("protocolVersion", "2025-03-26"))
            proto = requested if requested in ("2025-03-26", "2024-11-05") else "2025-03-26"
            stats = self.db.stats()
            agent_cfg = self.db.get_agent_config()
            summary_spec = str(agent_cfg.get("summary_spec", "")).strip()
            return self._rpc_result(
                req_id,
                {
                    "protocolVersion": proto,
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": {"name": "paperbase-nas", "version": __version__},
                    "instructions": (
                        f"已直连 PaperBase 2TB NAS SQLite+FTS5 文献数据库（当前收录 {stats['papers']} 篇文献、"
                        f"{stats['pdfs']} 份 PDF、{stats['pages_indexed']} 页全文索引、{stats['knowledge_items']} 条知识点）。\n"
                        "工作流建议：\n"
                        "1. 盘点待补全或总结过浅的论文：调用 `audit_library_gaps`。\n"
                        "2. 深度阅读某篇论文：调用 `get_paper` 查看现有档案，再调用 `read_paper_pages` 分段通读全文各页。\n"
                        "3. 写回深度总结、结构化笔记与知识点：调用 `save_paper_knowledge`（每条 item 的 `quote` 必须逐字复制自 `read_paper_pages` 返回的当页原文，服务端会自动核验并实时同步到所有设备）。\n"
                        f"4. 核心概括 (`summary`) 现行规范：\n{summary_spec}"
                    ),
                },
            )

        if method == "ping":
            return self._rpc_result(req_id, {})

        if method == "tools/list":
            return self._rpc_result(req_id, {"tools": MCP_TOOLS})

        if method == "tools/call":
            tool_name = str(params.get("name", "")).strip()
            args = params.get("arguments") if isinstance(params.get("arguments"), dict) else {}
            try:
                payload, is_err = self._call_tool(tool_name, args, actor=actor)
                pretty = json.dumps(payload, ensure_ascii=False, indent=2)
                return self._rpc_result(
                    req_id,
                    {
                        "content": [{"type": "text", "text": pretty}],
                        "structuredContent": payload,
                        "isError": is_err,
                    },
                )
            except Exception as exc:
                return self._rpc_result(
                    req_id,
                    {
                        "content": [{"type": "text", "text": f"工具执行异常: {exc}"}],
                        "isError": True,
                    },
                )

        return self._rpc_error(req_id, -32601, f"不支持的 MCP 方法: {method}")

    @staticmethod
    def _rpc_result(req_id: Any, result: dict[str, Any]) -> dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "result": result}

    @staticmethod
    def _rpc_error(req_id: Any, code: int, message: str) -> dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}

    # ------------------------------------------------------------------ tool implementations

    def _resolve_collection_ids(self, conn: Any, col_query: str) -> set[str]:
        q = col_query.strip().lower()
        if not q:
            return set()
        rows = conn.execute("SELECT id, name FROM collections WHERE deleted=0").fetchall()
        return {r["id"] for r in rows if r["id"].lower() == q or q in r["name"].lower()}

    def _paper_paths(self, paper_id: str, file_rel: str) -> dict[str, str]:
        out: dict[str, str] = {}
        if file_rel:
            nas_pdf = self.db.pdf_path_for(file_rel)
            if nas_pdf:
                out["nas_pdf_path"] = str(nas_pdf)
            rel_win = file_rel.replace("/", "\\")
            out["windows_smb_pdf_path"] = f"{self.smb_hint}\\{rel_win}"
        out["nas_text_path"] = str(self.db.library_root / "index" / "text" / f"{paper_id}.txt")
        out["windows_smb_text_path"] = f"{self.smb_hint}\\index\\text\\{paper_id}.txt"
        return out

    def _call_tool(
        self,
        name: str,
        args: dict[str, Any],
        *,
        actor: str,
    ) -> tuple[dict[str, Any], bool]:
        if name == "audit_library_gaps":
            return self._tool_audit_gaps(args), False
        if name == "list_papers":
            return self._tool_list_papers(args), False
        if name == "get_paper":
            return self._tool_get_paper(args)
        if name in ("read_paper_pages", "open_passage"):
            return self._tool_read_pages(args)
        if name == "search_evidence":
            return self._tool_search_evidence(args)
        if name == "find_similar":
            return self._tool_find_similar(args)
        if name == "get_claim":
            return self._tool_get_claim(args), False
        if name == "save_paper_knowledge":
            return self._tool_save_knowledge(args, actor=actor)
        if name == "rebuild_knowledge_graph":
            return self._tool_rebuild_knowledge_graph(args, actor=actor)
        if name in ("update_paper_note", "add_note"):
            return self._tool_update_note(args, actor=actor)
        if name == "submit_review":
            return self._tool_submit_review(args, actor=actor)
        return {"error": f"未知工具: {name}"}, True

    def _tool_audit_gaps(self, args: dict[str, Any]) -> dict[str, Any]:
        conn = self.db._conn()
        col_filter = self._resolve_collection_ids(conn, str(args.get("collection", "")))
        has_col_arg = bool(str(args.get("collection", "")).strip())
        q = str(args.get("query", "")).strip().lower()
        min_sum = int(args.get("min_summary_chars", 100))
        min_note = int(args.get("min_note_chars", 380))
        min_items = int(args.get("min_items", 10))
        lim = max(1, min(int(args.get("limit", 40)), 200))

        rows = conn.execute(
            """
            SELECT p.*,
                   (SELECT COUNT(*) FROM knowledge_items k WHERE k.paper_id=p.id AND k.deleted=0) AS k_cnt,
                   (SELECT COUNT(DISTINCT k.kind) FROM knowledge_items k WHERE k.paper_id=p.id AND k.deleted=0) AS kind_cnt,
                   (SELECT COUNT(*) FROM paper_pages pg WHERE pg.paper_id=p.id) AS pg_cnt
            FROM papers p
            WHERE p.deleted=0 AND p.kind != 'manuscript'
            ORDER BY p.added_at DESC
            """
        ).fetchall()

        unanalyzed: list[dict[str, Any]] = []
        shallow: list[dict[str, Any]] = []
        missing_pdf: list[dict[str, Any]] = []

        for r in rows:
            cols = json.loads(r["collections_json"])
            if has_col_arg and not (col_filter and any(c in col_filter for c in cols)):
                continue
            if q and not (
                q in r["title"].lower()
                or q in r["summary"].lower()
                or q in r["abstract"].lower()
                or q in r["authors_json"].lower()
            ):
                continue

            has_pdf_or_pages = int(r["bytes"] or 0) > 0 or int(r["pg_cnt"] or 0) > 0
            sum_len = len((r["summary"] or "").strip())
            note_len = len((r["note"] or "").strip())
            k_cnt = int(r["k_cnt"] or 0)
            pg_cnt = int(r["pg_cnt"] or 0)

            brief = {
                "paper_id": r["id"],
                "title": r["title"],
                "year": r["year"],
                "venue": r["venue"],
                "indexed_pages": pg_cnt,
                "knowledge_items": k_cnt,
                "summary_chars": sum_len,
                "note_chars": note_len,
                "current_summary": r["summary"],
            }

            if not has_pdf_or_pages:
                missing_pdf.append(
                    {
                        "paper_id": r["id"],
                        "title": r["title"],
                        "year": r["year"],
                        "doi": r["doi"],
                        "arxiv": r["arxiv"],
                    }
                )
            elif k_cnt == 0:
                unanalyzed.append(brief)
            else:
                reasons: list[str] = []
                if r["state"] == "waiting":
                    reasons.append("状态仍为待补全(waiting)")
                if sum_len < min_sum:
                    reasons.append(f"summary偏短({sum_len}<{min_sum}字)")
                if note_len < min_note:
                    reasons.append(f"note不够详细({note_len}<{min_note}字)")
                if k_cnt < min_items:
                    reasons.append(f"知识点偏少({k_cnt}<{min_items}条)")
                if reasons:
                    shallow.append({**brief, "reasons": reasons})

        # Sort shallow papers by fewest knowledge items & shortest summary/note first
        shallow.sort(key=lambda x: (x["knowledge_items"], x["summary_chars"] + x["note_chars"]))

        return {
            "thresholds": {
                "min_summary_chars": min_sum,
                "min_note_chars": min_note,
                "min_items": min_items,
            },
            "counts": {
                "unanalyzed_with_pdf": len(unanalyzed),
                "shallow_analysis_with_pdf": len(shallow),
                "missing_pdf_records": len(missing_pdf),
            },
            "unanalyzed_with_pdf": unanalyzed[:lim],
            "shallow_analysis_with_pdf": shallow[:lim],
            "missing_pdf_records": missing_pdf[:lim],
        }

    def _tool_list_papers(self, args: dict[str, Any]) -> dict[str, Any]:
        conn = self.db._conn()
        col_names = {
            r["id"]: r["name"]
            for r in conn.execute("SELECT id, name FROM collections WHERE deleted=0")
        }
        col_arg = str(args.get("collection", "")).strip()
        col_filter = self._resolve_collection_ids(conn, col_arg) if col_arg else set()
        state_arg = str(args.get("state", "")).strip().lower()
        tag_arg = str(args.get("tag", "")).strip().lower()
        q_arg = str(args.get("query", "")).strip().lower()
        y_from = args.get("year_from")
        y_to = args.get("year_to")
        offset = max(0, int(args.get("offset", 0)))
        limit = max(1, min(int(args.get("limit", 50)), 200))

        rows = conn.execute(
            """
            SELECT p.*,
                   (SELECT COUNT(*) FROM knowledge_items k WHERE k.paper_id=p.id AND k.deleted=0) AS k_cnt,
                   (SELECT COUNT(*) FROM paper_pages pg WHERE pg.paper_id=p.id) AS pg_cnt
            FROM papers p
            WHERE p.deleted=0 AND p.kind != 'manuscript'
            ORDER BY COALESCE(p.year, 0) DESC, p.id ASC
            """
        ).fetchall()

        matched: list[dict[str, Any]] = []
        for r in rows:
            if state_arg and r["state"].lower() != state_arg:
                continue
            cols = json.loads(r["collections_json"])
            if col_arg and not (col_filter and any(c in col_filter for c in cols)):
                continue
            tags = json.loads(r["tags_json"])
            if tag_arg and not any(tag_arg == str(t).lower() for t in tags):
                continue
            yr = r["year"]
            if y_from is not None and (yr is None or int(yr) < int(y_from)):
                continue
            if y_to is not None and (yr is None or int(yr) > int(y_to)):
                continue
            if q_arg and not (
                q_arg in r["title"].lower()
                or q_arg in r["summary"].lower()
                or q_arg in r["authors_json"].lower()
                or q_arg in r["id"].lower()
            ):
                continue

            matched.append(
                {
                    "paper_id": r["id"],
                    "title": r["title"],
                    "authors": json.loads(r["authors_json"]),
                    "year": r["year"],
                    "venue": r["venue"],
                    "doi": r["doi"],
                    "state": r["state"],
                    "has_pdf": int(r["bytes"] or 0) > 0,
                    "indexed_pages": int(r["pg_cnt"] or 0),
                    "knowledge_items": int(r["k_cnt"] or 0),
                    "summary_chars": len((r["summary"] or "").strip()),
                    "note_chars": len((r["note"] or "").strip()),
                    "summary": r["summary"],
                    "collections": [col_names.get(c, c) for c in cols],
                    "tags": tags,
                    **self._paper_paths(r["id"], r["file_rel"]),
                }
            )

        return {
            "total": len(matched),
            "offset": offset,
            "limit": limit,
            "collections": [{"id": cid, "name": cname} for cid, cname in col_names.items()],
            "papers": matched[offset : offset + limit],
        }

    def _tool_get_paper(self, args: dict[str, Any]) -> tuple[dict[str, Any], bool]:
        pid = str(args.get("paper_id", "")).strip()
        if not pid:
            return {"error": "paper_id 不能为空"}, True
        dossier = self.db.get_paper_dossier(pid)
        if dossier is None:
            return {"error": f"未找到论文 {pid}"}, True
        paper = dossier["paper"]
        return {
            **dossier,
            **self._paper_paths(pid, str(paper.get("file", ""))),
        }, False

    def _tool_read_pages(self, args: dict[str, Any]) -> tuple[dict[str, Any], bool]:
        pid = str(args.get("paper_id", "")).strip()
        if not pid:
            return {"error": "paper_id 不能为空"}, True
        conn = self.db._conn()
        prow = conn.execute("SELECT id, title, pages FROM papers WHERE id=? AND deleted=0", (pid,)).fetchone()
        if not prow:
            return {"error": f"未找到论文 {pid}"}, True

        total_rows = conn.execute(
            "SELECT MAX(page_num) AS max_p, COUNT(*) AS cnt FROM paper_pages WHERE paper_id=?",
            (pid,),
        ).fetchone()
        total_pages = int(total_rows["max_p"] or 0) if total_rows else 0
        if total_pages == 0:
            return {
                "error": f"论文 {pid} 尚未建立逐页文本索引（可能是无 PDF 原文的题录）",
                "paper_id": pid,
            }, True

        single_page = args.get("page")
        start_p = int(args.get("start_page") or single_page or 1)
        end_p = int(args.get("end_page") or single_page or start_p)
        start_p = max(1, start_p)
        end_p = min(total_pages, max(start_p, min(end_p, start_p + 14)))
        quote = str(args.get("quote", "")).strip()

        page_rows = conn.execute(
            "SELECT page_num, char_count, text FROM paper_pages WHERE paper_id=? AND page_num BETWEEN ? AND ? ORDER BY page_num",
            (pid, start_p, end_p),
        ).fetchall()

        pages_out = []
        quote_located = False
        for r in page_rows:
            txt = r["text"]
            entry: dict[str, Any] = {
                "page": int(r["page_num"]),
                "char_count": int(r["char_count"]),
                "text": txt,
            }
            if quote:
                span = locate_quote_in_page(txt, quote)
                if span is not None:
                    quote_located = True
                    c_from = max(0, span[0] - 400)
                    c_to = min(len(txt), span[1] + 400)
                    entry["quote_found"] = True
                    entry["matched_excerpt"] = txt[c_from:c_to]
                else:
                    entry["quote_found"] = False
            pages_out.append(entry)

        return {
            "paper_id": pid,
            "title": prow["title"],
            "total_indexed_pages": total_pages,
            "start_page": start_p,
            "end_page": end_p,
            "has_more_pages": end_p < total_pages,
            **({"quote_found_in_range": quote_located} if quote else {}),
            "pages": pages_out,
        }, False

    def _tool_search_evidence(self, args: dict[str, Any]) -> tuple[dict[str, Any], bool]:
        query = str(args.get("query", "")).strip()
        if not query:
            return {"error": "query 不能为空"}, True
        pid = str(args.get("paper_id", "")).strip()
        kinds = {str(k).strip().lower() for k in (args.get("kinds") or []) if str(k).strip()}
        limit = max(1, min(int(args.get("limit", 15)), 50))

        raw_hits = self.db.search_fts(query, paper_id=pid, limit=limit * 2)
        conn = self.db._conn()
        paper_titles = {
            r["id"]: (r["title"], r["year"])
            for r in conn.execute("SELECT id, title, year FROM papers WHERE deleted=0")
        }

        k_hits = []
        for item in raw_hits["knowledge_hits"]:
            if kinds and item["kind"].lower() not in kinds:
                continue
            title, yr = paper_titles.get(item["paperId"], ("", None))
            k_hits.append({**item, "paper_title": title, "year": yr})
            if len(k_hits) >= limit:
                break

        p_hits = []
        for ph in raw_hits["page_hits"][:limit]:
            title, yr = paper_titles.get(ph["paperId"], ("", None))
            p_hits.append({**ph, "paper_title": title, "year": yr})

        # Also match cross-paper claims
        like = f"%{query}%"
        claim_rows = conn.execute(
            "SELECT * FROM claims WHERE text LIKE ? OR topic LIKE ? LIMIT 5",
            (like, like),
        ).fetchall()
        claims = [
            {
                "id": r["id"],
                "text": r["text"],
                "topic": r["topic"],
                "evidence": json.loads(r["evidence_json"]),
            }
            for r in claim_rows
        ]

        return {
            "query": query,
            "knowledge_hits": k_hits,
            "page_text_hits": p_hits,
            "related_claims": claims,
        }, False

    def _tool_find_similar(self, args: dict[str, Any]) -> tuple[dict[str, Any], bool]:
        pid = str(args.get("paper_id", "")).strip()
        text = str(args.get("text", "")).strip()
        limit = max(1, min(int(args.get("limit", 8)), 25))
        conn = self.db._conn()

        if pid:
            my_concepts: set[str] = set()
            for r in conn.execute(
                "SELECT concepts_json FROM knowledge_items WHERE paper_id=? AND deleted=0",
                (pid,),
            ):
                my_concepts.update(json.loads(r["concepts_json"]))
            ties = {
                r["to_id"]: r["note"]
                for r in conn.execute("SELECT to_id, note FROM paper_ties WHERE from_id=?", (pid,))
            }
            ties.update(
                {
                    r["from_id"]: r["note"]
                    for r in conn.execute("SELECT from_id, note FROM paper_ties WHERE to_id=?", (pid,))
                }
            )
            scores: dict[str, tuple[float, str]] = {}
            for other_id, note in ties.items():
                scores[other_id] = (1.0, f"关联：{note}")
            if my_concepts:
                for r in conn.execute(
                    "SELECT paper_id, concepts_json FROM knowledge_items WHERE paper_id!=? AND deleted=0",
                    (pid,),
                ):
                    oid = r["paper_id"]
                    overlap = my_concepts.intersection(json.loads(r["concepts_json"]))
                    if overlap:
                        prev_sc, prev_rs = scores.get(oid, (0.0, ""))
                        sc = prev_sc + len(overlap) * 0.25
                        rs = prev_rs or f"共享概念：{', '.join(sorted(overlap)[:4])}"
                        scores[oid] = (sc, rs)
            ranked = sorted(scores.items(), key=lambda kv: kv[1][0], reverse=True)[:limit]
            out = []
            for oid, (sc, reason) in ranked:
                prow = conn.execute("SELECT id, title, year, summary FROM papers WHERE id=? AND deleted=0", (oid,)).fetchone()
                if prow:
                    out.append(
                        {
                            "paper_id": prow["id"],
                            "title": prow["title"],
                            "year": prow["year"],
                            "summary": prow["summary"],
                            "score": round(sc, 3),
                            "reason": reason,
                        }
                    )
            return {"paper_id": pid, "similar": out}, False

        if not text:
            return {"error": "请提供 paper_id 或 text"}, True

        hits = self.db.search_fts(text, limit=30)
        by_paper: dict[str, list[str]] = {}
        for h in hits["knowledge_hits"]:
            by_paper.setdefault(h["paperId"], []).append(h["text"])
        for h in hits["page_hits"]:
            by_paper.setdefault(h["paperId"], []).append(h["snippet"])
        ranked_ids = sorted(by_paper.keys(), key=lambda k: len(by_paper[k]), reverse=True)[:limit]
        out = []
        for oid in ranked_ids:
            prow = conn.execute("SELECT id, title, year, summary FROM papers WHERE id=? AND deleted=0", (oid,)).fetchone()
            if prow:
                out.append(
                    {
                        "paper_id": prow["id"],
                        "title": prow["title"],
                        "year": prow["year"],
                        "summary": prow["summary"],
                        "matched_snippets": by_paper[oid][:2],
                    }
                )
        return {"text": text, "similar": out}, False

    def _tool_get_claim(self, args: dict[str, Any]) -> dict[str, Any]:
        cid = str(args.get("claim_id", "")).strip()
        text = str(args.get("text", "")).strip()
        conn = self.db._conn()
        if cid:
            rows = conn.execute("SELECT * FROM claims WHERE id=?", (cid,)).fetchall()
        elif text:
            like = f"%{text}%"
            rows = conn.execute(
                "SELECT * FROM claims WHERE text LIKE ? OR topic LIKE ? LIMIT 15",
                (like, like),
            ).fetchall()
        else:
            rows = conn.execute("SELECT * FROM claims ORDER BY id LIMIT 25").fetchall()
        return {
            "claims": [
                {
                    "claim_id": r["id"],
                    "text": r["text"],
                    "topic": r["topic"],
                    "evidence": json.loads(r["evidence_json"]),
                }
                for r in rows
            ]
        }

    def _tool_save_knowledge(
        self,
        args: dict[str, Any],
        *,
        actor: str,
    ) -> tuple[dict[str, Any], bool]:
        pid = str(args.get("paper_id") or args.get("paperId") or "").strip()
        if not pid:
            return {"error": "paper_id 不能为空"}, True

        with self.db._write_lock:
            conn = self.db._conn()
            prow = conn.execute("SELECT * FROM papers WHERE id=? AND deleted=0", (pid,)).fetchone()
            if prow is None:
                return {"error": f"未找到论文 {pid}"}, True
            if prow["kind"] == "manuscript":
                return {"error": "待审稿件不能写入知识库"}, True

            pages_by_num = {
                int(r["page_num"]): str(r["text"])
                for r in conn.execute(
                    "SELECT page_num, text FROM paper_pages WHERE paper_id=?",
                    (pid,),
                )
            }

            ts = now_iso()
            merge_items = bool(args.get("merge_items", False))
            raw_items = args.get("items")
            verified_items: list[dict[str, Any]] = []
            rejected_items: list[dict[str, Any]] = []

            # Upsert concepts & concept links first so items can reference them
            for c in args.get("concepts") or []:
                if not isinstance(c, dict):
                    continue
                cname = str(c.get("name", "")).strip()
                cid = _slugify_concept(str(c.get("id", "")), str(c.get("english") or cname))
                if cid and cname:
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO concepts (id, name, english, definition, aliases_json, updated_at, revision)
                        VALUES (?, ?, ?, ?, ?, ?, 1)
                        """,
                        (
                            cid,
                            cname,
                            str(c.get("english", "")).strip(),
                            str(c.get("definition", "")).strip(),
                            json.dumps(c.get("aliases") or [], ensure_ascii=False),
                            ts,
                        ),
                    )

            for link in args.get("links") or []:
                if isinstance(link, dict):
                    f_id = _slugify_concept(str(link.get("from", "")), "")
                    t_id = _slugify_concept(str(link.get("to", "")), "")
                    lbl = str(link.get("label", "")).strip()
                    if f_id and t_id and lbl:
                        conn.execute(
                            """
                            INSERT OR REPLACE INTO concept_links (from_id, to_id, label, updated_at, revision)
                            VALUES (?, ?, ?, ?, 1)
                            """,
                            (f_id, t_id, lbl, ts),
                        )

            if isinstance(raw_items, list):
                for item in raw_items:
                    if not isinstance(item, dict):
                        continue
                    txt = str(item.get("text", "")).strip()
                    raw_q = str(item.get("quote", "")).strip()
                    req_page = int(item.get("page", 1) or 1)
                    if not txt or not raw_q:
                        continue
                    hit = verify_quote_across_pages(pages_by_num, raw_q, req_page)
                    if hit is None:
                        rejected_items.append(
                            {
                                "requested_page": req_page,
                                "quote": raw_q[:140],
                                "reason": "未能在论文各页原文中逐字定位该引句，请调用 read_paper_pages 复制原文原句",
                            }
                        )
                        continue
                    v_page, v_quote = hit
                    kind = str(item.get("kind", "result")).strip().lower()
                    if kind not in ("problem", "definition", "method", "data", "result", "limitation"):
                        kind = "result"
                    concepts_norm = [
                        _slugify_concept(str(cid), str(cid))
                        for cid in (item.get("concepts") or [])
                        if str(cid).strip()
                    ]
                    verified_items.append(
                        {
                            "kind": kind,
                            "text": txt,
                            "quote": v_quote,
                            "page": v_page,
                            "section": str(item.get("section", "")).strip(),
                            "concepts": concepts_norm,
                        }
                    )

                # Only replace existing items if either merge_items=True or at least 1 valid item was verified (or raw_items was empty intentionally)
                if raw_items and not verified_items and rejected_items:
                    return {
                        "status": "rejected_all_quotes",
                        "paper_id": pid,
                        "verified_items": 0,
                        "rejected_items": rejected_items,
                        "message": "提交的所有 quote 均未通过原文逐字校验，原有知识点未被覆盖。请用 read_paper_pages 读取当页原文并逐字照抄 quote。",
                    }, True

                start_idx = 1
                if not merge_items:
                    conn.execute("UPDATE knowledge_items SET deleted=1, updated_at=? WHERE paper_id=?", (ts, pid))
                    conn.execute("DELETE FROM knowledge_fts WHERE paper_id=?", (pid,))
                else:
                    row_cnt = conn.execute(
                        "SELECT COUNT(*) FROM knowledge_items WHERE paper_id=?",
                        (pid,),
                    ).fetchone()
                    start_idx = (int(row_cnt[0]) if row_cnt else 0) + 1

                for offset_i, vi in enumerate(verified_items):
                    iid = f"{pid}#{start_idx + offset_i}"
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
                            vi["kind"],
                            vi["text"],
                            vi["quote"],
                            vi["page"],
                            vi["section"],
                            json.dumps(vi["concepts"], ensure_ascii=False),
                            ts,
                        ),
                    )
                    conn.execute(
                        "INSERT INTO knowledge_fts (item_id, paper_id, text, quote, section) VALUES (?, ?, ?, ?, ?)",
                        (iid, pid, vi["text"], vi["quote"], vi["section"]),
                    )

            # Upsert cross-paper claims with verbatim evidence verification
            verified_claims = 0
            for cl in args.get("claims") or []:
                if not isinstance(cl, dict):
                    continue
                cl_text = str(cl.get("text", "")).strip()
                if not cl_text:
                    continue
                new_evs = []
                for ev in cl.get("evidence") or []:
                    if not isinstance(ev, dict):
                        continue
                    hit = verify_quote_across_pages(
                        pages_by_num,
                        str(ev.get("quote", "")),
                        int(ev.get("page", 1) or 1),
                    )
                    if hit is not None:
                        new_evs.append(
                            {
                                "paperId": pid,
                                "stance": str(ev.get("stance", "supports")),
                                "note": str(ev.get("note", "")).strip(),
                                "page": hit[0],
                                "section": str(ev.get("section", "")).strip(),
                                "quote": hit[1],
                            }
                        )
                if not new_evs:
                    continue
                existing_cl = conn.execute(
                    "SELECT * FROM claims WHERE id=? OR text=?",
                    (str(cl.get("id", "")), cl_text),
                ).fetchone()
                if existing_cl:
                    cid = existing_cl["id"]
                    kept_evs = [
                        e for e in json.loads(existing_cl["evidence_json"]) if e.get("paperId") != pid
                    ]
                    merged_evs = kept_evs + new_evs
                    conn.execute(
                        "UPDATE claims SET evidence_json=?, updated_at=?, revision=revision+1 WHERE id=?",
                        (json.dumps(merged_evs, ensure_ascii=False), ts, cid),
                    )
                else:
                    cid = str(cl.get("id", "")).strip() or f"cl-{hashlib.sha1(cl_text.encode('utf-8')).hexdigest()[:10]}"
                    conn.execute(
                        "INSERT OR REPLACE INTO claims (id, text, topic, evidence_json, updated_at, revision) VALUES (?, ?, ?, ?, ?, 1)",
                        (
                            cid,
                            cl_text,
                            str(cl.get("topic", "")).strip(),
                            json.dumps(new_evs, ensure_ascii=False),
                            ts,
                        ),
                    )
                verified_claims += 1

            # Update paper summary, optional deep note, and optional metadata
            new_summary = str(args.get("summary", "")).strip() or prow["summary"]
            raw_note = str(args.get("note", "")).strip()
            note_mode = str(args.get("note_mode", "replace")).strip().lower()
            new_note = prow["note"]
            if raw_note and note_mode != "keep":
                if note_mode == "append" and prow["note"].strip():
                    new_note = prow["note"].rstrip() + "\n\n" + raw_note
                else:
                    new_note = raw_note

            meta = args.get("metadata") if isinstance(args.get("metadata"), dict) else {}
            new_title = str(meta.get("title", "")).strip() or prow["title"]
            new_authors = (
                json.dumps(meta["authors"], ensure_ascii=False)
                if isinstance(meta.get("authors"), list) and meta["authors"]
                else prow["authors_json"]
            )
            new_year = int(meta["year"]) if meta.get("year") is not None else prow["year"]
            new_venue = str(meta.get("venue", "")).strip() or prow["venue"]
            new_doi = str(meta.get("doi", "")).strip() or prow["doi"]
            new_arxiv = str(meta.get("arxiv", "")).strip() or prow["arxiv"]
            new_abstract = str(meta.get("abstract", "")).strip() or prow["abstract"]
            existing_tags = json.loads(prow["tags_json"])
            if isinstance(meta.get("tags"), list):
                if meta.get("replace_tags"):
                    existing_tags = [str(t).strip() for t in meta["tags"] if str(t).strip()]
                else:
                    for t in meta["tags"]:
                        ts_clean = str(t).strip()
                        if ts_clean and ts_clean not in existing_tags:
                            existing_tags.append(ts_clean)

            existing_cols = json.loads(prow["collections_json"])
            if isinstance(meta.get("collections"), list) and meta["collections"]:
                valid_col_ids = {
                    r["id"] for r in conn.execute("SELECT id FROM collections WHERE deleted=0")
                }
                picked_cols = [str(c).strip() for c in meta["collections"] if str(c).strip() in valid_col_ids]
                if picked_cols:
                    existing_cols = picked_cols

            verified_ties = 0
            raw_ties = args.get("ties")
            if isinstance(raw_ties, list):
                valid_pids = {
                    r["id"] for r in conn.execute("SELECT id FROM papers WHERE deleted=0")
                }
                if not merge_items:
                    conn.execute("DELETE FROM paper_ties WHERE from_id=?", (pid,))
                for tie in raw_ties:
                    if not isinstance(tie, dict):
                        continue
                    to_id = str(tie.get("to") or tie.get("to_id") or "").strip()
                    tnote = str(tie.get("note", "")).strip()
                    if to_id and to_id != pid and to_id in valid_pids and tnote:
                        conn.execute(
                            """
                            INSERT OR REPLACE INTO paper_ties (from_id, to_id, note, updated_at, revision)
                            VALUES (?, ?, ?, ?, 1)
                            """,
                            (pid, to_id, tnote, ts),
                        )
                        verified_ties += 1

            has_pdf = int(prow["bytes"] or 0) > 0 or bool(pages_by_num)
            new_state = "ready" if has_pdf else "noFile"

            last_seq = self.db._record_event(
                conn,
                paper_id=pid,
                entity_type="knowledge",
                entity_id=pid,
                action="enrich",
                summary=(
                    f"AI 深度更新了总结与知识库（核验入库 {len(verified_items)} 条知识点"
                    f"{'，同步更新深度笔记' if raw_note and note_mode != 'keep' else ''}）"
                ),
                actor=actor,
                ts=ts,
            )

            conn.execute(
                """
                UPDATE papers
                SET title=?, authors_json=?, year=?, venue=?, doi=?, arxiv=?,
                    abstract=?, summary=?, note=?, tags_json=?, collections_json=?,
                    state=?, state_note='', updated_at=?, revision=?
                WHERE id=?
                """,
                (
                    new_title,
                    new_authors,
                    new_year,
                    new_venue,
                    new_doi,
                    new_arxiv,
                    new_abstract,
                    new_summary,
                    new_note,
                    json.dumps(existing_tags, ensure_ascii=False),
                    json.dumps(existing_cols, ensure_ascii=False),
                    new_state,
                    ts,
                    last_seq,
                    pid,
                ),
            )
            conn.commit()
            self.db._export_library_json(conn)
            self.db._export_knowledge_json(conn)

        self.db._notify_listeners(last_seq)
        return {
            "status": "saved",
            "paper_id": pid,
            "seq": last_seq,
            "state": new_state,
            "summary_chars": len(new_summary),
            "note_chars": len(new_note),
            "verified_items": len(verified_items),
            "verified_claims": verified_claims,
            "verified_ties": verified_ties,
            "rejected_items": rejected_items,
            "message": "已通过原文核验并写入 2TB NAS SQLite 数据库，所有在线设备将实时收到同步更新。",
        }, False

    def _tool_rebuild_knowledge_graph(
        self,
        args: dict[str, Any],
        *,
        actor: str,
    ) -> tuple[dict[str, Any], bool]:
        replace_all = bool(args.get("replace_all", True))
        raw_concepts = args.get("concepts") if isinstance(args.get("concepts"), list) else []
        raw_links = args.get("links") if isinstance(args.get("links"), list) else []
        raw_claims = args.get("claims") if isinstance(args.get("claims"), list) else []
        raw_ties = args.get("ties") if isinstance(args.get("ties"), list) else []

        with self.db._write_lock:
            conn = self.db._conn()
            ts = now_iso()
            valid_pids = {
                r["id"] for r in conn.execute("SELECT id FROM papers WHERE deleted=0")
            }
            page_cache: dict[str, dict[int, str]] = {}

            def get_pages(target_pid: str) -> dict[int, str]:
                if target_pid not in page_cache:
                    page_cache[target_pid] = {
                        int(r["page_num"]): str(r["text"])
                        for r in conn.execute(
                            "SELECT page_num, text FROM paper_pages WHERE paper_id=?",
                            (target_pid,),
                        )
                    }
                return page_cache[target_pid]

            # Pre-verify claims before wiping old tables if replace_all is requested
            prepared_claims: list[tuple[str, str, str, list[dict[str, Any]]]] = []
            rejected_evidence: list[dict[str, Any]] = []
            total_verified_evidence = 0

            for idx, cl in enumerate(raw_claims, 1):
                if not isinstance(cl, dict):
                    continue
                cl_text = str(cl.get("text", "")).strip()
                if not cl_text:
                    continue
                cl_topic = str(cl.get("topic", "")).strip()
                cid = str(cl.get("id", "")).strip() or f"claim-{idx:03d}"
                evs_verified: list[dict[str, Any]] = []
                for ev in cl.get("evidence") or []:
                    if not isinstance(ev, dict):
                        continue
                    ev_pid = str(ev.get("paperId") or ev.get("paper_id") or "").strip()
                    ev_q = str(ev.get("quote", "")).strip()
                    ev_pg = int(ev.get("page", 1) or 1)
                    if not ev_pid or ev_pid not in valid_pids or not ev_q:
                        rejected_evidence.append(
                            {"claim_id": cid, "paper_id": ev_pid, "page": ev_pg, "reason": "无效 paper_id 或空 quote"}
                        )
                        continue
                    hit = verify_quote_across_pages(get_pages(ev_pid), ev_q, ev_pg)
                    if hit is None:
                        rejected_evidence.append(
                            {
                                "claim_id": cid,
                                "paper_id": ev_pid,
                                "page": ev_pg,
                                "quote": ev_q[:120],
                                "reason": "原文未逐字匹配该引句",
                            }
                        )
                        continue
                    stance = str(ev.get("stance", "supports")).strip().lower()
                    if stance not in ("supports", "qualifies", "refutes"):
                        stance = "supports"
                    evs_verified.append(
                        {
                            "paperId": ev_pid,
                            "stance": stance,
                            "note": str(ev.get("note", "")).strip(),
                            "page": hit[0],
                            "section": str(ev.get("section", "")).strip(),
                            "quote": hit[1],
                        }
                    )
                if evs_verified:
                    prepared_claims.append((cid, cl_text, cl_topic, evs_verified))
                    total_verified_evidence += len(evs_verified)

            if replace_all:
                if raw_concepts:
                    conn.execute("DELETE FROM concepts")
                if raw_links:
                    conn.execute("DELETE FROM concept_links")
                if prepared_claims:
                    conn.execute("DELETE FROM claims")
                if raw_ties:
                    conn.execute("DELETE FROM paper_ties")

            concepts_written = 0
            for c in raw_concepts:
                if not isinstance(c, dict):
                    continue
                cname = str(c.get("name", "")).strip()
                cid = _slugify_concept(str(c.get("id", "")), str(c.get("english") or cname))
                if cid and cname:
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO concepts (id, name, english, definition, aliases_json, updated_at, revision)
                        VALUES (?, ?, ?, ?, ?, ?, 1)
                        """,
                        (
                            cid,
                            cname,
                            str(c.get("english", "")).strip(),
                            str(c.get("definition", "")).strip(),
                            json.dumps([str(a).strip() for a in (c.get("aliases") or []) if str(a).strip()], ensure_ascii=False),
                            ts,
                        ),
                    )
                    concepts_written += 1

            known_cids = {r["id"] for r in conn.execute("SELECT id FROM concepts")}
            # Also auto-ensure any concept ID referenced by knowledge_items is present in concepts
            for r in conn.execute("SELECT DISTINCT concepts_json FROM knowledge_items WHERE deleted=0"):
                for ref_cid in json.loads(r["concepts_json"]):
                    scid = _slugify_concept(str(ref_cid), str(ref_cid))
                    if scid and scid not in known_cids:
                        conn.execute(
                            """
                            INSERT OR IGNORE INTO concepts (id, name, english, definition, aliases_json, updated_at, revision)
                            VALUES (?, ?, ?, '', '[]', ?, 1)
                            """,
                            (scid, scid, scid.replace("-", " "), ts),
                        )
                        known_cids.add(scid)

            links_written = 0
            for link in raw_links:
                if not isinstance(link, dict):
                    continue
                f_id = _slugify_concept(str(link.get("from", "")), "")
                t_id = _slugify_concept(str(link.get("to", "")), "")
                lbl = str(link.get("label", "")).strip()
                if f_id and t_id and f_id != t_id and lbl and f_id in known_cids and t_id in known_cids:
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO concept_links (from_id, to_id, label, updated_at, revision)
                        VALUES (?, ?, ?, ?, 1)
                        """,
                        (f_id, t_id, lbl, ts),
                    )
                    links_written += 1

            for cid, cl_text, cl_topic, evs in prepared_claims:
                conn.execute(
                    """
                    INSERT OR REPLACE INTO claims (id, text, topic, evidence_json, updated_at, revision)
                    VALUES (?, ?, ?, ?, ?, 1)
                    """,
                    (cid, cl_text, cl_topic, json.dumps(evs, ensure_ascii=False), ts),
                )

            ties_written = 0
            for tie in raw_ties:
                if not isinstance(tie, dict):
                    continue
                f_id = str(tie.get("from") or tie.get("from_id") or "").strip()
                t_id = str(tie.get("to") or tie.get("to_id") or "").strip()
                tnote = str(tie.get("note", "")).strip()
                if f_id and t_id and f_id != t_id and f_id in valid_pids and t_id in valid_pids and tnote:
                    conn.execute(
                        """
                        INSERT OR REPLACE INTO paper_ties (from_id, to_id, note, updated_at, revision)
                        VALUES (?, ?, ?, ?, 1)
                        """,
                        (f_id, t_id, tnote, ts),
                    )
                    ties_written += 1

            last_seq = self.db._record_event(
                conn,
                paper_id="",
                entity_type="knowledge",
                entity_id="global-graph",
                action="rebuild_graph",
                summary=(
                    f"重构全局知识图谱（{concepts_written} 个概念、{links_written} 条概念关系、"
                    f"{len(prepared_claims)} 条跨篇论断、{ties_written} 条文献关联）"
                ),
                actor=actor,
                ts=ts,
            )
            conn.commit()
            self.db._export_knowledge_json(conn)

        self.db._notify_listeners(last_seq)
        return {
            "status": "rebuilt",
            "seq": last_seq,
            "concepts_written": concepts_written,
            "links_written": links_written,
            "claims_written": len(prepared_claims),
            "verified_evidence_count": total_verified_evidence,
            "ties_written": ties_written,
            "rejected_evidence": rejected_evidence,
        }, False

    def _tool_update_note(
        self,
        args: dict[str, Any],
        *,
        actor: str,
    ) -> tuple[dict[str, Any], bool]:
        pid = str(args.get("paper_id") or args.get("paperId") or "").strip()
        note_body = str(args.get("note") or args.get("text") or "").strip()
        if not pid or not note_body:
            return {"error": "paper_id 与 note 不能为空"}, True
        mode = str(args.get("mode", "replace")).strip().lower()
        new_sum_arg = str(args.get("summary", "")).strip()

        with self.db._write_lock:
            conn = self.db._conn()
            prow = conn.execute("SELECT * FROM papers WHERE id=? AND deleted=0", (pid,)).fetchone()
            if prow is None:
                return {"error": f"未找到论文 {pid}"}, True

            pages_by_num = {
                int(r["page_num"]): str(r["text"])
                for r in conn.execute("SELECT page_num, text FROM paper_pages WHERE paper_id=?", (pid,))
            }
            verified_refs: list[str] = []
            for ps in args.get("passages") or []:
                if isinstance(ps, dict):
                    q = str(ps.get("quote", "")).strip()
                    pg = int(ps.get("page", 1) or 1)
                    if q:
                        hit = verify_quote_across_pages(pages_by_num, q, pg)
                        if hit:
                            verified_refs.append(f"第 {hit[0]} 页")

            if verified_refs:
                note_body = f"{note_body}\n（核验依据：{'、'.join(dict.fromkeys(verified_refs))}）"

            final_note = (
                f"{prow['note'].rstrip()}\n\n{note_body}"
                if mode == "append" and prow["note"].strip()
                else note_body
            )
            final_summary = new_sum_arg if new_sum_arg else prow["summary"]
            tags = json.loads(prow["tags_json"])
            for t in args.get("tags") or []:
                tc = str(t).strip()
                if tc and tc not in tags:
                    tags.append(tc)

            ts = now_iso()
            last_seq = self.db._record_event(
                conn,
                paper_id=pid,
                entity_type="paper",
                entity_id=pid,
                action="update_note",
                summary=f"AI 更新了深度阅读笔记（{len(final_note)} 字）",
                actor=actor,
                ts=ts,
            )
            conn.execute(
                "UPDATE papers SET note=?, summary=?, tags_json=?, updated_at=?, revision=? WHERE id=?",
                (final_note, final_summary, json.dumps(tags, ensure_ascii=False), ts, last_seq, pid),
            )
            conn.commit()
            self.db._export_library_json(conn)

        self.db._notify_listeners(last_seq)
        return {
            "status": "saved",
            "paper_id": pid,
            "seq": last_seq,
            "note_chars": len(final_note),
            "summary_chars": len(final_summary),
        }, False

    def _tool_submit_review(
        self,
        args: dict[str, Any],
        *,
        actor: str,
    ) -> tuple[dict[str, Any], bool]:
        raw_findings = args.get("findings")
        if not isinstance(raw_findings, list) or not raw_findings:
            return {"error": "findings 不能为空"}, True

        ms_id = str(args.get("manuscript_id") or args.get("manuscriptId") or "").strip()
        with self.db._write_lock:
            conn = self.db._conn()
            if not ms_id:
                ms_row = conn.execute(
                    "SELECT id, title FROM papers WHERE kind='manuscript' AND deleted=0 ORDER BY added_at DESC LIMIT 1"
                ).fetchone()
                if ms_row:
                    ms_id = ms_row["id"]

            page_cache: dict[str, dict[int, str]] = {}

            def get_pages(target_pid: str) -> dict[int, str]:
                if target_pid not in page_cache:
                    page_cache[target_pid] = {
                        int(r["page_num"]): str(r["text"])
                        for r in conn.execute(
                            "SELECT page_num, text FROM paper_pages WHERE paper_id=?",
                            (target_pid,),
                        )
                    }
                return page_cache[target_pid]

            verified_findings = []
            for idx, f in enumerate(raw_findings, 1):
                if not isinstance(f, dict):
                    continue
                f_quote = str(f.get("quote", "")).strip()
                f_page = int(f.get("page", 1) or 1)
                if ms_id and f_quote:
                    ms_pages = get_pages(ms_id)
                    if ms_pages:
                        hit = verify_quote_across_pages(ms_pages, f_quote, f_page)
                        if hit:
                            f_page, f_quote = hit

                ev_out = []
                for ev in f.get("evidence") or []:
                    if not isinstance(ev, dict):
                        continue
                    ev_pid = str(ev.get("paper_id") or ev.get("paperId") or "").strip()
                    ev_q = str(ev.get("quote", "")).strip()
                    ev_pg = int(ev.get("page", 1) or 1)
                    if not ev_pid or not ev_q:
                        continue
                    ev_pages = get_pages(ev_pid)
                    hit = verify_quote_across_pages(ev_pages, ev_q, ev_pg)
                    if hit is not None:
                        ev_out.append(
                            {
                                "paperId": ev_pid,
                                "stance": str(ev.get("stance", "supports")),
                                "note": str(ev.get("note", "")).strip(),
                                "page": hit[0],
                                "section": str(ev.get("section", "")).strip(),
                                "quote": hit[1],
                            }
                        )
                verified_findings.append(
                    {
                        "id": f"fd-{idx}",
                        "verdict": str(f.get("verdict", "doubtful")),
                        "severity": str(f.get("severity", "minor")),
                        "title": str(f.get("title", f"审阅意见 {idx}")),
                        "page": f_page,
                        "section": str(f.get("section", "")),
                        "quote": f_quote,
                        "comment": str(f.get("comment", "")),
                        "suggestion": str(f.get("suggestion", "")),
                        "evidence": ev_out,
                        "decision": "open",
                    }
                )

            rid = f"rev-{int(time.time() * 1000):x}"
            title = str(args.get("title", "")).strip() or "外部 Agent 审阅报告"
            ts = now_iso()
            last_seq = self.db._record_event(
                conn,
                paper_id=ms_id,
                entity_type="review",
                entity_id=rid,
                action="create",
                summary=f"提交审阅报告：{title}（{len(verified_findings)} 条意见）",
                actor=actor,
                ts=ts,
            )
            conn.execute(
                """
                INSERT INTO reviews (
                    id, title, manuscript_id, agent, scope_json, checks_json,
                    status, step, findings_json, created_at, updated_at, deleted, revision
                ) VALUES (?, ?, ?, ?, '[]', '[]', 'done', 5, ?, ?, ?, 0, ?)
                """,
                (
                    rid,
                    title,
                    ms_id,
                    actor,
                    json.dumps(verified_findings, ensure_ascii=False),
                    ts,
                    ts,
                    last_seq,
                ),
            )
            conn.commit()
            self.db._export_library_json(conn)

        self.db._notify_listeners(last_seq)
        return {
            "status": "recorded",
            "review_id": rid,
            "seq": last_seq,
            "findings_count": len(verified_findings),
        }, False
