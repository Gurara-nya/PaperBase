# PaperBase 客户端

需要 Flutter 3.50 及以上（Dart 3.14+）。以下命令除另有说明外均在 `client/` 目录中执行。

## 运行

```bash
flutter pub get
flutter run -d macos    # macOS
flutter run -d windows  # Windows
```

想试用而不改动默认文库，可以先指定另一个文件夹（不存在会自动新建）：

```bash
# macOS / Linux
PAPERBASE_HOME=/tmp/paperbase-try flutter run -d macos
```

```powershell
# Windows PowerShell
$env:PAPERBASE_HOME='D:\试用文库'
flutter run -d windows
```

## 构建与打包

### macOS（通用架构 DMG）

在装有 Xcode 与 Flutter 3.50+ 的 Mac 上执行：

```bash
bash tool/build_macos.sh
```

产出 `build/macos/PaperBase-<版本>-macos.dmg`，同时支持 Apple Silicon（`arm64`）与 Intel（`x86_64`），系统要求 macOS 12.0 及以上。脚本会自动校验 `codesign` 与所有内嵌 Framework 的双架构完整性。

`tool/try_macos.sh` 可在专门的编译机上挂载刚打好的 DMG，用快捷键与系统菜单走查各页面、沿途截图，并校验 `⌘Q` / `⌘W` 退出与落盘完整性。

### Windows（x64）

```powershell
flutter build windows --release
```

产出位于 `build\windows\x64\runner\Release` 整个文件夹。

### Android

```bash
flutter build apk --release
```

产出位于 `build/app/outputs/flutter-apk/app-release.apk`。

## 检查与测试

```bash
flutter analyze
flutter test
```

- `test/continuity_*_test.dart` 会以逐帧方式走查桌面端、移动端与窗口缩放，任何元素在单帧内发生位置或尺寸跳变、凭空出现或消失即判定失败。
- `test/local_backend_test.dart` 覆盖 Crossref/arXiv 题录解析、本地 Streamable HTTP MCP 服务的鉴权/Origin 防护/8 个工具调用、PDF 逐页抽取与原句逐字核验、按 SHA-256 复用缓存以及待审稿件隐私开关。
- 改过 `packages/prism_ui` 后，请进入 `packages/prism_ui` 再跑一遍 `flutter test`，并将改动记入它的 `CHANGELOG.md` 与根目录 `NOTICE`。

核对某个文库里所有引用原句是否都能在对应 PDF 页上定位：

```powershell
$env:PAPERBASE_HOME='D:\你的文库'; flutter test tool/check_library.dart
```

在真实窗口中边操作边打印跳变检测：

```powershell
flutter run -d windows -t tool/watch_jumps.dart
```

## 代码结构

| 位置 | 内容 |
|---|---|
| `lib/model/` | 论文、知识、审阅、Agent 密钥与待确认笔记的数据结构（均可与 JSON 互转） |
| `lib/data/` | 文库存储 `store.dart`、PDF/BibTeX 导入、逐页提取与原句校验 `pdf_extractor.dart`、Crossref/arXiv 查询 `metadata_lookup.dart`、OpenAI/Ollama 客户端 `llm_client.dart`、本地 MCP 服务 `mcp_server.dart`、检索 `knowledge_search.dart` 与 `local_backend.dart` |
| `lib/state/` | 文库、处理队列、审阅、问答、Agent 服务状态、待确认笔记与监视文件夹的 Riverpod 状态 |
| `lib/pages/` | 概览、文库、论文详情、PDF 阅读器、知识与图谱、审阅、工具（含模型与题录设置、Agent 接入等） |
| `lib/widgets/` | 跨页面共用组件 |
| `lib/ui/` | 移植自 FlClash 的界面骨架、卡片、图标与 `motion/` 弹簧连续过渡组件 |
| `lib/app/` | 启动、桌面窗口、macOS 原生菜单栏、主题、提示条、拖放与文件对话框 |
| `assets/sample/` | 内置示例文库，由 `tools/sample_library/build.py` 生成，请勿手改 |

## 界面约定

- **位置、形状、大小的变化都要连续**，出现与消失同样如此：换文字用 `ChangingText` / `SwapText`，换内容用 `SpringSwap`，展开收起用 `SpringReveal`，列表增删用 `MotionColumn` / `MotionWrap`。中途改变目标时从当前位置与速度平滑衔接。
- 文字样式只用 `AppTextStyle`，颜色从 `context.colorScheme` 与 `SurfaceLevel` 取。
- 手机系统无法直接访问任意文件夹，涉及文件夹的功能先判断 `readsFolders`。

## 重新生成图标与示例文库

在仓库根目录执行（图标生成需 `Pillow`，示例文库还需 `reportlab` 与 `PyMuPDF`）：

```bash
python tools/app_icon/make_icons.py
python tools/sample_library/build.py
```
