import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/demo_backend.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:path/path.dart' as p;

/// A folder of the test's own, gone after it.
Directory scratch() {
  final folder = Directory.systemTemp.createTempSync('paperbase_test_');
  addTearDown(() async {
    for (var tries = 0; tries < 20 && folder.existsSync(); tries++) {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException {
        // Still being let go of.
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });
  return folder;
}

/// The PDF engine of the last build of the app, if there was one.
final pdfEngine = [
  for (final kind in ['Debug', 'Release', 'Profile'])
    Platform.isMacOS
        ? p.absolute(
            'build/macos/Build/Products/$kind/PaperBase.app/Contents/Frameworks',
            'PDFium.framework/PDFium',
          )
        : p.absolute('build', 'windows', 'x64', 'runner', kind, 'pdfium.dll'),
].where((path) => File(path).existsSync()).firstOrNull;

/// Has every test run as on a desktop, where folders lie open.
void onDesktop() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
  tearDown(() => debugDefaultTargetPlatformOverride = null);
}

/// Waits for what happens in its own time.
Future<void> until(bool Function() isSo) async {
  for (var tries = 0; !isSo(); tries++) {
    if (tries == 200) {
      fail('it has not come to that in ten seconds');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// Answers the system's question where an app keeps its own files; null is a
/// system that has no place for them.
void keepAppFilesIn(Directory? folder) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => folder?.path,
      );
}

Paper paper(
  String id, {
  String? title,
  List<String> authors = const ['Mei Lin'],
  int? year = 2024,
  String venue = 'Journal',
  PaperKind kind = PaperKind.article,
  String doi = '',
  String arxiv = '',
  String file = '',
  String digest = '',
  List<String> tags = const [],
  List<String> collections = const [],
  String note = '',
  String duplicateOf = '',
  List<Mention> mentions = const [],
  IndexState state = IndexState.waiting,
  bool demo = false,
}) => Paper(
  id: id,
  title: title ?? 'The paper known as $id',
  authors: authors,
  year: year,
  venue: venue,
  kind: kind,
  doi: doi,
  arxiv: arxiv,
  file: file,
  digest: digest,
  tags: tags,
  collections: collections,
  note: note,
  duplicateOf: duplicateOf,
  mentions: mentions,
  state: state,
  demo: demo,
  addedAt: DateTime(2026, 12, 25, 10),
);

Library libraryOf(
  List<Paper> papers, {
  List<Collection> collections = const [],
  List<Highlight> highlights = const [],
  List<ReviewTask> reviews = const [],
  List<AgentKey> keys = const [],
}) => Library(
  papers: {for (final paper in papers) paper.id: paper},
  collections: collections,
  highlights: highlights,
  reviews: reviews,
  keys: keys,
);

/// The app's state over a library in a folder of the test's own.
ProviderContainer stateOver(
  Library library, {
  Directory? folder,
  AppSettings settings = const AppSettings(autoIndex: false),
  PaperBackend? backend,
}) {
  final store = LibraryStore(folder ?? scratch());
  store.papers.createSync(recursive: true);
  final container = ProviderContainer(
    overrides: [
      storeProvider.overrideWithValue(store),
      savedLibraryProvider.overrideWithValue(library),
      savedSettingsProvider.overrideWithValue(settings),
      backendProvider.overrideWithValue(backend ?? const NoBackend()),
    ],
  );
  addTearDown(() async {
    await store.flush();
    container.dispose();
  });
  return container;
}

extension Reading on ProviderContainer {
  Library get library => read(libraryProvider);
  LibraryNotifier get edits => read(libraryProvider.notifier);
  LibraryStore get store => read(storeProvider);
}

/// The sample library's backend, read without an asset bundle.
DemoBackend demoBackend() => DemoBackend.of(
  (jsonDecode(File(sampleOf('library.json')).readAsStringSync()) as Map)
      .cast<String, dynamic>(),
);

String sampleOf(String name) => p.join('assets', 'sample', name);

/// A backend that can do nothing, or what a test has it do.
class NoBackend implements PaperBackend {
  const NoBackend({
    this.onIndex,
    this.onLookUp,
    this.onSimilar,
    this.onReview,
    this.onAsk,
  });

  final Stream<IndexProgress> Function(Paper paper)? onIndex;
  final Future<Paper?> Function(Paper paper)? onLookUp;
  final FutureOr<List<Similar>> Function(Paper paper)? onSimilar;
  final Stream<ReviewEvent> Function(ReviewTask task)? onReview;
  final Stream<AnswerPart> Function(Paper paper, String question)? onAsk;

  @override
  Set<BackendPart> get missing => const {};

  @override
  bool canIndex(Paper paper) => onIndex != null;

  @override
  Stream<IndexProgress> index(Paper paper) => onIndex!(paper);

  @override
  KnowledgeBase get knowledge => const KnowledgeBase();

  @override
  Future<SearchResult> search(SearchQuery query, KnowledgeBase within) async =>
      SearchResult(query: query);

  @override
  Future<Paper?> lookUp(Paper paper) =>
      onLookUp?.call(paper) ?? Future.error(const BackendMissing('联网补全要等后端接入'));

  @override
  FutureOr<List<Similar>> similarTo(Paper paper, KnowledgeBase within) =>
      onSimilar?.call(paper) ?? const [];

  @override
  bool canReview(Paper manuscript) => onReview != null;

  @override
  Stream<ReviewEvent> review(ReviewTask task) => onReview!(task);

  @override
  Stream<AnswerPart> ask(Paper paper, String question) =>
      onAsk!(paper, question);

  @override
  List<AgentCall> get recentCalls => const [];

  @override
  List<int> get dailyCalls => List.filled(14, 0);
}
