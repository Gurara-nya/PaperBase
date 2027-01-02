import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../data/pdf_source.dart';
import '../data/store.dart';
import '../model/model.dart';

/// First pages as images, rendered two at a time, cached in RAM and persisted
/// as compact PNG thumbnails under `<store>/index/thumbs/` so cold starts and
/// fast library scrolling avoid reopening PDFs via PDFium.
class ThumbCache {
  ThumbCache(this._store, {bool? persistToDisk})
    : _persistToDisk =
          persistToDisk ?? !Platform.environment.containsKey('FLUTTER_TEST');

  static const width = 420;
  static const _limit = 160;
  static const _workers = 2;

  final LibraryStore _store;
  final bool _persistToDisk;
  final _done = <String, ui.Image>{};

  /// Those that came to nothing, not tried again before that time. A drive may
  /// have been away.
  final _failed = <String, DateTime>{};
  final _pending = <String, Completer<ui.Image?>>{};
  final _waiters = <String, int>{};
  final _queue = Queue<Paper>();
  int _running = 0;

  static String _keyOf(Paper paper) =>
      '${paper.id}|${paper.file}|${paper.digest}';

  File _diskThumbFile(Paper paper) {
    final safeId = paper.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final sig = sha256
        .convert(utf8.encode('${paper.file}|${paper.digest}|$width'))
        .toString()
        .substring(0, 12);
    return File(
      p.join(_store.root.path, 'index', 'thumbs', '${safeId}_$sig.png'),
    );
  }

  bool _hasLocalFileNow(Paper paper) {
    if (!paper.hasFile) {
      return false;
    }
    if (paper.file.startsWith('asset:')) {
      return true;
    }
    final path = pdfPathOf(paper, _store);
    return path != null && File(path).existsSync();
  }

  /// Already rendered, so it can show without a fade.
  ui.Image? peek(Paper paper) => _done[_keyOf(paper)];

  Future<ui.Image?> of(Paper paper) {
    final key = _keyOf(paper);
    if (_done.remove(key) case final image?) {
      _done[key] = image;
      return SynchronousFuture(image);
    }
    // Never trigger remote downloads just to paint grid thumbnails; render as
    // soon as the PDF (or its persisted PNG thumbnail) is cached locally!
    final hasDiskThumb =
        _persistToDisk && !paper.demo && _diskThumbFile(paper).existsSync();
    if (!hasDiskThumb && !_hasLocalFileNow(paper)) {
      return SynchronousFuture(null);
    }
    if (_failed[key]?.isAfter(DateTime.now()) ?? false) {
      return SynchronousFuture(null);
    }
    _waiters[key] = (_waiters[key] ?? 0) + 1;
    final waiting = _pending[key];
    if (waiting != null) {
      return waiting.future;
    }
    final completer = _pending[key] = Completer<ui.Image?>();
    _queue.add(paper);
    _pump();
    return completer.future;
  }

  /// Releases one active consumer waiting on [paper] (e.g. when a cover scrolls
  /// off-screen before its PDFium render starts), preventing fling scroll storms.
  void release(Paper paper) {
    final key = _keyOf(paper);
    final current = _waiters[key];
    if (current == null) return;
    if (current <= 1) {
      _waiters.remove(key);
    } else {
      _waiters[key] = current - 1;
    }
  }

  void _pump() {
    while (_running < _workers && _queue.isNotEmpty) {
      // The latest asked for is the one in view.
      final paper = _queue.removeLast();
      final key = _keyOf(paper);
      if ((_waiters[key] ?? 0) <= 0) {
        _pending.remove(key)?.complete(null);
        continue;
      }
      _running++;
      unawaited(
        _loadOrRender(paper).then((image) {
          _running--;
          _waiters.remove(key);
          if (image == null) {
            _failed[key] = DateTime.now().add(const Duration(minutes: 1));
          } else {
            _failed.remove(key);
            _done[key] = image;
          }
          // Dropped from here only: a widget may still be painting it.
          while (_done.length > _limit) {
            _done.remove(_done.keys.first);
          }
          _pending.remove(key)?.complete(image);
          _pump();
        }),
      );
    }
  }

  Future<ui.Image?> _loadOrRender(Paper paper) async {
    if (_persistToDisk && !paper.demo) {
      final thumbFile = _diskThumbFile(paper);
      if (await thumbFile.exists()) {
        try {
          final bytes = await thumbFile.readAsBytes();
          if (bytes.isNotEmpty) {
            final codec = await ui.instantiateImageCodec(bytes);
            try {
              final frame = await codec.getNextFrame();
              return frame.image;
            } finally {
              codec.dispose();
            }
          }
        } on Object {
          // Corrupted disk thumb falls through to fresh PDFium render.
        }
      }
    }

    final rendered = await _render(paper);
    if (rendered != null && _persistToDisk && !paper.demo) {
      unawaited(_saveDiskThumb(paper, rendered));
    }
    return rendered;
  }

  Future<void> _saveDiskThumb(Paper paper, ui.Image image) async {
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final out = _diskThumbFile(paper);
      await out.parent.create(recursive: true);
      final tmp = File('${out.path}.tmp');
      await tmp.writeAsBytes(
        byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        ),
        flush: true,
      );
      await tmp.rename(out.path);
    } on Object {
      // Non-fatal cache write failure (e.g. read-only volume).
    }
  }

  Future<ui.Image?> _render(Paper paper) async {
    try {
      final document = await openPdfOf(paper, _store);
      try {
        final page = await document.pages.first.ensureLoaded();
        final height = (width * page.height / page.width).round();
        final image = await page.render(
          width: width,
          height: height,
          fullWidth: width.toDouble(),
          fullHeight: height.toDouble(),
          backgroundColor: 0xFFFFFFFF,
        );
        if (image == null) {
          return null;
        }
        try {
          return await image.createImage();
        } finally {
          image.dispose();
        }
      } finally {
        await document.dispose();
      }
    } on Object catch (error) {
      debugPrint('No cover for ${paper.id}: $error');
      return null;
    }
  }
}
