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
import '../../widgets/answer_timeline.dart';
import '../../widgets/ai_quick_bar.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/passages.dart';
import '../../widgets/voice_mic_button.dart';
import '../overview/status_card.dart' show ShareBar;
import '../notes/memo_actions.dart';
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
  static const _columnWidth = 1040.0;
  final _controller = TextEditingController();
  final _scroll = ScrollController();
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
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _handleTyping(String text) {
    _typing?.cancel();
    // Invalidate pending submissions as soon as the query changes, including
    // the debounce interval before a replacement search starts.
    _run++;
    if (text.trim().isEmpty) {
      unawaited(_search());
      return;
    }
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
    final pending = _search();
    final run = _run;
    final searchRes = await pending;
    if (!mounted || run != _run || !autoAskAi) {
      return;
    }
    final hasKey = ref.read(aiApiKeyProvider).trim().isNotEmpty;
    if (!hasKey) {
      if (promptKeyIfMissing) {
        await showAiSetupDialog(context, ref);
      }
      return;
    }
    await ref
        .read(knowledgeQaProvider.notifier)
        .ask(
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
        if (_scroll.hasClients &&
            _scroll.offset > 0 &&
            ref.read(aiApiKeyProvider).trim().isEmpty) {
          if (context.disableAnimations) {
            _scroll.jumpTo(0);
          } else {
            unawaited(
              _scroll.animateTo(
                0,
                duration: commonDuration,
                curve: Easing.standard,
              ),
            );
          }
        }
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

    final chat = qaTurns.isNotEmpty;
    final searchOnly =
        result != null && !qaTurns.any((t) => t.question == result.query.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Padding(
            // The search strip stays put. Keep text, selection handles and
            // source controls out from underneath it while scrolling.
            padding: EdgeInsets.only(top: context.contentTopPadding),
            child: AnswerTimeline(
              controller: _scroll,
              active: chat,
              maxContentWidth: _columnWidth,
              contentStart: ReadingLayout.pageStart(context),
              contentMargin: context.listInsets.margin,
              child: PageScroll(
                controller: _scroll,
                padding: EdgeInsets.fromLTRB(
                  ReadingLayout.pageStart(context),
                  ReadingLayout.gap,
                  context.listInsets.margin,
                  chat
                      ? ReadingLayout.small
                      : context.bottomInset + ReadingLayout.bottom,
                ),
                child: Align(
                  alignment: AlignmentDirectional.topStart,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: _columnWidth),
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
                                hintText: '检索原文或提问',
                                onChanged: _handleTyping,
                                onSubmitted: () => unawaited(
                                  _submitQuestionAndSearch(autoAskAi: true),
                                ),
                              ),
                            ),
                            SizedBox(
                              height: 48,
                              child: DecoratedBox(
                                decoration: ShapeDecoration(
                                  color: SurfaceLevel.card.colorOf(scheme),
                                  shape: AppShape.full,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  child: VoiceMicButton(
                                    controller: _controller,
                                    onTextInserted: () =>
                                        _handleTyping(_controller.text),
                                  ),
                                ),
                              ),
                            ),
                            FilledButton(
                              style: const ButtonStyle(
                                minimumSize: Size(80, 48),
                                padding: EdgeInsets.symmetric(horizontal: 14),
                              ),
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
                              child: SwapText(
                                qaBusy ? '停止' : 'AI 问答',
                                alignment: Alignment.center,
                              ),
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
                              width:
                                  240 *
                                  MediaQuery.textScalerOf(context).scale(1),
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
                                        (state) =>
                                            state.copyWith(searchMode: value),
                                      );
                                  unawaited(_search());
                                },
                              ),
                            ),
                            Row(
                              key: const ValueKey('filters'),
                              mainAxisSize: MainAxisSize.min,
                              spacing: 8,
                              children: [
                                _Picker(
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
                                          setState(
                                            () =>
                                                _kinds = _toggled(_kinds, kind),
                                          );
                                          unawaited(_search());
                                        },
                                      ),
                                  ],
                                ),
                                _Picker(
                                  label: '合集',
                                  count: _collections.length,
                                  items: () => [
                                    for (final entry in collections)
                                      PopupMenuItem(
                                        label: entry.name,
                                        checked: _collections.contains(
                                          entry.id,
                                        ),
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
                        const SizedBox(height: ReadingLayout.section),

                        // Multi-turn Cross-Literature AI Q&A Workspace
                        SpringReveal(
                          visible: qaTurns.isNotEmpty,
                          child: Padding(
                            padding: EdgeInsets.only(
                              bottom: result == null ? 0 : ReadingLayout.gap,
                            ),
                            child: _KnowledgeQaWorkspace(
                              turns: qaTurns,
                              collections: _collections.toList(),
                              kinds: _kinds,
                            ),
                          ),
                        ),

                        SpringSwap(
                          lift: 12,
                          child: result == null
                              ? (qaTurns.isNotEmpty
                                    ? const SizedBox.shrink(
                                        key: ValueKey('qa-only'),
                                      )
                                    : _Ideas(
                                        key: const ValueKey('ideas'),
                                        onAsk: _ask,
                                      ))
                              : chat && !searchOnly
                              ? AnswerDetails(
                                  key: ValueKey(('search', result.query.text)),
                                  label: '查看检索结果 · ${result.hits.length} 段原文',
                                  child: _Results(
                                    result: result,
                                    busy: _busy,
                                    asAgent: _asAgent,
                                    onAsAgent: (value) =>
                                        setState(() => _asAgent = value),
                                  ),
                                )
                              : _Results(
                                  key: const ValueKey('results'),
                                  result: result,
                                  busy: _busy,
                                  asAgent: _asAgent,
                                  onAsAgent: (value) =>
                                      setState(() => _asAgent = value),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        SpringReveal(
          visible: chat,
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              ReadingLayout.pageStart(context),
              6,
              context.listInsets.margin,
              context.bottomInset + ReadingLayout.gap,
            ),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _columnWidth),
                child: _FollowUp(
                  busy: qaBusy,
                  collections: _collections.toList(),
                  kinds: _kinds,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  static Set<T> _toggled<T>(Set<T> set, T value) =>
      set.contains(value) ? ({...set}..remove(value)) : {...set, value};
}

class _KnowledgeQaWorkspace extends ConsumerWidget {
  const _KnowledgeQaWorkspace({
    required this.turns,
    required this.collections,
    required this.kinds,
  });

  final List<KnowledgeQaTurn> turns;
  final List<String> collections;
  final Set<KnowledgeKind> kinds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final knownPapers = ref.watch(libraryProvider.select((s) => s.papers));
    return MotionColumn(
      gap: ReadingLayout.gap,
      children: [
        for (final turn in turns)
          _KnowledgeQaTurnCard(
            key: ValueKey(turn.id),
            turn: turn,
            knownPapers: knownPapers,
            onRegenerate: () => unawaited(
              ref
                  .read(knowledgeQaProvider.notifier)
                  .regenerateTurn(
                    turn.id,
                    collections: collections,
                    kinds: kinds,
                  ),
            ),
            onDelete: () =>
                ref.read(knowledgeQaProvider.notifier).removeTurn(turn.id),
          ),
      ],
    );
  }
}

class _FollowUp extends ConsumerStatefulWidget {
  const _FollowUp({
    required this.busy,
    required this.collections,
    required this.kinds,
  });
  final bool busy;
  final List<String> collections;
  final Set<KnowledgeKind> kinds;
  @override
  ConsumerState<_FollowUp> createState() => _FollowUpState();
}

class _FollowUpState extends ConsumerState<_FollowUp> {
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
      notifier.ask(text, collections: widget.collections, kinds: widget.kinds),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return FieldPlate(
      key: const ValueKey('follow-up'),
      focusNode: _followFocus,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(scheme),
          shape: AppShape.all(ReadingLayout.cardRadius),
        ),
        child: Padding(
          padding: ReadingLayout.input,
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
                      hintText: '继续追问',
                    ),
                  ),
                ),
              ),
              VoiceMicButton(controller: _followCtrl),
              FilledButton(
                onPressed: widget.busy
                    ? () =>
                          ref.read(knowledgeQaProvider.notifier).stopStreaming()
                    : _sendFollowUp,
                child: SwapText(
                  widget.busy ? '停止' : '追问',
                  alignment: Alignment.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KnowledgeQaTurnCard extends ConsumerStatefulWidget {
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
  ConsumerState<_KnowledgeQaTurnCard> createState() =>
      _KnowledgeQaTurnCardState();
}

class _KnowledgeQaTurnCardState extends ConsumerState<_KnowledgeQaTurnCard> {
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
      padding: ReadingLayout.card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          // Keep actions on the metadata line so the question has the full
          // card width, including while an answer starts streaming.
          Row(
            spacing: 6,
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  shape: AppShape.all(ReadingLayout.smallRadius),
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
                    if (turn.modelLabel.isNotEmpty)
                      ChangingText(
                        turn.modelLabel,
                        style: AppTextStyle.footnote.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                    ChangingText(
                      '${turn.citations.length} ${turn.citations.any((c)=>c.passage.quote.isEmpty)?"条依据":"段原文"} · ${relativeTime(turn.createdAt)}',
                      style: AppTextStyle.caption2
                          .of(context)
                          .toTabular
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              SpringReveal(
                axis: Axis.horizontal,
                alignment: AlignmentDirectional.centerEnd,
                visible: turn.answer.isNotEmpty,
                child: IconButton(
                  tooltip: '复制问答',
                  icon: const GlyphIcon(AppGlyphs.copy, size: 17),
                  onPressed: () => unawaited(
                    copyText(
                      '### ${turn.question}\n\n${turn.answer}',
                      message: '已复制 Markdown 问答内容',
                    ),
                  ),
                ),
              ),
              SizedBox.square(
                dimension: 40,
                child: SpringSwap(
                  resizes: false,
                  alignment: Alignment.center,
                  child: !turn.done
                      ? const Center(
                          key: ValueKey('busy'),
                          child: SizedBox.square(
                            dimension: 16,
                            child: ActivityIndicator(),
                          ),
                        )
                      : PopupAnchor(
                          key: const ValueKey('actions'),
                          popupBuilder: (_) => PopupMenu(
                            items: [
                              PopupMenuItem(
                                label: '重新生成',
                                glyph: AppGlyphs.refresh,
                                onPressed: widget.onRegenerate,
                              ),
                              PopupMenuItem(
                                label: '删除这条问答',
                                glyph: AppGlyphs.delete,
                                danger: true,
                                onPressed: widget.onDelete,
                              ),
                            ],
                          ),
                          targetBuilder: (open) => IconButton(
                            tooltip: '问答操作',
                            onPressed: open,
                            icon: const GlyphIcon(AppGlyphs.more, size: 18),
                          ),
                        ),
                ),
              ),
            ],
          ),

          SelectionArea(
            child: Text(
              turn.question,
              style: AppTextStyle.headline.of(context, emphasized: true),
            ),
          ),
          // Answer body (Rich Markdown + Inline Clickable `[1 · ID]` Badges)
          if (waiting)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '正在比对文献中的原文证据…',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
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
              onExcerpt: (excerpt) => addAnswerToMemo(
                context,
                ref,
                excerpt,
                question: turn.question,
              ),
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
            AnswerDetails(
              label: citedSources.isNotEmpty
                  ? '已引用 ${citedSources.length} 条原文'
                  : '关联原文 ${turn.citations.length} 条',
              child: MotionColumn(
                gap: 8,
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
                        key: ValueKey('cit-${c.index}'),
                        citation: c,
                        highlighted: false,
                      ),
                  if (extraSources.isNotEmpty)
                    TextAction(
                      _showUncited
                          ? '收起其余 ${extraSources.length} 条'
                          : '展开其余 ${extraSources.length} 条',
                      key: const ValueKey('more-sources'),
                      onPressed: () =>
                          setState(() => _showUncited = !_showUncited),
                    ),
                ],
              ),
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
                  title: '从这些论断开始查证',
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
    padding: ReadingLayout.row,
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
        : '$sources 篇论文 · ${hits.length} 段原文 · ${result.elapsed.inMilliseconds} 毫秒';
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return AnimatedOpacity(
      duration: context.motionDuration(midDuration),
      opacity: busy ? 0.55 : 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          LayoutBuilder(
            builder: (context, box) {
              final stacked = box.maxWidth < 530 * scale;
              return MotionFlow(
                structure: stacked,
                items: [
                  FlowItem(
                    key: 'summary',
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(start: 4),
                      child: Row(
                        spacing: 6,
                        children: [
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: AlignmentDirectional.centerStart,
                              child: SwapText(
                                summary,
                                style: AppTextStyle.footnote
                                    .of(context)
                                    .toTabular
                                    .copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                          ),
                          SpringReveal(
                            axis: Axis.horizontal,
                            visible: demo,
                            child: const DemoMark(),
                          ),
                        ],
                      ),
                    ),
                  ),
                  FlowItem(
                    key: 'perspective',
                    child: SegmentedControl<bool>(
                      segments: const [(false, '我看到的'), (true, 'Agent 看到的')],
                      value: asAgent,
                      onChanged: onAsAgent,
                    ),
                  ),
                ],
                layout: (width) {
                  const height = viewSwitcherHeight;
                  final selector = stacked ? width : 236 * scale;
                  final top = stacked ? 24 * scale + 8 : 0.0;
                  return (
                    height: top + height,
                    rects: [
                      Rect.fromLTWH(
                        0,
                        0,
                        stacked ? width : width - selector - 10,
                        stacked ? top - 8 : height,
                      ),
                      Rect.fromLTWH(width - selector, top, selector, height),
                    ],
                  );
                },
              );
            },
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
      padding: ReadingLayout.card,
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
