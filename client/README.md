# PaperBase 客户端

需要 Flutter 3.50 及以上（Dart 3.14+）。以下命令除另有说明外均在 `client/` 目录中执行。

## 运行

```bash
flutter pub get
flutter run -d macos    # macOS
flutter run -d windows  # Windows
flutter run -d android  # Android
```

临时指定另一个文库目录（不存在会自动新建）：

```bash
PAPERBASE_HOME=/tmp/paperbase-try flutter run -d macos
```

```powershell
$env:PAPERBASE_HOME='D:\试用文库'
flutter run -d windows
```

## 构建与打包

### macOS（通用架构 DMG）

```bash
bash tool/build_macos.sh
```

产出 `build/macos/PaperBase-<版本>-macos.dmg`（同时支持 Apple Silicon `arm64` 与 Intel `x86_64`，macOS 12.0+）。`tool/try_macos.sh` 可在编译机上挂载 DMG 自动走查快捷键、菜单与落盘完整性。

### Windows（x64）

```powershell
flutter build windows --release
```

产出位于 `build\windows\x64\runner\Release` 整个文件夹。

### Android（ARM64 APK）

```powershell
flutter build apk --release --split-per-abi --target-platform android-arm64
```

产出位于 `build\app\outputs\flutter-apk\app-arm64-v8a-release.apk`。
- 正式签名读取 `android/key.properties`（字段：`storeFile`、`storePassword`、`keyAlias`、`keyPassword`，已被 `android/.gitignore` 排除）；未配置时自动回退到 debug 签名以保证新克隆仓库可直接编译。
- 注意 `--target-platform android-arm64` 必须与 `--split-per-abi` 配合使用，避免插件混入 32 位原生库导致旧设备误装崩溃。

## 检查与测试

```bash
flutter analyze
flutter test
```

- `test/continuity_*_test.dart`：逐帧走查桌面端、手机端与窗口拖拽缩放，任何单帧跳变即判定失败。
- `test/local_backend_test.dart`：覆盖 Crossref/arXiv 题录查询、`AGENTS.md` 与 `index/manifest.json` 生成、`index/inbox/*.json` 外部 Agent 热加载与原句核验、Lumina PDF `/LuminaData` 批注解析与双向同步、以及本地 Streamable HTTP MCP 服务的 9 个工具。
- 改过 `packages/prism_ui` 后，进入 `packages/prism_ui` 再跑一遍 `flutter test`，并将改动记入其 `CHANGELOG.md` 与根目录 `NOTICE`。
