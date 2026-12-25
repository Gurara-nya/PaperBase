import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/backend.dart';
import '../data/local_backend.dart';
import '../model/model.dart';
import 'base.dart';
import 'library.dart';

/// Incremented whenever the backend writes new extracted knowledge to disk.
class KnowledgeRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final knowledgeRevisionProvider = NotifierProvider<KnowledgeRevision, int>(
  KnowledgeRevision.new,
);

/// Live state of the local MCP HTTP server.
class AgentServiceNotifier extends Notifier<AgentServiceState> {
  @override
  AgentServiceState build() {
    final settings = ref.read(settingsProvider);
    return AgentServiceState(port: settings.agentPort);
  }

  void update(AgentServiceState next) => state = next;
}

final agentServiceProvider =
    NotifierProvider<AgentServiceNotifier, AgentServiceState>(
      AgentServiceNotifier.new,
    );

final savedPendingNotesProvider = Provider<List<PendingNote>>(
  (ref) => const [],
);

/// Proposed notes submitted by agents via `add_note`, held until confirmed.
class PendingNotesNotifier extends Notifier<List<PendingNote>> {
  @override
  List<PendingNote> build() => ref.read(savedPendingNotesProvider);

  void _set(List<PendingNote> next) {
    state = next;
    ref
        .read(storeProvider)
        .write(
          'index/pending_notes',
          () => {'notes': [for (final entry in state) entry.toJson()]},
        );
  }

  void add(PendingNote note) => _set([note, ...state]);

  void dismiss(String id) =>
      _set([for (final entry in state) if (entry.id != id) entry]);

  void accept(String id, {bool replace = false}) {
    final note = state.firstWhereOrNull((entry) => entry.id == id);
    if (note == null) {
      return;
    }
    final stamps = [
      if (note.passages.isNotEmpty)
        '（依据：${[for (final p in note.passages) '第 ${p.page} 页'].join('、')}）',
    ].join();
    final block = '${note.text.trim()}${stamps.isEmpty ? '' : '\n$stamps'}';
    ref.read(libraryProvider.notifier).editPaper(note.paperId, (own) {
      if (replace || own.note.trim().isEmpty) {
        return own.copyWith(note: block);
      }
      return own.copyWith(note: '${own.note.trimRight()}\n\n$block');
    });
    dismiss(id);
  }
}

final pendingNotesProvider =
    NotifierProvider<PendingNotesNotifier, List<PendingNote>>(
      PendingNotesNotifier.new,
    );

@immutable
class QueueState {
  const QueueState({this.running = false, this.current, this.progress});

  final bool running;

  /// The paper being processed.
  final String? current;
  final IndexProgress? progress;

  /// Over all three stages, 0 … 1.
  double get share {
    final progress = this.progress;
    if (progress == null) {
      return 0;
    }
    final stage = switch (progress.state) {
      IndexState.parsing => 0,
      IndexState.indexing => 1,
      IndexState.extracting => 2,
      _ => 3,
    };
    return ((stage + progress.share) / 3).clamp(0, 1).toDouble();
  }
}

/// Works through waiting papers one after the other while it is on. Papers
/// the backend cannot take stay where they are.
class QueueNotifier extends Notifier<QueueState> {
  StreamSubscription<IndexProgress>? _work;

  @override
  QueueState build() {
    ref.onDispose(() => unawaited(_work?.cancel()));
    ref.listen(waitingPapersProvider, (_, _) => _next());
    return const QueueState();
  }

  void toggle() => state.running ? pause() : start();

  void start() {
    state = QueueState(
      running: true,
      current: state.current,
      progress: state.progress,
    );
    final work = _work;
    if (work != null && work.isPaused) {
      work.resume();
    } else {
      _next();
    }
  }

  /// Holds the paper in hand where it is.
  void pause() {
    _work?.pause();
    state = QueueState(current: state.current, progress: state.progress);
  }

  /// Puts papers back in line and starts on them.
  void redo(Iterable<String> ids) {
    final backend = ref.read(backendProvider);
    if (backend is LocalBackend) {
      backend.markForRedo(ids);
    }
    ref
        .read(libraryProvider.notifier)
        .editPapers(
          ids,
          (paper) => paper.hasFile
              ? paper.copyWith(state: IndexState.waiting, stateNote: '')
              : paper,
        );
    start();
  }

  void _next() {
    if (!state.running || _work != null) {
      return;
    }
    final backend = ref.read(backendProvider);
    final paper = ref
        .read(waitingPapersProvider)
        .firstWhereOrNull(backend.canIndex);
    if (paper == null) {
      return;
    }
    final library = ref.read(libraryProvider.notifier);
    var shown = paper.state;
    state = QueueState(running: true, current: paper.id);
    _work = backend
        .index(paper)
        .listen(
          (progress) {
            if (ref.read(libraryProvider).papers[paper.id] == null) {
              _finish();
              return;
            }
            if (progress.read.isNotEmpty) {
              library.learn(progress.read);
            }
            state = QueueState(
              running: state.running,
              current: paper.id,
              progress: progress,
            );
            if (progress.state != shown || progress.note.isNotEmpty) {
              shown = progress.state;
              library.editPaper(
                paper.id,
                (own) => own.copyWith(
                  state: progress.state,
                  stateNote: progress.state == IndexState.ready
                      ? ''
                      : progress.note.isNotEmpty
                      ? progress.note
                      : own.stateNote,
                ),
              );
            }
          },
          onError: (Object error) {
            library.editPaper(
              paper.id,
              (own) =>
                  own.copyWith(state: IndexState.failed, stateNote: '$error'),
            );
            _finish();
          },
          onDone: _finish,
        );
  }

  void _finish() {
    unawaited(_work?.cancel());
    _work = null;
    state = QueueState(running: state.running);
    // Off the stream's own callback, so the next paper starts clean.
    scheduleMicrotask(_next);
  }
}

final queueProvider = NotifierProvider<QueueNotifier, QueueState>(
  QueueNotifier.new,
);

final waitingPapersProvider = Provider<List<Paper>>((ref) {
  final library = ref.watch(libraryProvider);
  return [
    for (final paper in library.works)
      if (paper.state == IndexState.waiting && paper.hasFile) paper,
  ]..sort((a, b) => a.addedAt.compareTo(b.addedAt));
});

class CallsNotifier extends Notifier<List<AgentCall>> {
  final _added = <AgentCall>[];

  @override
  List<AgentCall> build() {
    final demo = ref.watch(libraryProvider.select((state) => state.hasDemo));
    final fromBackend = ref
        .read(backendProvider)
        .recentCalls
        .where((call) => demo || !call.demo)
        .toList();
    final seen = <(DateTime, String, String)>{};
    return [
      for (final call in [..._added, ...fromBackend])
        if ((demo || !call.demo) &&
            seen.add((call.time, call.tool, call.query)))
          call,
    ];
  }

  void add(AgentCall call) {
    if (!call.demo) {
      _added.insert(0, call);
      final backend = ref.read(backendProvider);
      if (backend is LocalBackend) {
        backend.recordCall(call);
      }
    }
    state = [call, ...state];
  }
}

final callsProvider = NotifierProvider<CallsNotifier, List<AgentCall>>(
  CallsNotifier.new,
);

/// Queries per day for the last two weeks, today last.
final dailyCallsProvider = Provider<List<int>>((ref) {
  final calls = ref.watch(callsProvider);
  if (calls.isEmpty) {
    return List.filled(14, 0);
  }
  final backend = ref.watch(backendProvider);
  if (backend is LocalBackend) {
    return backend.dailyCalls;
  }
  final known = backend.recentCalls.length;
  final days = [...backend.dailyCalls];
  days[days.length - 1] += calls.length - known;
  return days;
});

/// Papers added per day for the last two weeks, today last.
final dailyAddedProvider = Provider<List<int>>((ref) {
  final library = ref.watch(libraryProvider);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final days = List.filled(14, 0);
  for (final paper in library.works) {
    final added = paper.addedAt;
    final ago = today
        .difference(DateTime(added.year, added.month, added.day))
        .inDays;
    if (ago >= 0 && ago < 14) {
      days[13 - ago]++;
    }
  }
  return days;
});

/// Reviews in progress. The findings go into the library as they come.
class ReviewRunner extends Notifier<Set<String>> {
  final _work = <String, StreamSubscription<ReviewEvent>>{};
  final _watches = <String, Stopwatch>{};

  @override
  Set<String> build() {
    ref.onDispose(() {
      for (final work in _work.values) {
        unawaited(work.cancel());
      }
    });
    return const {};
  }

  ReviewTask? _task(String id) =>
      ref.read(libraryProvider).reviews.firstWhereOrNull((t) => t.id == id);

  void _edit(String id, ReviewTask Function(ReviewTask task) edit) {
    if (_task(id) case final task?) {
      ref.read(libraryProvider.notifier).putReview(edit(task));
    } else {
      _end(id);
    }
  }

  void start(ReviewTask task) {
    final fresh = task.copyWith(
      status: ReviewStatus.running,
      step: 0,
      findings: const [],
      elapsed: Duration.zero,
      trouble: '',
    );
    ref.read(libraryProvider.notifier).putReview(fresh);
    _watches[task.id] = Stopwatch()..start();
    state = {...state, task.id};
    unawaited(_work[task.id]?.cancel());
    _work[task.id] = ref
        .read(backendProvider)
        .review(fresh)
        .listen(
          (event) {
            switch (event) {
              case ReviewStep(:final index):
                _edit(task.id, (own) => own.copyWith(step: index));
              case ReviewFound(:final finding):
                _edit(
                  task.id,
                  (own) => own.copyWith(findings: [...own.findings, finding]),
                );
              case ReviewCalled(:final call):
                ref.read(callsProvider.notifier).add(call);
            }
          },
          onError: (Object error) => stop(task.id, trouble: '$error'),
          onDone: () {
            final elapsed = _watches[task.id]?.elapsed;
            _edit(
              task.id,
              (own) => own.copyWith(
                status: ReviewStatus.done,
                step: reviewSteps.length,
                elapsed: elapsed,
              ),
            );
            _end(task.id);
          },
        );
  }

  void stop(String id, {String trouble = ''}) {
    final elapsed = _watches[id]?.elapsed;
    _edit(
      id,
      (own) => own.copyWith(
        status: ReviewStatus.stopped,
        elapsed: elapsed,
        trouble: trouble,
      ),
    );
    _end(id);
  }

  void _end(String id) {
    unawaited(_work.remove(id)?.cancel());
    _watches.remove(id);
    state = {...state}..remove(id);
  }
}

final reviewRunnerProvider = NotifierProvider<ReviewRunner, Set<String>>(
  ReviewRunner.new,
);

/// The review shown on the review page.
class OpenReview extends Notifier<String?> {
  @override
  String? build() => null;

  void show(String? id) => state = id;
}

final openReviewProvider = NotifierProvider<OpenReview, String?>(
  OpenReview.new,
);
