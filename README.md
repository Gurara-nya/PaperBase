# PaperBase

自己的论文库：给人读，也给外部 Agent 审稿时查证。

PaperBase 管理本地论文、题录和逐页文本，支持从检索结果回到 PDF 中的原句。外部 Agent 可以通过本地文件或 MCP 接口抽取知识、审阅稿件。文库管理和本地检索无需 AI 密钥。配置模型接口后，还可以使用跨文献问答、语音输入和划词翻译。压感手写与图形批注可通过 **[Lumina PDF](https://github.com/Gurara-nya/Lumina-PDF)** 联动。

![文库](docs/library.png)

## 阅读 AI 回答

- 在单篇问答和跨文献问答中，鼠标拖选或触屏长按可以只复制需要的文字。选区跨过公式时，复制结果会带上 LaTeX。
- 选择“添加到笔记”可预览摘录及对应来源，新建随记或追加到已有笔记。预览中点击引用编号，可回到 PDF 原句。详见[阅读与笔记界面规范](docs/reading-ui.md)。
- 点行内公式复制源码。独立公式可横向滑动，右上角可以切换源码和排版视图，也能单独复制。
- 回答生成时，向上翻阅会暂停自动跟随。手动滑到最底部或点右下角的向下箭头即可恢复。原文依据和检索结果可以按需展开。
- 平板侧栏可以点按切换，也可以按住沿玻璃高亮上下滑动，松手后打开目标页面。宽屏下点左上角按钮即可收起或展开，收起后仍保留文字。

## 阅读、对比和笔记

1. **标记要回读的地方。** 点星标关注整篇文献。在内置阅读器下方点书签保留整页，选中原句可划线、写批注或直接引用到笔记。
2. **临时对比。** 在文库长按或右键选择“多选文献”，也可以在“笔记 → 星标”多选。点“对比”并排核对摘要、批注和已有的方法、数据与结果。需要长期保留时点“存为合集”。
3. **记录自己的判断。** 在“笔记 → 随记”写一条记录，插入文献、星标、批注或知识库原句。预览时点编号返回出处，也能从论文详情反查关联随记。可选的 AI 润色会先显示建议，由你决定是否采用。

v0.8.0 将主导航第四项设为“笔记”。审阅入口暂时隐藏，既有报告与接口保留。详见[功能清单](docs/features.md)。

## 功能

- **入库与整理**：支持选择或拖入 PDF 与 BibTeX（Zotero、JabRef、EndNote 导出可补全题录并收进关联 PDF）、系统“打开方式／分享到 PaperBase”以及监视文件夹自动入库；支持按 DOI 或 arXiv 编号向 Crossref 与 arXiv 查询登记题录；自动标出疑似重复论文，合并时保留全部标签、笔记和划线。
- **与 [Lumina PDF](https://github.com/Gurara-nya/Lumina-PDF) 深度双向互通**：
  - 在 Windows、macOS 与 Android 上自动识别已安装的 Lumina PDF，可一键“用 Lumina PDF 打开”（或设为默认阅读器）；点击知识卡片或审阅证据时，支持**直接带页码与原句深跳至 Lumina PDF 对应位置并高亮该句**。
  - **双向批注镜像与原位回流**：PaperBase 内置阅读器划的高亮会自动同步带入 Lumina PDF；在 Lumina PDF 中使用压感钢笔、图形框选、便签与划线批注并保存后（桌面端 `Ctrl+S` / `⌘S`，Android 端通过可写 `FileProvider` 原位写回并在返回时自动重扫），`/LuminaData` 无损批注会秒级同步回 PaperBase，全库可搜、Agent 可查。
- **内置阅读与引用**：连续滚动、缩放、跳页、目录与缩略图、全文搜索；选中文字可四色划线、写批注、复制、就该段查证；笔记与批注可一键复制或分享为 Markdown，引用支持 BibTeX、GB/T 7714 和 APA。
- **手机 / 桌面端远程触发本机 Codex 解析与可调提示词（v0.12.0+）**：
  - 在 **工具 → 远程 Agent 解析与提示词** 或任意论文详情页点击 **「Agent 解析」**，即可从 Android 手机、平板或电脑远程调度家里的 Codex 后台节点（`server/paperbase_codex_worker.py`）精读全文并写回 NAS；支持随时切换模型与思考等级（`low / medium / high / xhigh / max / ultra`），支持全局编辑 **四要素核心概括规范**（研究目标/为什么、研究对象/是什么、研究方法/怎么做、效果与结论/怎么样）与自定义提示词预设，也支持在手机端发起前临时注入补充指令、替换/更新 PDF 后一键重析并实时查看执行日志。
- **面向外部 Agent 的纯本地文件协议 + 百篇分批派发 + MCP 服务**：
  - 导入论文与待审稿件 PDF 后自动通过内置 PDFium 提取逐页纯文本（`index/text/<id>.txt`，每页以 `=== 第 N 页 ===` 标记），并在文库根目录实时生成 **`AGENTS.md`** 与 **`index/manifest.json`**；针对百篇级大文库支持按合集与每批 5/10/20 篇**一键导出无冲突分批任务单（`index/batches/`）**供多 Agent 并行抽取。
  - 外部 Agent 把知识抽取、审阅报告或笔记 JSON 放入 `index/inbox/`（或调用本地 MCP 服务 `http://127.0.0.1:7423/mcp` 的 9 个工具），PaperBase 会实时热加载并对**知识条目、论断、审阅证据及笔记依据全部执行 PDF 当页逐字防幻觉核验**，无法在原文定位的伪造引文自动剔除。
  - Android 手机端除 `.paperbase` 备份包外，还支持绑定自定义跨设备同步目录（如 Syncthing、FolderSync、Obsidian 共享目录）。
- **内置全局 AI 深度问答与学术划词翻译（支持自带 ChatGPT / OpenAI 兼容 API）**：
  - 在 **工具 → AI 问答与翻译**（或阅读器侧栏一键入口）填入一次全局 API Key（Windows 采用系统级 DPAPI 加密本机隔离存储，绝不写入 `settings.json`、备份包或云端），单篇多轮问答、知识库跨文献综合解答与阅读器翻译即可共用该密钥，并自动识别系统代理（如 FlClash / Clash）。
  - **带原文依据与富文本学术排版的单篇／跨文献多轮 AI 问答**：支持快捷模型与思考深度（`关 / 默认 / 低 / 中 / 高 / 极高`）切换、16 kHz 流式语音输入、完整 Markdown 富文本解析（标题、加粗、列表、数据对比表、代码块与 `$LaTeX$` 公式排版）；自动将 `[1]`、`[1, 3]`、`[1-3]` 与文献编号（如 `[F06]`）解析为**可点击交互引用徽章**并在回答下方附上带完整篇名、作者、年份、页码与逐字原句的引用文献卡片，点击即可查看文献详情或直跳 PDF 当页。
  - **与 Lumina PDF 同源的侧栏 AI 流式翻译**：PDF 选中文字点悬浮栏「翻译」（或开启「划词即译」）即可自动合并 PDF 跨行断词、流式输出学术译文；短词自动切换为词典模式（含音标与学科多义项），支持学科预设、自定义专业术语表（`原词 = 译法`），译文可一键存为当页批注并同步至 NAS。
- **自建 NAS SQLite 数据库、无 NAS 本机局域网直连主机与一键全量离线拉取（`server/` + 桌面端内置主机）**：
  - **支持独立 24 小时 NAS 与无 NAS 本机局域网两种部署形态**：
    - 有独立 NAS 时，使用零第三方依赖的纯标准库服务端（`python3 -m paperbase_server`，SQLite WAL + FTS5 全文检索 + 原生 `/mcp` 接口），支持公网 VPS HTTPS 加密流式转发与局域网千兆直连自动切换。
    - 没有独立 NAS 时，只需在 Windows / macOS / Linux 桌面端打开 **工具 → NAS 云同步与缓存 → 开启本机局域网共享服务**（无需安装 Python），同一 Wi-Fi 下的手机、平板即可粘贴连接码双向同步或一键全量离线拉取，也可直接用手机浏览器打开带令牌的局域网下载页搜索并下载 PDF 原文。
  - **全链路按需流式传输 + 一键全量拉取最新到本地（断网完整可用）**：日常采用渐进 NDJSON 流式引导、游标增量同步（`?since=<seq>`）、SSE 实时推送与 `256 KB` `HTTP 206 Partial Content` 分片流式阅读；同时在 **工具 → NAS 云同步与缓存** 提供**「一键全量拉取最新（不借助旧缓存）」**，带实时速度与动画进度条直接将远端最新题录、深度笔记、知识图谱、全部 PDF 原文与逐页全文检索索引一次性完整落地本机，彻底断网也能无损阅读、全文检索与查证；内置软件自更新器支持在应用内直接检查 GitHub Releases、动画流式下载并一键升级。

详见 [功能清单](docs/features.md) 与 [外部 Agent 文件协议与 MCP 接口](docs/backend.md)。

## 下载与安装

前往 [Releases](https://github.com/Gurara-nya/PaperBase/releases) 下载对应系统的安装包：

- **macOS（Apple Silicon 与 Intel 通用，macOS 12.0+）**：打开 `PaperBase-<版本>-macos.dmg`，把 `PaperBase.app` 拖进 `Applications`。首次打开若系统提示无法验证，前往“系统设置 → 隐私与安全性”底部点一次“仍要打开”（或执行 `xattr -cr /Applications/PaperBase.app`）。
- **Windows（64 位）**：解压 `PaperBase-<版本>-windows-x64.zip`，运行 `PaperBase\PaperBase.exe`。
- **Android（ARM64）**：下载 `PaperBase-<版本>-android-arm64.apk` 直接安装（正式密钥签名，支持后续覆盖升级，支持从微信、文件管理器或 Lumina PDF 直接“用 PaperBase 打开／分享到 PaperBase”）。
- **Linux / Ubuntu（x64）**：解压 `PaperBase-<版本>-linux-x64.tar.gz`，运行 `./PaperBase/paper_base`。

默认文库位于桌面用户目录下的 `PaperBase` 文件夹（macOS 为 `~/PaperBase`，Windows 为 `%USERPROFILE%\PaperBase`），直接复制整个文件夹即可备份或换电脑。“工具 → 存储”里可随时更换位置；启动参数 `--library=<文件夹>` 或环境变量 `PAPERBASE_HOME` 可临时打开指定文库。

从源码运行与构建见 [client/README.md](client/README.md)。

## 目录

| 位置 | 内容 |
|---|---|
| `client/` | Flutter 客户端与本地文件／MCP／NAS 流式缓存／Lumina PDF 桥接层（桌面端与手机端共用一套代码） |
| `server/` | 自建 NAS 端 SQLite WAL + FTS5 数据库与 HTTP Range 按需流式同步服务（详见 [server/README.md](server/README.md)） |
| `client/packages/prism_ui/` | FlClash 的组件库，按需要做过定制，改动记在它的 `CHANGELOG.md` 里 |
| `docs/` | 功能清单、外部 Agent 文件协议与 MCP 接口说明 |
| `tools/app_icon/` | 生成各平台应用图标 |
| `tools/sample_library/` | 生成内置示例论文 PDF 与示例知识库 |

## 许可

GPL-3.0。界面骨架与部分组件移植自 [FlClash](https://github.com/chen08209/FlClash) 并使用其组件库 `prism_ui`，PDF 阅读联动与批注互通对接姊妹项目 [Lumina PDF](https://github.com/Gurara-nya/Lumina-PDF)，均为 GPL-3.0。来源与改动明细见 [NOTICE](NOTICE)。
