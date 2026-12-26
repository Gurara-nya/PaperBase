import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/theme.dart';
import '../../data/agent_view.dart';
import '../../data/backend.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/academic_markdown.dart';
import '../../widgets/ai_quick_bar.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/passages.dart';
import '../../widgets/voice_mic_button.dart';
import '../overview/status_card.dart' show ShareBar;
import '../tools/ai_settings_page.dart' show showAiSetupDialog;
import 'claim_card.dart';

/// Cross-literature AI Q&A and verbatim evidence search workspace on the
/// Knowledge Page (`知识 -> 问答与检索`).
class SearchTab extends ConsumerStatefulWidget {
  const SearchTab({super.key});

  @override
  ConsumerState<SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends ConsumerState<SearchTab> {
  final _controller = TextEditingController();
  final _focus = FocusNode(debugLabel: 'knowledge search');
  Timer? _typing;
  var _kinds = <KnowledgeKind>{};
  var _collections = <String>{};
  SearchResult? _result;
  var _busy = false;
  var _asAgent = false;
  var _run = 0;

  @override
  void initState() {
    super.initState();
    final asked = ref.read(askedProvider);
    if (asked.isNotEmpty) {
      _controller.text = asked;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_submitQuestionAndSearch(autoAskAi: true));
        }
      });
    }
  }

  @override
  void dispose() {
    _typing?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _handleTyping(String text) {
    _typing?.cancel();
    setState(() {});
    _typing = Timer(const Duration(milliseconds: 380), _search);
  }

  Future<SearchResult?> _search() async {
    _typing?.cancel();
    final text = _controller.text.trim();
    final run = ++_run;
    if (text.isEmpty) {
      setState(() {
        _result = null;
        _busy = false;
      });
      return null;
    }
    setState(() => _busy = true);
    final query = SearchQuery(
      text: text,
      mode: ref.read(settingsProvider).searchMode,
      collections: _collections.toList(),
      kinds: _kinds,
    );
    try {
      final result = await ref
          .read(backendProvider)
          .search(query, _within(ref.read(knowledgeProvider)));
      if (mounted && run == _run) {
        setState(() => _result = result);
      }
      return result;
    } on Object catch (error) {
      if (mounted && run == _run) {
        showMessage(
          error is BackendMissing ? error.message : '没有查成：$error',
          level: BannerLevel.warning,
        );
      }
      return null;
    } finally {
      if (mounted && run == _run) {
        setState(() => _busy = false);
      }
    }
  }

  /// Runs evidence retrieval and—when [autoAskAi] is true and an API key is
  /// configured (or [promptKeyIfMissing] is true)—streams a multi-turn
  /// cross-literature AI Q&A answer grounded in the retrieved papers.
  Future<void> _submitQuestionAndSearch({
    required bool autoAskAi,
    bool promptKeyIfMissing = false,
  }) async {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      return;
    }
    final searchRes = await _search();
    if (!mounted || !autoAskAi) {
      return;
    }
    final hasKey = ref.read(aiApiKeyProvider).trim().isNotEmpty;
    if (!hasKey) {
      if (promptKeyIfMissing) {
        await showAiSetupDialog(context, ref);
      }
      return;
    }
    await ref.read(knowledgeQaProvider.notifier).ask(
      text,
      collections: _collections.toList(),
      kinds: _kinds,
      precomputedSearch: searchRes,
    );
  }

  /// What the papers of the chosen collections say, or all of them.
  KnowledgeBase _within(KnowledgeBase base) => _collections.isEmpty
      ? base
      : base.within({
          for (final paper in ref.read(libraryProvider).papers.values)
            if (paper.collections.any(_collections.contains)) paper.id,
        });

  void _ask(String text) {
    _controller.text = text;
    unawaited(_submitQuestionAndSearch(autoAskAi: true));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(askedProvider, (_, asked) {
      if (asked.isNotEmpty) {
        _ask(asked);
      }
    });
    final mode = ref.watch(
      settingsProvider.select((state) => state.searchMode),
    );
    final collections = ref.watch(
      libraryProvider.select((state) => state.collections),
    );
    final qaTurns = ref.watch(knowledgeQaProvider);
    final qaBusy = qaTurns.isNotEmpty && !qaTurns.last.done;
    final result = _result;
    final scheme = context.colorScheme;

    return PageScroll(
      padding: EdgeInsets.fromLTRB(
        20,
        context.contentTopPadding,
        20,
        context.bottomInset + 32,
      ),
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1040),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: SearchField(
                      controller: _controller,
                      focusNode: _focus,
                      height: 48,
                      fill: SurfaceLevel.card.colorOf(scheme),
                      hintText: '向全库提问（回车自动跨文献 AI 解答并标注引用），或检索论断原文…',
                      onChanged: _handleTyping,
                      onSubmitted: () => unawaited(
                        _submitQuestionAndSearch(autoAskAi: true),
                      ),
                    ),
                  ),
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: SurfaceLevel.card.colorOf(scheme),
                      shape: AppShape.all(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: VoiceMicButton(
                        controller: _controller,
                        onTextInserted: () => _handleTyping(_controller.text),
                      ),
                    ),
                  ),
                  FilledButton(
                    onPressed: qaBusy
                        ? () => ref
                              .read(knowledgeQaProvider.notifier)
                              .stopStreaming()
                        : () => unawaited(
                            _submitQuestionAndSearch(
                              autoAskAi: true,
                              promptKeyIfMissing: true,
                            ),
                          ),
                    child: Text(qaBusy ? '停止' : 'AI 问答'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              MotionWrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  SizedBox(
                    key: const ValueKey('mode'),
                    width: 240 * MediaQuery.textScalerOf(context).scale(1),
                    child: SegmentedControl<SearchMode>(
                      segments: [
                        for (final item in SearchMode.values)
                          (item, item.label),
                      ],
                      value: mode,
                      onChanged: (value) {
                        ref
                            .read(settingsProvider.notifier)
                            .change(
                              (state) => state.copyWith(searchMode: value),
                            );
                        unawaited(_search());
                      },
                    ),
                  ),
                  _Picker(
                    key: const ValueKey('kinds'),
                    label: '类型',
                    count: _kinds.length,
                    items: () => [
                      for (final kind in KnowledgeKind.values)
                        PopupMenuItem(
                          label: kind.label,
                          glyph: kindGlyphOf(kind),
                          checked: _kinds.contains(kind),
                          keepsOpen: true,
                          onPressed: () {
                            setState(() => _kinds = _toggled(_kinds, kind));
                            unawaited(_search());
                          },
                        ),
                    ],
                  ),
                  _Picker(
                    key: const ValueKey('collections'),
                    label: '合集',
                    count: _collections.length,
                    items: () => [
                      for (final entry in collections)
                        PopupMenuItem(
                          label: entry.name,
                          checked: _collections.contains(entry.id),
                          keepsOpen: true,
                          onPressed: () {
                            setState(
                              () => _collections = _toggled(
                                _collections,
                                entry.id,
                              ),
                            );
                            unawaited(_search());
                          },
                        ),
                    ],
                  ),
                  const AiQuickBar(
                    key: ValueKey('ai-quick'),
                    target: AiQuickTarget.qa,
                  ),
                  if (qaTurns.isNotEmpty)
                    Chip(
                      key: const ValueKey('clear-qa'),
                      label: '清空对话 (${qaTurns.length})',
                      onPressed: () => ref
                          .read(knowledgeQaProvider.notifier)
                          .clearSession(),
                    ),
                ],
              ),
              const SizedBox(height: 18),

              // Multi-turn Cross-Literature AI Q&A Workspace
              if (qaTurns.isNotEmpty) ...[
                _KnowledgeQaWorkspace(
                  turns: qaTurns,
                  collections: _collections.toList(),
                  kinds: _kinds,
                ),
                const SizedBox(height: 22),
              ],

              SpringSwap(
                lift: 12,
                child: result == null
                    ? (qaTurns.isNotEmpty
                          ? const SizedBox.shrink(key: ValueKey('qa-only'))
                          : _Ideas(key: const ValueKey('ideas'), onAsk: _ask))
                    : _Results(
                        key: const ValueKey('results'),
                        result: result,
                        busy: _busy,
                        asAgent: _asAgent,
                        onAsAgent: (value) => setState(() => _asAgent = value),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Set<T> _toggled<T>(Set<T> set, T value) =>
      set.contains(value) ? ({...set}..remove(value)) : {...set, value};
}

class _KnowledgeQaWorkspace extends ConsumerStatefulWidget {
  const _KnowledgeQaWorkspace({
    required this.turns,
    required this.collections,
    required this.kinds,
  });

  final List<KnowledgeQaTurn> turns;
  final List<String> collections;
  final Set<KnowledgeKind> kinds;

  @override
  ConsumerState<_KnowledgeQaWorkspace> createState() =>
      _KnowledgeQaWorkspaceState();
}

class _KnowledgeQaWorkspaceState extends ConsumerState<_KnowledgeQaWorkspace> {
  final _followCtrl = TextEditingController();
  final _followFocus = FocusNode(debugLabel: 'knowledge-followup');

  @override
  void dispose() {
    _followCtrl.dispose();
    _followFocus.dispose();
    super.dispose();
  }

  void _sendFollowUp() {
    final text = _followCtrl.text.trim();
    final notifier = ref.read(knowledgeQaProvider.notifier);
    if (text.isEmpty || notifier.isBusy) {
      return;
    }
    _followCtrl.clear();
    unawaited(
      notifier.ask(
        text,
        collections: widget.collections,
        kinds: widget.kinds,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final knownPapers = ref.watch(libraryProvider.select((s) => s.papers));
    final busy = widget.turns.isNotEmpty && !widget.turns.last.done;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: [
        for (final turn in widget.turns)
          _KnowledgeQaTurnCard(
            key: ValueKey(turn.id),
            turn: turn,
            knownPapers: knownPapers,
            onRegenerate: () => unawaited(
              ref.read(knowledgeQaProvider.notifier).regenerateTurn(
                turn.id,
                collections: widget.collections,
                kinds: widget.kinds,
              ),
            ),
            onDelete: () =>
                ref.read(knowledgeQaProvider.notifier).removeTurn(turn.id),
          ),

        // Inline multi-turn follow-up bar
        FieldPlate(
          focusNode: _followFocus,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(scheme),
              shape: AppShape.all(18),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 5, 6, 5),
              child: Row(
                spacing: 8,
                children: [
                  GlyphIcon(
                    PaperGlyphs.chat,
                    size: 17,
                    color: scheme.onSurfaceVariant,
                  ),
                  Expanded(
                    child: CallbackShortcuts(
                      bindings: {
                        const SingleActivator(LogicalKeyboardKey.enter):
                            _sendFollowUp,
                      },
                      child: TextField(
                        controller: _followCtrl,
                        focusNode: _followFocus,
                        minLines: 1,
                        maxLines: 3,
                        style: AppTextStyle.subheadline.of(context),
                        decoration: const InputDecoration.collapsed(
                          hintText: '结合上文继续跨文献追问（例如：这些试验的室压和氧化剂通量范围有何差异？）…',
                        ),
                      ),
                    ),
                  ),
                  VoiceMicButton(controller: _followCtrl),
                  FilledButton(
                    onPressed: busy ? null : _sendFollowUp,
                    child: const Text('追问'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _KnowledgeQaTurnCard extends StatefulWidget {
  const _KnowledgeQaTurnCard({
    super.key,
    required this.turn,
    required this.knownPapers,
    required this.onRegenerate,
    required this.onDelete,
  });

  final KnowledgeQaTurn turn;
  final Map<String, Paper> knownPapers;
  final VoidCallback onRegenerate;
  final VoidCallback onDelete;

  @override
  State<_KnowledgeQaTurnCard> createState() => _KnowledgeQaTurnCardState();
}

class _KnowledgeQaTurnCardState extends State<_KnowledgeQaTurnCard> {
  bool _showUncited = false;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final turn = widget.turn;
    final waiting = !turn.done && turn.answer.isEmpty;
    final citedSet = extractCitedIndices(
      turn.answer,
      maxIndex: turn.citations.length,
    );

    final citedSources = [
      for (final c in turn.citations)
        if (citedSet.contains(c.index)) c,
    ];
    final uncitedSources = [
      for (final c in turn.citations)
        if (!citedSet.contains(c.index)) c,
    ];
    // While still streaming before citations settle (or if the model didn't emit brackets yet),
    // show the top 4 retrieved sources immediately so the user always sees grounding papers.
    final primarySources = citedSources.isNotEmpty
        ? citedSources
        : turn.citations.take(4).toList();
    final extraSources = citedSources.isNotEmpty
        ? uncitedSources
        : turn.citations.skip(4).toList();

    return Block(
      radius: 20,
      padding: const EdgeInsets.fromLTRB(18, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          // Question & actions header
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  shape: AppShape.all(10),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: GlyphIcon(
                    AppGlyphs.sparkle,
                    size: 16,
                    color: scheme.primary,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Text(
                      turn.question,
                      style: AppTextStyle.headline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                    Text(
                      [
                        if (turn.modelLabel.isNotEmpty) turn.modelLabel,
                        '检索 ${turn.citations.length} 段跨文献证据',
                        relativeTime(turn.createdAt),
                      ].join(' · '),
                      style: AppTextStyle.caption2
                          .of(context)
                          .toTabular
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (!turn.done)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: SizedBox.square(
                    dimension: 16,
                    child: ActivityIndicator(),
                  ),
                ),
              if (turn.answer.isNotEmpty)
                TextAction(
                  '复制',
                  onPressed: () => unawaited(
                    copyText(
                      '### ${turn.question}\n\n${turn.answer}',
                      message: '已复制 Markdown 问答内容',
                    ),
                  ),
                ),
              if (turn.done) ...[
                TextAction('重新生成', onPressed: widget.onRegenerate),
                TextAction('删除', onPressed: widget.onDelete),
              ],
            ],
          ),

          // Answer body (Rich Markdown + Inline Clickable `[1 · ID]` Badges)
          if (waiting)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                spacing: 10,
                children: [
                  const SizedBox.square(
                    dimension: 16,
                    child: ActivityIndicator(),
                  ),
                  Text(
                    '正在跨文献比对原文证据并生成结构化解答…',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            )
          else if (turn.error.isNotEmpty && turn.answer.isEmpty)
            Text(
              turn.error,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.error),
            )
          else
            AcademicMarkdown(
              data: turn.answer,
              citations: turn.citationMap,
              knownPapers: widget.knownPapers,
              namesPaperInBadge: true,
            ),

          // Interactive Cited Papers & Passages Section
          if (primarySources.isNotEmpty) ...[
            Container(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.35),
            ),
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Text(
                    citedSources.isNotEmpty
                        ? '本回答引用的文献与原文证据（${citedSources.length} 条，点击直达原文页或文献详情）'
                        : '关联文献证据（${primarySources.length} 条）',
                    style: AppTextStyle.caption1
                        .of(context, emphasized: true)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
                if (extraSources.isNotEmpty)
                  TextAction(
                    _showUncited
                        ? '收起其余 ${extraSources.length} 条'
                        : '展开其余 ${extraSources.length} 条',
                    onPressed: () =>
                        setState(() => _showUncited = !_showUncited),
                  ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                for (final c in primarySources)
                  AcademicCitationCard(
                    key: ValueKey('cit-${c.index}'),
                    citation: c,
                    highlighted: citedSet.contains(c.index),
                  ),
                if (_showUncited)
                  for (final c in extraSources)
                    AcademicCitationCard(
                      key: ValueKey('extra-${c.index}'),
                      citation: c,
                      highlighted: false,
                    ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// A chip that opens the choices behind it.
class _Picker extends StatelessWidget {
  const _Picker({
    super.key,
    required this.label,
    required this.count,
    required this.items,
  });

  final String label;
  final int count;
  final List<PopupMenuItem> Function() items;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final ink = count > 0 ? colorScheme.primary : colorScheme.onSurface;
    final style = AppTextStyle.footnote
        .of(context, emphasized: true)
        .toTabular
        .copyWith(color: ink);
    return PopupAnchor(
      popupBuilder: (_) =>
          StatefulBuilder(builder: (context, _) => PopupMenu(items: items())),
      targetBuilder: (open) => PressSurface(
        fill: count > 0
            ? colorScheme.primary.opacity12
            : SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.full,
        onPressed: open,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 9, 10, 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(label, maxLines: 1, style: style),
                  SpringReveal(
                    axis: Axis.horizontal,
                    visible: count > 0,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 5),
                      child: RollingNumber('$count', style: style),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 4),
              GlyphIcon(AppGlyphs.chevronDown, size: 16, color: ink),
            ],
          ),
        ),
      ),
    );
  }
}

/// Before anything is asked: what the library could be asked, and what agents
/// asked of late.
class _Ideas extends ConsumerWidget {
  const _Ideas({super.key, required this.onAsk});

  final ValueChanged<String> onAsk;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final base = ref.watch(knowledgeProvider);
    final calls = ref.watch(callsProvider);
    final asked = <String>{
      for (final call in calls)
        if (call.query.isNotEmpty && call.tool.startsWith('search')) call.query,
    }.take(5).toList();
    final topics = <String>{};
    final (first, other) = (<Claim>[], <Claim>[]);
    for (final claim in base.claims) {
      (topics.add(claim.topic) ? first : other).add(claim);
    }
    return SpringSwap(
      child: base.items.isEmpty
          ? const Padding(
              key: ValueKey('none'),
              padding: EdgeInsets.only(top: 40),
              child: EmptyNote(
                glyph: PaperGlyphs.lightbulb,
                text: '知识库还是空的。论文整理完成后，就能在这里按意思检索，每条结果都带原句和页码',
              ),
            )
          : MotionColumn(
              key: const ValueKey('some'),
              gap: 20,
              children: [
                Stretch(
                  key: const ValueKey('claims'),
                  title: '可以从这些跨文献科学论断问起（点击直接进行 AI 深度问答与取证）',
                  child: MotionColumn(
                    gap: 8,
                    children: [
                      for (final claim in [...first, ...other].take(6))
                        _Idea(
                          key: ValueKey(claim.id),
                          glyph: PaperGlyphs.balance,
                          text: claim.text,
                          onPressed: () => onAsk(claim.text),
                        ),
                    ],
                  ),
                ),
                if (asked.isNotEmpty)
                  Stretch(
                    key: const ValueKey('asked'),
                    title: 'Agent 最近问过',
                    child: MotionColumn(
                      gap: 8,
                      children: [
                        for (final query in asked)
                          _Idea(
                            key: ValueKey(query),
                            glyph: PaperGlyphs.robot,
                            text: query,
                            onPressed: () => onAsk(query),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

class _Idea extends StatelessWidget {
  const _Idea({
    super.key,
    required this.glyph,
    required this.text,
    required this.onPressed,
  });

  final Glyph glyph;
  final String text;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Block(
    radius: 18,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    onPressed: onPressed,
    child: Row(
      spacing: 12,
      children: [
        GlyphIcon(glyph, size: 18, color: context.colorScheme.onSurfaceVariant),
        Expanded(
          child: Text(text, style: AppTextStyle.subheadline.of(context)),
        ),
      ],
    ),
  );
}

class _Results extends ConsumerWidget {
  const _Results({
    super.key,
    required this.result,
    required this.busy,
    required this.asAgent,
    required this.onAsAgent,
  });

  final SearchResult result;
  final bool busy;
  final bool asAgent;
  final ValueChanged<bool> onAsAgent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final papers = ref.watch(libraryProvider.select((state) => state.papers));
    final hits = result.hits;
    final demo = hits.any(
      (hit) => papers[hit.item.passage.paperId]?.demo ?? false,
    );
    final sources = {for (final hit in hits) hit.item.passage.paperId}.length;
    final summary = hits.isEmpty
        ? '库内没有证据'
        : '检索到 ${hits.length} 段原文，来自 $sources 篇论文 · ${result.elapsed.inMilliseconds} 毫秒';
    return AnimatedOpacity(
      duration: context.motionDuration(midDuration),
      opacity: busy ? 0.55 : 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Row(
            spacing: 10,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: SpringSwap(
                    child: Text(
                      summary,
                      key: ValueKey(summary),
                      style: AppTextStyle.footnote
                          .of(context)
                          .toTabular
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ),
              if (demo) const DemoMark(),
              SizedBox(
                width: 236 * MediaQuery.textScalerOf(context).scale(1),
                child: SegmentedControl<bool>(
                  segments: const [(false, '我看到的'), (true, 'Agent 看到的')],
                  value: asAgent,
                  onChanged: onAsAgent,
                ),
              ),
            ],
          ),
          SpringSwap(
            lift: 10,
            child: asAgent
                ? _AgentText(
                    key: const ValueKey('agent'),
                    text: agentJsonOf(result, papers),
                  )
                : MotionColumn(
                    key: const ValueKey('people'),
                    gap: 10,
                    entersAtFirst: true,
                    children: [
                      if (hits.isEmpty && result.claims.isEmpty)
                        const Padding(
                          key: ValueKey('none'),
                          padding: EdgeInsets.only(top: 24),
                          child: EmptyNote(
                            glyph: AppGlyphs.search,
                            text: '论文库里没有找到相关原文。\nAgent 会得到同样的答复，不会拿别的内容来凑。\n可以换个说法，或者先导入相关论文。',
                          ),
                        ),
                      if (result.claims.isNotEmpty)
                        const _Title('相关论断', key: ValueKey('claims')),
                      for (final claim in result.claims)
                        ClaimCard(
                          key: ValueKey('claim ${claim.id}'),
                          claim: claim,
                        ),
                      if (hits.isNotEmpty)
                        const _Title('全部检索到的原文证据', key: ValueKey('hits')),
                      for (final hit in hits)
                        PassageTile(
                          key: ValueKey(hit.item.id),
                          passage: hit.item.passage,
                          note: hit.item.text,
                          matched: hit.matched,
                          level: SurfaceLevel.card,
                          glyph: kindGlyphOf(hit.item.kind),
                          trailing: Tooltip(
                            message:
                                '相关度 ${(hit.score * 100).round()}%，只在这次结果内可比',
                            child: SizedBox(
                              width: 44,
                              child: ShareBar(value: hit.score, height: 4),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
    child: Text(
      text,
      style: AppTextStyle.footnote
          .of(context, emphasized: true)
          .copyWith(color: context.colorScheme.onSurfaceVariant),
    ),
  );
}

class _AgentText extends StatelessWidget {
  const _AgentText({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Block(
      padding: const EdgeInsets.fromLTRB(18, 10, 12, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${AgentTool.searchEvidence.id} 的返回值',
                  style: AppTextStyle.footnote
                      .of(context, emphasized: true)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
              TextAction('复制', onPressed: () => unawaited(copyText(text))),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(text, style: monospaceOf(context)),
        ],
      ),
    );
  }
}
