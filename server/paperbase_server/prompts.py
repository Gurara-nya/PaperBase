"""Built-in high-quality prompt presets, four-element summary specification,
and template rendering for PaperBase remote & local external Agent analysis.
"""

from __future__ import annotations

from typing import Any

DEFAULT_SUMMARY_SPEC = (
    "中文核心概括必须控制在 150~260 字，逻辑连贯、可读性强（避免机械罗列零散参数），"
    "且完整交代以下四个要素（建议按“为什么 → 是什么 → 怎么做 → 怎么样”组织）：\n"
    "1. 【研究目标 / 为什么】：针对什么未解决的科学问题、工程痛点或现有方法局限，本文旨在解决或验证什么目标；\n"
    "2. 【研究对象 / 是什么】：具体研究的物理体系、材料/工质、几何构型、现象或理论对象；\n"
    "3. 【研究方法 / 怎么做】：采用的核心实验手段、理论推导、数值模型或算法，以及关键变量与工况范围；\n"
    "4. 【效果与结论 / 怎么样】：取得的核心定量结果、性能提升/误差表现、关键机理结论，以及适用条件或主要局限。"
)

DEFAULT_MODEL = "gpt-6.3-astra"
DEFAULT_EFFORT = "high"

DEFAULT_CODEX_MODELS: list[dict[str, Any]] = [
    {
        "id": "gpt-6.3-astra",
        "displayName": "GPT-6.3-Astra",
        "description": "旗舰主力模型，深度文献精读与机理提炼效果最佳",
        "defaultReasoningEffort": "high",
        "supportedReasoningEfforts": ["low", "medium", "high", "xhigh", "max", "ultra"],
    },
    {
        "id": "gpt-6.2-astra",
        "displayName": "GPT-6.2-Astra",
        "description": "上一代旗舰推理模型，稳定可靠",
        "defaultReasoningEffort": "high",
        "supportedReasoningEfforts": ["low", "medium", "high", "xhigh", "max", "ultra"],
    },
    {
        "id": "gpt-6.2-sol",
        "displayName": "GPT-6.2-Sol",
        "description": "速度与质量均衡的日常分析模型",
        "defaultReasoningEffort": "medium",
        "supportedReasoningEfforts": ["low", "medium", "high", "xhigh", "max", "ultra"],
    },
    {
        "id": "gpt-6.1-terra",
        "displayName": "GPT-6.1 Terra",
        "description": "高效通用模型，擅长图表与结构理解",
        "defaultReasoningEffort": "medium",
        "supportedReasoningEfforts": ["low", "medium", "high", "xhigh", "max", "ultra"],
    },
    {
        "id": "gpt-6-luna",
        "displayName": "GPT-6-Luna",
        "description": "轻量高速模型，适合快速初筛或批量速览",
        "defaultReasoningEffort": "medium",
        "supportedReasoningEfforts": ["low", "medium", "high", "xhigh", "max"],
    },
]

BUILTIN_PROMPT_PRESETS: list[dict[str, Any]] = [
    {
        "id": "deep_full",
        "name": "完整深度解析（推荐）",
        "description": "通读全文，输出四要素核心概括、结构化深度导读笔记、10~18 条原文锚定知识点与概念/论断关联。",
        "builtin": True,
        "template": (
            "你正在执行 PaperBase 远程文献深度解析任务。请仅通过已连接的 `paperbase` MCP 工具读取与写回数据库，"
            "**严禁修改本地代码仓库中的任何文件**。\n\n"
            "### 目标文献\n"
            "{{paper_list}}\n\n"
            "### 执行步骤\n"
            "1. 对每篇目标文献，先调用 `get_paper(paper_id=...)` 检查题录、页数与现有记录。\n"
            "2. 调用 `read_paper_pages(paper_id=..., start_page=..., end_page=...)`（每次最多 15 页，长文分段读完），完整通读正文与结论。\n"
            "3. 如题录存在缺失或错误（标题、作者、年份、期刊、DOI、摘要），顺手在 `metadata` 中补全。\n"
            "4. 调用 `save_paper_knowledge` 写回数据库（`merge_items=false`, `note_mode='replace'`），须满足：\n"
            "   - **核心概括 (`summary`)**：严格遵守下方【核心概括四要素规范】。\n"
            "   - **深度导读笔记 (`note`)**：使用清晰 Markdown，包含：① 研究背景与核心问题；② 实验装置/控制方程/方法与关键工况范围；"
            "③ 核心定量结果与物理机理（注明关键图表页码）；④ 模型假设、适用边界与主要局限。\n"
            "   - **原文锚定知识点 (`items`)**：抽取 10~18 条高价值知识点，覆盖 `problem`、`definition`、`method`、`data`、`result`、`limitation`。"
            "每条 `quote` 必须**逐字原样复制**自 `read_paper_pages` 返回的对应物理页原文，严禁改写或跨页拼接。\n"
            "   - **概念与跨篇关联 (`concepts` / `links` / `claims` / `ties`)**：提炼核心专业概念，并尽量关联库内已有论断或相关文献。\n"
            "5. 若 `save_paper_knowledge` 返回有未通过校验的 `rejected_items`，请核对页码与原句后修正补交。\n\n"
            "### 核心概括四要素规范\n"
            "{{summary_spec}}\n\n"
            "{{extra_instructions}}\n"
            "完成后，用简洁中文汇报每篇写入的核心概括字数、知识点通过条数及关键发现。"
        ),
    },
    {
        "id": "summary_rewrite",
        "name": "仅重写四要素概括与导读",
        "description": "保留现有原文知识点，精读后高质量重写「核心概括（四要素）」与结构化导读笔记。",
        "builtin": True,
        "template": (
            "你正在执行 PaperBase 文献概括升级任务。请仅使用 `paperbase` MCP 工具，**严禁修改本地代码文件**。\n\n"
            "### 目标文献\n"
            "{{paper_list}}\n\n"
            "### 执行步骤\n"
            "1. 调用 `get_paper` 查看当前概括、笔记、已有知识点与页数。\n"
            "2. 调用 `read_paper_pages` 精读摘要、引言（明确研究目标与痛点）、方法核心段及结果与结论页。\n"
            "3. 调用 `update_paper_note(paper_id=..., mode='replace', summary=..., note=...)` 写回升级后的核心概括与导读笔记（保留现有知识点不动）。\n\n"
            "### 核心概括四要素规范\n"
            "{{summary_spec}}\n\n"
            "### 导读笔记要求\n"
            "采用结构化 Markdown（核心目标、研究对象与工况、方法亮点、核心定量结论、局限与重点页码），便于手机端快速复盘。\n\n"
            "{{extra_instructions}}\n"
            "完成后，简洁汇报重写后的核心概括内容。"
        ),
    },
    {
        "id": "pdf_updated",
        "name": "PDF 补全 / 更新后全面重析",
        "description": "适合在手机或电脑刚补上 PDF 或替换新版全文后使用：核对题录、清除占位说明并全量重建知识。",
        "builtin": True,
        "template": (
            "用户刚刚在 PaperBase 中补全或更新了以下文献的 PDF 原文，请你基于最新提取的逐页全文做一次完整重新解析。"
            "仅使用 `paperbase` MCP 工具，**严禁修改本地代码文件**。\n\n"
            "### 目标文献\n"
            "{{paper_list}}\n\n"
            "### 执行步骤\n"
            "1. 调用 `get_paper` 查看现有记录与最新 `indexed_pages`。\n"
            "2. 调用 `read_paper_pages` 分段通读全文各页，核对首页真实题录（标题、作者、年份、期刊/会议、DOI、摘要）并在 `metadata` 中修正补全。\n"
            "3. 彻底替换原有的“【待补全文 PDF】”或过时简略内容，调用 `save_paper_knowledge(merge_items=false, note_mode='replace', ...)` 写回：\n"
            "   - 严格符合四要素规范的全新 `summary`；\n"
            "   - 详实的结构化 Markdown 导读 `note`（含关键图表页码）；\n"
            "   - 10~18 条逐字原句核验通过的 `items`（覆盖 problem/method/data/result/limitation）及概念/论断。\n\n"
            "### 核心概括四要素规范\n"
            "{{summary_spec}}\n\n"
            "{{extra_instructions}}\n"
            "完成后，简洁汇报题录补全情况、核心概括与通过核验的知识点数量。"
        ),
    },
    {
        "id": "quick_scan",
        "name": "快速四要素速览",
        "description": "轻量高效，聚焦目标、对象、方法与核心结果，输出四要素概括 + 6~10 条关键知识点。",
        "builtin": True,
        "template": (
            "你正在执行 PaperBase 快速文献速览解析任务。仅使用 `paperbase` MCP 工具，**严禁修改本地代码文件**。\n\n"
            "### 目标文献\n"
            "{{paper_list}}\n\n"
            "### 执行步骤\n"
            "1. 调用 `get_paper` 与 `read_paper_pages` 快速通读摘要、引言、方法概述及结果/结论章节。\n"
            "2. 调用 `save_paper_knowledge(merge_items=false, note_mode='replace', ...)` 写回：\n"
            "   - 严格符合下方四要素规范的 `summary`；\n"
            "   - 简明结构化 `note`（300~500 字，提炼要点与关键页码）；\n"
            "   - 6~10 条核心逐字原句锚定 `items`（优先覆盖 problem、method、result、limitation）。\n\n"
            "### 核心概括四要素规范\n"
            "{{summary_spec}}\n\n"
            "{{extra_instructions}}\n"
            "完成后简洁汇报结果。"
        ),
    },
]

_PRESETS_BY_ID = {p["id"]: p for p in BUILTIN_PROMPT_PRESETS}


def default_agent_config() -> dict[str, Any]:
    return {
        "default_model": DEFAULT_MODEL,
        "default_effort": DEFAULT_EFFORT,
        "active_preset_id": "deep_full",
        "summary_spec": DEFAULT_SUMMARY_SPEC,
        "prompt_template": _PRESETS_BY_ID["deep_full"]["template"],
        "custom_presets": [],
        "updated_at": "",
    }


def merge_presets(config: dict[str, Any]) -> list[dict[str, Any]]:
    """Returns built-in presets followed by user-defined custom presets."""
    out = [dict(p) for p in BUILTIN_PROMPT_PRESETS]
    builtin_ids = {p["id"] for p in out}
    for raw in config.get("custom_presets", []) or []:
        if not isinstance(raw, dict):
            continue
        pid = str(raw.get("id", "")).strip()
        name = str(raw.get("name", "")).strip()
        tmpl = str(raw.get("template", "")).strip()
        if not pid or not name or not tmpl or pid in builtin_ids:
            continue
        out.append(
            {
                "id": pid,
                "name": name,
                "description": str(raw.get("description", "")).strip() or "自定义提示词预设",
                "builtin": False,
                "template": tmpl,
            }
        )
    return out


def resolve_preset_template(config: dict[str, Any], preset_id: str) -> str:
    pid = (preset_id or "").strip()
    if pid:
        for preset in merge_presets(config):
            if preset["id"] == pid:
                return str(preset["template"])
    tmpl = str(config.get("prompt_template", "")).strip()
    return tmpl or str(_PRESETS_BY_ID["deep_full"]["template"])


def render_analysis_prompt(
    *,
    papers: list[dict[str, Any]],
    template: str,
    summary_spec: str,
    extra_instructions: str = "",
) -> str:
    """Renders the final prompt sent to Codex with clean placeholder substitution."""
    clean_summary_spec = (summary_spec or "").strip() or DEFAULT_SUMMARY_SPEC
    clean_extra = (extra_instructions or "").strip()

    paper_lines: list[str] = []
    for idx, p in enumerate(papers, start=1):
        pid = str(p.get("id", "")).strip()
        title = str(p.get("title", "")).strip() or pid
        authors = p.get("authors") or []
        authors_str = "、".join(str(a) for a in authors[:6]) if isinstance(authors, list) else str(authors)
        year = str(p.get("year") or "")
        venue = str(p.get("venue") or "")
        pages = int(p.get("indexed_pages") or p.get("pages") or 0)
        meta_bits = [bit for bit in (authors_str, year, venue, f"{pages} 页" if pages > 0 else "") if bit]
        meta_suffix = f"（{' · '.join(meta_bits)}）" if meta_bits else ""
        paper_lines.append(f"{idx}. `paper_id`: `{pid}` — 《{title}》{meta_suffix}")

    paper_list_block = "\n".join(paper_lines) if paper_lines else "（请先调用 audit_library_gaps 查看待分析文献）"
    first = papers[0] if papers else {}
    first_authors = first.get("authors") or []
    first_authors_str = (
        "、".join(str(a) for a in first_authors[:6]) if isinstance(first_authors, list) else str(first_authors)
    )

    extra_block = (
        f"### 用户本次特别注入的要求（最高优先级）\n{clean_extra}\n"
        if clean_extra
        else ""
    )

    rendered = (template or "").strip() or str(_PRESETS_BY_ID["deep_full"]["template"])
    has_summary_placeholder = "{{summary_spec}}" in rendered
    has_extra_placeholder = "{{extra_instructions}}" in rendered
    has_paper_placeholder = "{{paper_list}}" in rendered or "{{paper_id}}" in rendered

    replacements = {
        "{{paper_list}}": paper_list_block,
        "{{paper_id}}": str(first.get("id", "")),
        "{{title}}": str(first.get("title", "")),
        "{{authors}}": first_authors_str,
        "{{year}}": str(first.get("year") or ""),
        "{{venue}}": str(first.get("venue") or ""),
        "{{pages}}": str(first.get("indexed_pages") or first.get("pages") or 0),
        "{{summary_spec}}": clean_summary_spec,
        "{{extra_instructions}}": extra_block,
    }
    for key, val in replacements.items():
        rendered = rendered.replace(key, val)

    # If the user wrote a freeform custom prompt without placeholders, still attach
    # target papers, summary spec, and extra instructions cleanly.
    append_parts: list[str] = []
    if not has_paper_placeholder and paper_lines:
        append_parts.append(f"### 目标文献\n{paper_list_block}")
    if not has_summary_placeholder and clean_summary_spec:
        append_parts.append(f"### 核心概括四要素规范\n{clean_summary_spec}")
    if not has_extra_placeholder and clean_extra:
        append_parts.append(f"### 用户本次特别注入的要求（最高优先级）\n{clean_extra}")
    if append_parts:
        rendered = rendered.rstrip() + "\n\n" + "\n\n".join(append_parts)

    return rendered.strip()
