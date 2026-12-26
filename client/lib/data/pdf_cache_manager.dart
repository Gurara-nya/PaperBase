import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../model/model.dart';
import 'nas_http.dart';
import 'pdf_source.dart';
import 'settings.dart';
import 'store.dart';

/// Preset options for local PDF cache limit (`0` = unlimited, the default).
const List<({int bytes, String label})> cacheLimitPresets = [
  (bytes: 0, label: '无上限（默认）'),
  (bytes: 5 * 1024 * 1024 * 1024, label: '5 GB'),
  (bytes: 20 * 1024 * 1024 * 1024, label: '20 GB'),
  (bytes: 50 * 1024 * 1024 * 1024, label: '50 GB'),
];

String formatCacheLimitLabel(int maxBytes) {
  if (maxBytes <= 0) {
    return '无上限';
  }
  final gb = maxBytes / (1024 * 1024 * 1024);
  return '${gb.toStringAsFixed(gb.truncateToDouble() == gb ? 0 : 1)} GB';
}

/// Manages on-demand HTTP Byte-Range PDF streaming (`256 KiB` blocks) and
/// per-device persistent local PDF caching (`<store.root>/papers/<id>.pdf`).
///
/// - Default cache limit is `0` (`无上限`): once streamed, PDFs remain cached on
///   local disk indefinitely across restarts and offline sessions.
/// - Cached files are ONLY re-fetched when modified on NAS (`sha256 != digest`)
///   or when the user triggers manual force refresh (`forceRefreshPaperPdf`).
class PdfCacheManager {
  PdfCacheManager({
    required this.store,
    required this.client,
    required this.readSettings,
    this.onCacheChanged,
  });

  static const int streamBlockBytes = 256 * 1024; // 256 KiB per Range block

  final LibraryStore store;
  final NasHttpClient client;
  final AppSettings Function() readSettings;
  final VoidCallback? onCacheChanged;

  final Map<String, CachedPdfMeta> _meta = {};
  final Map<String, _PdfRangeSession> _sessions = {};
  final Map<String, Future<String?>> _inflightDownloads = {};
  final Set<String> _hashingLocal = {};
  Timer? _saveTimer;

  static Future<PdfCacheManager> open({
    required LibraryStore store,
    required NasHttpClient client,
    required AppSettings Function() readSettings,
    VoidCallback? onCacheChanged,
  }) async {
    final mgr = PdfCacheManager(
      store: store,
      client: client,
      readSettings: readSettings,
      onCacheChanged: onCacheChanged,
    );
    await mgr._loadMeta();
    return mgr;
  }

  File get _metaFile => File(p.join(store.root.path, 'index', 'cache_meta.json'));

  Directory get _blocksRoot =>
      Directory(p.join(store.root.path, 'index', 'stream_blocks'));

  CachedPdfMeta? metaOf(String paperId) => _meta[paperId];

  Future<void> _loadMeta() async {
    if (!await _metaFile.exists()) {
      return;
    }
    try {
      final decoded = jsonDecode(await _metaFile.readAsString());
      if (decoded is Map) {
        final entries = decoded['entries'];
        if (entries is Map) {
          for (final entry in entries.entries) {
            if (entry.value is Map) {
              _meta[entry.key.toString()] = CachedPdfMeta.fromJson(
                entry.key.toString(),
                (entry.value as Map).cast<String, dynamic>(),
              );
            }
          }
        }
      }
    } on Object {
      // Rebuild metadata lazily on demand if corrupted.
    }
  }

  void _scheduleSaveMeta() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(flushMetaNow());
    });
  }

  /// Immediately flushes `index/cache_meta.json` atomically to disk so offline
  /// sessions and immediate restarts recognize freshly pulled PDFs.
  Future<void> flushMetaNow() async {
    _saveTimer?.cancel();
    try {
      await _metaFile.parent.create(recursive: true);
      final tmp = File('${_metaFile.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'entries': {
            for (final e in _meta.entries) e.key: e.value.toJson(),
          },
        }),
        flush: true,
      );
      await tmp.rename(_metaFile.path);
    } on Object {
      // Ignore teardown write race.
    }
  }

  /// Synchronous check: returns `true` when [paper]'s PDF is already present on
  /// local disk AND matches the latest known `paper.digest` from NAS.
  bool isLocallyCurrent(Paper paper) {
    if (!paper.hasFile) {
      return false;
    }
    if (paper.file.startsWith('asset:')) {
      return true;
    }
    final path = pdfPathOf(paper, store);
    if (path == null) {
      return false;
    }
    final file = File(path);
    if (!file.existsSync()) {
      return false;
    }
    final settings = readSettings();
    if (!settings.nasEnabled ||
        !settings.hasNasEndpoint ||
        paper.digest.isEmpty) {
      return true;
    }
    final recorded = _meta[paper.id];
    if (recorded != null) {
      return recorded.sha256 == paper.digest;
    }
    // Pre-existing local file not yet indexed in `cache_meta.json`:
    final localSize = file.lengthSync();
    if (paper.bytes > 0 && localSize != paper.bytes) {
      return false;
    }
    _indexExistingLocalFileAsync(paper.id, file);
    return true;
  }

  void _indexExistingLocalFileAsync(String paperId, File file) {
    if (!_hashingLocal.add(paperId)) {
      return;
    }
    unawaited(() async {
      try {
        final digest = await sha256.bind(file.openRead()).first;
        final stat = await file.stat();
        final now = DateTime.now();
        _meta[paperId] = CachedPdfMeta(
          paperId: paperId,
          sha256: digest.toString(),
          bytes: stat.size,
          cachedAt: now,
          lastAccessedAt: now,
        );
        _scheduleSaveMeta();
        onCacheChanged?.call();
      } on Object {
        // File moved or deleted concurrently.
      } finally {
        _hashingLocal.remove(paperId);
      }
    }());
  }

  void recordLocalPdf({
    required String paperId,
    required String sha256Hex,
    required int bytes,
  }) {
    final now = DateTime.now();
    _meta[paperId] = CachedPdfMeta(
      paperId: paperId,
      sha256: sha256Hex,
      bytes: bytes,
      cachedAt: now,
      lastAccessedAt: now,
    );
    _scheduleSaveMeta();
    onCacheChanged?.call();
  }

  void touch(String paperId) {
    final old = _meta[paperId];
    if (old != null) {
      _meta[paperId] = old.touched();
      _scheduleSaveMeta();
    }
  }

  /// Whether [paper] can be opened right now (either from local disk cache or
  /// via live HTTP Range streaming from NAS).
  bool canOpen(Paper paper) {
    if (!paper.hasFile) {
      return false;
    }
    if (isLocallyCurrent(paper)) {
      return true;
    }
    final localPath = pdfPathOf(paper, store);
    if (localPath != null && File(localPath).existsSync()) {
      return true;
    }
    final settings = readSettings();
    return settings.nasEnabled && settings.hasNasEndpoint;
  }

  /// Returns a [PdfDocumentRef] for `ReaderView`:
  /// - Local file (`PdfDocumentRefFile`) if [isLocallyCurrent] is true (0 network!).
  /// - Random-access HTTP Range streamer (`PdfDocumentRefCustom`) if remote on
  ///   NAS or modified on NAS (`cachedSha256 != paper.digest`)!
  PdfDocumentRef? readerRefOf(
    Paper paper, {
    int generation = 0,
    int? resolvedRemoteBytes,
  }) {
    if (!paper.hasFile) {
      return null;
    }
    if (paper.file.startsWith('asset:')) {
      return PdfDocumentRefAsset(paper.file.substring('asset:'.length));
    }
    final localPath = pdfPathOf(paper, store);
    if (isLocallyCurrent(paper) && localPath != null) {
      touch(paper.id);
      if (generation == 0 && paper.digest.isEmpty) {
        return PdfDocumentRefFile(localPath);
      }
      return PdfDocumentRefFile(
        localPath,
        key: PdfDocumentRefKey('$localPath#${paper.digest}#$generation'),
      );
    }

    final settings = readSettings();
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      // Offline & not locally cached: return local ref only if an older file exists
      if (localPath != null && File(localPath).existsSync()) {
        return PdfDocumentRefFile(localPath);
      }
      return null;
    }

    final totalBytes = paper.bytes > 0 ? paper.bytes : (resolvedRemoteBytes ?? 0);
    if (totalBytes <= 0) {
      return null;
    }

    final sessionKey = '${paper.id}|${paper.digest}|$totalBytes|$generation';
    final session = _sessions.putIfAbsent(
      sessionKey,
      () => _PdfRangeSession(
        paper: paper,
        fileSize: totalBytes,
        localTargetPath:
            localPath ?? p.join(store.papers.path, '${paper.id}.pdf'),
        blocksDir: Directory(
          p.join(
            _blocksRoot.path,
            '${paper.id}-${paper.digest.isEmpty ? "raw" : paper.digest.substring(0, math.min(12, paper.digest.length))}',
          ),
        ),
        client: client,
        onPromotedToCache: (sha, size) {
          recordLocalPdf(paperId: paper.id, sha256Hex: sha, bytes: size);
          unawaited(enforceCacheLimit(protectPaperId: paper.id));
        },
      ),
    )..startBackgroundCompletion();

    return PdfDocumentRefCustom(
      fileSize: totalBytes,
      read: session.read,
      sourceName: 'nas://${paper.id}#${paper.digest}#$generation',
      useProgressiveLoading: false,
    );
  }

  /// Ensures [paper]'s complete PDF is cached locally on disk (for external
  /// handoff to Lumina PDF, system share sheet, or manual force refresh).
  Future<String?> ensureLocalFile(
    Paper paper, {
    bool forceRefresh = false,
    void Function(int received, int total)? onProgress,
  }) {
    if (!paper.hasFile) {
      return SynchronousFuture(null);
    }
    if (paper.file.startsWith('asset:')) {
      return SynchronousFuture(null);
    }
    final localPath =
        pdfPathOf(paper, store) ?? p.join(store.papers.path, '${paper.id}.pdf');
    if (!forceRefresh && isLocallyCurrent(paper)) {
      touch(paper.id);
      return SynchronousFuture(localPath);
    }
    final settings = readSettings();
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      return SynchronousFuture(File(localPath).existsSync() ? localPath : null);
    }
    final inflightKey = '${paper.id}|$forceRefresh';
    if (_inflightDownloads[inflightKey] case final active?) {
      return active;
    }
    final future = _downloadToCache(
      paper,
      localPath,
      forceRefresh: forceRefresh,
      onProgress: onProgress,
    );
    _inflightDownloads[inflightKey] = future;
    future.whenComplete(() => _inflightDownloads.remove(inflightKey));
    return future;
  }

  Future<String?> _downloadToCache(
    Paper paper,
    String localPath, {
    required bool forceRefresh,
    void Function(int received, int total)? onProgress,
  }) async {
    final destFile = File(localPath);
    final tmpFile = File('$localPath.pull-${DateTime.now().microsecondsSinceEpoch}.tmp');
    final existingSha = _meta[paper.id]?.sha256;
    final hasExistingFile = await destFile.exists();
    try {
      final res = await client.streamPdfToFile(
        paper.id,
        tmpFile,
        cachedSha256: hasExistingFile ? existingSha : null,
        force: forceRefresh,
        onProgress: onProgress,
      );
      if (res.notModified && hasExistingFile) {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
        touch(paper.id);
        return localPath;
      }
      await destFile.parent.create(recursive: true);
      await tmpFile.rename(destFile.path);
      recordLocalPdf(
        paperId: paper.id,
        sha256Hex: res.sha256,
        bytes: res.bytes,
      );
      await enforceCacheLimit(protectPaperId: paper.id);
      return localPath;
    } on Object {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } on Object {
          // Best-effort cleanup of incomplete download.
        }
      }
      rethrow;
    }
  }

  /// Enforces `settings.cacheMaxBytes` using LRU eviction.
  /// When `cacheMaxBytes <= 0` (the default `'无上限'`), nothing is ever evicted!
  Future<int> enforceCacheLimit({String? protectPaperId}) async {
    final maxBytes = readSettings().cacheMaxBytes;
    if (maxBytes <= 0) {
      return 0;
    }
    var total = 0;
    final candidates = <({String id, CachedPdfMeta meta, File file})>[];
    for (final entry in _meta.entries) {
      final f = File(p.join(store.papers.path, '${entry.key}.pdf'));
      if (await f.exists()) {
        final sz = (await f.stat()).size;
        total += sz;
        if (entry.key != protectPaperId) {
          candidates.add((id: entry.key, meta: entry.value, file: f));
        }
      }
    }
    if (total <= maxBytes) {
      return 0;
    }
    // Evict least-recently accessed files first.
    candidates.sort(
      (a, b) => a.meta.lastAccessedAt.compareTo(b.meta.lastAccessedAt),
    );
    var evicted = 0;
    for (final item in candidates) {
      if (total <= maxBytes) {
        break;
      }
      try {
        final sz = (await item.file.stat()).size;
        await item.file.delete();
        _meta.remove(item.id);
        total -= sz;
        evicted++;
      } on FileSystemException {
        // File currently open in reader; skip.
      }
    }
    if (evicted > 0) {
      _scheduleSaveMeta();
      onCacheChanged?.call();
    }
    return evicted;
  }

  /// Clears locally cached PDF copies (only safe/offered when NAS sync holds
  /// the authoritative cloud copies) and cleans temporary streaming blocks.
  Future<({int files, int bytes})> clearLocalPdfCache(
    Iterable<Paper> allPapers,
  ) async {
    var removedFiles = 0;
    var freedBytes = 0;
    for (final sess in _sessions.values) {
      sess.cancel();
    }
    _sessions.clear();

    for (final paper in allPapers) {
      if (paper.demo ||
          !paper.hasFile ||
          paper.linked ||
          paper.file.startsWith('asset:')) {
        continue;
      }
      final path = pdfPathOf(paper, store);
      if (path == null) {
        continue;
      }
      final f = File(path);
      if (await f.exists()) {
        try {
          final sz = (await f.stat()).size;
          await f.delete();
          removedFiles++;
          freedBytes += sz;
        } on FileSystemException {
          // Currently open in viewer; leave in place.
        }
      }
    }
    _meta.clear();
    if (await _blocksRoot.exists()) {
      try {
        await _blocksRoot.delete(recursive: true);
      } on FileSystemException {
        // Ignore locked temporary directory during cleanup.
      }
    }
    _scheduleSaveMeta();
    onCacheChanged?.call();
    return (files: removedFiles, bytes: freedBytes);
  }

  /// Synchronous summary of cached PDF count, local text index count, and byte
  /// usage on this device.
  ({
    int cachedCount,
    int textIndexedCount,
    int totalWithFile,
    int cachedBytes,
  }) summarize(
    Iterable<Paper> papers,
  ) {
    var cached = 0;
    var texts = 0;
    var totalWithFile = 0;
    var bytes = 0;
    for (final paper in papers) {
      if (paper.demo || !paper.hasFile || paper.file.startsWith('asset:')) {
        continue;
      }
      totalWithFile++;
      final path = pdfPathOf(paper, store);
      if (path != null) {
        final f = File(path);
        if (f.existsSync()) {
          cached++;
          bytes += f.lengthSync();
        }
      }
      final txtFile = File(
        p.join(store.root.path, 'index', 'text', '${paper.id}.txt'),
      );
      if (txtFile.existsSync()) {
        texts++;
      }
    }
    return (
      cachedCount: cached,
      textIndexedCount: texts,
      totalWithFile: totalWithFile,
      cachedBytes: bytes,
    );
  }

  Future<void> dispose() async {
    _saveTimer?.cancel();
    for (final s in _sessions.values) {
      s.cancel();
    }
    _sessions.clear();
  }
}

/// On-demand `256 KiB` random-access HTTP `Range` block streamer for `pdfrx`
/// (`PdfDocumentRefCustom`) with gentle background full-file cache promotion.
class _PdfRangeSession {
  _PdfRangeSession({
    required this.paper,
    required this.fileSize,
    required this.localTargetPath,
    required this.blocksDir,
    required this.client,
    required this.onPromotedToCache,
  }) : totalBlocks = (fileSize + PdfCacheManager.streamBlockBytes - 1) ~/
           PdfCacheManager.streamBlockBytes;

  final Paper paper;
  final int fileSize;
  final int totalBlocks;
  final String localTargetPath;
  final Directory blocksDir;
  final NasHttpClient client;
  final void Function(String sha256Hex, int bytes) onPromotedToCache;

  final Map<int, Uint8List> _memBlocks = {};
  final Map<int, Future<Uint8List>> _inflight = {};
  DateTime _lastForegroundRead = DateTime.fromMillisecondsSinceEpoch(0);
  bool _promoted = false;
  bool _cancelled = false;
  bool _bgStarted = false;

  void cancel() {
    _cancelled = true;
    _memBlocks.clear();
  }

  Future<int> read(Uint8List buffer, int position, int size) async {
    if (position >= fileSize || size <= 0) {
      return 0;
    }
    final want = math.min(size, fileSize - position);
    _lastForegroundRead = DateTime.now();

    // Fast path: once promoted to local `<store.root>/papers/<id>.pdf`, read straight from local disk!
    if (_promoted) {
      final f = File(localTargetPath);
      if (await f.exists()) {
        final raf = await f.open();
        try {
          await raf.setPosition(position);
          return await raf.readInto(buffer, 0, want);
        } finally {
          await raf.close();
        }
      }
    }

    const blockSize = PdfCacheManager.streamBlockBytes;
    final firstBlock = position ~/ blockSize;
    final lastBlock = (position + want - 1) ~/ blockSize;

    // Fetch any missing blocks in parallel (typically 1-2 blocks of 256 KiB).
    final List<Uint8List> blocks;
    try {
      final blockFutures = <Future<Uint8List>>[
        for (var b = firstBlock; b <= lastBlock; b++) _getBlock(b),
      ];
      blocks = await Future.wait(blockFutures);
    } on Object {
      // Offline resilience: if network is disconnected while a local PDF copy
      // exists on disk, fall back seamlessly to local file I/O.
      final f = File(localTargetPath);
      if (await f.exists()) {
        final raf = await f.open();
        try {
          final len = await raf.length();
          if (position >= len) {
            return 0;
          }
          final avail = math.min(want, len - position);
          await raf.setPosition(position);
          return await raf.readInto(buffer, 0, avail);
        } finally {
          await raf.close();
        }
      }
      rethrow;
    }

    var written = 0;
    for (var i = 0; i < blocks.length; i++) {
      final bIdx = firstBlock + i;
      final blockData = blocks[i];
      final blockStartInFile = bIdx * blockSize;
      final copyStartInFile = math.max(position, blockStartInFile);
      final offsetInBlock = copyStartInFile - blockStartInFile;
      final availableInBlock = blockData.length - offsetInBlock;
      if (availableInBlock <= 0) {
        continue;
      }
      final toCopy = math.min(want - written, availableInBlock);
      buffer.setRange(
        written,
        written + toCopy,
        blockData,
        offsetInBlock,
      );
      written += toCopy;
    }
    return written;
  }

  Future<Uint8List> _getBlock(int blockIndex) {
    if (_memBlocks[blockIndex] case final cached?) {
      return SynchronousFuture(cached);
    }
    if (_inflight[blockIndex] case final active?) {
      return active;
    }
    final fut = _loadOrFetchBlock(blockIndex);
    _inflight[blockIndex] = fut;
    fut.whenComplete(() => _inflight.remove(blockIndex));
    return fut;
  }

  Future<Uint8List> _loadOrFetchBlock(int blockIndex) async {
    final blockFile = File(p.join(blocksDir.path, 'b_$blockIndex.bin'));
    const blockSize = PdfCacheManager.streamBlockBytes;
    final start = blockIndex * blockSize;
    final endInclusive = math.min(fileSize - 1, start + blockSize - 1);
    final expectedLen = endInclusive - start + 1;

    if (await blockFile.exists()) {
      final diskBytes = await blockFile.readAsBytes();
      if (diskBytes.length == expectedLen) {
        _keepInMem(blockIndex, diskBytes);
        return diskBytes;
      }
    }

    final netBytes = await client.fetchPdfRange(
      paper.id,
      start,
      endInclusive,
      expectedSha256: paper.digest.isEmpty ? null : paper.digest,
    );
    _keepInMem(blockIndex, netBytes);
    try {
      await blocksDir.create(recursive: true);
      final tmp = File('${blockFile.path}.tmp');
      await tmp.writeAsBytes(netBytes);
      await tmp.rename(blockFile.path);
    } on FileSystemException {
      // Optional disk block persistence; in-memory block still succeeds.
    }
    return netBytes;
  }

  void _keepInMem(int blockIndex, Uint8List bytes) {
    // Cap per-session RAM cache to 64 blocks (16 MiB) while disk holds all blocks.
    if (_memBlocks.length >= 64 && !_memBlocks.containsKey(blockIndex)) {
      _memBlocks.remove(_memBlocks.keys.first);
    }
    _memBlocks[blockIndex] = bytes;
  }

  /// Gently fills remaining blocks in the background (yielding priority whenever
  /// PDFium performs an active foreground page read) and promotes the verified
  /// PDF permanently to `<store.root>/papers/<id>.pdf`.
  void startBackgroundCompletion() {
    if (_bgStarted || _promoted || _cancelled) {
      return;
    }
    _bgStarted = true;
    unawaited(() async {
      // Let initial xref + visible page blocks finish with zero contention first.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      try {
        for (var b = 0; b < totalBlocks; b++) {
          if (_cancelled || _promoted) {
            return;
          }
          final sinceFg = DateTime.now().difference(_lastForegroundRead);
          if (sinceFg < const Duration(milliseconds: 350)) {
            await Future<void>.delayed(const Duration(milliseconds: 350));
          }
          await _getBlock(b);
        }
        if (_cancelled || _promoted) {
          return;
        }
        await _stitchAndPromote();
      } on Object {
        // Transient network loss pauses background promotion; on-demand reads still retry.
        _bgStarted = false;
      }
    }());
  }

  Future<void> _stitchAndPromote() async {
    final dest = File(localTargetPath);
    await dest.parent.create(recursive: true);
    final tmp = File(
      '$localTargetPath.promote-${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    final sink = tmp.openWrite();
    final digestOut = _PromoteDigestSink();
    final hasher = sha256.startChunkedConversion(digestOut);
    var totalWritten = 0;
    try {
      for (var b = 0; b < totalBlocks; b++) {
        if (_cancelled) {
          throw StateError('cancelled');
        }
        final bytes = await _getBlock(b);
        sink.add(bytes);
        hasher.add(bytes);
        totalWritten += bytes.length;
      }
      hasher.close();
      await sink.flush();
    } finally {
      await sink.close();
    }

    final actualSha = digestOut.digest.toString();
    if (paper.digest.isNotEmpty && actualSha != paper.digest) {
      if (await tmp.exists()) {
        await tmp.delete();
      }
      // Digest changed mid-stream; wipe stale block directory so next read gets fresh blocks.
      if (await blocksDir.exists()) {
        await blocksDir.delete(recursive: true);
      }
      _memBlocks.clear();
      return;
    }

    await tmp.rename(dest.path);
    _promoted = true;
    _memBlocks.clear();
    if (await blocksDir.exists()) {
      try {
        await blocksDir.delete(recursive: true);
      } on FileSystemException {
        // Optional block folder cleanup after atomic cache promotion.
      }
    }
    onPromotedToCache(actualSha, totalWritten);
  }
}

class _PromoteDigestSink implements Sink<Digest> {
  late Digest digest;

  @override
  void add(Digest data) => digest = data;

  @override
  void close() {}
}
