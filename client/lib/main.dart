import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:prism_ui/prism_ui.dart' show BannerLevel;

import 'app/application.dart';
import 'app/binding.dart';
import 'app/files.dart';
import 'app/messages.dart';
import 'app/platform_bridge.dart';
import 'app/start_trouble.dart';
import 'app/window.dart';
import 'data/app_updater.dart';
import 'data/demo_backend.dart';
import 'data/importer.dart';
import 'data/lan_sync_server.dart';
import 'data/local_backend.dart';
import 'data/lumina_bridge.dart';
import 'data/mcp_server.dart';
import 'data/nas_http.dart';
import 'data/pdf_cache_manager.dart';
import 'data/pdf_extractor.dart';
import 'data/secret_store.dart';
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
  PaperLanSyncServer? lanServer;
  LocalBackend? activeBackend;
  AppLifecycleListener? lifecycle;

  Future<Widget> open({String? folder}) async {
    lifecycle?.dispose();
    await mcpServer?.stop();
    await lanServer?.stop();
    await activeBackend?.stopWatchingIndex();
    await LuminaBridge.disposeWatchers();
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
    final notebook = await store.read(notebookFile);
    final pendingJson = await store.read('index/pending_notes');
    final pendingNotes = pendingJson == null
        ? const <PendingNote>[]
        : pendingJson.list('notes', PendingNote.fromJson);
    final qaJson = await store.read('index/qa_history');
    final savedQa = qaJson == null
        ? const <PaperQaRecord>[]
        : qaJson.list('records', PaperQaRecord.fromJson);
    final histJson = await store.read('index/paper_history');
    final savedHistory = histJson == null
        ? const <PaperHistoryEntry>[]
        : histJson.list('history', PaperHistoryEntry.fromJson);
    final secretStore = SecretStore();
    final savedAiKey =
        (await secretStore.read(SecretStore.globalAiKeyName)) ?? '';
    final sample = await DemoBackend.load();

    late final ProviderContainer container;
    final nasClient = NasHttpClient(
      readSettings: () => container.read(settingsProvider),
    );
    final pdfCache = await PdfCacheManager.open(
      store: store,
      client: nasClient,
      readSettings: () => container.read(settingsProvider),
      onCacheChanged: () =>
          container.read(pdfCacheRevisionProvider.notifier).bump(),
    );
    final backend = activeBackend = await LocalBackend.open(
      store,
      sample,
      readSettings: () => container.read(settingsProvider),
      readLibrary: () => container.read(libraryProvider),
      onKnowledgeChanged: () =>
          container.read(knowledgeRevisionProvider.notifier).bump(),
      embeddedHighlightReader: (paper, pages) =>
          LuminaBridge.readEmbeddedHighlights(paper, store, pages: pages),
      remoteAsk: (paper, question) => container
          .read(nasSyncProvider.notifier)
          .askRemoteAndSave(paper, question),
      remoteSaveKnowledge: (raw) async {
        final s = container.read(settingsProvider);
        if (s.nasEnabled && s.hasNasEndpoint) {
          await nasClient.callMcpTool('save_paper_knowledge', raw);
          unawaited(container.read(nasSyncProvider.notifier).syncNow());
        }
      },
      onExternalSync:
          ({
            learned = const [],
            markedReady = const [],
            highlights = const [],
            reviews = const [],
            notes = const [],
          }) {
            final lib = container.read(libraryProvider.notifier);
            if (learned.isNotEmpty) {
              lib.learn(learned);
            }
            if (markedReady.isNotEmpty) {
              lib.editPapers(
                markedReady,
                (own) => own.copyWith(state: IndexState.ready, stateNote: ''),
              );
            }
            if (highlights.isNotEmpty) {
              final byPaper = <String, List<Highlight>>{};
              for (final h in highlights) {
                byPaper.putIfAbsent(h.paperId, () => []).add(h);
              }
              for (final entry in byPaper.entries) {
                lib.syncEmbeddedHighlights(entry.key, entry.value);
              }
            }
            for (final task in reviews) {
              lib.putReview(task);
            }
            for (final note in notes) {
              container.read(pendingNotesProvider.notifier).add(note);
            }
          },
    );

    container = ProviderContainer(
      overrides: [
        storeProvider.overrideWithValue(store),
        savedNotebookProvider.overrideWithValue(
          notebook == null ? const Notebook() : Notebook.fromJson(notebook),
        ),
        backendProvider.overrideWithValue(backend),
        secretStoreProvider.overrideWithValue(secretStore),
        savedAiApiKeyProvider.overrideWithValue(savedAiKey),
        nasHttpClientProvider.overrideWithValue(nasClient),
        pdfCacheManagerProvider.overrideWithValue(pdfCache),
        savedSettingsProvider.overrideWithValue(settings),
        savedPendingNotesProvider.overrideWithValue(pendingNotes),
        savedQaRecordsProvider.overrideWithValue(savedQa),
        savedPaperHistoryProvider.overrideWithValue(savedHistory),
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
    } else if (!settings.nasEnabled) {
      await _reconcileRestoredReadyPapers(container, store, backend);
    }

    unawaited(container.read(nasSyncProvider.notifier).initializeAndStart());
    Future<void>.delayed(const Duration(seconds: 4), () {
      unawaited(
        container
            .read(appUpdaterProvider.notifier)
            .checkForUpdates(silent: true),
      );
    });

    if (readsFolders) {
      await backend.startWatchingIndex();
      backend.scheduleManifestRefresh();
      container.listen(
        libraryProvider,
        (_, _) => backend.scheduleManifestRefresh(),
      );

      final server = mcpServer = PaperMcpServer(
        store: store,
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
        (_, next) {
          backend.scheduleManifestRefresh();
          unawaited(server.sync(enabled: next.$1, port: next.$2));
        },
        fireImmediately: true,
      );

      final hostServer = lanServer = PaperLanSyncServer(
        store: store,
        readSettings: () => container.read(settingsProvider),
        readLibrary: () => container.read(libraryProvider),
        readQaRecords: () => container.read(qaRecordsProvider),
        readHistory: () => container.read(paperHistoryProvider),
        readNotebook: () => container.read(notebookProvider),
        readBackend: () => backend,
        applyLibraryUpdate: (transform) {
          final next = transform(container.read(libraryProvider));
          container.read(libraryProvider.notifier).replaceAll(next);
        },
        applyQaUpsertsAndDeletes: (upserts, deletedIds) => container
            .read(qaRecordsProvider.notifier)
            .mergeRemote(upserts, deletedIds),
        recordHistoryEntry: (entry) => container
            .read(paperHistoryProvider.notifier)
            .mergeRemote([entry]),
        applyNotebookPeerEntry: (id, rev, incoming) => container
            .read(notebookProvider.notifier)
            .applyLanPeerEntry(id, rev, incoming),
        onStatus: (status) =>
            container.read(lanHostProvider.notifier).update(status),
      );
      container.listen(
        settingsProvider.select(
          (s) => (s.lanHostEnabled, s.lanHostPort, s.lanHostToken),
        ),
        (_, next) {
          final (enabled, port, token) = next;
          if (enabled && token.trim().isEmpty) {
            container.read(settingsProvider.notifier).change(
              (s) => s.copyWith(lanHostToken: generateLanHostToken()),
            );
            return;
          }
          unawaited(
            hostServer.sync(enabled: enabled, port: port, token: token),
          );
        },
        fireImmediately: true,
      );
      container.listen(libraryProvider, (prev, next) {
        if (hostServer.isRunning) {
          hostServer.notifyLocalLibraryDiff(prev, next);
        }
      });
      container.listen(qaRecordsProvider, (prev, next) {
        if (hostServer.isRunning) {
          hostServer.notifyLocalQaDiff(prev, next);
        }
      });
      container.listen(notebookProvider, (prev, next) {
        if (hostServer.isRunning) {
          hostServer.notifyLocalNotebookDiff(prev, next);
        }
      });
      container.listen(knowledgeRevisionProvider, (_, _) {
        if (hostServer.isRunning) {
          hostServer.notifyLocalKnowledgeChanged();
        }
      });
    }

    if (settings.autoIndex) {
      container.read(queueProvider.notifier).start();
    }

    lifecycle = AppLifecycleListener(
      onResume: () {
        unawaited(backend.reloadExternalChanges());
        unawaited(LuminaBridge.checkPendingSyncs());
        unawaited(lanServer?.refreshLanAddresses());
        if (container.read(settingsProvider).nasEnabled) {
          unawaited(container.read(nasSyncProvider.notifier).syncNow());
        }
      },
    );

    unawaited(
      PlatformBridge.attachIncomingFiles(
        arguments: arguments,
        onFiles: (paths) => _importIncomingFiles(container, paths),
      ),
    );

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

Future<void> _importIncomingFiles(
  ProviderContainer container,
  List<String> paths,
) async {
  final report = await container
      .read(libraryProvider.notifier)
      .importFiles(paths);
  await dropCopies(paths);
  final brought = [...report.added, ...report.completed];
  if (brought.isNotEmpty && container.read(settingsProvider).autoIndex) {
    container.read(queueProvider.notifier).start();
  }
  final focusId = [...brought, ...report.known].firstOrNull;
  if (focusId != null) {
    container.read(navProvider.notifier).to(AppTab.library);
    container.read(focusedPaperProvider.notifier).show(focusId);
  }
  showMessage(
    report.failed.isEmpty
        ? report.message
        : '${report.message}：${report.failed.first.name}，${report.failed.first.reason}',
    level: report.failed.isNotEmpty
        ? BannerLevel.warning
        : brought.isEmpty
        ? BannerLevel.info
        : BannerLevel.success,
  );
}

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
    container
        .read(libraryProvider.notifier)
        .editPapers(
          missingIndex,
          (own) => own.copyWith(state: IndexState.waiting),
        );
  }
}
