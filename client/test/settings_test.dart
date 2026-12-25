import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:prism_ui/prism_ui.dart' show ColorStyle, ThemeMode;

import 'support.dart';

/// Every value of a kind it is not meant to be.
Map<String, dynamic> _twisted(Map<String, dynamic> json) => {
  for (final MapEntry(:key, :value) in json.entries)
    key: value is String
        ? 7
        : value is List
        ? 'no list'
        : 'neither',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('settings', () {
    test('at first: clear glass, blue, as the system is', () {
      final settings = AppSettings.fromJson({});
      expect(settings.glass, GlassLook.clear);
      expect(settings.themeMode, ThemeMode.system);
      expect(settings.colorStyle, ColorStyle.vivid);
      expect(settings.seed, 0xFF007AFF);
      expect(settings.textScale, isNull);
      expect(settings.toJson(), const AppSettings().toJson());
    });

    test('come back as they were written', () {
      final settings = const AppSettings().copyWith(
        themeMode: ThemeMode.dark,
        glass: GlassLook.frosted,
        pureBlack: true,
        textScale: 1.2,
        sidebarExpanded: false,
        libraryLayout: LibraryLayout.list,
        sort: LibrarySort.title,
        sortAscending: true,
        agentPort: 9000,
        watchedFolders: ['D:/papers'],
        readerTint: ReaderTint.sepia,
        citationStyle: CitationStyle.gbt,
        window: const WindowGeometry(width: 900, height: 700, left: -8, top: 4),
        demoOffered: true,
      );
      final json = jsonDecode(jsonEncode(settings.toJson())) as Map;
      final again = AppSettings.fromJson(json.cast());
      expect(again.toJson(), settings.toJson());
      expect(again.copyWith(clearTextScale: true).textScale, isNull);
    });

    test('of another version still open', () {
      final json = const AppSettings()
          .copyWith(
            textScale: 1.2,
            window: const WindowGeometry(width: 900, height: 700),
          )
          .toJson();
      expect(
        AppSettings.fromJson(_twisted(json)).toJson(),
        const AppSettings().toJson(),
      );
      expect(
        AppSettings.fromJson({
          'glass': 'liquid',
          'window': {'width': 'wide'},
        }).toJson(),
        const AppSettings().toJson(),
      );
    });
  });

  group('the library file', () {
    test('comes back as it was written', () {
      final demo = demoBackend().library();
      final library = Library(
        papers: {for (final paper in demo.papers) paper.id: paper},
        collections: demo.collections,
        highlights: demo.highlights,
        reviews: demo.reviews,
        keys: demo.keys,
      );
      final json = jsonDecode(jsonEncode(library.toJson())) as Map;
      final again = Library.fromJson(json.cast());
      expect(jsonEncode(again.toJson()), jsonEncode(library.toJson()));
      expect(again.papers, isNotEmpty);
      expect(again.reviews.single.findings, isNotEmpty);
      expect(again.keys, isNotEmpty);
    });

    test('finds its files on every system', () {
      final papers = Library.fromJson({
        'papers': [
          {'id': 'copy', 'file': r'papers\a.pdf'},
          {'id': 'left', 'file': r'D:\Papers\a.pdf', 'linked': true},
        ],
      }).papers;
      expect(papers['copy']!.file, 'papers/a.pdf');
      expect(papers['left']!.file, r'D:\Papers\a.pdf');
    });

    test('of another version still opens', () {
      final demo = demoBackend().library();
      final library = Library.fromJson({
        'papers': [
          _twisted(demo.papers.first.toJson()),
          'no paper',
          {'id': 'a', 'state': 'extracting', 'progress': 7, 'lastSpot': -3},
          {'id': 'b', 'duplicateOf': 'gone', 'kind': 'poem'},
        ],
        'collections': [_twisted(demo.collections.first.toJson())],
        'highlights': [_twisted(demo.highlights.first.toJson())],
        'reviews': [
          _twisted(demo.reviews.first.toJson()),
          {'id': 'r', 'status': 'running'},
        ],
        'keys': 'none',
      });
      final a = library.papers['a']!;
      expect(a.state, IndexState.waiting, reason: 'nobody works on it now');
      expect((a.progress, a.lastSpot, a.lastPage), (1.0, -1.0, 1));
      expect(library.papers['b']!.duplicateOf, isEmpty);
      expect(library.papers['b']!.kind, PaperKind.article);
      expect(library.reviews.last.status, ReviewStatus.stopped);
      expect(library.keys, isEmpty);
    });
  });

  group('a backup', () {
    test('holds everything but what belongs to this computer', () {
      final library = libraryOf(
        [paper('a', note: '笔记')],
        collections: const [Collection(id: 'c', name: 'C')],
      );
      final backup = readBackup(
        backupOf(
          library,
          const AppSettings().copyWith(
            glass: GlassLook.opaque,
            watchedFolders: ['D:/papers'],
            window: const WindowGeometry(width: 900, height: 700),
          ),
        ),
      )!;
      expect(jsonEncode(backup.library.toJson()), jsonEncode(library.toJson()));
      expect(backup.createdAt, isNotNull);
      expect(backup.settings!['glass'], 'opaque');
      expect(backup.settings!.keys, isNot(contains('window')));
      expect(backup.settings!.keys, isNot(contains('watchedFolders')));
    });

    test('is told from any other file', () {
      expect(readBackup('no json'), isNull);
      expect(readBackup('[1]'), isNull);
      expect(readBackup('{"papers": []}'), isNull);
      expect(readBackup('{"kind": "paperbase-backup"}'), isNull);
      expect(
        readBackup('{"kind": "paperbase-backup", "library": {}}')!.settings,
        isNull,
      );
    });
  });
}
