import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../model/paper.dart';
import 'citation.dart';
import 'store.dart';

/// Whether the user's folders lie open to the app. A phone hands over single
/// files only, those one picks, as copies that do not last.
bool get readsFolders => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.macOS ||
  TargetPlatform.linux => true,
  TargetPlatform.android ||
  TargetPlatform.iOS ||
  TargetPlatform.fuchsia => false,
};

final _random = math.Random();
var _lastTime = 0;

String newId(String prefix) {
  // Many are made in a row, faster than the clock may tell.
  _lastTime = math.max(_lastTime + 1, DateTime.now().microsecondsSinceEpoch);
  final time = _lastTime.toRadixString(36);
  final tail = _random.nextInt(36 * 36 * 36).toRadixString(36).padLeft(3, '0');
  return '$prefix-$time$tail';
}

/// The entries of the BibTeX file at [path], which may be thousands, so they
/// are read beside the interface.
Future<List<BibtexEntry>> readBibtex(String path) => Isolate.run(
  () async =>
      parseBibtex(await File(path).readAsString(), newId: () => newId('p')),
);

/// What the first page gives away about a paper.
class PdfGlance {
  const PdfGlance({
    required this.pages,
    this.title = '',
    this.doi = '',
    this.arxiv = '',
    this.hasText = true,
  });

  final int pages;
  final String title;
  final String doi;
  final String arxiv;

  /// Scans have none, and will need OCR.
  final bool hasText;
}

final _doi = RegExp(r'10\.\d{4,9}/[-._;()/:A-Za-z0-9]+[A-Za-z0-9]');
final _arxiv = RegExp(r'arXiv:\s*(\d{4}\.\d{4,5})', caseSensitive: false);

Future<PdfGlance> glanceAt(String path) async {
  final document = await PdfDocument.openFile(path);
  try {
    if (document.pages.isEmpty) {
      return const PdfGlance(pages: 0, hasText: false);
    }
    final text = await document.pages.first.loadStructuredText();
    return PdfGlance(
      pages: document.pages.length,
      title: _titleOf(text, document.pages.first.height),
      doi: _doi.firstMatch(text.fullText)?.group(0) ?? '',
      arxiv: _arxiv.firstMatch(text.fullText)?.group(1) ?? '',
      hasText: text.fullText.trim().length > 40,
    );
  } finally {
    await document.dispose();
  }
}

/// The largest type in the upper part of the page, read in order.
String _titleOf(PdfPageText text, double pageHeight) {
  final lines = <({double height, double top, String text})>[];
  final full = text.fullText;
  var start = 0;
  while (start < full.length) {
    var end = full.indexOf('\n', start);
    if (end == -1) {
      end = full.length;
    }
    final line = full.substring(start, end).trim();
    if (line.length > 2 && end <= text.charRects.length) {
      final rects = text.charRects.sublist(start, end);
      final heights = [
        for (final rect in rects)
          if (rect.height > 1) rect.height,
      ]..sort();
      if (heights.isNotEmpty) {
        lines.add((
          height: heights[heights.length ~/ 2],
          top: rects.first.top,
          text: line,
        ));
      }
    }
    start = end + 1;
  }
  final upper = [
    for (final line in lines)
      if (line.top > pageHeight * 0.45) line,
  ];
  if (upper.isEmpty) {
    return '';
  }
  final tallest = upper.map((line) => line.height).reduce(math.max);
  final title = [
    for (final line in upper)
      if (line.height > tallest * 0.86) line.text,
  ].take(4).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return title.length > 8 && title.length < 300 ? title : '';
}

sealed class ImportOutcome {
  const ImportOutcome(this.path);

  final String path;
}

class Imported extends ImportOutcome {
  const Imported(super.path, this.paper);

  final Paper paper;
}

class AlreadyThere extends ImportOutcome {
  const AlreadyThere(super.path, this.paperId);

  final String paperId;
}

class ImportFailed extends ImportOutcome {
  const ImportFailed(super.path, this.reason);

  final String reason;
}

/// Brings one PDF in, copied into the library folder unless [link] is set,
/// with what its first page says filled in. [holder] names the record that has
/// a file of this content, if one does.
Future<ImportOutcome> importPdf(
  String path, {
  required LibraryStore store,
  required bool link,
  required Future<String?> Function(String digest) holder,
}) async {
  final file = File(path);
  try {
    if (!await file.exists()) {
      return ImportFailed(path, '文件不存在');
    }
    final digest = (await sha256.bind(file.openRead()).first).toString();
    if (await holder(digest) case final id?) {
      return AlreadyThere(path, id);
    }
    final glance = await glanceAt(path);
    final id = newId('p');
    var stored = path;
    if (!link) {
      stored = 'papers/$id.pdf';
      await file.copy(p.join(store.root.path, stored));
    }
    final name = p.basenameWithoutExtension(path).replaceAll('_', ' ').trim();
    return Imported(
      path,
      Paper(
        id: id,
        title: glance.title.isEmpty ? name : glance.title,
        doi: glance.doi,
        arxiv: glance.arxiv,
        kind: glance.arxiv.isEmpty ? PaperKind.article : PaperKind.preprint,
        pages: glance.pages,
        bytes: await file.length(),
        file: stored,
        linked: link,
        digest: digest,
        addedAt: DateTime.now(),
        stateNote: glance.hasText ? '' : '没有文字层，可能是扫描件，需要 OCR',
      ),
    );
  } on Exception catch (error) {
    return ImportFailed(path, _reasonOf(error));
  }
}

String _reasonOf(Exception error) => switch (error) {
  PdfPasswordException() => '文件有密码',
  PdfException() => '不是有效的 PDF',
  final FileSystemException error => reasonOf(error, otherwise: '无法读取文件'),
  _ => '$error',
};

/// All files under [folder] that end in one of [extensions].
Future<List<String>> filesUnder(
  String folder, [
  Set<String> extensions = const {'.pdf'},
]) async {
  // One that may not be read, further in, is no reason to stop.
  final all = Directory(folder)
      .list(recursive: true, followLinks: false)
      .handleError((_) {}, test: (error) => error is FileSystemException);
  return [
    await for (final entity in all)
      if (entity is File &&
          extensions.contains(p.extension(entity.path).toLowerCase()))
        entity.path,
  ]..sort();
}
