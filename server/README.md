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

## 独立随记同步（v0.8.0 起）

客户端将随记保存在本地文库的 `notebook.json`。启用 NAS 同步后，客户端根据 `/api/v1/overview` 中的 `stats.notebook_seq` 检测支持情况。遇到旧服务端时，随记和待同步修改保留在本机，原有文库同步仍可使用。

服务端首次启动时会在现有 SQLite 数据库中新增 `notebook` 表。它独立于文献和全文索引，移除文献不会级联删除随记。备份服务端时，请用 SQLite 在线备份接口保存数据库。仅复制旧版的 `library.json` 无法包含这张表。

经过原有令牌认证的 `POST /api/v1/notebook/sync` 接收 `since` 和 `changes`。每项修改包括 `id`、客户端已知的 `base` 版本、本次 `revision` 和 `data`。删除时显式传入 `data: null`。响应包含 `cursor` 和 `entries`，也会返回本次提交涉及的最新版本。重复提交同一版本不会生成新记录。两台设备并发写入同一条随记时，后提交的客户端保留本机副本。公共变更历史只记录操作类型与随记编号。

## 远程 Agent 解析队列与可调提示词（v0.12.0 起）

服务端新增 `agent_workers` 与 `analysis_jobs` 表及全局同步的提示词配置（`meta.agent_config_json`），使手机端、平板端与桌面端均可远程触发本机 Codex 解析文献，并在任意设备修改模型、思考等级、四要素核心概括规范与提示词模板：

- `GET / PUT /api/v1/agent/config`：读写全局默认模型、思考等级（`low / medium / high / xhigh / max / ultra`）、四要素核心概括规范（研究目标/为什么、研究对象/是什么、研究方法/怎么做、效果与结论/怎么样）、内置与自定义提示词预设，并返回在线执行节点及其上报的实时模型列表。
- `GET / POST /api/v1/agent/jobs`、`GET / DELETE /api/v1/agent/jobs/<id>`、`POST /api/v1/agent/jobs/<id>/(cancel|retry)`：从手机端或桌面端发起单篇/批量解析任务（支持临时注入最高优先级 `extra_instructions` 或覆盖完整提示词）、查看实时流式日志、取消或修改参数重跑。
- `POST /api/v1/agent/workers/heartbeat`、`POST /api/v1/agent/jobs/claim`、`POST /api/v1/agent/jobs/<id>/(progress|complete)`：由本机后台守护进程 `server/paperbase_codex_worker.py` 调用；通过 `/api/v1/events` 的 `event: agent` 实现秒级接单与取消响应。Windows 一键注册开机自启：`powershell -ExecutionPolicy Bypass -File server/install_windows_worker.ps1`。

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
