import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../app/platform_bridge.dart';
import '../app/version.dart';
import 'system_proxy.dart';

export '../app/version.dart';

const _kLatestReleaseApi =
    'https://api.github.com/repos/Gurara-nya/PaperBase/releases/latest';

enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  installing,
  failed,
}

@immutable
class ReleaseAssetInfo {
  const ReleaseAssetInfo({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
    this.sha256Url = '',
  });

  final String name;
  final String downloadUrl;
  final int sizeBytes;
  final String sha256Url;
}

@immutable
class AppUpdateState {
  const AppUpdateState({
    this.phase = UpdatePhase.idle,
    this.currentVersion = kCurrentAppVersion,
    this.latestVersion = '',
    this.releaseTitle = '',
    this.releaseNotes = '',
    this.htmlUrl = 'https://github.com/Gurara-nya/PaperBase/releases',
    this.publishedAt,
    this.asset,
    this.progress = 0.0,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.bytesPerSec = 0.0,
    this.downloadedPath = '',
    this.statusText = '',
    this.error = '',
  });

  final UpdatePhase phase;
  final String currentVersion;
  final String latestVersion;
  final String releaseTitle;
  final String releaseNotes;
  final String htmlUrl;
  final DateTime? publishedAt;
  final ReleaseAssetInfo? asset;
  final double progress;
  final int downloadedBytes;
  final int totalBytes;
  final double bytesPerSec;
  final String downloadedPath;
  final String statusText;
  final String error;

  bool get hasUpdate =>
      latestVersion.isNotEmpty &&
      compareSemver(latestVersion, currentVersion) > 0;

  bool get isBusy =>
      phase == UpdatePhase.checking ||
      phase == UpdatePhase.downloading ||
      phase == UpdatePhase.verifying ||
      phase == UpdatePhase.installing;

  AppUpdateState copyWith({
    UpdatePhase? phase,
    String? latestVersion,
    String? releaseTitle,
    String? releaseNotes,
    String? htmlUrl,
    DateTime? publishedAt,
    ReleaseAssetInfo? asset,
    double? progress,
    int? downloadedBytes,
    int? totalBytes,
    double? bytesPerSec,
    String? downloadedPath,
    String? statusText,
    String? error,
  }) => AppUpdateState(
    phase: phase ?? this.phase,
    currentVersion: currentVersion,
    latestVersion: latestVersion ?? this.latestVersion,
    releaseTitle: releaseTitle ?? this.releaseTitle,
    releaseNotes: releaseNotes ?? this.releaseNotes,
    htmlUrl: htmlUrl ?? this.htmlUrl,
    publishedAt: publishedAt ?? this.publishedAt,
    asset: asset ?? this.asset,
    progress: progress ?? this.progress,
    downloadedBytes: downloadedBytes ?? this.downloadedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    bytesPerSec: bytesPerSec ?? this.bytesPerSec,
    downloadedPath: downloadedPath ?? this.downloadedPath,
    statusText: statusText ?? this.statusText,
    error: error ?? this.error,
  );
}

/// Compares two semantic version strings (e.g. `v0.6.0` vs `0.5.0`).
int compareSemver(String a, String b) {
  List<int> parse(String raw) {
    final clean = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.split('-').first;
    return [
      for (final seg in clean.split('.')) int.tryParse(seg.trim()) ?? 0,
    ];
  }

  final pa = parse(a);
  final pb = parse(b);
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) {
      return va.compareTo(vb);
    }
  }
  return 0;
}

String formatByteSize(int bytes) {
  if (bytes <= 0) {
    return '0 B';
  }
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var idx = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  return '${value.toStringAsFixed(idx >= 2 ? 1 : 0)} ${units[idx]}';
}

/// In-app GitHub Releases update checker, streaming downloader, SHA-256
/// verifier, and 1-click platform installer.
class AppUpdaterNotifier extends Notifier<AppUpdateState> {
  HttpClient? _activeClient;
  bool _cancelled = false;

  @override
  AppUpdateState build() {
    ref.onDispose(cancelDownload);
    return const AppUpdateState();
  }

  HttpClient _newClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..idleTimeout = const Duration(seconds: 20)
    ..userAgent = 'PaperBase/$kCurrentAppVersion'
    ..findProxy = SystemProxy.directiveFor;

  static String _platformAssetSuffix() {
    if (kIsWeb) {
      return '';
    }
    if (Platform.isWindows) {
      return '-windows-x64.zip';
    }
    if (Platform.isMacOS) {
      return '-macos.dmg';
    }
    if (Platform.isAndroid) {
      return '-android-arm64.apk';
    }
    if (Platform.isLinux) {
      return '-linux-x64.tar.gz';
    }
    return '';
  }

  Future<void> checkForUpdates({bool silent = false}) async {
    if (state.isBusy) {
      return;
    }
    if (!silent) {
      state = state.copyWith(
        phase: UpdatePhase.checking,
        error: '',
        statusText: '正在连接 GitHub 检查最新版本…',
      );
    }
    final client = _newClient();
    try {
      final req = await client.getUrl(Uri.parse(_kLatestReleaseApi));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final resp = await req.close().timeout(const Duration(seconds: 18));
      final body = await utf8.decodeStream(resp).timeout(
        const Duration(seconds: 18),
      );
      if (resp.statusCode != 200) {
        throw HttpException('GitHub 返回 HTTP ${resp.statusCode}');
      }
      final json = jsonDecode(body);
      if (json is! Map) {
        throw const FormatException('无法解析版本信息');
      }
      final tag = (json['tag_name']?.toString() ?? '').trim();
      final latestVer = tag.replaceFirst(RegExp(r'^[vV]'), '');
      final title = (json['name']?.toString() ?? tag).trim();
      final notes = (json['body']?.toString() ?? '').trim();
      final htmlUrl =
          (json['html_url']?.toString() ?? state.htmlUrl).trim();
      final published = DateTime.tryParse(
        json['published_at']?.toString() ?? '',
      );

      ReleaseAssetInfo? matchedAsset;
      final suffix = _platformAssetSuffix();
      final rawAssets = json['assets'];
      if (suffix.isNotEmpty && rawAssets is List) {
        final byName = <String, Map<String, dynamic>>{};
        for (final entry in rawAssets) {
          if (entry is Map && entry['name'] is String) {
            byName[entry['name'] as String] = entry.cast<String, dynamic>();
          }
        }
        for (final e in byName.entries) {
          if (e.key.toLowerCase().endsWith(suffix)) {
            final shaEntry = byName['${e.key}.sha256'];
            matchedAsset = ReleaseAssetInfo(
              name: e.key,
              downloadUrl: e.value['browser_download_url']?.toString() ?? '',
              sizeBytes: (e.value['size'] is num)
                  ? (e.value['size'] as num).toInt()
                  : 0,
              sha256Url:
                  shaEntry?['browser_download_url']?.toString() ?? '',
            );
            break;
          }
        }
      }

      if (!ref.mounted) {
        return;
      }
      final newer =
          latestVer.isNotEmpty &&
          compareSemver(latestVer, kCurrentAppVersion) > 0;
      state = state.copyWith(
        phase: newer ? UpdatePhase.available : UpdatePhase.upToDate,
        latestVersion: latestVer,
        releaseTitle: title,
        releaseNotes: notes,
        htmlUrl: htmlUrl,
        publishedAt: published,
        asset: matchedAsset,
        progress: 0,
        downloadedBytes: 0,
        totalBytes: matchedAsset?.sizeBytes ?? 0,
        statusText: newer
            ? '发现新版本 v$latestVer'
            : '当前已是最新版本（v$kCurrentAppVersion）',
        error: '',
      );
    } on Object catch (e) {
      if (!ref.mounted || silent) {
        return;
      }
      state = state.copyWith(
        phase: UpdatePhase.failed,
        error: '检查更新失败：$e',
        statusText: '',
      );
    } finally {
      client.close(force: true);
    }
  }

  void cancelDownload() {
    _cancelled = true;
    _activeClient?.close(force: true);
    _activeClient = null;
    if (ref.mounted && state.phase == UpdatePhase.downloading) {
      state = state.copyWith(
        phase: state.hasUpdate ? UpdatePhase.available : UpdatePhase.idle,
        progress: 0,
        bytesPerSec: 0,
        statusText: '已取消下载',
      );
    }
  }

  Future<void> downloadUpdate({bool autoInstall = true}) async {
    final asset = state.asset;
    if (asset == null || asset.downloadUrl.isEmpty || state.isBusy) {
      return;
    }
    _cancelled = false;
    final client = _activeClient = _newClient();
    final outDir = Directory(
      p.join(Directory.systemTemp.path, 'paperbase-updates'),
    );
    await outDir.create(recursive: true);
    final partFile = File(p.join(outDir.path, '${asset.name}.part'));
    final finalFile = File(p.join(outDir.path, asset.name));
    IOSink? sink;

    state = state.copyWith(
      phase: UpdatePhase.downloading,
      progress: 0.0,
      downloadedBytes: 0,
      totalBytes: asset.sizeBytes,
      bytesPerSec: 0.0,
      statusText: '正在准备下载 ${asset.name}…',
      error: '',
    );

    try {
      final req = await client.getUrl(Uri.parse(asset.downloadUrl));
      final resp = await req.close().timeout(const Duration(seconds: 25));
      if (resp.statusCode >= 300) {
        throw HttpException('下载失败（HTTP ${resp.statusCode}）');
      }
      final total = resp.contentLength > 0
          ? resp.contentLength
          : asset.sizeBytes;
      if (await partFile.exists()) {
        await partFile.delete();
      }
      final fileSink = sink = partFile.openWrite();

      var received = 0;
      var windowBytes = 0;
      var smoothedSpeed = 0.0;
      var lastTick = DateTime.now();

      await for (final chunk in resp) {
        if (_cancelled) {
          await fileSink.close();
          sink = null;
          return;
        }
        fileSink.add(chunk);
        received += chunk.length;
        windowBytes += chunk.length;

        final now = DateTime.now();
        final elapsedMs = now.difference(lastTick).inMilliseconds;
        if (elapsedMs >= 110 || (total > 0 && received >= total)) {
          final instSpeed = elapsedMs > 0
              ? (windowBytes * 1000.0 / elapsedMs)
              : smoothedSpeed;
          smoothedSpeed = smoothedSpeed <= 0
              ? instSpeed
              : (smoothedSpeed * 0.65 + instSpeed * 0.35);
          windowBytes = 0;
          lastTick = now;

          final frac = total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0;
          if (ref.mounted) {
            state = state.copyWith(
              phase: UpdatePhase.downloading,
              progress: frac,
              downloadedBytes: received,
              totalBytes: total,
              bytesPerSec: smoothedSpeed,
              statusText:
                  '正在下载 ${formatByteSize(received)}'
                  '${total > 0 ? " / ${formatByteSize(total)}" : ""}'
                  ' · ${formatByteSize(smoothedSpeed.round())}/s',
            );
          }
        }
      }

      await fileSink.flush();
      await fileSink.close();
      sink = null;

      // Optional SHA-256 verification against release sidecar
      if (asset.sha256Url.isNotEmpty && !_cancelled) {
        if (ref.mounted) {
          state = state.copyWith(
            phase: UpdatePhase.verifying,
            progress: 1.0,
            statusText: '正在校验安装包 SHA-256 完整性…',
          );
        }
        final expectedHash = await _fetchExpectedSha256(client, asset.sha256Url);
        if (expectedHash.isNotEmpty) {
          final digest = await sha256.bind(partFile.openRead()).first;
          if (digest.toString().toLowerCase() != expectedHash.toLowerCase()) {
            throw const FileSystemException('安装包 SHA-256 校验不一致，已拦截损坏文件');
          }
        }
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(finalFile.path);

      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        phase: UpdatePhase.readyToInstall,
        progress: 1.0,
        downloadedPath: finalFile.path,
        bytesPerSec: 0,
        statusText: '下载校验完成，可立即安装更新',
      );
      if (autoInstall) {
        await installDownloadedUpdate();
      }
    } on Object catch (e) {
      await sink?.close();
      if (_cancelled || !ref.mounted) {
        return;
      }
      state = state.copyWith(
        phase: UpdatePhase.failed,
        bytesPerSec: 0,
        error: '更新下载失败：$e',
      );
    } finally {
      _activeClient = null;
      client.close(force: true);
    }
  }

  static Future<String> _fetchExpectedSha256(
    HttpClient client,
    String url,
  ) async {
    try {
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) {
        return '';
      }
      final text = (await utf8.decodeStream(resp)).trim();
      final match = RegExp(r'([a-fA-F0-9]{64})').firstMatch(text);
      return match?.group(1) ?? '';
    } on Object {
      return '';
    }
  }

  Future<void> installDownloadedUpdate() async {
    final pkgPath = state.downloadedPath;
    if (pkgPath.isEmpty || !await File(pkgPath).exists()) {
      state = state.copyWith(
        phase: UpdatePhase.failed,
        error: '未找到已下载的安装包，请重新下载',
      );
      return;
    }
    state = state.copyWith(
      phase: UpdatePhase.installing,
      statusText: '正在准备安装新版本…',
      error: '',
    );

    try {
      if (Platform.isWindows) {
        await _applyWindowsZipAndRestart(pkgPath);
      } else if (Platform.isMacOS) {
        await Process.run('open', [pkgPath]);
        if (ref.mounted) {
          state = state.copyWith(
            phase: UpdatePhase.readyToInstall,
            statusText: '已自动挂载打开 DMG 安装镜像，拖入 Applications 即可完成替换',
          );
        }
      } else if (Platform.isAndroid) {
        final ok = await PlatformBridge.installAndroidApk(pkgPath);
        if (ref.mounted) {
          state = state.copyWith(
            phase: UpdatePhase.readyToInstall,
            statusText: ok
                ? '已调起系统安装器，请确认安装'
                : '请在弹出的系统设置中允许“安装未知应用”后再次点击安装',
          );
        }
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [File(pkgPath).parent.path]);
        if (ref.mounted) {
          state = state.copyWith(
            phase: UpdatePhase.readyToInstall,
            statusText: '已打开安装包所在目录（$pkgPath），解压替换即可完成升级',
          );
        }
      }
    } on Object catch (e) {
      if (ref.mounted) {
        state = state.copyWith(
          phase: UpdatePhase.failed,
          error: '启动安装失败：$e',
        );
      }
    }
  }

  Future<void> _applyWindowsZipAndRestart(String zipPath) async {
    final exePath = Platform.resolvedExecutable;
    final appDir = File(exePath).parent.path;
    final exeName = p.basename(exePath);
    final stageRoot = Directory(
      p.join(
        Directory.systemTemp.path,
        'paperbase-updates',
        'stage-${DateTime.now().millisecondsSinceEpoch}',
      ),
    );
    await stageRoot.create(recursive: true);

    final extractRes = await Process.run('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      'Expand-Archive -LiteralPath "${zipPath.replaceAll('"', '`"')}" '
          '-DestinationPath "${stageRoot.path.replaceAll('"', '`"')}" -Force',
    ]);
    if (extractRes.exitCode != 0) {
      throw ProcessException(
        'Expand-Archive',
        [zipPath],
        '${extractRes.stderr}',
        extractRes.exitCode,
      );
    }

    // Release zip packages files under `PaperBase/`
    var sourceDir = stageRoot.path;
    final nested = Directory(p.join(stageRoot.path, 'PaperBase'));
    if (await nested.exists()) {
      sourceDir = nested.path;
    }

    final scriptFile = File(
      p.join(Directory.systemTemp.path, 'paperbase-updates', 'apply_update.ps1'),
    );
    final currentPid = pid;
    final psScript = '''
\$ErrorActionPreference = 'SilentlyContinue'
for (\$i = 0; \$i -lt 60; \$i++) {
  if (-not (Get-Process -Id $currentPid -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 250
}
Start-Sleep -Milliseconds 350
Copy-Item -Path '${sourceDir.replaceAll("'", "''")}\\*' -Destination '${appDir.replaceAll("'", "''")}' -Recurse -Force
\$targetExe = Join-Path '${appDir.replaceAll("'", "''")}' '${exeName.replaceAll("'", "''")}'
if (-not (Test-Path \$targetExe)) {
  \$alt = Get-ChildItem -Path '${appDir.replaceAll("'", "''")}' -Filter '*.exe' | Select-Object -First 1
  if (\$alt) { \$targetExe = \$alt.FullName }
}
if (Test-Path \$targetExe) {
  Start-Process -FilePath \$targetExe
}
''';
    await scriptFile.writeAsString(psScript, flush: true);

    await Process.start(
      'powershell',
      [
        '-NoProfile',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptFile.path,
      ],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }
}

final appUpdaterProvider =
    NotifierProvider<AppUpdaterNotifier, AppUpdateState>(
      AppUpdaterNotifier.new,
    );
