import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/messages.dart';
import '../app/theme.dart';
import '../model/model.dart';
import '../state/state.dart';
import '../ui/ui.dart';
import 'blocks.dart';
import 'marks.dart';

MarkColors remoteJobColorsOf(ColorScheme scheme, RemoteJobStatus status) =>
    switch (status) {
      RemoteJobStatus.done => (
        fill: scheme.successContainer,
        ink: scheme.onSuccessContainer,
        mark: scheme.success,
      ),
      RemoteJobStatus.failed => (
        fill: scheme.errorContainer,
        ink: scheme.onErrorContainer,
        mark: scheme.error,
      ),
      RemoteJobStatus.canceled => (
        fill: SurfaceLevel.block.colorOf(scheme),
        ink: scheme.onSurfaceVariant,
        mark: scheme.onSurfaceVariant,
      ),
      RemoteJobStatus.running => (
        fill: scheme.primaryContainer,
        ink: scheme.onPrimaryContainer,
        mark: scheme.primary,
      ),
      RemoteJobStatus.queued => (
        fill: scheme.warningContainer,
        ink: scheme.onWarningContainer,
        mark: scheme.warning,
      ),
    };

/// Reusable live status card for one remote Agent analysis job.
class RemoteJobCard extends StatelessWidget {
  const RemoteJobCard({
    super.key,
    required this.job,
    this.onTap,
    this.compact = false,
  });

  final RemoteAnalysisJob job;
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final colors = remoteJobColorsOf(scheme, job.status);
    final meta = [
      job.model,
      remoteEffortShortLabel(job.effort),
      if (job.workerName.isNotEmpty) job.workerName,
      if (job.requestedBy.isNotEmpty) '由 ${job.requestedBy} 发起',
      relativeTime(job.createdAt),
    ].join(' · ');

    return Block(
      radius: ReadingLayout.cardRadius,
      padding: ReadingLayout.row,
      onPressed: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Row(
            spacing: 8,
            children: [
              Pill(
                label: job.status.label,
                dot: true,
                fill: colors.fill,
                foreground: colors.ink,
              ),
              if (job.status == RemoteJobStatus.running)
                const SizedBox.square(
                  dimension: 14,
                  child: ActivityIndicator(),
                ),
              Expanded(
                child: Text(
                  job.headline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
              ),
              const GlyphIcon(AppGlyphs.chevronForward, size: 16),
            ],
          ),
          Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1
                .of(context)
                .toTabular
                .copyWith(color: scheme.onSurfaceVariant),
          ),
          if (job.progressPhase.isNotEmpty || job.error.isNotEmpty)
            Text(
              job.error.isNotEmpty ? job.error : job.progressPhase,
              maxLines: compact ? 2 : 3,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.footnote.of(context).copyWith(
                color: job.error.isNotEmpty
                    ? scheme.error
                    : job.status == RemoteJobStatus.running
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
            ),
          if (!compact &&
              job.status == RemoteJobStatus.done &&
              job.resultSummary.isNotEmpty)
            Text(
              job.resultSummary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

/// Opens the remote Agent dispatch sheet so Android, macOS, and Windows users
/// can choose model, reasoning effort, prompt preset, inject custom
/// instructions, or edit the full prompt before dispatching to the home Codex
/// worker via NAS.
Future<RemoteAnalysisJob?> showRemoteAnalyzeSheet(
  BuildContext context,
  WidgetRef ref,
  List<Paper> papers, {
  String? initialPresetId,
}) async {
  final settings = ref.read(settingsProvider);
  if (!settings.nasEnabled || !settings.hasNasEndpoint) {
    showMessage(
      '请先在「工具 → NAS 云同步与缓存」开启 NAS 同步，才可远程触发电脑 Codex 解析',
      level: BannerLevel.warning,
    );
    return null;
  }
  final targets = [
    for (final p in papers)
      if (!p.demo && p.kind != PaperKind.manuscript) p,
  ];
  if (targets.isEmpty) {
    showMessage('没有可派发解析的真实论文（待审稿件与演示数据不参与解析）', level: BannerLevel.warning);
    return null;
  }
  unawaited(ref.read(remoteAgentProvider.notifier).refresh(silent: true));
  return showSheet<RemoteAnalysisJob>(
    context: context,
    props: const SheetProps(sideMaxWidth: 540),
    builder: (_) =>
        _RemoteAnalyzeSheet(papers: targets, initialPresetId: initialPresetId),
  );
}

class _RemoteAnalyzeSheet extends ConsumerStatefulWidget {
  const _RemoteAnalyzeSheet({required this.papers, this.initialPresetId});

  final List<Paper> papers;
  final String? initialPresetId;

  @override
  ConsumerState<_RemoteAnalyzeSheet> createState() =>
      _RemoteAnalyzeSheetState();
}

class _RemoteAnalyzeSheetState extends ConsumerState<_RemoteAnalyzeSheet> {
  late String _presetId;
  late String _model;
  late String _effort;
  late String _summarySpec;
  late String _promptTemplate;
  var _extraInstructions = '';
  var _showAdvancedPrompt = false;
  var _saveAsGlobalDefault = false;
  var _showCustomModelInput = false;
  var _seededFromRemote = false;
  var _userTouched = false;
  var _promptEdited = false;

  late final TextEditingController _customModelCtrl;

  @override
  void initState() {
    super.initState();
    final agentState = ref.read(remoteAgentProvider);
    _applyConfig(agentState.config, isInitial: true);
    _customModelCtrl = TextEditingController(text: _model);
    _seededFromRemote = agentState.loaded;
  }

  void _applyConfig(RemoteAgentConfig cfg, {bool isInitial = false}) {
    final desiredPreset = (isInitial && widget.initialPresetId != null)
        ? widget.initialPresetId!
        : cfg.activePresetId;
    final matchedPreset = cfg.presetById(desiredPreset);
    _presetId = matchedPreset?.id ?? desiredPreset;
    _model = cfg.defaultModel.isNotEmpty
        ? cfg.defaultModel
        : kDefaultRemoteModel;
    final efforts = cfg.effortsForModel(_model);
    _effort = efforts.contains(cfg.defaultEffort)
        ? cfg.defaultEffort
        : (efforts.contains('high') ? 'high' : efforts.first);
    _summarySpec = cfg.summarySpec.isNotEmpty
        ? cfg.summarySpec
        : kDefaultRemoteSummarySpec;
    _promptTemplate =
        matchedPreset?.template ??
        (cfg.promptTemplate.isNotEmpty ? cfg.promptTemplate : '');
  }

  @override
  void dispose() {
    _customModelCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final notifier = ref.read(remoteAgentProvider.notifier);
    final chosenModel = _showCustomModelInput
        ? _customModelCtrl.text.trim()
        : _model.trim();
    if (chosenModel.isEmpty) {
      showMessage('请选择或填写模型名称', level: BannerLevel.warning);
      return;
    }
    try {
      if (_saveAsGlobalDefault) {
        await notifier.saveConfig(
          defaultModel: chosenModel,
          defaultEffort: _effort,
          activePresetId: _presetId,
          summarySpec: _summarySpec,
          promptTemplate: _promptTemplate,
        );
      }
      final job = await notifier.enqueueJob(
        paperIds: [for (final p in widget.papers) p.id],
        presetId: _presetId,
        model: chosenModel,
        effort: _effort,
        summarySpec: _summarySpec,
        customPrompt: _promptEdited ? _promptTemplate : '',
        extraInstructions: _extraInstructions,
      );
      if (!mounted) {
        return;
      }
      final online = ref.read(remoteAgentProvider).hasOnlineWorker;
      Navigator.of(context).pop(job);
      showMessage(
        online
            ? '已派发给电脑 Codex（$chosenModel · ${remoteEffortShortLabel(_effort)}），正在开始解析'
            : '任务已入队 NAS（电脑离线，开机后将自动由 Codex 执行）',
        level: BannerLevel.success,
      );
    } on Object catch (e) {
      if (mounted) {
        showMessage('派发失败：$e', level: BannerLevel.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final agentState = ref.watch(remoteAgentProvider);
    final cfg = agentState.config;
    if (!_seededFromRemote && agentState.loaded) {
      _seededFromRemote = true;
      if (!_userTouched) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _userTouched) {
            return;
          }
          setState(() {
            _applyConfig(cfg, isInitial: true);
            _customModelCtrl.text = _model;
          });
        });
      }
    }

    final scheme = context.colorScheme;
    final onlineWorkers = agentState.onlineWorkers;
    final presets = cfg.presets;
    final models = cfg.models;
    final efforts = cfg.effortsForModel(_model);
    if (!efforts.contains(_effort) && efforts.isNotEmpty) {
      _effort = efforts.contains('high') ? 'high' : efforts.first;
    }

    return Scaffold(
      title: widget.papers.length == 1
          ? '远程 Agent 解析'
          : '批量远程解析（${widget.papers.length} 篇）',
      body: Builder(
        builder: (context) => SingleChildScrollView(
          controller: sheetScrollController(context),
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding + 4,
            20,
            context.bottomInset + 28,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 18,
            children: [
              // Live worker status banner
              Block(
                color: onlineWorkers.isNotEmpty
                    ? scheme.successContainer
                    : scheme.warningContainer,
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Row(
                  spacing: 10,
                  children: [
                    GlyphIcon(
                      PaperGlyphs.robot,
                      size: 18,
                      color: onlineWorkers.isNotEmpty
                          ? scheme.onSuccessContainer
                          : scheme.onWarningContainer,
                    ),
                    Expanded(
                      child: Text(
                        onlineWorkers.isNotEmpty
                            ? '执行节点在线：${onlineWorkers.first.name}（${onlineWorkers.first.statusLabel}），提交后将立即拉起本机 Codex 解析并回写 NAS。'
                            : '当前电脑 Codex 节点离线：你仍可提交任务，任务会保存在 NAS 队列中，电脑开机后自动接单执行。',
                        style: AppTextStyle.footnote.of(context).copyWith(
                          color: onlineWorkers.isNotEmpty
                              ? scheme.onSuccessContainer
                              : scheme.onWarningContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Target papers summary
              Stretch(
                title: '目标文献（${widget.papers.length} 篇）',
                child: Block(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      for (final p in widget.papers.take(4))
                        Text(
                          '· [${p.id}] ${p.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.footnote.of(context),
                        ),
                      if (widget.papers.length > 4)
                        Text(
                          '…及其他 ${widget.papers.length - 4} 篇',
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
              ),

              // Prompt preset picker
              if (presets.isNotEmpty)
                Stretch(
                  title: '提示词模式',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final preset in presets)
                            Chip(
                              label: preset.name,
                              selected: _presetId == preset.id,
                              onPressed: () => setState(() {
                                _userTouched = true;
                                _promptEdited = false;
                                _presetId = preset.id;
                                _promptTemplate = preset.template;
                              }),
                            ),
                        ],
                      ),
                      if (cfg.presetById(_presetId)?.description case final d?
                          when d.isNotEmpty)
                        Text(
                          d,
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),

              // Model picker
              Stretch(
                title: 'Codex 模型',
                trailing: TextAction(
                  _showCustomModelInput ? '选列表' : '手动填写',
                  onPressed: () => setState(() {
                    _showCustomModelInput = !_showCustomModelInput;
                    if (_showCustomModelInput) {
                      _customModelCtrl.text = _model;
                    }
                  }),
                ),
                child: _showCustomModelInput
                    ? Block(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        child: TextField(
                          controller: _customModelCtrl,
                          style: AppTextStyle.subheadline.of(context),
                          decoration: const InputDecoration.collapsed(
                            hintText: '输入 Codex 模型 ID，如 gpt-6.3-astra',
                          ),
                          onChanged: (v) {
                            _userTouched = true;
                            _model = v.trim();
                          },
                        ),
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final m in models)
                            Chip(
                              label: m.label,
                              selected: _model == m.id,
                              onPressed: () => setState(() {
                                _userTouched = true;
                                _model = m.id;
                                _customModelCtrl.text = m.id;
                                final sup = cfg.effortsForModel(m.id);
                                if (!sup.contains(_effort) && sup.isNotEmpty) {
                                  _effort = sup.contains('high')
                                      ? 'high'
                                      : sup.first;
                                }
                              }),
                            ),
                        ],
                      ),
              ),

              // Reasoning effort picker
              Stretch(
                title: '思考等级 (Reasoning Effort)',
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final level in efforts)
                      Chip(
                        label: remoteEffortLabel(level),
                        selected: _effort == level,
                        onPressed: () => setState(() {
                          _userTouched = true;
                          _effort = level;
                        }),
                      ),
                  ],
                ),
              ),

              // Per-job injected extra instructions (highest priority!)
              Stretch(
                title: '本次注入提示词（可选，最高优先级）',
                child: TextArea(
                  value: _extraInstructions,
                  minLines: 3,
                  hint:
                      '例如：这篇刚换了带完整附录的 PDF，请重点整理误差对比表；核心概括突出它为什么改进传统模型、效果提升多少…',
                  onChanged: (v) {
                    _userTouched = true;
                    _extraInstructions = v;
                  },
                ),
              ),

              // Toggle full prompt & four-element summary spec editor
              Block(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  children: [
                    ListItem.toggle(
                      leading: const GlyphIcon(AppGlyphs.edit),
                      title: const Text('展开修改四要素概括规范与完整提示词'),
                      subtitle: const Text('可在手机端直接精调发给 Codex 的每一句话'),
                      value: _showAdvancedPrompt,
                      onChanged: (v) =>
                          setState(() => _showAdvancedPrompt = v),
                    ),
                    ListItem.toggle(
                      leading: const GlyphIcon(AppGlyphs.sync),
                      title: const Text('将本次模型、思考等级与提示词存为全局默认'),
                      subtitle: const Text('同步到 NAS，后续手机与电脑自动沿用'),
                      value: _saveAsGlobalDefault,
                      onChanged: (v) =>
                          setState(() => _saveAsGlobalDefault = v),
                    ),
                  ],
                ),
              ),

              if (_showAdvancedPrompt) ...[
                Stretch(
                  title: '核心概括四要素规范（{{summary_spec}}）',
                  trailing: TextAction(
                    '恢复默认',
                    onPressed: () => setState(
                      () => _summarySpec = kDefaultRemoteSummarySpec,
                    ),
                  ),
                  child: TextArea(
                    value: _summarySpec,
                    minLines: 5,
                    hint: '写明研究目标、研究对象、研究方法、效果与结论要求…',
                    onChanged: (v) {
                      _userTouched = true;
                      _summarySpec = v;
                    },
                  ),
                ),
                Stretch(
                  title: '完整提示词模板',
                  child: TextArea(
                    value: _promptTemplate,
                    minLines: 8,
                    hint: '支持占位符 {{paper_list}}、{{summary_spec}}、{{extra_instructions}}',
                    onChanged: (v) {
                      _userTouched = true;
                      _promptEdited = true;
                      _promptTemplate = v;
                    },
                  ),
                ),
              ],

              FilledButton.icon(
                style: const ButtonStyle(minimumSize: Size(0, 48)),
                onPressed: agentState.submitting
                    ? null
                    : () => unawaited(_submit()),
                icon: agentState.submitting
                    ? const SizedBox.square(
                        dimension: 18,
                        child: ActivityIndicator(),
                      )
                    : const GlyphIcon(PaperGlyphs.robot, size: 18),
                label: Text(
                  agentState.submitting
                      ? '正在同步 PDF 并派发任务…'
                      : '发起远程 Codex 解析',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Live inspector sheet for a single remote analysis job (logs, rendered
/// prompt, cancel, retry, delete).
Future<void> showRemoteJobDetailSheet(
  BuildContext context,
  WidgetRef ref,
  String jobId,
) {
  unawaited(ref.read(remoteAgentProvider.notifier).refreshJob(jobId));
  return showSheet<void>(
    context: context,
    props: const SheetProps(sideMaxWidth: 560),
    builder: (_) => _RemoteJobDetailSheet(jobId: jobId),
  );
}

class _RemoteJobDetailSheet extends ConsumerStatefulWidget {
  const _RemoteJobDetailSheet({required this.jobId});

  final String jobId;

  @override
  ConsumerState<_RemoteJobDetailSheet> createState() =>
      _RemoteJobDetailSheetState();
}

class _RemoteJobDetailSheetState extends ConsumerState<_RemoteJobDetailSheet> {
  var _showPrompt = false;
  var _busy = false;
  Timer? _logPoll;

  @override
  void initState() {
    super.initState();
    _logPoll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) {
        return;
      }
      final cur = ref.read(remoteAgentProvider).jobById(widget.jobId);
      if (cur != null && cur.isActive) {
        unawaited(ref.read(remoteAgentProvider.notifier).refreshJob(widget.jobId));
      } else {
        _logPoll?.cancel();
        _logPoll = null;
      }
    });
  }

  @override
  void dispose() {
    _logPoll?.cancel();
    super.dispose();
  }

  Future<void> _cancel(RemoteAnalysisJob job) async {
    setState(() => _busy = true);
    try {
      await ref.read(remoteAgentProvider.notifier).cancelJob(job.id);
      if (mounted) {
        showMessage('已发送取消指令', level: BannerLevel.info);
      }
    } on Object catch (e) {
      if (mounted) {
        showMessage('取消失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _retry(RemoteAnalysisJob job) async {
    setState(() => _busy = true);
    try {
      await ref.read(remoteAgentProvider.notifier).retryJob(job.id);
      if (mounted) {
        Navigator.of(context).pop();
        showMessage('已重新入队解析任务', level: BannerLevel.success);
      }
    } on Object catch (e) {
      if (mounted) {
        showMessage('重试失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(RemoteAnalysisJob job) async {
    setState(() => _busy = true);
    try {
      await ref.read(remoteAgentProvider.notifier).deleteJob(job.id);
      if (mounted) {
        Navigator.of(context).pop();
        showMessage('已删除该任务记录');
      }
    } on Object catch (e) {
      if (mounted) {
        showMessage('删除失败：$e', level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = ref.watch(
      remoteAgentProvider.select((s) => s.jobById(widget.jobId)),
    );
    final scheme = context.colorScheme;
    if (job == null) {
      return const Scaffold(
        title: '任务详情',
        body: Center(child: Text('未找到该解析任务')),
      );
    }
    final colors = remoteJobColorsOf(scheme, job.status);

    return Scaffold(
      title: '解析任务详情',
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.sync,
          tooltip: '刷新日志',
          onPressed: () =>
              unawaited(ref.read(remoteAgentProvider.notifier).refreshJob(job.id)),
        ),
      ],
      body: Builder(
        builder: (context) => SingleChildScrollView(
          controller: sheetScrollController(context),
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding + 4,
            20,
            context.bottomInset + 28,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              Block(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Row(
                      spacing: 8,
                      children: [
                        Pill(
                          label: job.status.label,
                          dot: true,
                          fill: colors.fill,
                          foreground: colors.ink,
                        ),
                        if (job.status == RemoteJobStatus.running)
                          const SizedBox.square(
                            dimension: 15,
                            child: ActivityIndicator(),
                          ),
                        const Spacer(),
                        Text(
                          relativeTime(job.createdAt),
                          style: AppTextStyle.caption1
                              .of(context)
                              .toTabular
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                    Text(
                      job.headline,
                      style: AppTextStyle.headline.of(context, emphasized: true),
                    ),
                    Text(
                      '模型：${job.model} · 思考等级：${remoteEffortLabel(job.effort)}'
                      '${job.workerName.isNotEmpty ? " · 节点：${job.workerName}" : ""}'
                      '${job.requestedBy.isNotEmpty ? " · 发起端：${job.requestedBy}" : ""}',
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                    if (job.progressPhase.isNotEmpty)
                      Text(
                        job.progressPhase,
                        style: AppTextStyle.subheadline.of(context).copyWith(
                          color: job.status == RemoteJobStatus.failed
                              ? scheme.error
                              : scheme.primary,
                        ),
                      ),
                    if (job.codexThreadId.isNotEmpty)
                      Text(
                        'Codex 会话 ID：${job.codexThreadId}',
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                  ],
                ),
              ),

              if (job.error.isNotEmpty)
                Stretch(
                  title: '错误信息',
                  child: Block(
                    color: scheme.errorContainer,
                    child: SelectableText(
                      job.error,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.onErrorContainer),
                    ),
                  ),
                ),

              if (job.resultSummary.isNotEmpty)
                Stretch(
                  title: 'Codex 汇报',
                  child: Block(
                    child: SelectableText(
                      job.resultSummary,
                      style: AppTextStyle.subheadline.of(context),
                    ),
                  ),
                ),

              if (job.extraInstructions.isNotEmpty)
                Stretch(
                  title: '本次注入的额外提示词',
                  child: Block(
                    child: SelectableText(
                      job.extraInstructions,
                      style: AppTextStyle.footnote.of(context),
                    ),
                  ),
                ),

              Stretch(
                title: '实时执行日志',
                child: Block(
                  child: SelectableText(
                    job.logTail.trim().isEmpty
                        ? '等待执行节点输出日志…'
                        : job.logTail.trim(),
                    style: monospaceOf(context),
                  ),
                ),
              ),

              if (job.renderedPrompt.isNotEmpty)
                Stretch(
                  title: '实际发送给 Codex 的完整提示词',
                  trailing: TextAction(
                    _showPrompt ? '收起' : '展开查看',
                    onPressed: () => setState(() => _showPrompt = !_showPrompt),
                  ),
                  child: _showPrompt
                      ? Block(
                          child: SelectableText(
                            job.renderedPrompt,
                            style: AppTextStyle.caption1.of(context),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),

              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  if (job.isActive)
                    FilledButton(
                      onPressed: _busy ? null : () => unawaited(_cancel(job)),
                      child: const Text('取消任务'),
                    )
                  else ...[
                    FilledButton(
                      onPressed: _busy ? null : () => unawaited(_retry(job)),
                      child: const Text('重新执行'),
                    ),
                    OutlinedButton(
                      onPressed: _busy ? null : () => unawaited(_delete(job)),
                      child: const Text('删除记录'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
