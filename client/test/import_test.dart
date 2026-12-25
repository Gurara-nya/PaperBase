import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/import_flow.dart';
import 'package:paper_base/data/pdf_source.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = pdfEngine == null ? 'needs a build of the app before it' : null;

  late Directory desk;

  setUpAll(() async {
    if (pdfEngine case final engine?) {
      Pdfrx.pdfiumModulePath = engine;
      await pdfrxInitialize(tmpPath: scratch().path);
    }
  });

  setUp(() => desk = scratch());
  onDesktop();

  /// A copy of a sample paper on the desk.
  String lay(String sample, String name) {
    final place = p.join(desk.path, name);
    Directory(p.dirname(place)).createSync(recursive: true);
    return File(sampleOf('$sample.pdf')).copySync(place).path;
  }

  String write(String name, String text) {
    final file = File(p.join(desk.path, name))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    return file.path;
  }

  const granularity =
      'Passage Granularity and Evidence Recall in Scientific Question '
      'Answering';

  test('a PDF comes in with what its first page says', skip: skip, () async {
    final state = stateOver(libraryOf([]));
    final steps = <(int, int)>[];
    final report = await state.edits.importFiles(
      [lay('p-granularity', 'download (3).pdf')],
      collections: ['c-1'],
      onProgress: (done, total) => steps.add((done, total)),
    );
    expect(report.message, '导入 1 篇');
    expect(steps, [(0, 1)]);
    final own = state.library.papers[report.added.single]!;
    expect(own.title, granularity);
    expect(own.pages, 2);
    expect(own.state, IndexState.waiting);
    expect(own.collections, ['c-1']);
    expect(own.linked, isFalse);
    expect(own.lacksMetadata, isTrue);
    // One way of writing it for every system, and the system's own to find it.
    expect(own.file, 'papers/${own.id}.pdf');
    final place = pdfPathOf(own, state.store)!;
    expect(place, p.join(state.store.root.path, 'papers', '${own.id}.pdf'));
    expect(File(place).lengthSync(), own.bytes);
  });

  test(
    'the same file again is known, and joins the collection',
    skip: skip,
    () async {
      final state = stateOver(libraryOf([]));
      final first = await state.edits.importFiles([
        lay('p-granularity', 'a.pdf'),
        lay('p-granularity', 'b.pdf'),
      ]);
      expect(first.message, '导入 1 篇，1 篇已在库中');
      final again = await state.edits.importFiles(
        [p.join(desk.path, 'a.pdf')],
        collections: ['c-1'],
      );
      expect(again.message, '1 篇已在库中');
      expect(state.library.papers.values.single.collections, ['c-1']);
      expect(await state.edits.orphans(), isEmpty);
    },
  );

  test('left where it is when asked', skip: skip, () async {
    final state = stateOver(
      libraryOf([]),
      settings: const AppSettings(linkFiles: true, autoIndex: false),
    );
    final path = lay('p-granularity', 'a.pdf');
    await state.edits.importFiles([path]);
    final own = state.library.papers.values.single;
    expect((own.linked, own.file), (true, path));
    expect(state.store.papers.listSync(), isEmpty);
  });

  test('what is no PDF is named, and the rest goes on', skip: skip, () async {
    final state = stateOver(libraryOf([]));
    final report = await state.edits.importFiles([
      write('broken.pdf', 'no pdf'),
      write('notes.txt', 'not asked for'),
      lay('p-granularity', 'a.pdf'),
    ]);
    expect(report.message, '导入 1 篇，1 篇失败');
    expect(report.failed.single, (name: 'broken.pdf', reason: '不是有效的 PDF'));
  });

  test('a folder is gone through to the end', skip: skip, () async {
    final state = stateOver(libraryOf([]));
    lay('p-granularity', 'a.PDF');
    lay('p-overlap', 'more/still more/b.pdf');
    final report = await state.edits.importFiles([desk.path]);
    expect(report.message, '导入 2 篇');
    expect(
      (await stateOver(libraryOf([])).edits.importFiles([])).message,
      '没有找到 PDF',
    );
  });

  test(
    'a file for a record without one goes to that record',
    skip: skip,
    () async {
      final state = stateOver(
        libraryOf([
          paper(
            'known',
            title: granularity.toUpperCase(),
            state: IndexState.noFile,
            note: 'mine',
          ),
        ]),
      );
      final report = await state.edits.importFiles([
        lay('p-granularity', 'a.pdf'),
      ]);
      expect(report.message, '补全 1 篇');
      final own = state.library.papers.values.single;
      expect((own.id, own.note, own.pages), ('known', 'mine', 2));
      expect(own.state, IndexState.waiting);
      expect(own.authors, ['Mei Lin']);
    },
  );

  test(
    'another version of a work stands beside it as its double',
    skip: skip,
    () async {
      final state = stateOver(
        libraryOf([paper('known', title: granularity, file: 'papers/x.pdf')]),
      );
      final report = await state.edits.importFiles([
        lay('p-granularity', 'a.pdf'),
      ]);
      expect(report.message, '导入 1 篇');
      expect(state.library.papers[report.added.single]!.duplicateOf, 'known');
    },
  );

  test('BibTeX fills in what a paper lacks', skip: skip, () async {
    final state = stateOver(libraryOf([]));
    await state.edits.importFiles([lay('p-granularity', 'a.pdf')]);
    final bib = write('all.bib', '''
@inproceedings{a, title={{$granularity}}, author={Lin, Mei and Okafor, Chidi},
  year={2024}, booktitle={Proceedings}, doi={10.1000/one}, keywords={recall}}
@article{b, title={Something else altogether}, author={A B}, year={2020}, journal={J}}
''');
    final report = await state.edits.importFiles([bib]);
    expect(report.message, '导入 1 篇，补全 1 篇');
    final own = state.library.papers[report.completed.single]!;
    expect(own.authors, ['Mei Lin', 'Chidi Okafor']);
    expect((own.venue, own.kind), ('Proceedings', PaperKind.conference));
    expect((own.doi, own.tags.single), ('10.1000/one', 'recall'));
    expect(own.hasFile, isTrue);
    // Once more, and nothing is new.
    expect((await state.edits.importFiles([bib])).message, '2 篇已在库中');
    expect(state.library.papers, hasLength(2));
  });

  test('BibTeX brings the PDFs it names', skip: skip, () async {
    final state = stateOver(libraryOf([]));
    final far = lay('p-overlap', 'elsewhere/far.pdf').replaceAll(r'\', '/');
    lay('p-granularity', 'files/12/Lin - 2024.pdf');
    final bib = write('mine.bib', '''
@article{a, title={The title from the record}, author={Lin, Mei}, year={2024}, journal={J},
  file={Full Text PDF:files/12/Lin - 2024.pdf:application/pdf;Snapshot:files/13/x.html:text/html}}
@article{b, title={The second of the records}, author={A B}, year={2020}, journal={J}, file={$far}}
@article{c, title={One whose file is gone}, author={C D}, year={2021}, journal={J}, file={files/14/gone.pdf}}
''');
    // The folder has all of them as well, which are not to come in twice.
    final report = await state.edits.importFiles([bib, desk.path]);
    expect(report.message, '导入 3 篇');
    final byTitle = {
      for (final paper in state.library.papers.values) paper.title: paper,
    };
    expect(byTitle.keys, {
      'The title from the record',
      'The second of the records',
      'One whose file is gone',
    });
    expect(byTitle['The title from the record']!.pages, 2);
    expect(byTitle['The second of the records']!.hasFile, isTrue);
    expect(byTitle['One whose file is gone']!.state, IndexState.noFile);
  });

  test(
    'one work given in several ways at once is one paper',
    skip: skip,
    () async {
      final state = stateOver(libraryOf([]));
      final report = await state.edits.importFiles([
        write('a.bib', '@article{a, title={$granularity}, year={2024}}'),
        write('b.bib', '''
@article{b, title={$granularity}, author={Lin, Mei}, doi={10.1000/one}}
@article{c, title={$granularity}, doi={10.1000/ONE}}
'''),
        lay('p-granularity', 'a.pdf'),
      ]);
      expect(report.message, '导入 1 篇，1 篇已在库中');
      final own = state.library.papers.values.single;
      expect((own.year, own.doi, own.pages), (2024, '10.1000/one', 2));
      expect(own.authors, ['Mei Lin']);
    },
  );

  test('a paper edited or removed meanwhile stays so', skip: skip, () async {
    final state = stateOver(
      libraryOf([
        paper('a', title: granularity, state: IndexState.noFile),
        paper('b', title: 'Another one with a long title'),
      ]),
    );
    final report = await state.edits.importFiles(
      [lay('p-overlap', '1.pdf'), lay('p-granularity', '2.pdf')],
      onProgress: (done, total) {
        if (done == 1) {
          state.edits.editPaper('a', (own) => own.copyWith(note: 'new'));
          state.edits.removePapers(['b']);
        }
      },
    );
    expect(report.message, '导入 1 篇，补全 1 篇');
    expect(state.library.papers['a']!.note, 'new');
    expect(state.library.papers['a']!.hasFile, isTrue);
    expect(state.library.papers.containsKey('b'), isFalse);
  });

  group('a file that has gone', () {
    /// A library with one paper, worked through and with a note, whose file is
    /// no longer there. Gives another copy of that file too.
    Future<(ProviderContainer, String)> lost({bool linked = false}) async {
      final state = stateOver(
        libraryOf([paper('b', state: IndexState.noFile)]),
        settings: AppSettings(linkFiles: linked, autoIndex: false),
      );
      await state.edits.importFiles([lay('p-granularity', 'old/a.pdf')]);
      final id = state.library.papers.keys.firstWhere((id) => id != 'b');
      state.edits.editPaper(
        id,
        (own) => own.copyWith(state: IndexState.ready, note: 'mine'),
      );
      File(pdfPathOf(state.library.papers[id]!, state.store)!).deleteSync();
      return (state, id);
    }

    void expectBack(ProviderContainer state, String id) {
      final own = state.library.papers[id]!;
      expect((own.state, own.note), (IndexState.ready, 'mine'));
      expect(File(pdfPathOf(own, state.store)!).existsSync(), isTrue);
    }

    test('comes back with the same PDF', skip: skip, () async {
      final (state, id) = await lost();
      final path = lay('p-granularity', 'new/name.pdf');
      expect((await state.edits.importFiles([path])).message, '补全 1 篇');
      expectBack(state, id);
      expect((await state.edits.importFiles([path])).message, '1 篇已在库中');
      expect(state.library.papers, hasLength(2));
    });

    test('is followed to its new place', skip: skip, () async {
      final (state, id) = await lost(linked: true);
      final path = lay('p-granularity', 'new/name.pdf');
      await state.edits.importFiles([path]);
      expectBack(state, id);
      expect(state.library.papers[id]!.file, path);
    });

    test('can be shown to its record', skip: skip, () async {
      final (state, id) = await lost(linked: true);
      final path = lay('p-granularity', 'new/name.pdf');
      expect(await state.edits.attachFile(id, path), isNull);
      expectBack(state, id);
      expect(await state.edits.attachFile(id, path), isNull);
      expect(state.library.papers[id]!.duplicateOf, isEmpty);
    });

    test('goes to its own record when shown to another', skip: skip, () async {
      final (state, id) = await lost();
      final path = lay('p-granularity', 'new/name.pdf');
      expect(await state.edits.attachFile('b', path), contains('合并'));
      expectBack(state, id);
      expect(state.library.papers['b']!.hasFile, isFalse);
      expect(state.library.papers['b']!.duplicateOf, id);
    });
  });

  test('imports wait for each other, whatever became of the first', () async {
    final line = stateOver(libraryOf([])).read(importProgressProvider.notifier);
    final first = Completer<void>();
    final done = <String>[];
    final one = line.inTurn(() => first.future);
    final two = line.inTurn(() async => done.add('two'));
    await pumpEventQueue();
    expect(done, isEmpty);
    first.completeError('gone wrong');
    await expectLater(one, throwsA('gone wrong'));
    await two;
    expect(done, ['two']);
  });

  test('a PDF handed to a record, unless another has it', skip: skip, () async {
    final state = stateOver(
      libraryOf([
        paper('a', state: IndexState.noFile),
        paper('b', state: IndexState.noFile),
      ]),
    );
    final path = lay('p-granularity', 'a.pdf');
    expect(await state.edits.attachFile('a', path), isNull);
    expect(state.library.papers['a']!.pages, 2);
    expect(await state.edits.attachFile('b', path), contains('合并'));
    expect(state.library.papers['b']!.hasFile, isFalse);
    expect(state.library.papers['b']!.duplicateOf, 'a');
    expect(
      await state.edits.attachFile('b', p.join(desk.path, 'none.pdf')),
      '文件不存在',
    );
  });
}
