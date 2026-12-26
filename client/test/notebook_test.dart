import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/memo_tools.dart';
import 'package:paper_base/data/quotes.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/reader/reader_controller.dart';
import 'package:paper_base/state/state.dart';
import 'package:pdfrx/pdfrx.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final paperA = paper(
    'a',
    title: '原始题名',
    doi: '10.1234/sample',
    file: 'private/path.pdf',
  );
  final paperB = paper('b', title: '参考文献');
  final mark = Highlight(
    id: 'hl',
    paperId: 'a',
    page: 2,
    quote: '重复原句',
    at: 6,
    color: 3,
    note: '保留自己的想法',
    createdAt: DateTime.utc(2026),
  );
  final a = MemoSource.highlight(mark, paperA);
  final b = MemoSource.paper(paperB);
  final lib = libraryOf([paperA, paperB], highlights: [mark]);

  test(
    'PDFium resolves a saved highlight and distinguishes two occurrences on the same page',
    () async {
      Pdfrx.pdfiumModulePath = pdfEngine!;
      await pdfrxInitialize(tmpPath: scratch().path);
      final sample = demoBackend().library();
      final p = sample.papers.firstWhere((p) => p.id == 'p-granularity');
      final h = sample.highlights.firstWhere((h) => h.paperId == p.id);
      final doc = await PdfDocument.openFile(sampleOf('p-granularity.pdf'));
      final reader = ReaderController(const TestVSync());
      try {
        reader.open(doc);
        final memo = Memo.empty('n').attach([MemoSource.highlight(h, p)]).$1;
        final passage = Memo.fromJson(memo.toJson()).sources.single.passage;
        final found = await reader.locate(
          passage.quote,
          passage.page,
          near: passage.at,
        );
        expect(found?.page, h.page);
        expect(found!.lines, isNotEmpty);
        final page = await doc.pages.first.loadStructuredText();
        final repeated = RegExp(
          'the',
          caseSensitive: false,
        ).allMatches(page.fullText).toList();
        expect(repeated.length, greaterThan(1));
        final first = await reader.locate(
          repeated.first[0]!,
          1,
          near: repeated.first.start,
        );
        final last = await reader.locate(
          repeated.last[0]!,
          1,
          near: repeated.last.start,
        );
        expect(first?.page, 1);
        expect(last?.page, 1);
        expect((
          first!.bounds.left,
          first.bounds.top,
        ), isNot((last!.bounds.left, last.bounds.top)));
      } finally {
        reader.dispose();
        await doc.dispose();
      }
    },
    skip: pdfEngine == null
        ? 'requires a native build of the PDF reader'
        : null,
  );

  test(
    'different occurrences stay distinct and repeated links reuse their number',
    () {
      final other = MemoSource.highlight(
        Highlight.fromJson({...mark.toJson(), 'id': 'other', 'at': 0}),
        paperA,
      );
      final (m, added) = Memo.empty('n').attach([a, b, other, a]);
      expect(added.map((s) => s.number), [1, 2, 3]);
      expect(m.sources.first.passage.at, 6);
      expect(
        locateQuote(
          '重复原句。 重复原句',
          m.sources.first.quote,
          near: m.sources.first.at,
        )?.start,
        6,
      );
      final (next, caret) = insertSources(m.copyWith(body: '前文后文'), [
        b,
        a,
      ], const TextSelection(baseOffset: 0, extentOffset: 2));
      expect(next.body, '前文[2][1]后文');
      expect(caret.baseOffset, 8);
      final removed = next.withoutSource(2);
      expect(removed.body, '前文[1]后文');
      expect(removed.sources.map((s) => s.number), [1, 3]);
      final (again, refs) = removed.attach([b]);
      expect(refs.single.number, 4);
      expect(Memo.fromJson(again.toJson()).toJson(), again.toJson());
    },
  );

  test('the notebook is independent of reindexing, merges, deletion and restoration', () {
    final state = stateOver(lib);
    final book = state.read(notebookProvider.notifier);
    final memo = Memo.empty('n')
        .attach([a, b])
        .$1
        .copyWith(body: '思考 [1] 对比 [2]', pinned: true);
    book.put(memo);
    state.edits.mergePapers('b', 'a');
    expect(
      state.read(linkedMemosProvider('b')).single.sources.first.paperId,
      'b',
    );
    expect(state.read(linkedMemosProvider('a')), isEmpty);
    state.edits.restore(lib, ['a', 'b']);
    expect(state.read(memoProvider('n'))!.sources.first.paperId, 'a');
    state.edits.removeHighlight('hl');
    state.edits.removePapers(['a']);
    state.edits.replaceAll(const Library());
    final kept = state.read(notebookProvider).sorted.single;
    expect(kept.pinned, true);
    final out = memoMarkdown(kept);
    for (final text in [
      '思考 [1] 对比 [2]',
      '原始题名',
      '第 2 页',
      '重复原句',
      '保留自己的想法',
      'https://doi.org/10.1234/sample',
      '参考文献',
    ]) {
      expect(out, contains(text));
    }
    expect(out, isNot(contains('private/path.pdf')));
  });

  test('durable offline notebook and compatible backup round trip', () async {
    final folder = scratch();
    final state = stateOver(lib, folder: folder);
    final writer = state.read(notebookProvider.notifier);
    writer.put(Memo.empty('blank'));
    expect(state.read(notebookProvider).notes, isEmpty);
    final m = Memo.empty('n')
        .attach([a, b])
        .$1
        .copyWith(title: '记录', body: '复核 [1]', pinned: true);
    writer.put(m);
    writer.put(Memo.empty('removed').copyWith(body: '删除的草稿'));
    writer.remove('removed');
    final book = state.read(notebookProvider);
    await state.store.flush();
    final store = await LibraryStore.open(path: folder.path);
    final restarted = Notebook.fromJson((await store.read(notebookFile))!);
    expect(restarted.pending.keys, containsAll(['n', 'removed']));
    expect(restarted.notes.keys, ['n']);
    expect(restarted.notes['n']!.toJson(), book.notes['n']!.toJson());
    final backup = backupOf(
      lib,
      const AppSettings(nasToken: 'secret-do-not-backup'),
      memos: book.notes.values,
    );
    expect(backup, isNot(contains('secret-do-not-backup')));
    expect(
      readBackup(backup)!.memos!.single.toJson(),
      book.notes['n']!.toJson(),
    );
    final old = jsonDecode(backup) as Map<String, dynamic>..remove('memos');
    expect(readBackup(jsonEncode(old))!.memos, isNull);
  });

  test(
    'only acknowledged versions are cleared and conflicts retain both drafts',
    () {
      final state = stateOver(lib);
      final writer = state.read(notebookProvider.notifier);
      final original = Memo.empty('n').attach([a]).$1.copyWith(body: '初稿');
      writer.put(original);
      final sent = state.read(notebookProvider);
      final firstRev = sent.pending['n'];
      writer.put(original.copyWith(body: '同步时写下的修改'));
      writer.receive(sent, {
        'ok': true,
        'cursor': 1,
        'entries': sent.request()['changes'],
      });
      final edited = state.read(notebookProvider);
      expect(edited.pending['n'], isNot(firstRev));
      expect(edited.notes['n']!.body, '同步时写下的修改');
      expect(edited.request()['changes'][0]['base'], firstRev);
      expect(
        () => writer.receive(edited, {'ok': true, 'entries': [], 'cursor': 3}),
        throwsFormatException,
      );
      expect(state.read(notebookProvider).pending, isNotEmpty);
      writer.receive(edited, {
        'ok': true,
        'cursor': 4,
        'entries': [
          {
            'id': 'n',
            'revision': 'remote',
            'data': original.copyWith(body: '其他设备的修改').toJson(),
          },
        ],
      });
      final result = state.read(notebookProvider);
      expect(result.notes.length, 2);
      expect(result.notes['n']!.body, '其他设备的修改');
      expect(result.notes[result.pending.keys.single]!.body, '同步时写下的修改');
      expect(result.notes[result.pending.keys.single]!.sources.single.at, 6);
      expect(result.conflicts, 1);
      writer.receive(result, {
        'ok': true,
        'cursor': 5,
        'entries': result.request()['changes'],
      });
      final accepted = state.read(notebookProvider);
      expect(accepted.pending, isEmpty);
      writer.receive(accepted, {
        'ok': true,
        'cursor': 6,
        'entries': [
          {'id': 'n', 'revision': 'delete', 'data': null},
        ],
      });
      expect(state.read(notebookProvider).sorted.single.body, '同步时写下的修改');
    },
  );

  test(
    'AI sees the body only and cannot drop, reorder or invent references',
    () {
      const body = '甲 [1] 与乙 [F06] 不同。[1]';
      final sent = polishMessages(body, PolishMode.academic);
      expect(sent.last['content'], body);
      expect(sent.toString(), isNot(contains(mark.quote)));
      expect(preservesReferences(body, '甲 [1] 与乙 [F06] 有所区别。[1]'), isTrue);
      for (final changed in [
        '没有引用',
        '[1] [F06]',
        '[1] [1] [F06]',
        '[1] [F06] [1] [4]',
      ]) {
        expect(preservesReferences(body, changed), isFalse);
      }
    },
  );
}
