# 后端与 MCP 接口说明

应用默认装载 [LocalBackend](../client/lib/data/local_backend.dart) 与本地 MCP 服务 [PaperMcpServer](../client/lib/data/mcp_server.dart)（均实现或对接 [backend.dart](../client/lib/data/backend.dart) 中的 `PaperBackend` 抽象；测试环境仍可单独使用 [LibraryBackend](../client/lib/data/library_backend.dart) 或 [DemoBackend](../client/lib/data/demo_backend.dart)）。

## 1. 职责边界

| 模块 | 客户端状态 (`LibraryNotifier` / `SettingsNotifier`) | 本地后端 (`LocalBackend` / `PaperMcpServer`) |
|---|---|---|
| PDF 文件 | 导入、SHA-256 去重、存放、搬家 | 只读 |
| 人写的内容 | 题录修改、标签、合集、笔记、划线、审阅取舍 | 只读；Agent 提交的笔记进入 `index/pending_notes.json`，经人确认后才写入 `library.json` |
| 从论文得出的内容 | 展示、点击原句跳回 PDF 当页高亮 | 逐页文本提取、题录补全、知识抽取与逐字原句校验、概念与论断归并、互引检测 |
| 检索、问答、审阅 | 提问、流式展示、取舍与导出 | 执行（待审稿件受隐私开关保护） |
| 给 Agent 的 MCP 服务 | 开关、端口、密钥生成与权限管理 | 监听 `127.0.0.1`、校验 `Origin` 与密钥 SHA-256、鉴权执行、实时记录调用 |

## 2. 文库文件夹结构

```
PaperBase/
  library.json             题录、合集、划线、审阅任务、Agent 密钥摘要
  settings.json            界面偏好、Agent 端口、联网题录开关与模型配置
  watch.json               监视文件夹已扫描记录
  papers/                  复制入库的 PDF，文件名为论文 id
  backups/                 桌面端恢复备份前自动留存的快照
  *.json.bak               上一次原子写入前的备份
  index/                   由后端生成与维护，随文库文件夹一起搬家
    knowledge.json         知识条目、概念、关系、论断与论文关联（一条记录占一行）
    text/<id>.txt          逐页纯文本，每页以 `=== 第 N 页 ===` 分隔（从 1 起算）
    digests/<sha256>.json  按 PDF 内容摘要缓存的抽取结果，重导同文件直接复用
    calls.json             Agent 与审阅工具调用记录
    pending_notes.json     等待用户确认写入的 Agent 笔记建议
```

默认位于用户目录下的 `PaperBase`；换过位置后路径记在系统应用支持目录的 `home.txt` 中。启动参数 `--library=<文件夹>` 与环境变量 `PAPERBASE_HOME` 优先。

## 3. 核心流程与质量约束

1. **原句逐字校验（[pdf_extractor.dart](../client/lib/data/pdf_extractor.dart) / [quotes.dart](../client/lib/data/quotes.dart)）**：
   模型输出的每条 `quote` 都会在对应 PDF 页（含相邻页码偏差修正）执行 `locateQuote` 比对（忽略换行、连字符、合字与弯直引号差异，要求匹配跨度不低于原句 75%）。无法在 PDF 中定位的句子一律丢弃，保证阅读器总能跳回真凭实据。
2. **页码统一为 PDF 物理页码**（从 1 数起），不是印在版面上的期刊页码。
3. **待审稿件隔离**：`kind == manuscript` 的文件绝不进入知识库，也不会出现在任何检索、列表或单篇读取工具的返回中；当模型地址非本机（`127.0.0.1` / `localhost`）且未开启“允许把待审稿件发往外部模型服务”时，禁止将稿件正文发往外部接口。
4. **联网题录补全（[metadata_lookup.dart](../client/lib/data/metadata_lookup.dart)）**：仅凭 DOI 请求 Crossref（`api.crossref.org`）或凭 arXiv 编号请求 arXiv Atom 接口（`export.arxiv.org`），可在设置中随时关闭。

## 4. 本地 MCP 服务（Streamable HTTP）

默认地址为 `http://127.0.0.1:7423/mcp`。“工具 → Agent 接入”中可一键复制客户端配置：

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

### 安全机制

- 仅绑定 `127.0.0.1` 回环地址，并拦截非本机 `Origin` 请求头，防止网页借浏览器跨域试探。
- 密钥以 `pb_` 开头，明文只在生成时显示一次，`library.json` 仅保存小写十六进制 SHA-256。
- 停用或已删除的密钥返回 `401`；越权调用返回 JSON-RPC `-32003` 错误，并记入调用记录（`ok: false`）。

### 可调用工具

| 工具 | 所需权限 | 主要参数 | 返回内容 |
|---|---|---|---|
| `search_evidence` | `search` | `query`，可选 `collections` `kinds` `mode` `limit` | 带逐字原句、PDF 页码、论文简称/标题的证据列表及相关跨论文论断（与界面“Agent 看到的”完全一致） |
| `find_similar` | `search` | `paper_id` 或 `text`，可选 `limit` | 相近论文列表、得分与相近理由 |
| `list_papers` | `search` | 可选 `collection` `tag` `query` `year_from` `year_to` `offset` `limit` | 题录列表与合集字典 |
| `get_paper` | `read` | `paper_id` | 单篇完整题录、摘要、互引记录与全部已抽取知识条目 |
| `open_passage` | `read` | `paper_id` `page`，可选 `quote` | PDF 指定页原文（传入 `quote` 时定位并截取其上下文窗口） |
| `get_claim` | `claims` | 可选 `claim_id` 或 `text` | 论断及支持（`supports`）、限定（`qualifies`）、反驳（`refutes`）它的全部原文证据 |
| `add_note` | `write` | `paper_id` `text`，可选 `passages` | 提交至“待确认的笔记”，用户确认追加或替换后写入论文笔记 |
| `submit_review` | `write` | `findings`，可选 `manuscript_id` `title` `scope` | 将外部 Agent 的结构化审阅意见与库内证据直接送达“审阅”页 |
