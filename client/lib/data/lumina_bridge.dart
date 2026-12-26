import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../app/platform_bridge.dart';
import '../app/theme.dart' show highlightColors;
import '../model/model.dart';
import 'pdf_extractor.dart';
import 'pdf_source.dart';
import 'quotes.dart';
import 'settings.dart';
import 'store.dart';

const luminaHighlightPrefix = 'lumina-';
const paperbaseExportPrefix = 'pb-';
const luminaRepoUrl = 'https://github.com/Gurara-nya/Lumina-PDF';

typedef LuminaSavedCallback =
    void Function({
      required String newDigest,
      required int newBytes,
      required List<Highlight> luminaHighlights,
    });

class _TrackedOpen {
  _TrackedOpen({
    required this.paper,
    required this.pdfPath,
    required this.store,
    required this.lastModified,
    required this.lastSize,
    required this.onSaved,
  });

  final Paper paper;
  final String pdfPath;
  final LibraryStore store;
  DateTime lastModified;
  int lastSize;
  final LuminaSavedCallback onSaved;
}

/// Bidirectional integration with the sister project **Lumina PDF**
/// (`https://github.com/Gurara-nya/Lumina-PDF`):
/// 1. Detects & launches Lumina PDF on Windows, macOS and Android.
/// 2. Reads lossless `/LuminaData` annotations (highlights, underlines,
///    strikethroughs, sticky notes, text boxes, shapes and ink comments) as
///    well as standard PDF `/Contents` markup annotations directly from PDFs.
/// 3. Watches PDFs opened in Lumina PDF on desktop so pressing `Ctrl+S` / `⌘S`
///    in Lumina PDF updates the paper's SHA-256 digest and syncs highlights &
///    comments back into PaperBase live.
class LuminaBridge {
  static final _watchers = <String, StreamSubscription<FileSystemEvent>>{};
  static final _debouncers = <String, Timer>{};
  static final _trackedOpens = <String, _TrackedOpen>{};

  static File get handoffFile =>
      File(p.join(Directory.systemTemp.path, 'lumina_paperbase_handoff.json'));

  /// Serializes PaperBase-authored highlights into a compact JSON payload that
  /// Lumina PDF materializes into editable PDF text-markup annotations.
  static List<Map<String, dynamic>> serializeNativeMarks(
    List<Highlight> highlights,
  ) => [
    for (final h in highlights)
      if (!h.demo &&
          !h.id.startsWith(luminaHighlightPrefix) &&
          h.quote.trim().isNotEmpty)
        {
          'id': '$paperbaseExportPrefix${h.id}',
          'pageNumber': h.page,
          'quote': h.quote,
          if (h.at != null) 'at': h.at,
          'colorValue':
              highlightColors[h.color.clamp(0, highlightColors.length - 1)]
                  .toARGB32(),
          if (h.note.trim().isNotEmpty) 'comment': h.note.trim(),
          'createdAt': h.createdAt.toIso8601String(),
        },
  ];

  /// Finds the Lumina PDF executable or `.app` bundle on desktop, preferring
  /// [configuredPath] when set and valid.
  static String? resolveDesktopPath([String configuredPath = '']) {
    if (kIsWeb) {
      return null;
    }
    final custom = configuredPath.trim();
    if (custom.isNotEmpty) {
      if (Platform.isWindows && File(custom).existsSync()) {
        return custom;
      }
      if (Platform.isMacOS &&
          (Directory(custom).existsSync() || File(custom).existsSync())) {
        return custom;
      }
    }

    if (Platform.isWindows) {
      final exeDir = p.dirname(Platform.resolvedExecutable);
      final cwd = Directory.current.path;
      final localAppData = Platform.environment['LOCALAPPDATA'] ?? '';
      final programFiles = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
      final candidates = <String>[
        p.normalize(p.join(cwd, '..', 'Lumina PDF', 'lumina_pdf.exe')),
        p.normalize(p.join(cwd, '..', '..', 'Lumina PDF', 'lumina_pdf.exe')),
        p.normalize(p.join(exeDir, '..', 'Lumina PDF', 'lumina_pdf.exe')),
        p.normalize(
          p.join(exeDir, '..', '..', '..', '..', '..', '..', 'Lumina PDF', 'lumina_pdf.exe'),
        ),
        r'G:\Tools\Lumina PDF\lumina_pdf.exe',
        r'D:\Tools\Lumina PDF\lumina_pdf.exe',
        r'C:\Tools\Lumina PDF\lumina_pdf.exe',
        if (localAppData.isNotEmpty) ...[
          p.join(localAppData, 'Programs', 'Lumina PDF', 'lumina_pdf.exe'),
          p.join(localAppData, 'Lumina PDF', 'lumina_pdf.exe'),
        ],
        p.join(programFiles, 'Lumina PDF', 'lumina_pdf.exe'),
      ];
      for (final candidate in candidates) {
        if (File(candidate).existsSync()) {
          return candidate;
        }
      }
    } else if (Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? '';
      final candidates = <String>[
        '/Applications/Lumina PDF.app',
        if (home.isNotEmpty) p.join(home, 'Applications', 'Lumina PDF.app'),
      ];
      for (final candidate in candidates) {
        if (Directory(candidate).existsSync()) {
          return candidate;
        }
      }
    }
    return null;
  }

  static Future<bool> isAvailable(AppSettings settings) async {
    if (kIsWeb) {
      return false;
    }
    if (Platform.isAndroid) {
      return PlatformBridge.isAndroidLuminaInstalled();
    }
    return resolveDesktopPath(settings.luminaPath) != null;
  }

  /// Materializes a real file path for [paper] (extracting bundled demo assets
  /// into `<library>/index/lumina_preview/` if needed).
  static Future<String?> ensureLocalPdfPath(
    Paper paper,
    LibraryStore store,
  ) async {
    if (!paper.hasFile) {
      return null;
    }
    if (!paper.file.startsWith('asset:')) {
      final path = pdfPathOf(paper, store);
      return path != null && await File(path).exists() ? path : null;
    }
    final assetKey = paper.file.substring('asset:'.length);
    final preview = File(
      p.join(store.root.path, 'index', 'lumina_preview', '${paper.id}.pdf'),
    );
    if (!await preview.exists()) {
      await preview.parent.create(recursive: true);
      final data = await rootBundle.load(assetKey);
      await preview.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    return preview.path;
  }

  /// Launches Lumina PDF on [paper] (optionally jumping directly to [page] and
  /// highlighting [quote], and handing over [nativeHighlights] for two-way
  /// annotation mirroring) and watches for saved edits on desktop & Android.
  static Future<bool> openPaper({
    required Paper paper,
    required LibraryStore store,
    required AppSettings settings,
    int? page,
    String? quote,
    List<Highlight> nativeHighlights = const [],
    LuminaSavedCallback? onSavedInLumina,
  }) async {
    final pdfPath = await ensureLocalPdfPath(paper, store);
    if (pdfPath == null) {
      return false;
    }
    final targetPage = page != null && page > 0
        ? page
        : (paper.lastPage > 1 ? paper.lastPage : null);
    final cleanQuote = quote?.trim();
    final marks = serializeNativeMarks(nativeHighlights);

    if (Platform.isAndroid) {
      final ok = await PlatformBridge.openInAndroidLumina(
        pdfPath,
        title: paper.title,
        page: targetPage,
        quote: cleanQuote,
        paperbaseMarksJson: marks.isEmpty ? null : jsonEncode(marks),
      );
      if (ok && !paper.file.startsWith('asset:') && onSavedInLumina != null) {
        _trackForResumeSync(
          paper: paper,
          pdfPath: pdfPath,
          store: store,
          onSaved: onSavedInLumina,
        );
      }
      return ok;
    }

    final target = resolveDesktopPath(settings.luminaPath);
    if (target == null) {
      return false;
    }

    // Write ephemeral handoff ticket so even an already-running macOS/Windows
    // Lumina PDF instance picks up target page, quote, and PaperBase marks.
    try {
      await handoffFile.writeAsString(
        jsonEncode({
          'path': p.canonicalize(pdfPath),
          'timestampMs': DateTime.now().millisecondsSinceEpoch,
          'page': ?targetPage,
          if (cleanQuote != null && cleanQuote.isNotEmpty) 'quote': cleanQuote,
          if (marks.isNotEmpty) 'marks': marks,
        }),
        flush: true,
      );
    } on FileSystemException {
      // Optional handoff hint; CLI arguments still carry page & quote.
    }

    final cliFlags = <String>[
      if (targetPage != null) '--page=$targetPage',
      if (cleanQuote != null && cleanQuote.isNotEmpty) '--quote=$cleanQuote',
    ];

    try {
      if (Platform.isWindows) {
        await Process.start(
          target,
          [...cliFlags, pdfPath],
          mode: ProcessStartMode.detached,
        );
      } else if (Platform.isMacOS) {
        await Process.start(
          'open',
          [
            '-a',
            target,
            pdfPath,
            if (cliFlags.isNotEmpty) ...['--args', ...cliFlags],
          ],
        );
      } else {
        return false;
      }
      if (!paper.file.startsWith('asset:') && onSavedInLumina != null) {
        _trackForResumeSync(
          paper: paper,
          pdfPath: pdfPath,
          store: store,
          onSaved: onSavedInLumina,
        );
        _watchPdfForLuminaSaves(
          paper: paper,
          pdfPath: pdfPath,
          store: store,
          onSaved: onSavedInLumina,
        );
      }
      return true;
    } on ProcessException {
      return false;
    }
  }

  static void _trackForResumeSync({
    required Paper paper,
    required String pdfPath,
    required LibraryStore store,
    required LuminaSavedCallback onSaved,
  }) {
    try {
      final stat = File(pdfPath).statSync();
      final key = p.canonicalize(pdfPath);
      _trackedOpens[key] = _TrackedOpen(
        paper: paper,
        pdfPath: pdfPath,
        store: store,
        lastModified: stat.modified,
        lastSize: stat.size,
        onSaved: onSaved,
      );
    } on FileSystemException {
      // File inaccessible.
    }
  }

  /// Re-checks any PDFs handed to Lumina PDF (especially on Android after
  /// returning from Lumina PDF's writable `FileProvider` save).
  static Future<void> checkPendingSyncs() async {
    for (final entry in _trackedOpens.values.toList()) {
      final file = File(entry.pdfPath);
      if (!await file.exists()) {
        continue;
      }
      try {
        final stat = await file.stat();
        if (stat.modified == entry.lastModified &&
            stat.size == entry.lastSize) {
          continue;
        }
        entry
          ..lastModified = stat.modified
          ..lastSize = stat.size;
        final bytes = await file.readAsBytes();
        final digest = sha256.convert(bytes).toString();
        final pages = await loadOrExtractPages(entry.paper, entry.store);
        final highlights = extractEmbeddedHighlightsFromBytes(
          bytes,
          paperId: entry.paper.id,
          pages: pages,
        );
        entry.onSaved(
          newDigest: digest,
          newBytes: bytes.length,
          luminaHighlights: highlights,
        );
      } on FileSystemException {
        // Retry on next resume.
      }
    }
  }

  static void _watchPdfForLuminaSaves({
    required Paper paper,
    required String pdfPath,
    required LibraryStore store,
    required void Function({
      required String newDigest,
      required int newBytes,
      required List<Highlight> luminaHighlights,
    })
    onSaved,
  }) {
    final key = p.canonicalize(pdfPath);
    if (_watchers.containsKey(key)) {
      return;
    }
    var lastStat = File(pdfPath).statSync();
    try {
      final sub = Directory(p.dirname(pdfPath)).watch().listen((event) {
        if (p.canonicalize(event.path) != key) {
          return;
        }
        if (event.path.endsWith('.tmp') || event.path.endsWith('.part')) {
          return;
        }
        _debouncers[key]?.cancel();
        _debouncers[key] = Timer(const Duration(milliseconds: 650), () async {
          final file = File(pdfPath);
          if (!await file.exists()) {
            return;
          }
          final stat = await file.stat();
          if (stat.modified == lastStat.modified &&
              stat.size == lastStat.size) {
            return;
          }
          lastStat = stat;
          try {
            final bytes = await file.readAsBytes();
            final digest = sha256.convert(bytes).toString();
            final pages = await loadOrExtractPages(paper, store);
            final highlights = extractEmbeddedHighlightsFromBytes(
              bytes,
              paperId: paper.id,
              pages: pages,
            );
            onSaved(
              newDigest: digest,
              newBytes: bytes.length,
              luminaHighlights: highlights,
            );
          } on FileSystemException {
            // File still locked mid-write; next event will catch it.
          }
        });
      }, onError: (_) {});
      _watchers[key] = sub;
    } on FileSystemException {
      // Filesystem does not support directory watch.
    }
  }

  static Future<void> disposeWatchers() async {
    for (final timer in _debouncers.values) {
      timer.cancel();
    }
    _debouncers.clear();
    for (final sub in _watchers.values) {
      await sub.cancel();
    }
    _watchers.clear();
    _trackedOpens.clear();
  }

  /// Reads embedded `/LuminaData` and standard PDF markup `/Contents` from the
  /// PDF file of [paper].
  static Future<List<Highlight>> readEmbeddedHighlights(
    Paper paper,
    LibraryStore store, {
    List<String>? pages,
  }) async {
    final path = pdfPathOf(paper, store);
    if (path == null) {
      return const [];
    }
    final file = File(path);
    if (!await file.exists()) {
      return const [];
    }
    try {
      final bytes = await file.readAsBytes();
      final resolvedPages = pages ?? await loadOrExtractPages(paper, store);
      return extractEmbeddedHighlightsFromBytes(
        bytes,
        paperId: paper.id,
        pages: resolvedPages,
      );
    } on FileSystemException {
      return const [];
    }
  }

  /// Extracts annotations from raw PDF [bytes].
  ///
  /// Prefers lossless `/LuminaData` JSON entries written by Lumina PDF (starting
  /// from Lumina's trailing `%Lumina-Revision-SHA256` base offset if present so
  /// erased annotations in older revisions are ignored), and also picks up
  /// standard uncompressed `/Highlight` / `/Underline` / `/StrikeOut`
  /// `/Contents` entries written by other PDF readers.
  static List<Highlight> extractEmbeddedHighlightsFromBytes(
    Uint8List bytes, {
    required String paperId,
    List<String>? pages,
  }) {
    final startOffset = _findLuminaRevisionBase(bytes) ?? 0;
    final luminaById = <String, Highlight>{};

    // 1. Scan `/LuminaData` entries.
    final luminaToken = ascii.encode('/LuminaData');
    var cursor = startOffset;
    while (true) {
      final found = _indexOfBytes(bytes, luminaToken, cursor);
      if (found < 0) {
        break;
      }
      cursor = found + luminaToken.length;
      final parsedStr = _readPdfStringAfter(bytes, cursor);
      if (parsedStr == null) {
        continue;
      }
      cursor = parsedStr.nextIndex;
      try {
        final jsonText = utf8.decode(parsedStr.bytes, allowMalformed: true);
        final decoded = jsonDecode(jsonText);
        if (decoded is Map) {
          final highlight = _highlightFromLuminaJson(
            decoded.cast<String, dynamic>(),
            paperId: paperId,
            pages: pages,
          );
          if (highlight != null) {
            luminaById[highlight.id] = highlight;
          }
        }
      } on Object {
        // Ignore malformed custom key.
      }
    }

    if (luminaById.isNotEmpty) {
      return luminaById.values.toList();
    }

    // 2. Fallback: scan standard PDF `/Subtype /Highlight` (or `/Underline`,
    //    `/StrikeOut`) dictionaries carrying `/Contents`.
    final foreign = <Highlight>[];
    final subtypePattern = RegExp(
      r'/Subtype\s*/(Highlight|Underline|StrikeOut)\b',
    );
    final latin = latin1.decode(bytes, allowInvalid: true);
    var idx = 0;
    for (final match in subtypePattern.allMatches(latin)) {
      final windowStart = math.max(0, match.start - 600);
      final windowEnd = math.min(bytes.length, match.end + 1200);
      final slice = latin.substring(windowStart, windowEnd);
      if (slice.contains('/LuminaData')) {
        continue;
      }
      final contentsPos = slice.indexOf('/Contents');
      if (contentsPos < 0) {
        continue;
      }
      final str = _readPdfStringAfter(
        bytes,
        windowStart + contentsPos + '/Contents'.length,
      );
      if (str == null) {
        continue;
      }
      final text = _decodePdfTextString(str.bytes).trim();
      if (text.isEmpty) {
        continue;
      }
      var quote = text;
      var note = '';
      const sep = '—— 原文：';
      final sepAt = text.indexOf(sep);
      if (sepAt >= 0) {
        note = text.substring(0, sepAt).trim();
        quote = text.substring(sepAt + sep.length).trim();
      }
      var pageNumber = 1;
      int? at;
      if (pages != null && pages.isNotEmpty) {
        final verified = verifyQuoteOnPages(pages, quote, 1);
        if (verified != null) {
          pageNumber = verified.page;
          quote = verified.quote;
          at = locateQuote(pages[pageNumber - 1], quote)?.start;
        }
      }
      idx++;
      final digestKey = sha256
          .convert(utf8.encode('$pageNumber:$quote:$note'))
          .toString()
          .substring(0, 12);
      foreign.add(
        Highlight(
          id: '${luminaHighlightPrefix}pdf-$digestKey-$idx',
          paperId: paperId,
          page: pageNumber,
          quote: quote,
          at: at,
          color: 0,
          note: note,
          createdAt: DateTime.now(),
        ),
      );
    }
    return foreign;
  }

  static Highlight? _highlightFromLuminaJson(
    Json json, {
    required String paperId,
    List<String>? pages,
  }) {
    final rawId = json.str('id').trim();
    if (rawId.isEmpty) {
      return null;
    }
    final kind = json.str('kind');
    final page = json.integer('pageNumber', 1).clamp(
      1,
      pages == null || pages.isEmpty ? 99999 : pages.length,
    );
    final colorValue = json.integer('colorValue', 0xFFFFD43B);
    final colorIndex = mapColorToPaperBase(colorValue);
    final createdAt = json.time('createdAt') ?? DateTime.now();
    final comment = json.str('comment', json.str('note')).trim();

    String quote;
    String note;
    switch (kind) {
      case 'textMarkup':
        quote = json.str('quotedText').replaceAll(RegExp(r'\s+'), ' ').trim();
        note = comment;
        if (quote.isEmpty && note.isEmpty) {
          return null;
        }
        if (quote.isEmpty) {
          quote = '（第 $page 页高亮）';
        }
      case 'stickyNote' || 'textBox':
        final text = json.str('text').trim();
        if (text.isEmpty && comment.isEmpty) {
          return null;
        }
        quote = kind == 'stickyNote' ? '［Lumina 便签］' : '［Lumina 文本框］';
        note = [text, comment].where((s) => s.isNotEmpty).join('\n');
      case 'shape' || 'ink':
        if (comment.isEmpty) {
          return null;
        }
        quote = kind == 'shape' ? '［Lumina 图形框选］' : '［Lumina 手写批注］';
        note = comment;
      default:
        return null;
    }

    int? at;
    if (pages != null && page >= 1 && page <= pages.length) {
      at = locateQuote(pages[page - 1], quote)?.start;
    }
    final mappedId =
        rawId.startsWith(paperbaseExportPrefix) &&
            rawId.length > paperbaseExportPrefix.length
        ? rawId.substring(paperbaseExportPrefix.length)
        : '$luminaHighlightPrefix$rawId';
    return Highlight(
      id: mappedId,
      paperId: paperId,
      page: page,
      quote: quote,
      at: at,
      color: colorIndex,
      note: note,
      createdAt: createdAt,
    );
  }

  /// Maps an ARGB color from Lumina PDF to PaperBase's nearest 4 marker colors.
  static int mapColorToPaperBase(int argb) {
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    var bestIndex = 0;
    var bestDist = 1 << 30;
    for (final (index, swatch) in highlightColors.indexed) {
      final sr = (swatch.r * 255).round();
      final sg = (swatch.g * 255).round();
      final sb = (swatch.b * 255).round();
      final dist =
          (r - sr) * (r - sr) + (g - sg) * (g - sg) + (b - sb) * (b - sb);
      if (dist < bestDist) {
        bestDist = dist;
        bestIndex = index;
      }
    }
    return bestIndex;
  }

  /// Locates the start byte offset of Lumina PDF's active incremental revision:
  /// - Reads `/LuminaBase <offset>` from the newest revision's trailer (after
  ///   the second-to-last `%%EOF`) when present.
  /// - If the file had an older `%Lumina-Revision-SHA256` section followed by a
  ///   newer non-Lumina `%%EOF` (e.g. after Lumina's `removeLumina` stripped
  ///   marks), returns `bytes.length` so erased revisions never resurrect.
  static int? _findLuminaRevisionBase(Uint8List bytes) {
    final latin = latin1.decode(bytes, allowInvalid: true);
    final eofs = RegExp(r'%%EOF').allMatches(latin).toList();
    final lastRevStart = eofs.length >= 2 ? eofs[eofs.length - 2].end : 0;
    final newestTail = latin.substring(lastRevStart);

    final baseMatch = RegExp(r'/LuminaBase\s+(\d+)')
        .allMatches(newestTail)
        .lastOrNull;
    if (baseMatch != null) {
      final parsed = int.tryParse(baseMatch.group(1)!);
      if (parsed != null && parsed >= 0 && parsed < bytes.length) {
        return parsed;
      }
    }

    final revMarkers = RegExp(r'%Lumina-Revision-SHA256\s+[0-9a-fA-F]{64}')
        .allMatches(latin)
        .toList();
    if (revMarkers.isNotEmpty) {
      final lastMarker = revMarkers.last;
      if (eofs.isNotEmpty && lastMarker.start > eofs.last.start) {
        return lastRevStart;
      }
      final hasNewerEofWithoutLumina =
          eofs.isNotEmpty &&
          lastMarker.start < lastRevStart &&
          !newestTail.contains('/LuminaData');
      if (hasNewerEofWithoutLumina) {
        return bytes.length;
      }
      return lastMarker.start;
    }
    return null;
  }

  static int _indexOfBytes(Uint8List haystack, List<int> needle, int from) {
    final max = haystack.length - needle.length;
    for (var i = from; i <= max; i++) {
      if (haystack[i] != needle[0]) {
        continue;
      }
      var ok = true;
      for (var j = 1; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          ok = false;
          break;
        }
      }
      if (ok) {
        return i;
      }
    }
    return -1;
  }

  static ({Uint8List bytes, int nextIndex})? _readPdfStringAfter(
    Uint8List data,
    int start,
  ) {
    var i = start;
    while (i < data.length && _isPdfWhitespace(data[i])) {
      i++;
    }
    if (i >= data.length) {
      return null;
    }
    if (data[i] == 0x28 /* '(' */) {
      i++;
      final out = BytesBuilder(copy: false);
      var depth = 1;
      while (i < data.length && depth > 0) {
        final c = data[i++];
        if (c == 0x5C /* '\\' */ && i < data.length) {
          final next = data[i++];
          switch (next) {
            case 0x6E /* n */:
              out.addByte(0x0A);
            case 0x72 /* r */:
              out.addByte(0x0D);
            case 0x74 /* t */:
              out.addByte(0x09);
            case 0x62 /* b */:
              out.addByte(0x08);
            case 0x66 /* f */:
              out.addByte(0x0C);
            case 0x0D /* \r */:
              if (i < data.length && data[i] == 0x0A) i++;
            case 0x0A /* \n */:
              break;
            default:
              if (next >= 0x30 && next <= 0x37) {
                var octal = next - 0x30;
                for (var k = 0; k < 2 && i < data.length; k++) {
                  final d = data[i];
                  if (d >= 0x30 && d <= 0x37) {
                    octal = (octal << 3) | (d - 0x30);
                    i++;
                  } else {
                    break;
                  }
                }
                out.addByte(octal & 0xFF);
              } else {
                out.addByte(next);
              }
          }
        } else if (c == 0x28 /* '(' */) {
          depth++;
          out.addByte(c);
        } else if (c == 0x29 /* ')' */) {
          depth--;
          if (depth > 0) {
            out.addByte(c);
          }
        } else {
          out.addByte(c);
        }
      }
      return (bytes: out.takeBytes(), nextIndex: i);
    }
    if (data[i] == 0x3C /* '<' */ &&
        (i + 1 >= data.length || data[i + 1] != 0x3C)) {
      i++;
      final nibbles = <int>[];
      while (i < data.length && data[i] != 0x3E /* '>' */) {
        final c = data[i++];
        if (_isPdfWhitespace(c)) {
          continue;
        }
        final v = _hexValue(c);
        if (v < 0) {
          return null;
        }
        nibbles.add(v);
      }
      if (i < data.length && data[i] == 0x3E) {
        i++;
      }
      if (nibbles.length.isOdd) {
        nibbles.add(0);
      }
      final out = Uint8List(nibbles.length ~/ 2);
      for (var k = 0; k < out.length; k++) {
        out[k] = (nibbles[k * 2] << 4) | nibbles[k * 2 + 1];
      }
      return (bytes: out, nextIndex: i);
    }
    return null;
  }

  static bool _isPdfWhitespace(int byte) =>
      byte == 0x00 ||
      byte == 0x09 ||
      byte == 0x0A ||
      byte == 0x0C ||
      byte == 0x0D ||
      byte == 0x20;

  static int _hexValue(int byte) {
    if (byte >= 0x30 && byte <= 0x39) return byte - 0x30;
    if (byte >= 0x41 && byte <= 0x46) return byte - 0x41 + 10;
    if (byte >= 0x61 && byte <= 0x66) return byte - 0x61 + 10;
    return -1;
  }

  static String _decodePdfTextString(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[];
      for (var i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }
}
