import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import '../data/pdf_source.dart';
import '../data/store.dart';
import '../model/model.dart';

/// First pages as images, rendered two at a time and kept for the papers seen
/// last.
class ThumbCache {
  ThumbCache(this._store);

  static const width = 420;
  static const _limit = 160;
  static const _workers = 2;

  final LibraryStore _store;
  final _done = <String, ui.Image>{};

  /// Those that came to nothing, not tried again before that time. A drive may
  /// have been away.
  final _failed = <String, DateTime>{};
  final _pending = <String, Completer<ui.Image?>>{};
  final _queue = Queue<Paper>();
  int _running = 0;

  static String _keyOf(Paper paper) =>
      '${paper.id}|${paper.file}|${paper.digest}';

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
    // soon as the PDF is cached locally on disk!
    if (!_hasLocalFileNow(paper)) {
      return SynchronousFuture(null);
    }
    if (_failed[key]?.isAfter(DateTime.now()) ?? false) {
      return SynchronousFuture(null);
    }
    final waiting = _pending[key];
    if (waiting != null) {
      return waiting.future;
    }
    final completer = _pending[key] = Completer<ui.Image?>();
    _queue.add(paper);
    _pump();
    return completer.future;
  }

  void _pump() {
    while (_running < _workers && _queue.isNotEmpty) {
      // The latest asked for is the one in view.
      final paper = _queue.removeLast();
      _running++;
      unawaited(
        _render(paper).then((image) {
          _running--;
          final key = _keyOf(paper);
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
