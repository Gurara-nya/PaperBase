import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/nas_http.dart';
import '../model/model.dart';
import 'base.dart';
import 'nas_sync.dart';

@immutable
class RemoteAgentState {
  const RemoteAgentState({
    this.loading = false,
    this.submitting = false,
    this.savingConfig = false,
    this.loaded = false,
    this.config = const RemoteAgentConfig(),
    this.jobs = const [],
    this.error = '',
    this.lastRefreshedAt,
  });

  final bool loading;
  final bool submitting;
  final bool savingConfig;
  final bool loaded;
  final RemoteAgentConfig config;
  final List<RemoteAnalysisJob> jobs;
  final String error;
  final DateTime? lastRefreshedAt;

  List<RemoteWorkerInfo> get workers => config.workers;

  List<RemoteWorkerInfo> get onlineWorkers => [
    for (final w in workers)
      if (w.online) w,
  ];

  bool get hasOnlineWorker => onlineWorkers.isNotEmpty;

  List<RemoteAnalysisJob> get activeJobs => [
    for (final j in jobs)
      if (j.isActive) j,
  ];

  bool get hasActiveJobs => activeJobs.isNotEmpty;

  RemoteAnalysisJob? activeJobForPaper(String paperId) =>
      jobs.firstWhereOrNull((j) => j.isActive && j.paperIds.contains(paperId));

  List<RemoteAnalysisJob> jobsForPaper(String paperId) => [
    for (final j in jobs)
      if (j.paperIds.contains(paperId)) j,
  ];

  RemoteAnalysisJob? jobById(String jobId) =>
      jobs.firstWhereOrNull((j) => j.id == jobId);

  RemoteAgentState copyWith({
    bool? loading,
    bool? submitting,
    bool? savingConfig,
    bool? loaded,
    RemoteAgentConfig? config,
    List<RemoteAnalysisJob>? jobs,
    String? error,
    DateTime? lastRefreshedAt,
  }) => RemoteAgentState(
    loading: loading ?? this.loading,
    submitting: submitting ?? this.submitting,
    savingConfig: savingConfig ?? this.savingConfig,
    loaded: loaded ?? this.loaded,
    config: config ?? this.config,
    jobs: jobs ?? this.jobs,
    error: error ?? this.error,
    lastRefreshedAt: lastRefreshedAt ?? this.lastRefreshedAt,
  );
}

class RemoteAgentNotifier extends Notifier<RemoteAgentState> {
  Timer? _activePoll;
  Timer? _sseDebounce;
  bool _disposed = false;
  bool _jobsRefreshing = false;
  Set<String> _knownActiveIds = {};

  @override
  RemoteAgentState build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _activePoll?.cancel();
      _sseDebounce?.cancel();
    });
    final settings = ref.read(settingsProvider);
    if (settings.nasEnabled && settings.hasNasEndpoint) {
      Future.microtask(() => refresh(silent: true));
    }
    return const RemoteAgentState();
  }

  @visibleForTesting
  void seedForTest(RemoteAgentState next) {
    state = next;
  }

  List<RemoteAnalysisJob> _mergeJobsList(List<RemoteAnalysisJob> incoming) {
    final prevById = {for (final j in state.jobs) j.id: j};
    return [
      for (final fresh in incoming)
        if (prevById[fresh.id] case final prev?)
          prev.mergeCompactFrom(fresh)
        else
          fresh,
    ];
  }

  bool get _nasReady {
    final s = ref.read(settingsProvider);
    return s.nasEnabled && s.hasNasEndpoint;
  }

  void _syncPolling() {
    _activePoll?.cancel();
    _activePoll = null;
    if (_disposed || !_nasReady || !state.hasActiveJobs) {
      return;
    }
    _activePoll = Timer.periodic(const Duration(milliseconds: 2500), (_) {
      if (!_disposed && _nasReady && state.hasActiveJobs) {
        unawaited(refreshJobsOnly(silent: true));
      } else {
        _activePoll?.cancel();
        _activePoll = null;
      }
    });
  }

  void _checkCompletedTransitions(List<RemoteAnalysisJob> nextJobs) {
    final nextActive = {
      for (final j in nextJobs)
        if (j.isActive) j.id,
    };
    var anyFinishedDone = false;
    for (final prevId in _knownActiveIds) {
      if (!nextActive.contains(prevId)) {
        final match = nextJobs.firstWhereOrNull((j) => j.id == prevId);
        if (match?.status == RemoteJobStatus.done) {
          anyFinishedDone = true;
        }
      }
    }
    _knownActiveIds = nextActive;
    if (anyFinishedDone && !_disposed) {
      unawaited(ref.read(nasSyncProvider.notifier).syncNow());
    }
  }

  Future<void> refresh({bool silent = false}) async {
    if (!_nasReady) {
      return;
    }
    if (!silent) {
      state = state.copyWith(loading: true, error: '');
    }
    final client = ref.read(nasHttpClientProvider);
    try {
      final results = await Future.wait<Object>([
        client.fetchAgentConfig(),
        client.fetchAgentJobs(limit: 50),
      ]);
      if (_disposed) {
        return;
      }
      final cfg = results[0] as RemoteAgentConfig;
      final jobsRes =
          results[1]
              as ({
                List<RemoteAnalysisJob> jobs,
                List<RemoteWorkerInfo> workers,
              });
      final mergedCfg = jobsRes.workers.isNotEmpty
          ? cfg.copyWith(workers: jobsRes.workers)
          : cfg;
      final mergedJobs = _mergeJobsList(jobsRes.jobs);
      _checkCompletedTransitions(mergedJobs);
      state = state.copyWith(
        loading: false,
        loaded: true,
        config: mergedCfg,
        jobs: mergedJobs,
        error: '',
        lastRefreshedAt: DateTime.now(),
      );
      _syncPolling();
    } on Object catch (e) {
      if (_disposed) {
        return;
      }
      state = state.copyWith(
        loading: false,
        error: silent && state.loaded ? state.error : '$e',
      );
    }
  }

  Future<void> refreshJobsOnly({bool silent = true}) async {
    if (!_nasReady || _jobsRefreshing) {
      return;
    }
    _jobsRefreshing = true;
    final client = ref.read(nasHttpClientProvider);
    try {
      final res = await client.fetchAgentJobs(limit: 50);
      if (_disposed) {
        return;
      }
      final mergedJobs = _mergeJobsList(res.jobs);
      _checkCompletedTransitions(mergedJobs);
      state = state.copyWith(
        config: state.config.copyWith(workers: res.workers),
        jobs: mergedJobs,
        error: '',
        lastRefreshedAt: DateTime.now(),
      );
      _syncPolling();
    } on Object catch (e) {
      if (!_disposed && !silent) {
        state = state.copyWith(error: '$e');
      }
    } finally {
      _jobsRefreshing = false;
    }
  }

  Future<RemoteAnalysisJob?> refreshJob(String jobId) async {
    if (!_nasReady) {
      return null;
    }
    try {
      final job = await ref.read(nasHttpClientProvider).fetchAgentJob(jobId);
      if (_disposed) {
        return job;
      }
      final next = [
        for (final j in state.jobs)
          if (j.id == job.id) job else j,
      ];
      if (!next.any((j) => j.id == job.id)) {
        next.insert(0, job);
      }
      _checkCompletedTransitions(next);
      state = state.copyWith(jobs: next, lastRefreshedAt: DateTime.now());
      _syncPolling();
      return job;
    } on Object {
      return null;
    }
  }

  void onAgentSseEvent(Json event) {
    if (_disposed || !_nasReady) {
      return;
    }
    final action = event.str('action');
    final needsFullConfig =
        action == 'config_updated' || action == 'worker_status';
    _sseDebounce?.cancel();
    _sseDebounce = Timer(const Duration(milliseconds: 400), () {
      if (_disposed || !_nasReady) {
        return;
      }
      if (needsFullConfig) {
        unawaited(refresh(silent: true));
      } else {
        unawaited(refreshJobsOnly(silent: true));
      }
    });
  }

  Future<RemoteAgentConfig> saveConfig({
    String? defaultModel,
    String? defaultEffort,
    String? activePresetId,
    String? summarySpec,
    String? promptTemplate,
    List<RemotePromptPreset>? customPresets,
    bool resetDefaults = false,
  }) async {
    state = state.copyWith(savingConfig: true, error: '');
    try {
      final payload = <String, dynamic>{
        if (resetDefaults) 'reset_defaults': true,
        if (!resetDefaults && defaultModel != null)
          'default_model': defaultModel.trim(),
        if (!resetDefaults && defaultEffort != null)
          'default_effort': defaultEffort.trim(),
        if (!resetDefaults && activePresetId != null)
          'active_preset_id': activePresetId.trim(),
        if (!resetDefaults && summarySpec != null)
          'summary_spec': summarySpec.trim(),
        if (!resetDefaults && promptTemplate != null)
          'prompt_template': promptTemplate.trim(),
        if (!resetDefaults && customPresets != null)
          'custom_presets': [
            for (final p in customPresets)
              if (!p.builtin) p.toJson(),
          ],
      };
      final updated = await ref
          .read(nasHttpClientProvider)
          .updateAgentConfig(payload);
      if (!_disposed) {
        state = state.copyWith(
          savingConfig: false,
          loaded: true,
          config: updated,
          error: '',
          lastRefreshedAt: DateTime.now(),
        );
      }
      return updated;
    } on Object catch (e) {
      if (!_disposed) {
        state = state.copyWith(savingConfig: false, error: '$e');
      }
      rethrow;
    }
  }

  /// Syncs any pending local PDF uploads / paper edits to NAS first so remote
  /// Codex always reads the freshest PDF, then creates & enqueues the job.
  Future<RemoteAnalysisJob> enqueueJob({
    required List<String> paperIds,
    required String presetId,
    required String model,
    required String effort,
    String summarySpec = '',
    String customPrompt = '',
    String extraInstructions = '',
  }) async {
    state = state.copyWith(submitting: true, error: '');
    try {
      // Ensure newly attached/updated PDFs & page texts are fully synced first!
      await ref.read(nasSyncProvider.notifier).ensureSynced();
      final job = await ref.read(nasHttpClientProvider).createAgentJob({
        'paper_ids': paperIds,
        'preset_id': presetId,
        'model': model.trim(),
        'effort': effort.trim(),
        if (summarySpec.trim().isNotEmpty) 'summary_spec': summarySpec.trim(),
        if (customPrompt.trim().isNotEmpty) 'custom_prompt': customPrompt.trim(),
        if (extraInstructions.trim().isNotEmpty)
          'extra_instructions': extraInstructions.trim(),
      });
      if (!_disposed) {
        final next = [
          job,
          for (final j in state.jobs)
            if (j.id != job.id) j,
        ];
        _knownActiveIds = {..._knownActiveIds, if (job.isActive) job.id};
        state = state.copyWith(
          submitting: false,
          jobs: next,
          error: '',
          lastRefreshedAt: DateTime.now(),
        );
        _syncPolling();
      }
      return job;
    } on Object catch (e) {
      if (!_disposed) {
        state = state.copyWith(submitting: false, error: '$e');
      }
      rethrow;
    }
  }

  Future<RemoteAnalysisJob> cancelJob(String jobId) async {
    final job = await ref.read(nasHttpClientProvider).cancelAgentJob(jobId);
    if (!_disposed) {
      final next = [
        for (final j in state.jobs)
          if (j.id == job.id) job else j,
      ];
      state = state.copyWith(jobs: next);
      _syncPolling();
    }
    return job;
  }

  Future<RemoteAnalysisJob> retryJob(
    String jobId, {
    String? presetId,
    String? model,
    String? effort,
    String? summarySpec,
    String? customPrompt,
    String? extraInstructions,
  }) async {
    final job = await ref.read(nasHttpClientProvider).retryAgentJob(
      jobId,
      overrides: {
        if (presetId != null && presetId.trim().isNotEmpty)
          'preset_id': presetId.trim(),
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
        if (effort != null && effort.trim().isNotEmpty) 'effort': effort.trim(),
        if (summarySpec != null && summarySpec.trim().isNotEmpty)
          'summary_spec': summarySpec.trim(),
        if (customPrompt != null && customPrompt.trim().isNotEmpty)
          'custom_prompt': customPrompt.trim(),
        if (extraInstructions != null)
          'extra_instructions': extraInstructions.trim(),
      },
    );
    if (!_disposed) {
      final next = [
        job,
        for (final j in state.jobs)
          if (j.id != job.id) j,
      ];
      _knownActiveIds = {..._knownActiveIds, if (job.isActive) job.id};
      state = state.copyWith(jobs: next);
      _syncPolling();
    }
    return job;
  }

  Future<void> deleteJob(String jobId) async {
    await ref.read(nasHttpClientProvider).deleteAgentJob(jobId);
    if (!_disposed) {
      state = state.copyWith(
        jobs: [
          for (final j in state.jobs)
            if (j.id != jobId) j,
        ],
      );
    }
  }

  Future<int> clearFinishedJobs({RemoteJobStatus? onlyStatus}) async {
    if (onlyStatus != null && onlyStatus.isActive) {
      return 0;
    }
    final client = ref.read(nasHttpClientProvider);
    final statusName = onlyStatus?.name ?? '';
    int removed;
    try {
      removed = await client.clearFinishedAgentJobs(status: statusName);
    } on NasApiException catch (e) {
      if (e.statusCode != 404 && e.statusCode != 405) {
        rethrow;
      }
      // Fallback for older NAS servers without batch DELETE /api/v1/agent/jobs.
      final targets = [
        for (final j in state.jobs)
          if (!j.isActive && (onlyStatus == null || j.status == onlyStatus)) j,
      ];
      for (final j in targets) {
        await client.deleteAgentJob(j.id);
      }
      removed = targets.length;
    }
    if (!_disposed) {
      state = state.copyWith(
        jobs: [
          for (final j in state.jobs)
            if (j.isActive || (onlyStatus != null && j.status != onlyStatus)) j,
        ],
      );
    }
    return removed;
  }
}

final remoteAgentProvider =
    NotifierProvider<RemoteAgentNotifier, RemoteAgentState>(
      RemoteAgentNotifier.new,
    );
