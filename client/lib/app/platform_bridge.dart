import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native OS bridge (`paperbase/platform`) for:
/// - Receiving PDF / BibTeX files opened or shared into PaperBase from Finder,
///   Explorer, or Android `VIEW` / `SEND` / `SEND_MULTIPLE` intents.
/// - Sharing PDFs or Markdown text out via Android's native `FileProvider`
///   chooser (or macOS / Windows native commands).
/// - Detecting and launching the companion app **Lumina PDF** on Android
///   (`com.luminapdf.lumina_pdf`).
abstract final class PlatformBridge {
  static const _channel = MethodChannel('paperbase/platform');

  static bool get _usesNativeChannel =>
      !kIsWeb && (Platform.isAndroid || Platform.isMacOS);

  /// Attaches incoming OS "Open With" / "Share to PaperBase" listeners and
  /// processes any startup CLI file paths.
  static Future<void> attachIncomingFiles({
    required List<String> arguments,
    required Future<void> Function(List<String> paths) onFiles,
  }) async {
    final cliFiles = <String>[];
    for (final arg in arguments) {
      if (arg.startsWith('--')) {
        continue;
      }
      final lower = arg.toLowerCase();
      if ((lower.endsWith('.pdf') || lower.endsWith('.bib')) &&
          await File(arg).exists()) {
        cliFiles.add(arg);
      }
    }
    if (cliFiles.isNotEmpty) {
      await onFiles(cliFiles);
    }

    if (!_usesNativeChannel) {
      return;
    }

    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'openFile':
          if (call.arguments case final String path when path.isNotEmpty) {
            await onFiles([path]);
          }
        case 'openFiles':
          if (call.arguments case final List<dynamic> list) {
            final paths = [
              for (final entry in list)
                if (entry is String && entry.isNotEmpty) entry,
            ];
            if (paths.isNotEmpty) {
              await onFiles(paths);
            }
          }
      }
      return null;
    });

    try {
      await _channel.invokeMethod<void>('ready');
    } on MissingPluginException {
      // Running in unit tests without platform runner.
    } on PlatformException {
      // Ignore transient startup channel errors.
    }
  }

  /// Checks whether Lumina PDF (`com.luminapdf.lumina_pdf`) is installed on
  /// Android.
  static Future<bool> isAndroidLuminaInstalled() async {
    if (kIsWeb || !Platform.isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('isLuminaInstalled') ?? false;
    } on Object {
      return false;
    }
  }

  /// Opens [pdfPath] directly inside Lumina PDF on Android via `FileProvider`,
  /// granting read+write URI access so Lumina PDF can save annotations back in
  /// place and passing optional [page], [quote] and [paperbaseMarksJson].
  static Future<bool> openInAndroidLumina(
    String pdfPath, {
    String title = '',
    int? page,
    String? quote,
    String? paperbaseMarksJson,
  }) async {
    if (kIsWeb || !Platform.isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('openInLumina', {
            'path': pdfPath,
            'title': title,
            if (page != null && page > 0) 'page': page,
            if (quote != null && quote.trim().isNotEmpty) 'quote': quote.trim(),
            if (paperbaseMarksJson != null && paperbaseMarksJson.isNotEmpty)
              'paperbaseMarks': paperbaseMarksJson,
          }) ??
          false;
    } on Object {
      return false;
    }
  }

  /// Ensures external shared-directory access on Android 11+ when choosing a
  /// user-managed sync folder (e.g. Syncthing / FolderSync / Obsidian).
  static Future<bool> ensureAndroidStorageAccess() async {
    if (kIsWeb || !Platform.isAndroid) {
      return true;
    }
    try {
      return await _channel.invokeMethod<bool>('ensureStorageAccess') ?? true;
    } on Object {
      return true;
    }
  }

  /// Opens the native system share sheet for a local file (e.g. exporting a PDF
  /// from Android's private library folder or sharing to another app).
  static Future<bool> shareFile(
    String path, {
    required String title,
    String mimeType = 'application/pdf',
  }) async {
    if (kIsWeb || !await File(path).exists()) {
      return false;
    }
    if (Platform.isAndroid) {
      try {
        return await _channel.invokeMethod<bool>('shareFile', {
              'path': path,
              'title': title,
              'mimeType': mimeType,
            }) ??
            false;
      } on Object {
        return false;
      }
    }
    return false;
  }

  /// Shares plain Markdown / citation text via Android's system share sheet.
  static Future<bool> shareText(String text, {required String title}) async {
    if (kIsWeb || !Platform.isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('shareText', {
            'text': text,
            'title': title,
          }) ??
          false;
    } on Object {
      return false;
    }
  }

  /// Launches Android's native APK installer for [apkPath] via `FileProvider`.
  static Future<bool> installAndroidApk(String apkPath) async {
    if (kIsWeb || !Platform.isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('installApk', {
            'path': apkPath,
          }) ??
          false;
    } on Object {
      return false;
    }
  }

  /// Starts 16 kHz mono 16-bit PCM microphone capture on macOS or Android.
  static Future<bool> startVoiceCapture() async {
    if (!_usesNativeChannel) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('startVoiceCapture') ?? false;
    } on Object {
      return false;
    }
  }

  /// Polls buffered 16 kHz mono PCM16 bytes + normalized speech level `[0..1]`.
  static Future<({Uint8List pcm, double level})> pollVoiceCapture() async {
    if (!_usesNativeChannel) {
      return (pcm: Uint8List(0), level: 0.0);
    }
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'pollVoiceCapture',
      );
      if (raw == null) {
        return (pcm: Uint8List(0), level: 0.0);
      }
      final bytes = raw['pcm'] is Uint8List
          ? raw['pcm'] as Uint8List
          : Uint8List(0);
      final lvl = raw['level'] is num
          ? (raw['level'] as num).toDouble().clamp(0.0, 1.0)
          : _pcmLevel(bytes);
      return (pcm: bytes, level: lvl);
    } on Object {
      return (pcm: Uint8List(0), level: 0.0);
    }
  }

  /// Stops native microphone capture and returns any remaining PCM16 tail.
  static Future<Uint8List> stopVoiceCapture() async {
    if (!_usesNativeChannel) {
      return Uint8List(0);
    }
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('stopVoiceCapture');
      return bytes ?? Uint8List(0);
    } on Object {
      return Uint8List(0);
    }
  }

  static double _pcmLevel(Uint8List pcmBytes) {
    final count = pcmBytes.length ~/ 2;
    if (count == 0) {
      return 0.0;
    }
    final bd = ByteData.sublistView(pcmBytes);
    var sumSq = 0.0;
    for (var i = 0; i < count; i++) {
      final s = bd.getInt16(i * 2, Endian.little) / 32768.0;
      sumSq += s * s;
    }
    return (math.sqrt(sumSq / count) * 5.2).clamp(0.0, 1.0);
  }
}
