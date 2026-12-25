// Looks for every sentence quoted in a library on the page it is said to be on,
// with the engine and the search the reader uses, and prints those it cannot
// find:
//
//   $env:PAPERBASE_HOME='<folder of the library>'
//   flutter test tool/check_library.dart
//
// The app has to have been built once: its PDF engine is used.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/quotes.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../test/support.dart';

typedef _Quote = ({String owner, String text, int page});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every quote is on its page', () async {
    final home = Platform.environment['PAPERBASE_HOME'];
    if (home == null) {
      fail('Set PAPERBASE_HOME to the folder of the library');
    }
    Pdfrx.pdfiumModulePath = pdfEngine;
    await pdfrxInitialize(tmpPath: Directory.systemTemp.path);

    Map<String, dynamic> read(String name) =>
        jsonDecode(File(p.join(home, name)).readAsStringSync())
            as Map<String, dynamic>;
    final library = Library.fromJson(read('library.json'));
    final base = KnowledgeBase.fromJson(read('index/knowledge.json'));

    final quotes = <String, List<_Quote>>{};
    void want(String owner, String paperId, String text, int page) => quotes
        .putIfAbsent(paperId, () => [])
        .add((owner: owner, text: text, page: page));
    for (final item in base.items) {
      final passage = item.passage;
      want(item.id, passage.paperId, passage.quote, passage.page);
    }
    for (final claim in base.claims) {
      for (final Evidence(:passage) in claim.evidence) {
        want(claim.id, passage.paperId, passage.quote, passage.page);
      }
    }
    for (final paper in library.papers.values) {
      for (final mention in paper.mentions) {
        want(
          '${paper.id} on ${mention.paperId}',
          paper.id,
          mention.quote,
          mention.page,
        );
      }
    }

    var found = 0;
    final lost = <String>[
      for (final id in quotes.keys)
        if (!(library.papers[id]?.hasFile ?? false))
          '$id is quoted, but has no PDF',
    ];
    for (final paper in library.papers.values.where((paper) => paper.hasFile)) {
      final document = await PdfDocument.openFile(
        paper.linked ? paper.file : p.join(home, paper.file),
      );
      final texts = <int, String>{};
      for (final (:owner, :text, :page) in quotes[paper.id] ?? <_Quote>[]) {
        if (page < 1 || page > document.pages.length) {
          lost.add('$owner: there is no page $page');
          continue;
        }
        final all = texts[page] ??=
            (await document.pages[page - 1].loadStructuredText()).fullText;
        final at = locateQuote(all, text);
        // The reader is content with the first words of a quote. This is not.
        if (at == null || (at.end - at.start) < text.length * 0.8) {
          lost.add('$owner: not on page $page: $text');
        } else {
          found++;
        }
      }
      await document.dispose();
    }
    print('$found quotes found, ${lost.length} lost');
    lost.forEach(print);
    expect(lost, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
