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

### 方式二：连接本地 Streamable HTTP MCP（默认 `http://127.0.0.1:7423/mcp`）

在“工具 → Agent 接入”中创建 `pb_` 密钥并复制客户端配置：

```json
{
  "mcpServers": {
    "paperbase": {
      "type": "http",
      "url": "http://127.0.0.1:7423/mcp",
      "headers": { "Authorization": "Bearer <你的密钥>" }
    }
  }
}
```

| 工具 | 权限 | 说明 |
|---|---|---|
| `list_papers` | `search` | 列出论文题录及本地 `library_root`、`agents_guide`、`pdf_path`、`text_path`，支持按 `state`（如 `waiting`）、合集、标签、年份筛选 |
| `get_paper` | `read` | 读取单篇题录、本地 `pdf_path` / `text_path`、摘要、互引与已有知识条目 |
| `open_passage` | `read` | 读取 PDF 第 `page` 页原文（传入 `quote` 时定位并截取上下文） |
| `search_evidence` | `search` | 混合／概念／关键词检索证据段落与相关跨论文论断 |
| `find_similar` | `search` | 按 `paper_id` 或一段文字查找相近论文 |
| `get_claim` | `claims` | 查询跨论文论断及支持、限定、反驳它的全部原文证据 |
| `save_paper_knowledge` | `write` | 回写单篇的一句话概括、题录补全、知识条目、概念与论断，逐句校验后标为 `ready` |
| `add_note` | `write` | 提交笔记建议，用户在应用内确认追加或替换后写入 |
| `submit_review` | `write` | 将外部审阅的逐条意见与库内证据直接送达“审阅”页 |

## 3. 质量硬约束

1. **原句逐字照抄**：每条 `quote` 必须逐字来自对应 PDF 物理页（从 1 起算），不跨页；`locateQuote` 校验跨度不足 75% 的句子会被自动丢弃。
2. **待审稿件隔离**：`kind == manuscript` 的稿件绝不进入知识库，也不会出现在任何检索或论文读取结果中。
3. **没有就说没有**：库内未查到只说明论文库尚未收录，严禁编造论文或原句。
