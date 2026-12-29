import 'package:flutter/foundation.dart';

import 'json.dart';

/// Four-element Chinese core summary standard mirrored from NAS `prompts.py`.
const kDefaultRemoteSummarySpec =
    '中文核心概括必须控制在 150~260 字，逻辑连贯、可读性强（避免机械罗列零散参数），'
    '且完整交代以下四个要素（建议按“为什么 → 是什么 → 怎么做 → 怎么样”组织）：\n'
    '1. 【研究目标 / 为什么】：针对什么未解决的科学问题、工程痛点或现有方法局限，本文旨在解决或验证什么目标；\n'
    '2. 【研究对象 / 是什么】：具体研究的物理体系、材料/工质、几何构型、现象或理论对象；\n'
    '3. 【研究方法 / 怎么做】：采用的核心实验手段、理论推导、数值模型或算法，以及关键变量与工况范围；\n'
    '4. 【效果与结论 / 怎么样】：取得的核心定量结果、性能提升/误差表现、关键机理结论，以及适用条件或主要局限。';

const kDefaultRemoteModel = 'gpt-6.3-astra';
const kDefaultRemoteEffort = 'high';

const kRemoteEffortOrder = <String>[
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
  'ultra',
];

String remoteEffortLabel(String effort) => switch (effort.trim().toLowerCase()) {
  'low' => '低 · Low',
  'medium' => '中 · Medium',
  'high' => '高 · High',
  'xhigh' => '极高 · XHigh',
  'max' => '极限 · Max',
  'ultra' => '极致 · Ultra',
  'persistent' => '持久 · Persistent',
  final other when other.isNotEmpty => other,
  _ => '默认',
};

String remoteEffortShortLabel(String effort) =>
    switch (effort.trim().toLowerCase()) {
      'low' => '低',
      'medium' => '中',
      'high' => '高',
      'xhigh' => '极高',
      'max' => '极限',
      'ultra' => '极致',
      'persistent' => '持久',
      final other when other.isNotEmpty => other,
      _ => '默认',
    };

@immutable
class RemoteModelOption {
  const RemoteModelOption({
    required this.id,
    this.displayName = '',
    this.description = '',
    this.defaultEffort = 'high',
    this.supportedEfforts = const ['low', 'medium', 'high', 'xhigh', 'max'],
  });

  factory RemoteModelOption.fromJson(Json json) {
    final id = json.str('id').trim();
    final efforts = json.strings('supportedReasoningEfforts');
    return RemoteModelOption(
      id: id,
      displayName: json.str('displayName', id).trim(),
      description: json.str('description').trim(),
      defaultEffort: json.str('defaultReasoningEffort', 'high').trim(),
      supportedEfforts: efforts.isEmpty
          ? const ['low', 'medium', 'high', 'xhigh', 'max']
          : efforts,
    );
  }

  final String id;
  final String displayName;
  final String description;
  final String defaultEffort;
  final List<String> supportedEfforts;

  String get label => displayName.isNotEmpty ? displayName : id;

  Json toJson() => {
    'id': id,
    'displayName': displayName,
    'description': description,
    'defaultReasoningEffort': defaultEffort,
    'supportedReasoningEfforts': supportedEfforts,
  };
}

const kFallbackRemoteModels = <RemoteModelOption>[
  RemoteModelOption(
    id: 'gpt-6.3-astra',
    displayName: 'GPT-6.3-Astra',
    description: '旗舰主力模型，深度文献精读与机理提炼效果最佳',
    defaultEffort: 'high',
    supportedEfforts: ['low', 'medium', 'high', 'xhigh', 'max', 'ultra'],
  ),
  RemoteModelOption(
    id: 'gpt-6.2-astra',
    displayName: 'GPT-6.2-Astra',
    description: '上一代旗舰推理模型，稳定可靠',
    defaultEffort: 'high',
    supportedEfforts: ['low', 'medium', 'high', 'xhigh', 'max', 'ultra'],
  ),
  RemoteModelOption(
    id: 'gpt-6.2-sol',
    displayName: 'GPT-6.2-Sol',
    description: '速度与质量均衡的日常分析模型',
    defaultEffort: 'medium',
    supportedEfforts: ['low', 'medium', 'high', 'xhigh', 'max', 'ultra'],
  ),
  RemoteModelOption(
    id: 'gpt-6.1-terra',
    displayName: 'GPT-6.1 Terra',
    description: '高效通用模型，擅长图表与结构理解',
    defaultEffort: 'medium',
    supportedEfforts: ['low', 'medium', 'high', 'xhigh', 'max', 'ultra'],
  ),
  RemoteModelOption(
    id: 'gpt-6-luna',
    displayName: 'GPT-6-Luna',
    description: '轻量高速模型，适合快速初筛或批量速览',
    defaultEffort: 'medium',
    supportedEfforts: ['low', 'medium', 'high', 'xhigh', 'max'],
  ),
];

@immutable
class RemotePromptPreset {
  const RemotePromptPreset({
    required this.id,
    required this.name,
    this.description = '',
    required this.template,
    this.builtin = false,
  });

  factory RemotePromptPreset.fromJson(Json json) => RemotePromptPreset(
    id: json.str('id').trim(),
    name: json.str('name').trim(),
    description: json.str('description').trim(),
    template: json.str('template'),
    builtin: json.flag('builtin'),
  );

  final String id;
  final String name;
  final String description;
  final String template;
  final bool builtin;

  Json toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'template': template,
    'builtin': builtin,
  };
}

@immutable
class RemoteWorkerInfo {
  const RemoteWorkerInfo({
    required this.workerId,
    required this.name,
    this.hostname = '',
    this.agentKind = 'codex',
    this.codexVersion = '',
    this.models = const [],
    this.defaultModel = kDefaultRemoteModel,
    this.defaultEffort = kDefaultRemoteEffort,
    this.status = 'offline',
    this.currentJobId = '',
    this.online = false,
    this.ageSec = 0,
    this.lastSeenAt,
  });

  factory RemoteWorkerInfo.fromJson(Json json) => RemoteWorkerInfo(
    workerId: json.str('worker_id'),
    name: json.str('name', json.str('worker_id')),
    hostname: json.str('hostname'),
    agentKind: json.str('agent_kind', 'codex'),
    codexVersion: json.str('codex_version'),
    models: json.list('models', RemoteModelOption.fromJson),
    defaultModel: json.str('default_model', kDefaultRemoteModel),
    defaultEffort: json.str('default_effort', kDefaultRemoteEffort),
    status: json.str('status', 'offline'),
    currentJobId: json.str('current_job_id'),
    online: json.flag('online'),
    ageSec: json.number('age_sec'),
    lastSeenAt: json.time('last_seen_at'),
  );

  final String workerId;
  final String name;
  final String hostname;
  final String agentKind;
  final String codexVersion;
  final List<RemoteModelOption> models;
  final String defaultModel;
  final String defaultEffort;
  final String status;
  final String currentJobId;
  final bool online;
  final double ageSec;
  final DateTime? lastSeenAt;

  bool get busy => online && (status == 'busy' || currentJobId.isNotEmpty);

  String get statusLabel => !online
      ? '离线'
      : busy
      ? '执行中'
      : '在线空闲';
}

@immutable
class RemoteAgentConfig {
  const RemoteAgentConfig({
    this.defaultModel = kDefaultRemoteModel,
    this.defaultEffort = kDefaultRemoteEffort,
    this.activePresetId = 'deep_full',
    this.summarySpec = kDefaultRemoteSummarySpec,
    this.promptTemplate = '',
    this.customPresets = const [],
    this.presets = const [],
    this.models = kFallbackRemoteModels,
    this.workers = const [],
    this.updatedAt = '',
  });

  factory RemoteAgentConfig.fromJson(Json json) {
    final rawModels = json.list('models', RemoteModelOption.fromJson);
    return RemoteAgentConfig(
      defaultModel: json.str('default_model', kDefaultRemoteModel),
      defaultEffort: json.str('default_effort', kDefaultRemoteEffort),
      activePresetId: json.str('active_preset_id', 'deep_full'),
      summarySpec: json.str('summary_spec', kDefaultRemoteSummarySpec),
      promptTemplate: json.str('prompt_template'),
      customPresets: json.list('custom_presets', RemotePromptPreset.fromJson),
      presets: json.list('presets', RemotePromptPreset.fromJson),
      models: rawModels.isEmpty ? kFallbackRemoteModels : rawModels,
      workers: json.list('workers', RemoteWorkerInfo.fromJson),
      updatedAt: json.str('updated_at'),
    );
  }

  final String defaultModel;
  final String defaultEffort;
  final String activePresetId;
  final String summarySpec;
  final String promptTemplate;
  final List<RemotePromptPreset> customPresets;
  final List<RemotePromptPreset> presets;
  final List<RemoteModelOption> models;
  final List<RemoteWorkerInfo> workers;
  final String updatedAt;

  RemotePromptPreset? presetById(String id) {
    for (final p in presets) {
      if (p.id == id) {
        return p;
      }
    }
    return presets.isEmpty ? null : presets.first;
  }

  List<String> effortsForModel(String modelId) {
    for (final m in models) {
      if (m.id == modelId && m.supportedEfforts.isNotEmpty) {
        return m.supportedEfforts;
      }
    }
    return kRemoteEffortOrder;
  }

  RemoteAgentConfig copyWith({
    String? defaultModel,
    String? defaultEffort,
    String? activePresetId,
    String? summarySpec,
    String? promptTemplate,
    List<RemotePromptPreset>? customPresets,
    List<RemotePromptPreset>? presets,
    List<RemoteModelOption>? models,
    List<RemoteWorkerInfo>? workers,
    String? updatedAt,
  }) => RemoteAgentConfig(
    defaultModel: defaultModel ?? this.defaultModel,
    defaultEffort: defaultEffort ?? this.defaultEffort,
    activePresetId: activePresetId ?? this.activePresetId,
    summarySpec: summarySpec ?? this.summarySpec,
    promptTemplate: promptTemplate ?? this.promptTemplate,
    customPresets: customPresets ?? this.customPresets,
    presets: presets ?? this.presets,
    models: models ?? this.models,
    workers: workers ?? this.workers,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

enum RemoteJobStatus {
  queued('排队中'),
  running('解析中'),
  done('已完成'),
  failed('失败'),
  canceled('已取消');

  const RemoteJobStatus(this.label);

  final String label;

  bool get isActive => this == queued || this == running;

  static RemoteJobStatus parse(String raw) => switch (raw.trim().toLowerCase()) {
    'queued' => RemoteJobStatus.queued,
    'running' => RemoteJobStatus.running,
    'done' => RemoteJobStatus.done,
    'failed' => RemoteJobStatus.failed,
    'canceled' => RemoteJobStatus.canceled,
    _ => RemoteJobStatus.queued,
  };
}

@immutable
class RemoteAnalysisJob {
  const RemoteAnalysisJob({
    required this.id,
    required this.paperIds,
    this.paperTitles = const [],
    this.mode = 'deep_full',
    this.model = kDefaultRemoteModel,
    this.effort = kDefaultRemoteEffort,
    this.promptTemplate = '',
    this.extraInstructions = '',
    this.summarySpec = '',
    this.renderedPrompt = '',
    this.status = RemoteJobStatus.queued,
    this.cancelRequested = false,
    this.progressPhase = '',
    this.logTail = '',
    this.resultSummary = '',
    this.error = '',
    this.workerId = '',
    this.workerName = '',
    this.requestedBy = '',
    this.codexThreadId = '',
    required this.createdAt,
    this.startedAt,
    this.finishedAt,
    this.updatedAt,
  });

  factory RemoteAnalysisJob.fromJson(Json json) => RemoteAnalysisJob(
    id: json.str('id'),
    paperIds: json.strings('paper_ids'),
    paperTitles: json.strings('paper_titles'),
    mode: json.str('mode', 'deep_full'),
    model: json.str('model', kDefaultRemoteModel),
    effort: json.str('effort', kDefaultRemoteEffort),
    promptTemplate: json.str('prompt_template'),
    extraInstructions: json.str('extra_instructions'),
    summarySpec: json.str('summary_spec'),
    renderedPrompt: json.str('rendered_prompt'),
    status: RemoteJobStatus.parse(json.str('status', 'queued')),
    cancelRequested: json.flag('cancel_requested'),
    progressPhase: json.str('progress_phase'),
    logTail: json.str('log_tail'),
    resultSummary: json.str('result_summary'),
    error: json.str('error'),
    workerId: json.str('worker_id'),
    workerName: json.str('worker_name'),
    requestedBy: json.str('requested_by'),
    codexThreadId: json.str('codex_thread_id'),
    createdAt: json.time('created_at') ?? DateTime.now(),
    startedAt: json.time('started_at'),
    finishedAt: json.time('finished_at'),
    updatedAt: json.time('updated_at'),
  );

  final String id;
  final List<String> paperIds;
  final List<String> paperTitles;
  final String mode;
  final String model;
  final String effort;
  final String promptTemplate;
  final String extraInstructions;
  final String summarySpec;
  final String renderedPrompt;
  final RemoteJobStatus status;
  final bool cancelRequested;
  final String progressPhase;
  final String logTail;
  final String resultSummary;
  final String error;
  final String workerId;
  final String workerName;
  final String requestedBy;
  final String codexThreadId;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final DateTime? updatedAt;

  bool get isActive => status.isActive;

  String get headline {
    if (paperTitles.isEmpty) {
      return paperIds.length == 1
          ? paperIds.first
          : '${paperIds.length} 篇文献批量解析';
    }
    if (paperTitles.length == 1) {
      return paperTitles.first;
    }
    return '${paperTitles.first} 等 ${paperTitles.length} 篇';
  }

  /// Merges fresh metadata from a compact list response while preserving
  /// heavy fields (`logTail`, `renderedPrompt`, etc.) previously loaded for
  /// this job in a detail view.
  RemoteAnalysisJob mergeCompactFrom(RemoteAnalysisJob fresh) =>
      RemoteAnalysisJob(
        id: fresh.id,
        paperIds: fresh.paperIds,
        paperTitles: fresh.paperTitles,
        mode: fresh.mode,
        model: fresh.model,
        effort: fresh.effort,
        promptTemplate: fresh.promptTemplate.isNotEmpty
            ? fresh.promptTemplate
            : promptTemplate,
        extraInstructions: fresh.extraInstructions,
        summarySpec: fresh.summarySpec.isNotEmpty
            ? fresh.summarySpec
            : summarySpec,
        renderedPrompt: fresh.renderedPrompt.isNotEmpty
            ? fresh.renderedPrompt
            : renderedPrompt,
        status: fresh.status,
        cancelRequested: fresh.cancelRequested,
        progressPhase: fresh.progressPhase,
        logTail: fresh.logTail.isNotEmpty ? fresh.logTail : logTail,
        resultSummary: fresh.resultSummary,
        error: fresh.error,
        workerId: fresh.workerId,
        workerName: fresh.workerName,
        requestedBy: fresh.requestedBy,
        codexThreadId: fresh.codexThreadId.isNotEmpty
            ? fresh.codexThreadId
            : codexThreadId,
        createdAt: fresh.createdAt,
        startedAt: fresh.startedAt ?? startedAt,
        finishedAt: fresh.finishedAt ?? finishedAt,
        updatedAt: fresh.updatedAt ?? updatedAt,
      );
}
