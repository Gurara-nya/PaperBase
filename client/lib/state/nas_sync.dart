import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/importer.dart' show newId;
import '../data/local_backend.dart';
import '../data/lumina_bridge.dart';
import '../data/nas_http.dart';
import '../data/pdf_cache_manager.dart';
import '../data/pdf_extractor.dart';
import '../data/pdf_source.dart';
import '../model/model.dart';
import 'base.dart';
import 'library.dart';
import 'remote_agent.dart';
import 'notebook.dart';

/// Incremented whenever the local PDF cache acquires, updates, or evicts a file.
class PdfCacheRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final pdfCacheRevisionProvider = NotifierProvider<PdfCacheRevision, int>(
  PdfCacheRevision.new,
);

final nasHttpClientProvider = Provider<NasHttpClient>((ref) {
  final client = NasHttpClient(readSettings: () => ref.read(settingsProvider));
  ref.onDispose(client.close);
  return client;
});

final pdfCacheManagerProvider = Provider<PdfCacheManager>((ref) {
  final manager = PdfCacheManager(
    store: ref.watch(storeProvider),
    client: ref.watch(nasHttpClientProvider),
    readSettings: () => ref.read(settingsProvider),
    onCacheChanged: () {
      if (ref.mounted) {
        ref.read(pdfCacheRevisionProvider.notifier).bump();
      }
    },
  );
  ref.onDispose(() => unawaited(manager.dispose()));
  return manager;
});

// ---------------------------------------------------------------------------
// Persistent Per-Paper Q&A Records (`index/qa_history.json` + NAS `qa_records`)
// ---------------------------------------------------------------------------

final savedQaRecordsProvider = Provider<List<PaperQaRecord>>((ref) => const []);

class QaRecordsNotifier extends Notifier<List<PaperQaRecord>> {
  @override
  List<PaperQaRecord> build() => ref.read(savedQaRecordsProvider);

  void _save(List<PaperQaRecord> next) {
    state = next;
    ref
        .read(storeProvider)
        .write(
          'index/qa_history',
          () => {
            'records': [for (final r in state) r.toJson()],
          },
        );
  }

  void upsert(PaperQaRecord record, {bool fromRemote = false}) {
    final idx = state.indexWhere((r) => r.id == record.id);
    // Avoid duplicating an identical recent question/answer turn saved via remoteAsk
    if (idx < 0) {
      final dup = state.firstWhereOrNull(
        (r) =>
            r.paperId == record.paperId &&
            r.question == record.question &&
            r.answer == record.answer &&
            record.createdAt.difference(r.createdAt).inSeconds.abs() <= 5,
      );
      if (dup != null) {
        return;
      }
    }
    final next = [...state];
    if (idx >= 0) {
      next[idx] = record;
    } else {
      next.add(record);
    }
    next.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    _save(next);
    if (!fromRemote) {
      ref
          .read(paperHistoryProvider.notifier)
          .recordLocal(
            paperId: record.paperId,
            entityType: 'qa',
            entityId: record.id,
            action: 'ask',
            summary: '提问：${_clip(record.question, 42)}',
          );
      ref.read(nasSyncProvider.notifier).markQaUpserted(record.id);
    }
  }

  void remove(String id, {bool fromRemote = false}) {
    final old = state.firstWhereOrNull((r) => r.id == id);
    if (old == null) {
      return;
    }
    _save([
      for (final r in state)
        if (r.id != id) r,
    ]);
    if (!fromRemote) {
      ref
          .read(paperHistoryProvider.notifier)
          .recordLocal(
            paperId: old.paperId,
            entityType: 'qa',
            entityId: id,
            action: 'delete',
            summary: '删除问答：${_clip(old.question, 36)}',
          );
      ref.read(nasSyncProvider.notifier).markQaDeleted(id);
    }
  }

  void clearForPaper(String paperId) {
    final toRemove = [
      for (final r in state)
        if (r.paperId == paperId) r.id,
    ];
    if (toRemove.isEmpty) {
      return;
    }
    _save([
      for (final r in state)
        if (r.paperId != paperId) r,
    ]);
    for (final id in toRemove) {
      ref.read(nasSyncProvider.notifier).markQaDeleted(id);
    }
  }

  void mergeRemote(List<PaperQaRecord> upserts, List<String> deletedIds) {
    if (upserts.isEmpty && deletedIds.isEmpty) {
      return;
    }
    final deleted = deletedIds.toSet();
    final map = <String, PaperQaRecord>{
      for (final r in state)
        if (!deleted.contains(r.id)) r.id: r,
    };
    for (final r in upserts) {
      if (!deleted.contains(r.id)) {
        map[r.id] = r;
      }
    }
    final next = map.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    _save(next);
  }

  void replaceAllFromBootstrap(List<PaperQaRecord> remoteRecords) {
    final sorted = [...remoteRecords]
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    _save(sorted);
  }
}

final qaRecordsProvider =
    NotifierProvider<QaRecordsNotifier, List<PaperQaRecord>>(
      QaRecordsNotifier.new,
    );

final paperQaProvider = Provider.family<List<PaperQaRecord>, String>((
  ref,
  paperId,
) {
  final all = ref.watch(qaRecordsProvider);
  return [
    for (final r in all)
      if (r.paperId == paperId) r,
  ];
});

// ---------------------------------------------------------------------------
// Per-Paper & Global Chronological History (`index/paper_history.json` + NAS)
// ---------------------------------------------------------------------------

final savedPaperHistoryProvider = Provider<List<PaperHistoryEntry>>(
  (ref) => const [],
);

class PaperHistoryNotifier extends Notifier<List<PaperHistoryEntry>> {
  static const int _maxStored = 600;
  int _localNegSeq = -1;

  @override
  List<PaperHistoryEntry> build() => ref.read(savedPaperHistoryProvider);

  void _save(List<PaperHistoryEntry> next) {
    final trimmed = next.length > _maxStored
        ? next.sublist(0, _maxStored)
        : next;
    state = trimmed;
    ref
        .read(storeProvider)
        .write(
          'index/paper_history',
          () => {
            'history': [for (final h in state) h.toJson()],
          },
        );
  }

  void recordLocal({
    required String paperId,
    required String entityType,
    required String entityId,
    required String action,
    required String summary,
  }) {
    final actor = defaultDeviceActorName(ref.read(settingsProvider));
    final entry = PaperHistoryEntry(
      seq: _localNegSeq--,
      paperId: paperId,
      entityType: entityType,
      entityId: entityId,
      action: action,
      summary: summary,
      actor: actor,
      createdAt: DateTime.now(),
    );
    _save([entry, ...state]);
  }

  void mergeRemote(List<PaperHistoryEntry> incoming) {
    if (incoming.isEmpty) {
      return;
    }
    final bySeq = <int, PaperHistoryEntry>{
      for (final e in state)
        if (e.seq > 0) e.seq: e,
    };
    final localPending = [
      for (final e in state)
        if (e.seq <= 0 &&
            !incoming.any(
              (r) =>
                  r.paperId == e.paperId &&
                  r.entityType == e.entityType &&
                  r.createdAt.difference(e.createdAt).inSeconds.abs() < 15,
            ))
          e,
    ];
    for (final e in incoming) {
      if (e.seq > 0) {
        bySeq[e.seq] = e;
      }
    }
    final combined = [...localPending, ...bySeq.values]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _save(combined);
  }
}

final paperHistoryProvider =
    NotifierProvider<PaperHistoryNotifier, List<PaperHistoryEntry>>(
      PaperHistoryNotifier.new,
    );

final historyForPaperProvider =
    Provider.family<List<PaperHistoryEntry>, String>((ref, paperId) {
      final all = ref.watch(paperHistoryProvider);
      return [
        for (final e in all)
          if (e.paperId == paperId) e,
      ];
    });

String _clip(String text, int max) {
  final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return clean.length <= max ? clean : '${clean.substring(0, max)}…';
}

// ---------------------------------------------------------------------------
// Bidirectional Streaming & Delta Sync State (`nasSyncProvider`)
// ---------------------------------------------------------------------------

@immutable
class NasSyncStatus {
  const NasSyncStatus({
    this.syncing = false,
    this.bootstrapping = false,
    this.route = NasRouteKind.offline,
    this.lastSyncSeq = 0,
    this.lastSyncedAt,
    this.lastError = '',
    this.progressNote = '',
    this.remoteStats = const {},
    this.paperRefreshGen = const {},
    this.offlinePulling = false,
    this.offlinePullProgress = 0,
    this.offlinePullDone = 0,
    this.offlinePullTotal = 0,
    this.offlinePullBytes = 0,
    this.offlinePullBytesPerSec = 0,
    this.offlinePullCurrent = '',
  });

  final bool syncing;
  final bool bootstrapping;
  final NasRouteKind route;
  final int lastSyncSeq;
  final DateTime? lastSyncedAt;
  final String lastError;
  final String progressNote;
  final Map<String, int> remoteStats;
  final Map<String, int> paperRefreshGen;
  final bool offlinePulling;
  final double offlinePullProgress;
  final int offlinePullDone;
  final int offlinePullTotal;
  final int offlinePullBytes;
  final double offlinePullBytesPerSec;
  final String offlinePullCurrent;

  int generationOf(String paperId) => paperRefreshGen[paperId] ?? 0;

  NasSyncStatus copyWith({
    bool? syncing,
    bool? bootstrapping,
    NasRouteKind? route,
    int? lastSyncSeq,
    DateTime? lastSyncedAt,
    String? lastError,
    String? progressNote,
    Map<String, int>? remoteStats,
    Map<String, int>? paperRefreshGen,
    bool? offlinePulling,
    double? offlinePullProgress,
    int? offlinePullDone,
    int? offlinePullTotal,
    int? offlinePullBytes,
    double? offlinePullBytesPerSec,
    String? offlinePullCurrent,
  }) => NasSyncStatus(
    syncing: syncing ?? this.syncing,
    bootstrapping: bootstrapping ?? this.bootstrapping,
    route: route ?? this.route,
    lastSyncSeq: lastSyncSeq ?? this.lastSyncSeq,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    lastError: lastError ?? this.lastError,
    progressNote: progressNote ?? this.progressNote,
    remoteStats: remoteStats ?? this.remoteStats,
    paperRefreshGen: paperRefreshGen ?? this.paperRefreshGen,
    offlinePulling: offlinePulling ?? this.offlinePulling,
    offlinePullProgress: offlinePullProgress ?? this.offlinePullProgress,
    offlinePullDone: offlinePullDone ?? this.offlinePullDone,
    offlinePullTotal: offlinePullTotal ?? this.offlinePullTotal,
    offlinePullBytes: offlinePullBytes ?? this.offlinePullBytes,
    offlinePullBytesPerSec:
        offlinePullBytesPerSec ?? this.offlinePullBytesPerSec,
    offlinePullCurrent: offlinePullCurrent ?? this.offlinePullCurrent,
  );
}

class NasSyncNotifier extends Notifier<NasSyncStatus> {
  bool _applyingRemote = false;
  bool _started = false;
  bool _disposed = false;
  int _offlinePullToken = 0;
  Timer? _pushDebounce;
  Timer? _pollTimer;
  StreamSubscription<int>? _sseSub;
  Future<bool>? _inFlightSync;

  final Set<String> _dirtyPapers = {};
  final Set<String> _dirtyDeletedPapers = {};
  final Set<String> _dirtyCollections = {};
  final Set<String> _dirtyDeletedCollections = {};
  final Set<String> _dirtyHighlights = {};
  final Set<String> _dirtyDeletedHighlights = {};
  final Set<String> _dirtyQa = {};
  final Set<String> _dirtyDeletedQa = {};
  final Set<String> _dirtyReviews = {};
  final Set<String> _dirtyDeletedReviews = {};
  final Set<String> _pendingPdfUploads = {};

  @override
  NasSyncStatus build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _offlinePullToken++;
      _pushDebounce?.cancel();
      _pollTimer?.cancel();
      unawaited(_sseSub?.cancel());
    });
    _observeLocalLibraryDiffs();
    ref.listen(notebookProvider, (_, book) {
      if (book.pending.isNotEmpty) _scheduleOutboundPush();
    });
    return const NasSyncStatus();
  }

  File get _stateFile => File(
    p.join(ref.read(storeProvider).root.path, 'index', 'nas_sync_state.json'),
  );

  bool get isApplyingRemote => _applyingRemote;

  /// Attaches a diff watcher to [libraryProvider] so local edits to notes,
  /// reading progress, stars, collections, highlights, reviews, and imported
  /// PDFs queue automatically for debounced NAS sync.
  void _observeLocalLibraryDiffs() {
    ref.listen<Library>(libraryProvider, (prev, next) {
      if (_applyingRemote || prev == null) {
        return;
      }
      var changed = false;

      // Papers added or modified
      for (final entry in next.papers.entries) {
        final paper = entry.value;
        if (paper.demo) {
          continue;
        }
        final old = prev.papers[entry.key];
        if (identical(old, paper)) continue;
        if (old == null ||
            !const DeepCollectionEquality().equals(
              old.toJson(),
              paper.toJson(),
            )) {
          _dirtyPapers.add(paper.id);
          _dirtyDeletedPapers.remove(paper.id);
          changed = true;

          // Newly imported or updated local PDF -> queue streaming upload!
          if (paper.hasFile &&
              !paper.file.startsWith('asset:') &&
              (old == null ||
                  !old.hasFile ||
                  (paper.digest.isNotEmpty && old.digest != paper.digest))) {
            final localPath = pdfPathOf(paper, ref.read(storeProvider));
            if (localPath != null && File(localPath).existsSync()) {
              _pendingPdfUploads.add(paper.id);
            }
          }

          // Local history breadcrumb for meaningful manual edits
          if (old == null) {
            ref
                .read(paperHistoryProvider.notifier)
                .recordLocal(
                  paperId: paper.id,
                  entityType: 'paper',
                  entityId: paper.id,
                  action: 'create',
                  summary: '新增文献《${_clip(paper.title, 36)}》',
                );
          } else if (old.note != paper.note) {
            ref
                .read(paperHistoryProvider.notifier)
                .recordLocal(
                  paperId: paper.id,
                  entityType: 'paper',
                  entityId: paper.id,
                  action: 'note',
                  summary: '更新了读书笔记',
                );
          }
        }
      }
      for (final oldEntry in prev.papers.entries) {
        if (!oldEntry.value.demo && !next.papers.containsKey(oldEntry.key)) {
          _dirtyDeletedPapers.add(oldEntry.key);
          _dirtyPapers.remove(oldEntry.key);
          changed = true;
        }
      }

      // Collections
      final prevCols = {
        for (final c in prev.collections)
          if (!c.demo) c.id: c,
      };
      final nextCols = {
        for (final c in next.collections)
          if (!c.demo) c.id: c,
      };
      for (final entry in nextCols.entries) {
        final old = prevCols[entry.key];
        if (old == null ||
            old.name != entry.value.name ||
            old.color != entry.value.color ||
            old.note != entry.value.note) {
          _dirtyCollections.add(entry.key);
          _dirtyDeletedCollections.remove(entry.key);
          changed = true;
        }
      }
      for (final cid in prevCols.keys) {
        if (!nextCols.containsKey(cid)) {
          _dirtyDeletedCollections.add(cid);
          _dirtyCollections.remove(cid);
          changed = true;
        }
      }

      // Highlights
      final prevHl = {
        for (final h in prev.highlights)
          if (!h.demo) h.id: h,
      };
      final nextHl = {
        for (final h in next.highlights)
          if (!h.demo) h.id: h,
      };
      for (final entry in nextHl.entries) {
        final old = prevHl[entry.key];
        if (old == null ||
            old.paperId != entry.value.paperId ||
            old.page != entry.value.page ||
            old.at != entry.value.at ||
            old.note != entry.value.note ||
            old.color != entry.value.color ||
            old.quote != entry.value.quote) {
          _dirtyHighlights.add(entry.key);
          _dirtyDeletedHighlights.remove(entry.key);
          changed = true;
          if (old == null) {
            ref
                .read(paperHistoryProvider.notifier)
                .recordLocal(
                  paperId: entry.value.paperId,
                  entityType: 'highlight',
                  entityId: entry.key,
                  action: 'annotate',
                  summary:
                      '第 ${entry.value.page} 页批注：${_clip(entry.value.note.isNotEmpty ? entry.value.note : entry.value.quote, 36)}',
                );
          }
        }
      }
      for (final hid in prevHl.keys) {
        if (!nextHl.containsKey(hid)) {
          _dirtyDeletedHighlights.add(hid);
          _dirtyHighlights.remove(hid);
          changed = true;
        }
      }

      // Reviews
      final prevRev = {
        for (final r in prev.reviews)
          if (!r.demo) r.id: r,
      };
      final nextRev = {
        for (final r in next.reviews)
          if (!r.demo) r.id: r,
      };
      for (final entry in nextRev.entries) {
        final old = prevRev[entry.key];
        if (old == null ||
            !const DeepCollectionEquality().equals(
              old.toJson(),
              entry.value.toJson(),
            )) {
          _dirtyReviews.add(entry.key);
          _dirtyDeletedReviews.remove(entry.key);
          changed = true;
        }
      }
      for (final rid in prevRev.keys) {
        if (!nextRev.containsKey(rid)) {
          _dirtyDeletedReviews.add(rid);
          _dirtyReviews.remove(rid);
          changed = true;
        }
      }

      if (changed) {
        _persistSyncState();
        _scheduleOutboundPush();
      }
    });
  }

  void markQaUpserted(String id) {
    if (_applyingRemote) {
      return;
    }
    _dirtyQa.add(id);
    _dirtyDeletedQa.remove(id);
    _persistSyncState();
    _scheduleOutboundPush();
  }

  void markQaDeleted(String id) {
    if (_applyingRemote) {
      return;
    }
    _dirtyDeletedQa.add(id);
    _dirtyQa.remove(id);
    _persistSyncState();
    _scheduleOutboundPush();
  }

  Future<void> initializeAndStart() async {
    await _loadPersistedSyncState();
    _started = true;
    _reconfigureLiveConnections();
  }

  void onSettingsUpdated() {
    ref.read(nasHttpClientProvider).invalidateRoute();
    unawaited(ref.read(pdfCacheManagerProvider).enforceCacheLimit());
    if (_started) {
      _reconfigureLiveConnections();
    }
  }

  void _reconfigureLiveConnections() {
    _pollTimer?.cancel();
    unawaited(_sseSub?.cancel());
    _sseSub = null;

    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      state = state.copyWith(
        route: NasRouteKind.offline,
        syncing: false,
        bootstrapping: false,
        progressNote: '',
      );
      return;
    }

    unawaited(syncNow());
    _sseSub = ref
        .read(nasHttpClientProvider)
        .listenServerEvents(
          shouldRun: () =>
              !_disposed &&
              ref.read(settingsProvider).nasEnabled &&
              ref.read(settingsProvider).hasNasEndpoint,
          onAgentEvent: (event) {
            if (!_disposed) {
              ref.read(remoteAgentProvider.notifier).onAgentSseEvent(event);
            }
          },
        )
        .listen((serverSeq) {
          if (_disposed) {
            return;
          }
          final client = ref.read(nasHttpClientProvider);
          if (state.route != client.activeRoute) {
            state = state.copyWith(route: client.activeRoute);
          }
          if (serverSeq > state.lastSyncSeq && !state.syncing) {
            unawaited(syncNow());
          }
        });

    _pollTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (!_disposed &&
          ref.read(settingsProvider).nasEnabled &&
          ref.read(settingsProvider).hasNasEndpoint &&
          !state.syncing) {
        unawaited(syncNow());
      }
    });
  }

  void _scheduleOutboundPush() {
    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      return;
    }
    _pushDebounce?.cancel();
    _pushDebounce = Timer(const Duration(milliseconds: 800), () {
      if (!_disposed) {
        unawaited(syncNow());
      }
    });
  }

  Future<void> _loadPersistedSyncState() async {
    if (!await _stateFile.exists()) {
      return;
    }
    try {
      final decoded = jsonDecode(await _stateFile.readAsString());
      if (decoded is Map) {
        final json = decoded.cast<String, dynamic>();
        _dirtyPapers.addAll(json.strings('dirtyPapers'));
        _dirtyDeletedPapers.addAll(json.strings('dirtyDeletedPapers'));
        _dirtyCollections.addAll(json.strings('dirtyCollections'));
        _dirtyDeletedCollections.addAll(
          json.strings('dirtyDeletedCollections'),
        );
        _dirtyHighlights.addAll(json.strings('dirtyHighlights'));
        _dirtyDeletedHighlights.addAll(json.strings('dirtyDeletedHighlights'));
        _dirtyQa.addAll(json.strings('dirtyQa'));
        _dirtyDeletedQa.addAll(json.strings('dirtyDeletedQa'));
        _dirtyReviews.addAll(json.strings('dirtyReviews'));
        _dirtyDeletedReviews.addAll(json.strings('dirtyDeletedReviews'));
        _pendingPdfUploads.addAll(json.strings('pendingPdfUploads'));
        state = state.copyWith(
          lastSyncSeq: json.integer('lastSyncSeq', 0),
          lastSyncedAt: json.time('lastSyncedAt'),
        );
      }
    } on Object {
      // Corrupted state file starts fresh from bootstrap.
    }
  }

  void _persistSyncState() {
    try {
      ref
          .read(storeProvider)
          .write(
            'index/nas_sync_state',
            () => {
              'lastSyncSeq': state.lastSyncSeq,
              if (state.lastSyncedAt != null)
                'lastSyncedAt': state.lastSyncedAt!.toIso8601String(),
              'dirtyPapers': _dirtyPapers.toList(),
              'dirtyDeletedPapers': _dirtyDeletedPapers.toList(),
              'dirtyCollections': _dirtyCollections.toList(),
              'dirtyDeletedCollections': _dirtyDeletedCollections.toList(),
              'dirtyHighlights': _dirtyHighlights.toList(),
              'dirtyDeletedHighlights': _dirtyDeletedHighlights.toList(),
              'dirtyQa': _dirtyQa.toList(),
              'dirtyDeletedQa': _dirtyDeletedQa.toList(),
              'dirtyReviews': _dirtyReviews.toList(),
              'dirtyDeletedReviews': _dirtyDeletedReviews.toList(),
              'pendingPdfUploads': _pendingPdfUploads.toList(),
            },
          );
    } on Object {
      // Store already closed during teardown.
    }
  }

  bool get _hasOutboundDirty =>
      _dirtyPapers.isNotEmpty ||
      _dirtyDeletedPapers.isNotEmpty ||
      _dirtyCollections.isNotEmpty ||
      _dirtyDeletedCollections.isNotEmpty ||
      _dirtyHighlights.isNotEmpty ||
      _dirtyDeletedHighlights.isNotEmpty ||
      _dirtyQa.isNotEmpty ||
      _dirtyDeletedQa.isNotEmpty ||
      _dirtyReviews.isNotEmpty ||
      _dirtyDeletedReviews.isNotEmpty ||
      _pendingPdfUploads.isNotEmpty;

  /// Flushes any pending debounced local mutations & PDF uploads and awaits
  /// any in-flight sync cycle so remote actions (e.g. dispatching Codex) see
  /// up-to-date records and PDFs on NAS.
  Future<bool> ensureSynced() async {
    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      return false;
    }
    _pushDebounce?.cancel();
    _pushDebounce = null;
    if (_inFlightSync case final active?) {
      await active;
    }
    if (_disposed) {
      return false;
    }
    if (_hasOutboundDirty || state.lastSyncedAt == null) {
      return syncNow();
    }
    return state.lastError.isEmpty;
  }

  /// Runs a full sync cycle:
  /// 1. Resolves fastest route (LAN SSD direct vs Japan VPS HTTPS relay).
  /// 2. Flushes any local dirty mutations & newly imported/edited PDFs.
  /// 3. Streams progressive NDJSON bootstrap (first time or `forceFullBootstrap`)
  ///    OR fetches lightweight incremental delta changes (`?since=<seq>`).
  Future<bool> syncNow({bool forceFullBootstrap = false}) {
    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      return Future.value(false);
    }
    if (state.syncing) {
      return Future.value(false);
    }
    final future = _runSyncCycle(forceFullBootstrap: forceFullBootstrap);
    _inFlightSync = future;
    return future.whenComplete(() {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    });
  }

  Future<bool> _runSyncCycle({required bool forceFullBootstrap}) async {
    final client = ref.read(nasHttpClientProvider);
    state = state.copyWith(
      syncing: true,
      bootstrapping: forceFullBootstrap || state.lastSyncSeq <= 0,
      lastError: '',
      progressNote: '正在连接 NAS…',
    );

    try {
      final overview = await client.fetchOverview(
        forceProbe: forceFullBootstrap,
      );
      final statsMap = <String, int>{};
      if (overview['stats'] is Map) {
        for (final e in (overview['stats'] as Map).entries) {
          if (e.value is num) {
            statsMap[e.key.toString()] = (e.value as num).toInt();
          }
        }
      }
      state = state.copyWith(route: client.activeRoute, remoteStats: statsMap);

      final remoteLatestSeq = statsMap['latest_seq'];
      final cursorAheadOfServer =
          remoteLatestSeq != null && state.lastSyncSeq > remoteLatestSeq;
      final needBootstrap =
          forceFullBootstrap || state.lastSyncSeq <= 0 || cursorAheadOfServer;

      if (_hasOutboundDirty) {
        state = state.copyWith(progressNote: '正在同步本地修改到 NAS…');
        await _flushOutbound(client);
      }

      if (needBootstrap) {
        if (!state.bootstrapping) {
          state = state.copyWith(bootstrapping: true);
        }
        await _runProgressiveBootstrap(
          client,
          resetCursor: forceFullBootstrap || cursorAheadOfServer,
        );
      } else {
        await _pullIncrementalChanges(client);
      }
      await _syncNotebook(
        client,
        statsMap,
        full: forceFullBootstrap || cursorAheadOfServer,
      );
      if (_hasOutboundDirty) _scheduleOutboundPush();

      state = state.copyWith(
        syncing: false,
        bootstrapping: false,
        route: client.activeRoute,
        lastSyncedAt: DateTime.now(),
        lastError: '',
        progressNote: '',
      );
      _persistSyncState();
      return true;
    } on Object catch (error) {
      if (!_disposed) {
        state = state.copyWith(
          syncing: false,
          bootstrapping: false,
          route: client.activeRoute,
          lastError: '$error',
          progressNote: '',
        );
      }
      return false;
    }
  }

  /// Older servers cannot store free-standing notes. Do not send them a
  /// mutation they would silently discard or clear any pending local edits.
  Future<void> _syncNotebook(
    NasHttpClient client,
    Map<String, int> stats, {
    required bool full,
  }) async {
    final cursor = stats['notebook_seq'];
    if (cursor == null || _disposed) return;
    final sent = ref.read(notebookProvider);
    final cursorReset = sent.cursor > cursor;
    if (!full && !cursorReset && sent.cursor == cursor && sent.pending.isEmpty) {
      return;
    }
    final reply = await client.postJson(
      '/api/v1/notebook/sync',
      sent.request(full: full || cursorReset),
    );
    if (_disposed) return;
    ref.read(notebookProvider.notifier).receive(sent, reply);
    if (ref.read(notebookProvider).pending.isNotEmpty) _scheduleOutboundPush();
  }

  Future<void> _flushOutbound(NasHttpClient client) async {
    final library = ref.read(libraryProvider);
    final qaAll = ref.read(qaRecordsProvider);
    final store = ref.read(storeProvider);

    final papersToPush = [
      for (final id in _dirtyPapers)
        if (library.papers[id] case final pItem? when !pItem.demo)
          pItem.toJson(),
    ];
    final colsToPush = [
      for (final c in library.collections)
        if (!c.demo && _dirtyCollections.contains(c.id)) c.toJson(),
    ];
    final hlToPush = [
      for (final h in library.highlights)
        if (!h.demo && _dirtyHighlights.contains(h.id)) h.toJson(),
    ];
    final qaToPush = [
      for (final q in qaAll)
        if (_dirtyQa.contains(q.id)) q.toJson(),
    ];
    final revToPush = [
      for (final r in library.reviews)
        if (!r.demo && _dirtyReviews.contains(r.id)) r.toJson(),
    ];

    final hasJsonPush =
        papersToPush.isNotEmpty ||
        _dirtyDeletedPapers.isNotEmpty ||
        colsToPush.isNotEmpty ||
        _dirtyDeletedCollections.isNotEmpty ||
        hlToPush.isNotEmpty ||
        _dirtyDeletedHighlights.isNotEmpty ||
        qaToPush.isNotEmpty ||
        _dirtyDeletedQa.isNotEmpty ||
        revToPush.isNotEmpty ||
        _dirtyDeletedReviews.isNotEmpty;

    if (hasJsonPush) {
      final sentDeletes = {
        for (final ids in [
          _dirtyDeletedPapers,
          _dirtyDeletedCollections,
          _dirtyDeletedHighlights,
          _dirtyDeletedReviews,
          _dirtyDeletedQa,
        ])
          ids: ids.toList(),
      };
      await client.pushMutations({
        if (papersToPush.isNotEmpty) 'papers': papersToPush,
        if (_dirtyDeletedPapers.isNotEmpty)
          'deleted_papers': _dirtyDeletedPapers.toList(),
        if (colsToPush.isNotEmpty) 'collections': colsToPush,
        if (_dirtyDeletedCollections.isNotEmpty)
          'deleted_collections': _dirtyDeletedCollections.toList(),
        if (hlToPush.isNotEmpty) 'highlights': hlToPush,
        if (_dirtyDeletedHighlights.isNotEmpty)
          'deleted_highlights': _dirtyDeletedHighlights.toList(),
        if (qaToPush.isNotEmpty) 'qa_records': qaToPush,
        if (_dirtyDeletedQa.isNotEmpty)
          'deleted_qa_records': _dirtyDeletedQa.toList(),
        if (revToPush.isNotEmpty) 'reviews': revToPush,
        if (_dirtyDeletedReviews.isNotEmpty)
          'deleted_reviews': _dirtyDeletedReviews.toList(),
      });
      if (_disposed) return;
      // A second star, annotation or note edit may have arrived during
      // the HTTP request. Only acknowledge objects in the sent snapshot.
      final current = ref.read(libraryProvider);
      void acknowledge<T>(
        Set<String> dirty,
        List<Json> sent,
        Iterable<T> before,
        Iterable<T> now,
        String Function(T) key,
      ) {
        if (sent.isEmpty) return;
        final old = {for (final item in before) key(item): item};
        final live = {for (final item in now) key(item): item};
        for (final data in sent) {
          final id = data.str('id');
          if (identical(old[id], live[id])) dirty.remove(id);
        }
      }

      acknowledge(
        _dirtyPapers,
        papersToPush,
        library.papers.values,
        current.papers.values,
        (p) => p.id,
      );
      acknowledge(
        _dirtyCollections,
        colsToPush,
        library.collections,
        current.collections,
        (c) => c.id,
      );
      acknowledge(
        _dirtyHighlights,
        hlToPush,
        library.highlights,
        current.highlights,
        (h) => h.id,
      );
      acknowledge(
        _dirtyReviews,
        revToPush,
        library.reviews,
        current.reviews,
        (r) => r.id,
      );
      acknowledge(
        _dirtyQa,
        qaToPush,
        qaAll,
        ref.read(qaRecordsProvider),
        (q) => q.id,
      );
      for (final e in sentDeletes.entries) {
        e.key.removeAll(e.value);
      }
    }

    // Stream any newly imported or Lumina-annotated local PDFs up to NAS!
    for (final pid in _pendingPdfUploads.toList()) {
      final pItem = ref.read(libraryProvider).papers[pid];
      if (pItem == null || !pItem.hasFile || pItem.file.startsWith('asset:')) {
        _pendingPdfUploads.remove(pid);
        continue;
      }
      final path = pdfPathOf(pItem, store);
      if (path == null || !File(path).existsSync()) {
        _pendingPdfUploads.remove(pid);
        continue;
      }
      final file = File(path);
      final upRes = await client.uploadPdfStream(
        pid,
        file,
        expectedSha256: pItem.digest,
      );
      final uploadedSha = upRes.str('digest', pItem.digest);
      final uploadedBytes = upRes.integer('bytes', pItem.bytes);
      ref
          .read(pdfCacheManagerProvider)
          .recordLocalPdf(
            paperId: pid,
            sha256Hex: uploadedSha,
            bytes: uploadedBytes,
          );
      final txtFile = textCacheFile(store, pid);
      if (!await txtFile.exists()) {
        final backend = ref.read(backendProvider);
        final pages = await loadOrExtractPages(
          pItem,
          store,
          reader: backend is LocalBackend ? backend.pdfReader : null,
        );
        if (pages != null && pages.isNotEmpty && backend is LocalBackend) {
          backend.markTextPrepared(pid);
        }
      }
      if (await txtFile.exists()) {
        await client.uploadPaperText(pid, await txtFile.readAsString());
      }
      _pendingPdfUploads.remove(pid);
    }
    _persistSyncState();
  }

  /// Keep newer local changes over an earlier response, including explicit
  /// deletions. The next debounced push will send them to the server.
  List<T> _pendingOver<T>(
    Iterable<T> incoming,
    Iterable<T> local,
    Set<String> dirty,
    Set<String> deleted,
    String Function(T) id,
  ) {
    if (dirty.isEmpty && deleted.isEmpty) return incoming.toList();
    final result = {
      for (final value in incoming)
        if (!deleted.contains(id(value))) id(value): value,
    };
    for (final value in local) {
      if (dirty.contains(id(value))) result[id(value)] = value;
    }
    return result.values.toList();
  }

  void _installRemoteLibrary(Library incoming) {
    final current = ref.read(libraryProvider);
    final papers = _pendingOver(
      incoming.papers.values,
      current.papers.values,
      _dirtyPapers,
      _dirtyDeletedPapers,
      (p) => p.id,
    );
    ref
        .read(libraryProvider.notifier)
        .replaceAll(
          incoming.copyWith(
            papers: {for (final p in papers) p.id: p},
            collections: _pendingOver(
              incoming.collections,
              current.collections,
              _dirtyCollections,
              _dirtyDeletedCollections,
              (c) => c.id,
            ),
            highlights: _pendingOver(
              incoming.highlights,
              current.highlights,
              _dirtyHighlights,
              _dirtyDeletedHighlights,
              (h) => h.id,
            ),
            reviews: _pendingOver(
              incoming.reviews,
              current.reviews,
              _dirtyReviews,
              _dirtyDeletedReviews,
              (r) => r.id,
            ),
          ),
        );
  }

  Future<void> _runProgressiveBootstrap(
    NasHttpClient client, {
    bool resetCursor = false,
  }) async {
    var seq = resetCursor ? 0 : state.lastSyncSeq;
    final collections = <Collection>[];
    final papers = <String, Paper>{};
    final highlights = <Highlight>[];
    final qaList = <PaperQaRecord>[];
    final reviews = <ReviewTask>[];
    final concepts = <Concept>[];
    final links = <ConceptLink>[];
    final claims = <Claim>[];
    final ties = <PaperTie>[];
    final items = <KnowledgeItem>[];

    state = state.copyWith(progressNote: '正在流式拉取文库与知识索引…');

    await for (final row in client.streamBootstrapNdjson()) {
      final type = row.str('type');
      switch (type) {
        case 'header':
          seq = row.integer('seq', seq);
          collections.addAll(row.list('collections', Collection.fromJson));
        case 'paper':
          if (row.object('data') case final d?) {
            final pItem = Paper.fromJson(d);
            papers[pItem.id] = pItem;
            if (papers.length % 40 == 0 && !_disposed) {
              state = state.copyWith(
                progressNote: '已流式接收 ${papers.length} 篇题录…',
              );
            }
          }
        case 'highlight':
          if (row.object('data') case final d?) {
            highlights.add(Highlight.fromJson(d));
          }
        case 'qa':
          if (row.object('data') case final d?) {
            qaList.add(PaperQaRecord.fromJson(d));
          }
        case 'review':
          if (row.object('data') case final d?) {
            reviews.add(ReviewTask.fromJson(d));
          }
        case 'concept':
          if (row.object('data') case final d?) {
            concepts.add(Concept.fromJson(d));
          }
        case 'link':
          if (row.object('data') case final d?) {
            links.add(ConceptLink.fromJson(d));
          }
        case 'claim':
          if (row.object('data') case final d?) {
            claims.add(Claim.fromJson(d));
          }
        case 'tie':
          if (row.object('data') case final d?) {
            ties.add(PaperTie.fromJson(d));
          }
        case 'item':
          if (row.object('data') case final d?) {
            items.add(KnowledgeItem.fromJson(d));
          }
        case 'done':
          seq = row.integer('seq', seq);
      }
    }

    _applyingRemote = true;
    try {
      final current = ref.read(libraryProvider);
      final demoPapers = {
        for (final pItem in current.papers.values)
          if (pItem.demo) pItem.id: pItem,
      };
      final demoCols = [
        for (final c in current.collections)
          if (c.demo) c,
      ];
      final demoHl = [
        for (final h in current.highlights)
          if (h.demo) h,
      ];
      final demoRev = [
        for (final r in current.reviews)
          if (r.demo) r,
      ];

      _installRemoteLibrary(
        Library(
          papers: {...papers, ...demoPapers},
          collections: [...collections, ...demoCols],
          highlights: [...highlights, ...demoHl],
          reviews: [...reviews, ...demoRev],
          keys: current.keys,
        ),
      );

      ref
          .read(qaRecordsProvider.notifier)
          .replaceAllFromBootstrap(
            _pendingOver(
              qaList,
              ref.read(qaRecordsProvider),
              _dirtyQa,
              _dirtyDeletedQa,
              (q) => q.id,
            ),
          );
      _applyingRemote = false;

      final backend = ref.read(backendProvider);
      if (backend is LocalBackend) {
        await backend.replaceSyncedKnowledge(
          KnowledgeBase(
            items: items,
            concepts: concepts,
            links: links,
            claims: claims,
            ties: ties,
          ),
        );
      }

      // Fetch recent global history timeline so papers immediately display activity
      final recentHist = await client.fetchPaperHistory('', limit: 150);
      ref.read(paperHistoryProvider.notifier).mergeRemote(recentHist);
    } finally {
      _applyingRemote = false;
    }

    state = state.copyWith(lastSyncSeq: seq);
    ref.read(pdfCacheRevisionProvider.notifier).bump();
  }

  Future<void> _pullIncrementalChanges(NasHttpClient client) async {
    var cursor = state.lastSyncSeq;
    var hasMore = true;

    while (hasMore) {
      final delta = await client.fetchChanges(cursor, limit: 300);
      final nextCursor = delta.integer('cursor', cursor);
      hasMore = delta.flag('has_more');
      if (nextCursor <= cursor && !hasMore) {
        break;
      }

      final papersUp = delta.list('papers', Paper.fromJson);
      final papersDel = delta.strings('deleted_papers').toSet();
      final colsUp = delta.list('collections', Collection.fromJson);
      final colsDel = delta.strings('deleted_collections').toSet();
      final hlUp = delta.list('highlights', Highlight.fromJson);
      final hlDel = delta.strings('deleted_highlights').toSet();
      final qaUp = delta.list('qa_records', PaperQaRecord.fromJson);
      final qaDel = delta.strings('deleted_qa_records');
      final revUp = delta.list('reviews', ReviewTask.fromJson);
      final revDel = delta.strings('deleted_reviews').toSet();
      final historyEntries = delta.list('history', PaperHistoryEntry.fromJson);
      final knowBundle = delta.object('knowledge_bundle');

      _applyingRemote = true;
      try {
        if (papersUp.isNotEmpty ||
            papersDel.isNotEmpty ||
            colsUp.isNotEmpty ||
            colsDel.isNotEmpty ||
            hlUp.isNotEmpty ||
            hlDel.isNotEmpty ||
            revUp.isNotEmpty ||
            revDel.isNotEmpty) {
          final current = ref.read(libraryProvider);
          final nextPapers = <String, Paper>{
            for (final e in current.papers.entries)
              if (!papersDel.contains(e.key)) e.key: e.value,
            for (final pItem in papersUp) pItem.id: pItem,
          };

          final colMap = <String, Collection>{
            for (final c in current.collections)
              if (!colsDel.contains(c.id)) c.id: c,
            for (final c in colsUp) c.id: c,
          };
          final hlMap = <String, Highlight>{
            for (final h in current.highlights)
              if (!hlDel.contains(h.id)) h.id: h,
            for (final h in hlUp) h.id: h,
          };
          final revMap = <String, ReviewTask>{
            for (final r in current.reviews)
              if (!revDel.contains(r.id)) r.id: r,
            for (final r in revUp) r.id: r,
          };

          _installRemoteLibrary(
            current.copyWith(
              papers: nextPapers,
              collections: colMap.values.toList(),
              highlights: hlMap.values.toList(),
              reviews: revMap.values.toList(),
            ),
          );
        }

        if (qaUp.isNotEmpty || qaDel.isNotEmpty) {
          ref
              .read(qaRecordsProvider.notifier)
              .mergeRemote(
                qaUp
                    .where(
                      (q) =>
                          !_dirtyQa.contains(q.id) &&
                          !_dirtyDeletedQa.contains(q.id),
                    )
                    .toList(),
                qaDel.where((id) => !_dirtyQa.contains(id)).toList(),
              );
        }

        if (historyEntries.isNotEmpty) {
          ref.read(paperHistoryProvider.notifier).mergeRemote(historyEntries);
        }

        _applyingRemote = false;
        if (knowBundle != null) {
          final backend = ref.read(backendProvider);
          if (backend is LocalBackend) {
            await backend.replaceSyncedKnowledge(
              KnowledgeBase.fromJson(knowBundle),
            );
          }
        }
      } finally {
        _applyingRemote = false;
      }

      cursor = nextCursor;
      state = state.copyWith(lastSyncSeq: cursor);
      ref.read(pdfCacheRevisionProvider.notifier).bump();
    }
  }

  /// Explicitly uploads a locally modified PDF (e.g. saved in Lumina PDF) and
  /// pushes synced highlights immediately.
  Future<void> queuePdfUpload(String paperId) async {
    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      return;
    }
    _pendingPdfUploads.add(paperId);
    _dirtyPapers.add(paperId);
    _persistSyncState();
    _scheduleOutboundPush();
  }

  /// Manual per-paper force refresh: streams `?force=1` from NAS, replaces the
  /// local cached PDF file, bumps reader generation key, and syncs embedded
  /// PDF/Lumina annotations + per-paper history!
  Future<bool> forcePullPaperPdf(Paper paper) async {
    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      return false;
    }
    final cacheMgr = ref.read(pdfCacheManagerProvider);
    final path = await cacheMgr.ensureLocalFile(paper, forceRefresh: true);
    if (path == null) {
      return false;
    }
    final meta = cacheMgr.metaOf(paper.id);
    final store = ref.read(storeProvider);
    final embedded = await LuminaBridge.readEmbeddedHighlights(paper, store);

    _applyingRemote = true;
    try {
      ref
          .read(libraryProvider.notifier)
          .syncEmbeddedHighlights(
            paper.id,
            embedded,
            newDigest: meta?.sha256,
            newBytes: meta?.bytes,
            replaceExistingEmbedded: true,
          );
      if (meta != null && meta.sha256 != paper.digest) {
        ref
            .read(libraryProvider.notifier)
            .editPaper(
              paper.id,
              (own) => own.copyWith(digest: meta.sha256, bytes: meta.bytes),
            );
      }
    } finally {
      _applyingRemote = false;
    }

    final nextGen = {...state.paperRefreshGen};
    nextGen[paper.id] = (nextGen[paper.id] ?? 0) + 1;
    state = state.copyWith(paperRefreshGen: nextGen);
    ref.read(pdfCacheRevisionProvider.notifier).bump();
    await refreshPaperHistory(paper.id);
    return true;
  }

  /// Fetches the chronological history of [paperId] on demand from NAS.
  Future<void> refreshPaperHistory(String paperId) async {
    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint || paperId.isEmpty) {
      return;
    }
    try {
      final hist = await ref
          .read(nasHttpClientProvider)
          .fetchPaperHistory(paperId, limit: 100);
      if (!_disposed && hist.isNotEmpty) {
        ref.read(paperHistoryProvider.notifier).mergeRemote(hist);
      }
    } on Object {
      // Offline history refresh is non-fatal; cached entries remain visible.
    }
  }

  /// Cancels an active [pullAllForOffline] batch while preserving all files and
  /// database records already written to local persistent storage.
  void cancelOfflinePull() {
    if (!state.offlinePulling) {
      return;
    }
    _offlinePullToken++;
    state = state.copyWith(
      syncing: false,
      bootstrapping: false,
      offlinePulling: false,
      offlinePullBytesPerSec: 0,
      offlinePullCurrent: '',
      progressNote: '已停止全量拉取（已下载到本地的原文与知识库可直接离线使用）',
    );
  }

  /// One-click full offline pull (`一键全量拉取最新到本地`):
  /// When [ignoreExistingCache] is `true` (the default), bypasses existing
  /// local caches (`?force=1`), re-streams the entire authoritative metadata,
  /// deep notes, highlights, Q&A records, history, and 2,993-item knowledge
  /// graph from NAS, and pulls every paper's latest PDF (`papers/<id>.pdf`) plus
  /// per-page extracted full text (`index/text/<id>.txt`) directly to local
  /// disk so the entire app works 100% offline (`断网`).
  Future<bool> pullAllForOffline({bool ignoreExistingCache = true}) async {
    final settings = ref.read(settingsProvider);
    if (!settings.nasEnabled || !settings.hasNasEndpoint) {
      return false;
    }
    if (state.offlinePulling) {
      return false;
    }
    // Wait briefly if a background startup delta sync is just finishing.
    var waited = 0;
    while (state.syncing && waited < 50 && !_disposed) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      waited++;
    }
    if (_disposed || state.syncing || state.offlinePulling) {
      return false;
    }

    final pullToken = ++_offlinePullToken;
    final client = ref.read(nasHttpClientProvider);
    final cacheMgr = ref.read(pdfCacheManagerProvider);
    final store = ref.read(storeProvider);
    final backend = ref.read(backendProvider);

    state = state.copyWith(
      syncing: true,
      bootstrapping: true,
      offlinePulling: true,
      offlinePullProgress: 0.02,
      offlinePullDone: 0,
      offlinePullTotal: 0,
      offlinePullBytes: 0,
      offlinePullBytesPerSec: 0,
      offlinePullCurrent: '正在拉取最新题录、深度笔记、知识图谱与问答记录…',
      lastError: '',
      progressNote: ignoreExistingCache
          ? '正在忽略旧缓存，从 NAS 全量拉取最新数据…'
          : '正在同步数据库并补齐未缓存文献…',
    );

    try {
      final overview = await client.fetchOverview(forceProbe: true);
      final statsMap = <String, int>{};
      if (overview['stats'] is Map) {
        for (final e in (overview['stats'] as Map).entries) {
          if (e.value is num) {
            statsMap[e.key.toString()] = (e.value as num).toInt();
          }
        }
      }
      state = state.copyWith(route: client.activeRoute, remoteStats: statsMap);

      if (_hasOutboundDirty) {
        state = state.copyWith(offlinePullCurrent: '正在先推送本机未同步修改…');
        await _flushOutbound(client);
      }

      await _runProgressiveBootstrap(client, resetCursor: true);
      await _syncNotebook(client, statsMap, full: true);
      final fullHist = await client.fetchPaperHistory('', limit: 500);
      ref.read(paperHistoryProvider.notifier).mergeRemote(fullHist);

      if (_disposed || pullToken != _offlinePullToken) {
        return false;
      }

      final library = ref.read(libraryProvider);
      final targets = [
        for (final pItem in library.papers.values)
          if (!pItem.demo && pItem.hasFile && !pItem.file.startsWith('asset:'))
            pItem,
      ]..sort((a, b) => a.id.compareTo(b.id));

      if (targets.isEmpty) {
        await cacheMgr.flushMetaNow();
        state = state.copyWith(
          syncing: false,
          bootstrapping: false,
          offlinePulling: false,
          offlinePullProgress: 1.0,
          offlinePullDone: 0,
          offlinePullTotal: 0,
          offlinePullCurrent: '',
          offlinePullBytesPerSec: 0,
          lastSyncedAt: DateTime.now(),
          progressNote: '已完成全量数据库离线拉取',
        );
        _persistSyncState();
        return true;
      }

      state = state.copyWith(
        bootstrapping: false,
        offlinePullProgress: 0.08,
        offlinePullDone: 0,
        offlinePullTotal: targets.length,
        offlinePullCurrent: '准备拉取 ${targets.length} 篇 PDF 原文与全文索引…',
      );

      final sw = Stopwatch()..start();
      var lastSampleMs = 0;
      var lastSampleBytes = 0;
      var smoothedBps = 0.0;
      var nextIdx = 0;
      var doneCount = 0;
      var completedBytes = 0;
      final inflightBytes = <String, int>{};

      void publishProgress({String? currentLabel}) {
        if (_disposed || pullToken != _offlinePullToken) {
          return;
        }
        final totalBytesNow =
            completedBytes + inflightBytes.values.fold<int>(0, (a, b) => a + b);
        final elapsedMs = sw.elapsedMilliseconds;
        final dtMs = elapsedMs - lastSampleMs;
        if (dtMs >= 220) {
          final dBytes = totalBytesNow - lastSampleBytes;
          if (dBytes >= 0) {
            final inst = dBytes * 1000.0 / dtMs;
            smoothedBps = smoothedBps <= 0
                ? inst
                : (smoothedBps * 0.65 + inst * 0.35);
          }
          lastSampleMs = elapsedMs;
          lastSampleBytes = totalBytesNow;
        }
        final frac = 0.08 + 0.92 * (doneCount / targets.length);
        state = state.copyWith(
          offlinePullProgress: frac.clamp(0.02, 1.0),
          offlinePullDone: doneCount,
          offlinePullTotal: targets.length,
          offlinePullBytes: totalBytesNow,
          offlinePullBytesPerSec: smoothedBps,
          offlinePullCurrent: currentLabel ?? state.offlinePullCurrent,
          progressNote: '正在拉取本地离线包：$doneCount / ${targets.length} 篇',
        );
      }

      const concurrency = 3;
      Future<void> runWorker() async {
        while (!_disposed && pullToken == _offlinePullToken) {
          if (nextIdx >= targets.length) {
            return;
          }
          final paper = targets[nextIdx++];
          publishProgress(
            currentLabel: '[${paper.id}] ${_clip(paper.title, 34)}',
          );

          final hadCachedBefore =
              !ignoreExistingCache && cacheMgr.isLocallyCurrent(paper);
          await cacheMgr.ensureLocalFile(
            paper,
            forceRefresh: ignoreExistingCache,
            onProgress: (received, _) {
              inflightBytes[paper.id] = received;
              publishProgress();
            },
          );
          final streamedBytes = inflightBytes.remove(paper.id) ?? 0;
          if (!hadCachedBefore) {
            completedBytes += streamedBytes > 0
                ? streamedBytes
                : (cacheMgr.metaOf(paper.id)?.bytes ?? 0);
          }

          if (_disposed || pullToken != _offlinePullToken) {
            return;
          }

          // Pull per-page extracted full text (`index/text/<id>.txt`) for
          // 100% offline full-text search & single-paper/cross-paper RAG.
          final txtFile = textCacheFile(store, paper.id);
          if (ignoreExistingCache || !await txtFile.exists()) {
            final fullText = await client.fetchPaperFullText(paper.id);
            if (fullText != null && fullText.trim().isNotEmpty) {
              await txtFile.parent.create(recursive: true);
              final tmpTxt = File(
                '${txtFile.path}.pull-${DateTime.now().microsecondsSinceEpoch}.tmp',
              );
              await tmpTxt.writeAsString(fullText, flush: true);
              await tmpTxt.rename(txtFile.path);
              completedBytes += utf8.encode(fullText).length;
              if (backend is LocalBackend) {
                backend.markTextPrepared(paper.id);
              }
            } else if (!await txtFile.exists() && backend is LocalBackend) {
              await backend.loadPages(paper);
            }
          } else if (backend is LocalBackend) {
            backend.markTextPrepared(paper.id);
          }

          doneCount++;
          publishProgress();
        }
      }

      await Future.wait([for (var w = 0; w < concurrency; w++) runWorker()]);

      if (_disposed || pullToken != _offlinePullToken) {
        return false;
      }

      await cacheMgr.flushMetaNow();
      if (backend is LocalBackend) {
        backend.scheduleManifestRefresh();
      }

      final nextGen = {...state.paperRefreshGen};
      if (ignoreExistingCache) {
        for (final pItem in targets) {
          nextGen[pItem.id] = (nextGen[pItem.id] ?? 0) + 1;
        }
      }

      state = state.copyWith(
        syncing: false,
        bootstrapping: false,
        offlinePulling: false,
        offlinePullProgress: 1.0,
        offlinePullDone: doneCount,
        offlinePullTotal: targets.length,
        offlinePullBytes: completedBytes,
        offlinePullBytesPerSec: 0,
        offlinePullCurrent: '',
        paperRefreshGen: nextGen,
        route: client.activeRoute,
        lastSyncedAt: DateTime.now(),
        lastError: '',
        progressNote:
            '已完成全量离线拉取（$doneCount / ${targets.length} 篇原文与全文索引），断网亦可完整使用',
      );
      _persistSyncState();
      ref.read(pdfCacheRevisionProvider.notifier).bump();
      return true;
    } on Object catch (error) {
      if (!_disposed && pullToken == _offlinePullToken) {
        await cacheMgr.flushMetaNow();
        state = state.copyWith(
          syncing: false,
          bootstrapping: false,
          offlinePulling: false,
          offlinePullBytesPerSec: 0,
          offlinePullCurrent: '',
          route: client.activeRoute,
          lastError: '全量离线拉取中断：$error',
          progressNote: '',
        );
      }
      return false;
    }
  }

  /// Asks a question on NAS on-demand (for uncached remote papers) and records
  /// the resulting persisted `PaperQaRecord` locally.
  Future<PaperQaRecord?> askRemoteAndSave(Paper paper, String question) async {
    final qaId = newId('qa');
    final rec = await ref
        .read(nasHttpClientProvider)
        .askPaperRemote(paper.id, question, qaId: qaId);
    if (!_disposed) {
      ref.read(qaRecordsProvider.notifier).upsert(rec, fromRemote: true);
    }
    return rec;
  }
}

final nasSyncProvider = NotifierProvider<NasSyncNotifier, NasSyncStatus>(
  NasSyncNotifier.new,
);
