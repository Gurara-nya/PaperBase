# 外部 Agent 文件协议与 MCP 接口说明

PaperBase 本身**不内置大模型调用**。应用只负责本地论文存储、PDFium 逐页纯文本提取、原句逐字核验、知识检索展示以及与 [Lumina PDF](https://github.com/Gurara-nya/Lumina-PDF) 的批注同步；知识抽取与稿件审阅全部交由外部 Agent 通过**本地文件目录**或**本地 MCP 服务**完成。

## 1. 文库目录结构（外部 Agent 先看这里）

```
PaperBase/
  AGENTS.md                由应用自动生成并刷新的外部 Agent 操作指南（含待处理清单与回写模板）
  library.json             题录、合集、划线、审阅记录与密钥摘要（应用运行时由应用维护，勿直接覆盖）
  settings.json            界面偏好、MCP 端口、联网题录开关与 Lumina PDF 路径
  papers/<id>.pdf          复制入库的 PDF 原文（“只记原位置”的论文见 manifest.json 中的 pdf_path）
  index/
    manifest.json          实时机器清单：所有论文与待审稿件的 id、状态、绝对 pdf_path、text_path
    text/<id>.txt          内置 PDFium 提取的逐页纯文本，每页前有一行 `=== 第 N 页 ===`（从 1 起算）
    knowledge.json         结构化知识条目、概念、关系、跨论文论断与论文关联（一条记录占一行）
    inbox/                 外部 Agent 文件回写投递箱（放入 .json 自动热加载并校验归档至 inbox/done/）
    digests/<sha256>.json  按 PDF SHA-256 缓存的抽取结果
    calls.json             MCP 工具调用记录
    pending_notes.json     等待用户确认写入的 Agent 笔记建议
```

## 2. 外部 Agent 的两种工作方式

### 方式一：直接读写本地文件（无需连接端口，PaperBase 关着也能用）

1. 读取文库根目录的 `AGENTS.md` 与 `index/manifest.json`，获取 `pending_papers`（待抽取知识的论文）或 `manuscripts`（待审稿件）各自的 `pdf_path` 与 `text_path`（`index/text/<id>.txt`）。
2. 直接按行检索 `index/knowledge.json` 或搜索 `index/text/*.txt` 中的原文证据。
3. 将抽取好的论文知识或稿件审阅结果写成 JSON 文件放入 `index/inbox/<任意名称>.json`（完整 JSON 模板见自动生成的 `AGENTS.md`）。
   - PaperBase 运行中通过目录监听自动消费 `index/inbox/*.json`，对每条 `quote` 在 PDF 对应页做 `locateQuote` 逐字校验，合并进 `index/knowledge.json`、将论文标为 `ready` 或把审阅报告送入“审阅”页，最后将投递文件移入 `index/inbox/done/`。
   - 也可以在 PaperBase 关闭时直接按行编辑 `index/knowledge.json`，下次启动（或点“解析与索引 → 重新读取索引”）会自动同步状态。

### 方式二：直连 24/7 NAS SQLite 数据库 MCP（推荐：Codex / Claude 随时可用，无需打开桌面端）

PaperBase NAS 服务端（默认端口 `7424`，同时支持局域网直连与 VPS HTTPS 转发）原生内置 **`POST /mcp`**（JSON-RPC 2.0，兼容 MCP `2025-03-26` 与 `2024-11-05`），直连 2TB NAS 上的 SQLite WAL + FTS5 全文数据库。

仓库内附带零第三方依赖的 Stdio 桥接脚本 `server/paperbase_mcp_stdio.py`，会自动从本机 `PaperBase/library/settings.json` 读取连接地址与同步令牌，优先走局域网直连（900ms 探测），在外网时自动无缝切换至 HTTPS 转发地址。

**OpenAI Codex（`~/.codex/config.toml`）配置示例：**

```toml
[mcp_servers.paperbase]
command = 'python'
args = ['G:\Tools\PaperBase\server\paperbase_mcp_stdio.py']
startup_timeout_sec = 30
```

**支持 Streamable HTTP 的 MCP 客户端直连配置：**

```json
{
  "mcpServers": {
    "paperbase": {
      "type": "http",
      "url": "http://<NAS地址>:7424/mcp",
      "headers": { "Authorization": "Bearer <你的NAS同步令牌>" }
    }
  }
}
```

| 工具 | 说明 |
|---|---|
| `audit_library_gaps` | 盘点库内尚未分析（`unanalyzed_with_pdf`）、已有简要分析但总结/笔记/知识点不够深入（`shallow_analysis_with_pdf`，可自定义 `min_summary_chars` / `min_note_chars` / `min_items` 阈值）以及缺少 PDF 原文（`missing_pdf_records`）的论文清单 |
| `list_papers` | 按状态、合集、标签、年份或关键词列出论文题录、字数/知识点统计及 NAS / SMB PDF 路径 |
| `get_paper` | 读取单篇完整档案（题录、现有 summary、阅读笔记、全部知识点、划线、问答与历史记录） |
| `read_paper_pages` | 直接从 SQLite `paper_pages` 分段读取任意页码区间（`start_page..end_page`，单次最多 15 页）完整原文，供 AI 精读全文并复制逐字引句（兼容单页别名 `open_passage`） |
| `search_evidence` | 跨全库检索知识点（`knowledge_fts`）与全部论文原文页（`paper_pages_fts`），返回物理页码、原文证据与关联论断 |
| `find_similar` | 按 `paper_id` 或主题描述查找概念与互引关系最接近的库内论文 |
| `get_claim` | 查询跨论文科学论断及支持（`supports`）、限定（`qualifies`）、反驳（`refutes`）它的各篇原句证据 |
| `save_paper_knowledge` | 将四要素核心概括（`summary`：研究目标/为什么、研究对象/是什么、研究方法/怎么做、效果与结论/怎么样）、结构化 Markdown 导读笔记（`note`，支持 `replace` / `append` / `keep`）、题录补全（`metadata`）、知识点（`items`）、概念（`concepts`）与跨篇论断（`claims`）直接写回 NAS SQLite 数据库；服务端自动逐句防幻觉核验并通过 SSE 实时同步到 Windows / macOS / Android 全设备 |
| `update_paper_note` | 单独补充或重写某篇论文的深度阅读笔记与四要素核心概括（兼容别名 `add_note`） |
| `submit_review` | 将外部 Agent 审阅稿件得到的逐条意见与库内证据写入数据库并同步到所有设备的“审阅”页 |

### 方式二（进阶）：手机 / 桌面端远程触发本机 Codex 解析（v0.12.0+）

NAS 服务端提供远程解析队列与跨设备同步提示词配置接口（`/api/v1/agent/config`、`/api/v1/agent/jobs`、`/api/v1/agent/workers/heartbeat`）。在装有 OpenAI Codex 的电脑上运行 `server/paperbase_codex_worker.py`（Windows 可用 `server/install_windows_worker.ps1` 一键注册开机自启）后，手机、平板或任意桌面端即可：

- 远程选择 Codex 模型（自动同步电脑节点上报的实时模型列表）、思考等级（`low / medium / high / xhigh / max / ultra`）与提示词预设；
- 在发起前临时注入最高优先级补充要求，或在「工具 → 远程 Agent 解析与提示词」中全局编辑四要素核心概括规范与自定义提示词预设；
- 在手机上补全或替换 PDF 后一键发起重析，并实时查看执行日志、取消或修改参数重跑（电脑离线时任务自动排队，开机后继续执行）。

### 方式三：连接桌面端本地 Streamable HTTP MCP（默认 `http://127.0.0.1:7423/mcp`）

在桌面端“工具 → Agent 接入”中创建 `pb_` 密钥并复制客户端配置（当桌面端已开启 NAS 云同步时，通过 `:7423/mcp` 或 `index/inbox/` 回写的知识也会自动同步上推至 NAS 数据库）：

```json
{
  "mcpServers": {
    "paperbase-desktop": {
      "type": "http",
      "url": "http://127.0.0.1:7423/mcp",
      "headers": { "Authorization": "Bearer <你的pb_密钥>" }
    }
  }
}
```

## 3. 质量硬约束

1. **原句逐字照抄**：每条 `quote` 必须逐字来自对应 PDF 物理页（从 1 起算），不跨页；`locateQuote` 校验跨度不足 75% 的句子会被自动丢弃。
2. **待审稿件隔离**：`kind == manuscript` 的稿件绝不进入知识库，也不会出现在任何检索或论文读取结果中。
3. **没有就说没有**：库内未查到只说明论文库尚未收录，严禁编造论文或原句。
