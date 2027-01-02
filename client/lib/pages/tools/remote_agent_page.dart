import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/agent_workspace.dart';
import '../../data/local_backend.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/remote_analyze_sheet.dart';
import 'tools_page.dart';

/// Cross-device (Android / macOS / Windows) control center for remote Codex
/// paper analysis, live worker status, model & thinking-effort defaults, and
/// customizable four-element prompt presets synced on NAS.
class RemoteAgentPage extends ConsumerStatefulWidget {
  const RemoteAgentPage({super.key});

  static const title = '远程 Agent 解析与提示词';

  @override
  ConsumerState<RemoteAgentPage> createState() => _RemoteAgentPageState();
}

enum _JobFilter {
  all('全部'),
  active('进行中'),
  failed('失败'),
  done('已完成');

  const _JobFilter(this.label);
  final String label;

  bool matches(RemoteAnalysisJob job) => switch (this) {
    _JobFilter.all => true,
    _JobFilter.active => job.isActive,
    _JobFilter.failed => job.status == RemoteJobStatus.failed,
    _JobFilter.done => job.status == RemoteJobStatus.done,
  };
}

class _RemoteAgentPageState extends ConsumerState<RemoteAgentPage> {
  late String _model;
  late String _effort;
  late String _activePresetId;
  late String _summarySpec;
  late String _promptTemplate;
  late List<RemotePromptPreset> _customPresets;
  var _jobFilter = _JobFilter.all;
  var _clearingJobs = false;
  var _dirty = false;
  var _hydratedFromServer = false;

  late final TextEditingController _customModelCtrl;

  @override
  void initState() {
    super.initState();
    final state = ref.read(remoteAgentProvider);
    _loadFromConfig(state.config);
    _customModelCtrl = TextEditingController(text: _model);
    _hydratedFromServer = state.loaded;
    Future.microtask(
      () => ref.read(remoteAgentProvider.notifier).refresh(silent: false),
    );
  }

  void _loadFromConfig(RemoteAgentConfig cfg) {
    _model = cfg.defaultModel;
    _effort = cfg.defaultEffort;
    _activePresetId = cfg.activePresetId;
    _summarySpec = cfg.summarySpec;
    _promptTemplate = cfg.promptTemplate.isNotEmpty
        ? cfg.promptTemplate
        : (cfg.presetById(cfg.activePresetId)?.template ?? '');
    _customPresets = [
      for (final p in cfg.presets)
        if (!p.builtin) p,
    ];
    _dirty = false;
  }

  @override
  void dispose() {
    _customModelCtrl.dispose();
    super.dispose();
  }

  void _markDirty() {
    if (!_dirty) {
      setState(() => _dirty = true);
    }
  }

  Future<void> _saveGlobalConfig() async {
    final chosenModel = _customModelCtrl.text.trim().isEmpty
        ? _model
        : _customModelCtrl.text.trim();
    // If editing an existing custom preset, keep its saved template in sync.
    final syncedCustomPresets = [
      for (final p in _customPresets)
        if (p.id == _activePresetId && _promptTemplate.trim().isNotEmpty)
          RemotePromptPreset(
            id: p.id,
            name: p.name,
            description: p.description,
            template: _promptTemplate.trim(),
            builtin: false,
          )
        else
          p,
    ];
    try {
      final updated = await ref
          .read(remoteAgentProvider.notifier)
          .saveConfig(
            defaultModel: chosenModel,
            defaultEffort: _effort,
            activePresetId: _activePresetId,
            summarySpec: _summarySpec,
            promptTemplate: _promptTemplate,
            customPresets: syncedCustomPresets,
          );
      if (!mounted) {
        return;
      }
      setState(() {
        _loadFromConfig(updated);
        _customModelCtrl.text = _model;
      });
      showMessage('已保存并同步到 NAS，手机与电脑将立即生效', level: BannerLevel.success);
    } on Object catch (e) {
      if (mounted) {
        showMessage('保存失败：$e', level: BannerLevel.error);
      }
    }
  }

  Future<void> _resetDefaults() async {
    final ok = await confirm(
      context,
      title: '恢复默认提示词与参数',
      message: '将把四要素核心概括规范、默认提示词模板、默认模型和思考等级恢复为系统推荐值（已创建的自定义预设也会清空）。',
      action: '恢复默认',
      destructive: true,
    );
    if (!ok) {
      return;
    }
    try {
      final updated = await ref
          .read(remoteAgentProvider.notifier)
          .saveConfig(resetDefaults: true);
      if (!mounted) {
        return;
      }
      setState(() {
        _loadFromConfig(updated);
        _customModelCtrl.text = _model;
      });
      showMessage('已恢复默认推荐提示词与参数', level: BannerLevel.success);
    } on Object catch (e) {
      if (mounted) {
        showMessage('恢复失败：$e', level: BannerLevel.error);
      }
    }
  }

  Future<void> _saveCurrentAsCustomPreset() async {
    final name = await askText(
      context,
      title: '另存为自定义提示词预设',
      label: '预设名称（例如：流体力学深读版）',
      validator: (v) => v == null || v.trim().isEmpty ? '请填写预设名称' : null,
    );
    if (name == null || !mounted) {
      return;
    }
    final cleanName = name.trim();
    final id = 'custom-${DateTime.now().millisecondsSinceEpoch}';
    final preset = RemotePromptPreset(
      id: id,
      name: cleanName,
      description: '由用户自定义的解析提示词预设',
      template: _promptTemplate.trim(),
      builtin: false,
    );
    setState(() {
      _customPresets = [..._customPresets, preset];
      _activePresetId = id;
      _dirty = true;
    });
    await _saveGlobalConfig();
  }

  Future<void> _deleteCustomPreset(RemotePromptPreset preset) async {
    final ok = await confirm(
      context,
      title: '删除自定义预设',
      message: '确定删除「${preset.name}」？',
      action: '删除',
      destructive: true,
    );
    if (!ok) {
      return;
    }
    setState(() {
      _customPresets = [
        for (final p in _customPresets)
          if (p.id != preset.id) p,
      ];
      if (_activePresetId == preset.id) {
        _activePresetId = 'deep_full';
        final fallback = ref
            .read(remoteAgentProvider)
            .config
            .presetById('deep_full');
        if (fallback != null) {
          _promptTemplate = fallback.template;
        }
      }
      _dirty = true;
    });
    await _saveGlobalConfig();
  }

  Future<void> _clearFinishedJobs(int count) async {
    final ok = await confirm(
      context,
      title: '清理已结束的任务记录',
      message: '将清理队列中 $count 条已完成、失败或已取消的任务记录（排队中与解析中的任务不会受影响，已写入数据库的知识完整保留）。',
      action: '清理记录',
      destructive: true,
    );
    if (!ok || !mounted) {
      return;
    }
    setState(() => _clearingJobs = true);
    try {
      final removed = await ref
          .read(remoteAgentProvider.notifier)
          .clearFinishedJobs();
      if (mounted) {
        if (_jobFilter != _JobFilter.all && _jobFilter != _JobFilter.active) {
          setState(() => _jobFilter = _JobFilter.all);
        }
        showMessage('已清理 $removed 条历史任务记录', level: BannerLevel.success);
      }
    } on Object catch (e) {
      if (mounted) {
        showMessage('清理失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _clearingJobs = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final agentState = ref.watch(remoteAgentProvider);
    final library = ref.watch(libraryProvider);
    final backend = ref.watch(backendProvider);
    final scheme = context.colorScheme;

    if (!_hydratedFromServer && agentState.loaded && !_dirty) {
      _hydratedFromServer = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _dirty) {
          return;
        }
        setState(() {
          _loadFromConfig(agentState.config);
          _customModelCtrl.text = _model;
        });
      });
    }

    final nasOk = settings.nasEnabled && settings.hasNasEndpoint;
    final cfg = agentState.config;
    final allPresets = [
      for (final p in cfg.presets)
        if (p.builtin) p,
      ..._customPresets,
    ];
    final selectedPreset = allPresets
        .where((p) => p.id == _activePresetId)
        .firstOrNull;
    final efforts = cfg.effortsForModel(_model);
    final effectiveEffort = efforts.contains(_effort) || efforts.isEmpty
        ? _effort
        : (efforts.contains('high') ? 'high' : efforts.first);
    final finishedJobsCount = agentState.jobs
        .where((j) => !j.isActive)
        .length;
    final visibleJobs = [
      for (final j in agentState.jobs)
        if (_jobFilter.matches(j)) j,
    ];

    final ownKnowledge = backend is LocalBackend
        ? backend.ownKnowledge
        : const KnowledgeBase();
    final pendingPapers = AgentWorkspace.pendingPapersOf(
      library: library,
      ownKnowledge: ownKnowledge,
    );
    final onlineWorkers = agentState.onlineWorkers;

    return Scaffold(
      title: RemoteAgentPage.title,
      titleInset: ReadingLayout.pageStart(context),
      iconActions: [
        if (nasOk)
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: '刷新节点与任务',
            onPressed: () => unawaited(
              ref.read(remoteAgentProvider.notifier).refresh(silent: false),
            ),
          ),
      ],
      body: SectionsView(
        startInset: ReadingLayout.pageStart(context),
        bottom: 32,
        banner: !nasOk
            ? const Padding(
                padding: EdgeInsets.only(bottom: 18),
                child: PageNote(
                  '请先在「工具 → NAS 云同步与缓存」启用 NAS 连接，才可在手机与电脑间同步提示词并远程触发本机 Codex 解析。',
                  mark: Pill(label: '未连 NAS', glyph: AppGlyphs.proxies),
                ),
              )
            : Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: Block(
                  radius: ReadingLayout.cardRadius,
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      Row(
                        spacing: 8,
                        children: [
                          Pill(
                            label: onlineWorkers.isNotEmpty
                                ? '电脑 Codex 在线 (${onlineWorkers.length})'
                                : '电脑执行节点离线',
                            dot: true,
                            fill: onlineWorkers.isNotEmpty
                                ? scheme.successContainer
                                : scheme.warningContainer,
                            foreground: onlineWorkers.isNotEmpty
                                ? scheme.onSuccessContainer
                                : scheme.onWarningContainer,
                          ),
                          if (agentState.hasActiveJobs)
                            Pill(
                              label: '${agentState.activeJobs.length} 个任务进行中',
                              fill: scheme.primaryContainer,
                              foreground: scheme.onPrimaryContainer,
                            ),
                          const Spacer(),
                          if (agentState.loading)
                            const SizedBox.square(
                              dimension: 16,
                              child: ActivityIndicator(),
                            ),
                        ],
                      ),
                      if (agentState.workers.isEmpty)
                        Text(
                          '尚未检测到已注册的电脑执行节点。在安装了 Codex 的 Windows/macOS 电脑上运行 server/install_windows_worker.ps1（或 paperbase_codex_worker.py）即可自动上线接单。',
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        )
                      else
                        for (final w in agentState.workers)
                          Text(
                            '${w.online ? "●" : "○"} ${w.name} · ${w.statusLabel}'
                            '${w.codexVersion.isNotEmpty ? " · ${w.codexVersion}" : ""}'
                            '${w.models.isNotEmpty ? " · ${w.models.length} 个可用模型" : ""}',
                            style: AppTextStyle.footnote.of(context).copyWith(
                              color: w.online
                                  ? scheme.onSurface
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                      if (agentState.error.isNotEmpty)
                        Text(
                          agentState.error,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: scheme.error),
                        ),
                      if (pendingPapers.isNotEmpty)
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: () => unawaited(
                                showRemoteAnalyzeSheet(
                                  context,
                                  ref,
                                  pendingPapers.take(10).toList(),
                                ),
                              ),
                              icon: const GlyphIcon(
                                PaperGlyphs.robot,
                                size: 17,
                              ),
                              label: Text(
                                '批量解析待整理文献（取前 ${pendingPapers.length > 10 ? 10 : pendingPapers.length} / ${pendingPapers.length} 篇）',
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
        children: [
          if (nasOk) ...[
            generateSection(
              title: '默认模型与思考等级（跨设备同步）',
              footer:
                  '模型列表由家里在线的 Codex 节点自动上报，也可以手动输入任意 Codex 模型 ID。保存后手机与电脑共用同一套默认参数。',
              items: [
                SectionRow(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      Text(
                        '默认模型',
                        style: AppTextStyle.footnote.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final m in cfg.models)
                            Chip(
                              label: m.label,
                              selected: _model == m.id,
                              onPressed: () => setState(() {
                                _model = m.id;
                                _customModelCtrl.text = m.id;
                                final sup = cfg.effortsForModel(m.id);
                                if (!sup.contains(_effort) && sup.isNotEmpty) {
                                  _effort = sup.contains(m.defaultEffort)
                                      ? m.defaultEffort
                                      : (sup.contains('high')
                                            ? 'high'
                                            : sup.first);
                                }
                                _dirty = true;
                              }),
                            ),
                        ],
                      ),
                      Block(
                        color: SurfaceLevel.page.colorOf(scheme),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: TextField(
                          controller: _customModelCtrl,
                          style: AppTextStyle.footnote.of(context),
                          decoration: const InputDecoration.collapsed(
                            hintText: '也可直接输入自定义模型 ID，如 gpt-6.3-astra',
                          ),
                          onChanged: (v) => setState(() {
                            _model = v.trim();
                            _dirty = true;
                          }),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '默认思考等级 (Reasoning Effort)',
                        style: AppTextStyle.footnote.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final level in efforts)
                            Chip(
                              label: remoteEffortLabel(level),
                              selected: effectiveEffort == level,
                              onPressed: () => setState(() {
                                _effort = level;
                                _dirty = true;
                              }),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),

            generateSection(
              title: '提示词与「四要素核心概括」规范',
              footer:
                  '支持在手机端直接修改并同步至 NAS；所有远程 Codex 任务与 MCP 初始化指引均会自动读取此处配置。可用变量：{{paper_list}}、{{paper_id}}、{{title}}、{{summary_spec}}、{{extra_instructions}}。',
              items: [
                SectionRow(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '核心概括四要素规范（{{summary_spec}}）',
                              style: AppTextStyle.footnote.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                          ),
                          TextAction(
                            '恢复推荐规范',
                            onPressed: () => setState(() {
                              _summarySpec = kDefaultRemoteSummarySpec;
                              _dirty = true;
                            }),
                          ),
                        ],
                      ),
                      TextArea(
                        value: _summarySpec,
                        minLines: 5,
                        hint: '写明研究目标（为什么）、研究对象（是什么）、方法（怎么做）、效果与结论（怎么样）…',
                        onChanged: (v) {
                          _summarySpec = v;
                          _markDirty();
                        },
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '提示词预设',
                              style: AppTextStyle.footnote.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                          ),
                          TextAction(
                            '另存为自定义预设',
                            onPressed: () =>
                                unawaited(_saveCurrentAsCustomPreset()),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in allPresets)
                            Chip(
                              label: preset.name,
                              selected: _activePresetId == preset.id,
                              onPressed: () => setState(() {
                                _activePresetId = preset.id;
                                _promptTemplate = preset.template;
                                _dirty = true;
                              }),
                              onDeleted: preset.builtin
                                  ? null
                                  : () => unawaited(_deleteCustomPreset(preset)),
                            ),
                        ],
                      ),
                      if (selectedPreset != null &&
                          selectedPreset.description.isNotEmpty)
                        Text(
                          selectedPreset.description,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      Text(
                        '当前发送提示词模板',
                        style: AppTextStyle.footnote.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                      TextArea(
                        value: _promptTemplate,
                        minLines: 8,
                        hint: '编辑发送给 Codex 的主提示词模板…',
                        onChanged: (v) {
                          _promptTemplate = v;
                          _markDirty();
                        },
                      ),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          FilledButton.icon(
                            onPressed: agentState.savingConfig
                                ? null
                                : () => unawaited(_saveGlobalConfig()),
                            icon: agentState.savingConfig
                                ? const SizedBox.square(
                                    dimension: 16,
                                    child: ActivityIndicator(),
                                  )
                                : const GlyphIcon(AppGlyphs.check, size: 17),
                            label: Text(
                              agentState.savingConfig
                                  ? '正在保存到 NAS…'
                                  : _dirty
                                  ? '保存并同步到全设备'
                                  : '保存配置',
                            ),
                          ),
                          OutlinedButton(
                            onPressed: agentState.savingConfig
                                ? null
                                : () => unawaited(_resetDefaults()),
                            child: const Text('恢复全部默认'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),

            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Stretch.section(
                title: '远程解析任务队列（${agentState.jobs.length}）',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 10,
                  children: [
                    if (finishedJobsCount > 0)
                      TextAction(
                        '清理已结束',
                        onPressed: _clearingJobs
                            ? null
                            : () => unawaited(
                                _clearFinishedJobs(finishedJobsCount),
                              ),
                      ),
                    TextAction(
                      '刷新',
                      onPressed: () => unawaited(
                        ref
                            .read(remoteAgentProvider.notifier)
                            .refreshJobsOnly(silent: false),
                      ),
                    ),
                  ],
                ),
                child: agentState.jobs.isEmpty
                    ? const EmptyNote(
                        glyph: PaperGlyphs.robot,
                        text: '还没有远程解析任务。在任意论文详情页或菜单里点「Agent 解析」即可远程触发。',
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 10,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final f in _JobFilter.values)
                                Chip(
                                  label:
                                      '${f.label} (${agentState.jobs.where(f.matches).length})',
                                  selected: _jobFilter == f,
                                  onPressed: () =>
                                      setState(() => _jobFilter = f),
                                ),
                            ],
                          ),
                          if (visibleJobs.isEmpty)
                            EmptyNote(
                              glyph: PaperGlyphs.robot,
                              text: '当前「${_jobFilter.label}」筛选下没有任务记录',
                            )
                          else
                            MotionColumn(
                              gap: 10,
                              children: [
                                for (final job in visibleJobs)
                                  RemoteJobCard(
                                    key: ValueKey(job.id),
                                    job: job,
                                    onTap: () => unawaited(
                                      showRemoteJobDetailSheet(
                                        context,
                                        ref,
                                        job.id,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
