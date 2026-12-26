# PaperBase NAS Server (`paperbase_server`)

零外部第三方 Python 依赖（纯标准库 `sqlite3` WAL + FTS5 全文检索 + `ThreadingHTTPServer`）的文献库数据库与按需流式同步服务端。

## 核心特性

1. **单篇级结构化 SQLite WAL 数据库**
   - 每篇文献独立维护题录、PDF `SHA-256` 校验摘要、逐页全文索引（`paper_pages` + FTS5 `trigram`/`unicode61`）、原文锚定知识点（`knowledge_items`）、划线批注（`highlights`，含 `Lumina PDF` 双向批注）、**持久化问答记录（`qa_records`）**与**单调递增变更历史（`paper_history.seq`）**。
   - **重要存储约束**：SQLite WAL 数据库文件（`--db-path`）必须存放在 Linux 原生本地文件系统（如 `ext4` 的私有 `0700` 目录）并仅由本进程读写，切勿通过 Windows SMB 挂载盘并发打开 `.sqlite3-wal`。
   - 所有变更自动原子镜像回 `<library>/library.json`、`<library>/index/knowledge.json` 与 `<library>/index/qa_history.json`，并自动轮询消费外部 Agent 投递到 `<library>/index/inbox/*.json` 的提取结果。

2. **全链路流式与按需传输（拒绝全量死拉取）**
   - `GET /api/v1/stream/bootstrap`：`application/x-ndjson` 分块渐进流式引导。
   - `GET /api/v1/changes?since=<seq>`：轻量游标增量同步。
   - `GET /api/v1/events`：`text/event-stream` (SSE) 实时变更推送。
   - `GET /api/v1/papers/<id>/pdf`：标准 RFC 9110 `Range: bytes=start-end` (`206 Partial Content`, `64 KiB` 流式分片) + `ETag: "<sha256>"` (`304 Not Modified`) + `?force=1` 强制重拉。
   - `PUT /api/v1/papers/<id>/pdf`：流式分块上传并校验 `SHA-256`，原子替换后推进全局 `seq`。
   - `GET /api/v1/papers/<id>/pages/<num>`、`GET / POST /api/v1/papers/<id>/qa`、`GET /api/v1/papers/<id>/history`：无需下载整份 PDF 即可按需调阅单页文本、检索问答与历史记录。

3. **24/7 原生 MCP 检索与深度补全回写（`POST /mcp` + `paperbase_mcp_stdio.py`）**
   - 原生支持 MCP JSON-RPC 2.0（`2025-03-26` / `2024-11-05`），外部 Agent（如本机 GPT Codex、Claude Code）无需等待桌面端打开即可直连 SQLite + FTS5 数据库。
   - 内置 11 个 MCP 工具：`audit_library_gaps`（自动盘点未分析或总结过浅的论文）、`list_papers`、`get_paper`、`read_paper_pages`（分段读取各页全文）/`open_passage`、`search_evidence`、`find_similar`、`get_claim`、`save_paper_knowledge`（支持同时更新详实 `summary`、结构化深度 `note`、题录补全与经原文逐字核验的 `items`/`claims`，并通过 SSE 秒级推送至所有设备）、`update_paper_note`/`add_note`、`submit_review`。
   - `server/paperbase_mcp_stdio.py` 提供零依赖 Stdio 桥接，自动读取本地 `PaperBase/library/settings.json` 并在局域网直连与公网 HTTPS 转发间自动选路。

## 启动示例

```bash
PYTHONPATH=./server python3 -m paperbase_server \
  --host 0.0.0.0 \
  --port 7424 \
  --db-path /srv/nas/NAS-2TB/数据/.paperbase-db/paperbase.sqlite3 \
  --library-root /srv/nas/NAS-2TB/数据/PaperBase/library \
  --token-file ~/.config/paperbase-nas/token
```

运行单元测试：

```bash
PYTHONPATH=./server python3 -m unittest discover -v -s server/tests -p "test_*.py"
```
