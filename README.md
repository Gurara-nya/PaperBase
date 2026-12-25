# PaperBase

自己的论文库：给人读，也给 Agent 审稿时查证。

论文放在本地，从中整理出带原句和页码的知识。Agent 审阅论文时通过本地 MCP 服务直接查这个库，不用到网上盲目检索；你自己也用它来读论文、做批注、管题录和核对审稿意见。

![文库](docs/library.png)

## 功能

- **入库与整理**：支持选择或拖入 PDF 与 BibTeX（Zotero、JabRef、EndNote 导出可直接补全题录并收进关联 PDF），也可监视文件夹自动入库；支持按 DOI 或 arXiv 编号向 Crossref 与 arXiv 查询登记题录；自动标出疑似重复论文，合并时保留全部标签、笔记和划线。
- **阅读与批注**：连续滚动、缩放、跳页、目录与缩略图、全文搜索；选中文字可四色划线、写批注、就该段提问或到知识库查证；笔记与批注可一键复制为 Markdown，引用支持 BibTeX、GB/T 7714 和 APA。
- **可核查的知识库**：按问题、定义、方法、数据、结果和局限整理知识条目，归并跨论文概念图谱与正反面论断（支持、限定、反驳）；每条知识与证据都绑定 PDF 页码和逐字原句，点一下即跳回原文高亮，抽取时逐句做页面核验，对不上的原句自动丢弃。
- **本地 Agent MCP 服务**：内置 Streamable HTTP MCP 服务（默认监听 `http://127.0.0.1:7423/mcp`），仅接受本机连接并校验 `Origin` 与密钥 SHA-256 及细分权限；Claude Code、Codex、Antigravity 等可直接检索证据、读指定页原文、查论断正反证据、提交笔记建议（经你确认后写入）或交回结构化审阅意见。
- **模型接入与稿件审阅**：在“工具 → 模型与题录”中可连接本机 Ollama、LM Studio 或任意兼容 OpenAI Chat Completions 的服务（如 DeepSeek、OpenAI）；未发表的待审稿件永远不进知识库，且默认不发往外部云端模型。

详见 [功能清单](docs/features.md) 与 [后端与 MCP 接口说明](docs/backend.md)。

## 下载与打开

前往 [Releases](https://github.com/Gurara-nya/PaperBase/releases) 下载对应系统的安装包：

- **macOS（Apple Silicon 与 Intel 通用，macOS 12 及以上）**：打开 `PaperBase-<版本>-macos.dmg`，把 `PaperBase.app` 拖进 `Applications`。应用未附苹果开发者付费签名，首次打开若提示无法验证，到“系统设置 → 隐私与安全性”底部点一次“仍要打开”即可。
- **Windows（64 位）**：解压 `PaperBase-<版本>-windows-x64.zip`，运行其中的 `PaperBase.exe`（移动位置时请保留整个文件夹内同级的运行文件）。

默认文库放在用户目录下的 `PaperBase` 文件夹（macOS 为 `~/PaperBase`，Windows 为 `%USERPROFILE%\PaperBase`），题录、PDF、笔记与抽取的知识都是里面的普通文件，直接复制整个文件夹即可备份或换电脑。“工具 → 存储”里可以随时换位置。

- 临时打开另一个文库：启动时加上 `--library=<文件夹>`，或设置环境变量 `PAPERBASE_HOME`。
- 在空文件夹里第一次启动时，会自动放入 14 篇内置示例论文和 1 篇示例待审稿件供体验；在“工具 → 演示数据”里关掉即可整批移除，不影响你自己的论文。

从源码运行与编译见 [client/README.md](client/README.md)。

## 目录

| 位置 | 内容 |
|---|---|
| `client/` | Flutter 客户端与内置本地后端（桌面端与移动端共用一套代码） |
| `client/packages/prism_ui/` | FlClash 的组件库，按需要做过定制，改动记在它的 `CHANGELOG.md` 里 |
| `docs/` | 功能清单、后端与本地 MCP 接口说明 |
| `tools/app_icon/` | 生成各平台应用图标 |
| `tools/sample_library/` | 生成内置示例论文 PDF 与示例知识库 |

## 许可

GPL-3.0。界面骨架与部分组件移植自 [FlClash](https://github.com/chen08209/FlClash)，并使用它的组件库 `prism_ui`，两者均为 GPL-3.0。自己使用没有限制；分发修改版或安装包时请一并提供源码。来源与改动明细见 [NOTICE](NOTICE)。
