# 功能清单

PaperBase 支持本地文库管理、原文查证和外部 Agent 接入。可选的 AI 问答与翻译使用你在工具页配置的模型接口。阅读与压感手写批注可与 **[Lumina PDF](https://github.com/Gurara-nya/Lumina-PDF)** 联动。

## 已经能用

**入库与题录**

- 选择或拖入 PDF 与 BibTeX、选择整个文件夹、监视文件夹自动入库
- 支持从系统直接交给 PaperBase：Windows 命令行参数／打开方式、macOS 访达“打开方式”与程序坞拖放、Android 文件管理器／聊天软件／Lumina PDF 的“用 PaperBase 打开”及单／多文件“分享到 PaperBase”
- 首页自动识别标题、DOI 与 arXiv 编号，按文件内容 SHA-256 去重；开启联网查题录后自动向 Crossref 与 arXiv 补全作者、年份、出处与摘要
- 支持 Zotero、JabRef、EndNote 导出的 BibTeX 题录补全与关联 PDF 导入

**整理与备份**

- 合集、标签、星标、未读／在读／已读，支持多选批处理
- 封面网格与列表视图；多维排序与筛选；全库搜索标题、作者、标签、概括、笔记和批注
- 在文库搜索框粘贴 DOI、arXiv 链接或带方括号的文献编号（如 `[F06]`）。库中没有该 DOI 或 arXiv 编号时，点“按编号添加…”核对后再入库。
- 搜索时仍可打开筛选，按有无 PDF、笔记和批注缩小范围。标签较多时可搜索或展开，已选标签始终可见。点筛选条上的 × 可清除附加条件，保留搜索词、视图和合集。
- 从概览的“待补 PDF”直接查看缺少原文的论文。“有 PDF”表示已关联原文，NAS 上尚未下载到本机的 PDF 也算在内。
- 单选或多选论文，在“更多 → 复制引用”中选“Markdown 文献清单”。有 DOI 或 arXiv 编号的论文会附上出版链接，其余保留题名和已有题录信息。单篇也可直接复制出版链接。
- 自动标出疑似重复论文，无损合并标签、笔记、划线与引用指向；所有破坏性操作均可从提示条一键撤销
- 备份与恢复、文库文件夹一键搬家、清理未使用的孤立 PDF；Android 端支持通过原生系统分享面板把 PDF 或笔记 Markdown 分享／另存出去

**与 Lumina PDF 双向联动**

- 在 Windows、macOS、Android 上自动检测已安装的 **Lumina PDF**（桌面端也可在“工具 → 阅读与引用”手动指定位置，或开启“默认用 Lumina PDF 打开论文”）
- 从论文菜单或详情一键“用 Lumina PDF 打开”；在桌面端用 Lumina PDF 写批注并按 `Ctrl+S` / `⌘S` 保存后，PaperBase 会自动更新文件摘要并将 `/LuminaData` 中的高亮、下划线、删除线、便签、文本框及带说明的图形／手写批注实时同步进 PaperBase（在 Lumina 中擦除的批注也会同步移除，不改动你在 PaperBase 内建的划线）
- 导入任何由 Lumina PDF 或标准 PDF 阅读器批注过的 PDF 时，自动提取内嵌高亮与批注；也可随时点“从 PDF 同步内嵌批注”

**外部 Agent 文件协议与本地 MCP 服务**

- 导入论文或待审稿件后，自动用内置 PDFium 提取逐页纯文本到 `index/text/<id>.txt`（`=== 第 N 页 ===`），并在文库根目录自动维护 **`AGENTS.md`** 与 **`index/manifest.json`**，写明每篇论文的绝对 PDF 路径、逐页文本路径、待整理队列与待审稿件
- **一键复制给外部 Agent**：“工具 → Agent 接入”“解析与索引”“新建审阅”及论文右键菜单均可一键复制带精确本地路径的任务指令，直接粘贴给 Claude Code、Codex、Antigravity 等外部 Agent 处理
- **双通道回写与逐字原句校验**：
  1. **文件投递箱（`index/inbox/*.json`）**：无论 PaperBase 开着还是关着，外部 Agent 只需把抽取的知识或审阅报告写成 JSON 放入 `index/inbox/`，PaperBase 即会自动监听读取、在 PDF 当页做 `locateQuote` 逐字核验（剔除无法定位的句子、修正相邻页码偏差）、更新 `index/knowledge.json` 与审阅页，并将投递文件归档到 `index/inbox/done/`
  2. **本地 MCP 服务（`http://127.0.0.1:7423/mcp`）**：提供 `search_evidence`、`find_similar`、`list_papers`（含本地 `pdf_path` 与 `text_path`）、`get_paper`、`open_passage`、`get_claim`、`save_paper_knowledge`、`add_note`（经你确认后写入笔记）、`submit_review` 共 9 个工具

**知识检索、内置阅读器与审阅核对**

- 混合／概念／关键词检索，每条结果与跨论文正反面论断均绑定 PDF 页码与逐字原句，点击即跳回内置阅读器高亮该句
- 概念词典与概念—论文关系图谱、库内互引网络与相近论文对照
- 审阅页逐条对照稿件原句与库内证据，采纳、忽略或改写意见并导出 Markdown 审阅报告
