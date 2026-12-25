import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';

import 'app/application.dart';
import 'app/binding.dart';
import 'app/start_trouble.dart';
import 'app/window.dart';
import 'data/demo_backend.dart';
import 'data/importer.dart';
import 'data/local_backend.dart';
import 'data/mcp_server.dart';
import 'data/pdf_extractor.dart';
import 'data/settings.dart';
import 'data/store.dart';
import 'model/model.dart';
import 'state/state.dart';

/// `--library=<folder>` opens another library than the usual one.
Future<void> main(List<String> arguments) async {
  AppBinding.ensureInitialized();
  final named =
      arguments
          .where((argument) => argument.startsWith('--library='))
          .map((argument) => argument.substring('--library='.length))
          .firstOrNull ??
      Platform.environment['PAPERBASE_HOME'];
  AppWindow? window;
  PaperMcpServer? mcpServer;

  Future<Widget> open({String? folder}) async {
    await mcpServer?.stop();
    await pdfrxFlutterInitialize();
    if (folder != null && named == null) {
      // From now on that is the usual one.
      await Directory(folder).create(recursive: true);
      await LibraryStore.pointTo(folder);
    }
    final store = await LibraryStore.open(
      path: named == null ? null : folder ?? named,
    );
    final settings = switch (await store.read('settings')) {
      final json? => AppSettings.fromJson(json),
      null => const AppSettings(),
    };
    final saved = await store.read('library');
    final pendingJson = await store.read('index/pending_notes');
    final pendingNotes = pendingJson == null
        ? const <PendingNote>[]
        : pendingJson.list('notes', PendingNote.fromJson);
    final sample = await DemoBackend.load();

    late final ProviderContainer container;
    final backend = await LocalBackend.open(
      store,
      sample,
      readSettings: () => container.read(settingsProvider),
      readLibrary: () => container.read(libraryProvider),
      onKnowledgeChanged: () =>
          container.read(knowledgeRevisionProvider.notifier).bump(),
    );
    container = ProviderContainer(
      overrides: [
        storeProvider.overrideWithValue(store),
        backendProvider.overrideWithValue(backend),
        savedSettingsProvider.overrideWithValue(settings),
        savedPendingNotesProvider.overrideWithValue(pendingNotes),
        savedLibraryProvider.overrideWithValue(
          saved == null ? const Library() : Library.fromJson(saved),
        ),
        appWindowProvider.overrideWithValue(
          (window ??= AppWindow.open(settings.window))?..store = store,
        ),
      ],
    );
    if (!settings.demoOffered) {
      // A library that is there already is left as it is.
      if (saved == null) {
        container.read(libraryProvider.notifier).addDemo(sample.library());
      }
      container
          .read(settingsProvider.notifier)
          .change((state) => state.copyWith(demoOffered: true));
    } else {
      await _reconcileRestoredReadyPapers(container, store, backend);
    }

    if (readsFolders) {
      final server = mcpServer = PaperMcpServer(
        readLibrary: () => container.read(libraryProvider),
        readSettings: () => container.read(settingsProvider),
        readBackend: () => backend,
        loadPages: backend.loadPages,
        onCall: (call) => container.read(callsProvider.notifier).add(call),
        onPendingNote: (note) =>
            container.read(pendingNotesProvider.notifier).add(note),
        onExternalReview: (task) =>
            container.read(libraryProvider.notifier).putReview(task),
        onStatus: (status) =>
            container.read(agentServiceProvider.notifier).update(status),
      );
      container.listen(
        settingsProvider.select((s) => (s.agentAccess, s.agentPort)),
        (_, next) =>
            unawaited(server.sync(enabled: next.$1, port: next.$2)),
        fireImmediately: true,
      );
    }

    if (settings.autoIndex && settings.hasModel) {
      container.read(queueProvider.notifier).start();
    }

    return UncontrolledProviderScope(
      container: container,
      child: const Application(),
    );
  }

  try {
    runApp(await open());
  } on Object catch (error, stack) {
    // Or there would be no window at all, and no word.
    FlutterError.dumpErrorToConsole(
      FlutterErrorDetails(exception: error, stack: stack),
    );
    runApp(
      StartTrouble(
        error: error,
        window: window ??= AppWindow.open(),
        open: open,
      ),
    );
  }
}

/// If a library was restored from a JSON backup on a machine that does not have
/// `index/` yet, papers marked `ready` without any extracted items or cached
/// page text are returned to `waiting` so they can be indexed again.
Future<void> _reconcileRestoredReadyPapers(
  ProviderContainer container,
  LibraryStore store,
  LocalBackend backend,
) async {
  final knownPapers = {
    for (final item in backend.ownKnowledge.items) item.passage.paperId,
  };
  final library = container.read(libraryProvider);
  final missingIndex = <String>[];
  for (final paper in library.works) {
    if (paper.demo ||
        paper.state != IndexState.ready ||
        !paper.hasFile ||
        knownPapers.contains(paper.id)) {
      continue;
    }
    if (!await textCacheFile(store, paper.id).exists()) {
      missingIndex.add(paper.id);
    }
  }
  if (missingIndex.isNotEmpty) {
    container.read(libraryProvider.notifier).editPapers(
      missingIndex,
      (own) => own.copyWith(state: IndexState.waiting),
    );
  }
}
