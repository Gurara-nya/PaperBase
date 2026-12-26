import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/theme.dart';
import '../../data/agent_view.dart';
import '../../data/backend.dart';
import '../../data/openai_service.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/ai_quick_bar.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/passages.dart';
import '../../widgets/voice_mic_button.dart';
import '../overview/status_card.dart' show ShareBar;
import 'claim_card.dart';

/// Asks the library and shows what it holds on the matter, the way an agent
/// gets it.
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
      _search();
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

  Future<void> _search() async {
    _typing?.cancel();
    final text = _controller.text.trim();
    final run = ++_run;
    if (text.isEmpty) {
      setState(() {
        _result = null;
        _busy = false;
      });
      return;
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
    } on Object catch (error) {
      if (mounted && run == _run) {
        showMessage(
          error is BackendMissing ? error.message : '没有查成：$error',
          level: BannerLevel.warning,
        );
      }
    } finally {
      if (mounted && run == _run) {
        setState(() => _busy = false);
      }
    }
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
    unawaited(_search());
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
    final result = _result;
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
                      fill: SurfaceLevel.card.colorOf(context.colorScheme),
                      hintText: '问一个问题，或输入一个论断来找支持和反对它的原文',
                      onChanged: _handleTyping,
                      onSubmitted: () => unawaited(_search()),
                    ),
                  ),
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: SurfaceLevel.card.colorOf(context.colorScheme),
                      shape: AppShape.all(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: VoiceMicButton(
                        controller: _controller,
                        onTextInserted: () => _handleTyping(_controller.text),
                      ),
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
                ],
              ),
              const SizedBox(height: 18),
              SpringSwap(
                lift: 12,
                child: result == null
                    ? _Ideas(key: const ValueKey('ideas'), onAsk: _ask)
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
    // One from each of the first subjects, so that they show what is there.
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
                  title: '可以从这些论断问起',
                  child: MotionColumn(
                    gap: 8,
                    children: [
                      for (final claim in [...first, ...other].take(4))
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
    final hasAiKey = ref.watch(
      aiApiKeyProvider.select((k) => k.trim().isNotEmpty),
    );
    final hits = result.hits;
    final demo = hits.any(
      (hit) => papers[hit.item.passage.paperId]?.demo ?? false,
    );
    final sources = {for (final hit in hits) hit.item.passage.paperId}.length;
    final summary = hits.isEmpty
        ? '库内没有证据'
        : '${hits.length} 段原文，来自 $sources 篇论文 · ${result.elapsed.inMilliseconds} 毫秒';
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
                      if (hasAiKey && hits.isNotEmpty)
                        _LibraryAiSynthesisCard(
                          key: ValueKey('ai-syn-${result.query.text}'),
                          question: result.query.text,
                          hits: hits,
                          papers: papers,
                        ),
                      if (result.claims.isNotEmpty)
                        const _Title('相关论断', key: ValueKey('claims')),
                      for (final claim in result.claims)
                        ClaimCard(
                          key: ValueKey('claim ${claim.id}'),
                          claim: claim,
                        ),
                      if (hits.isNotEmpty)
                        const _Title('原文证据', key: ValueKey('hits')),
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

class _LibraryAiSynthesisCard extends ConsumerStatefulWidget {
  const _LibraryAiSynthesisCard({
    super.key,
    required this.question,
    required this.hits,
    required this.papers,
  });

  final String question;
  final List<SearchHit> hits;
  final Map<String, Paper> papers;

  @override
  ConsumerState<_LibraryAiSynthesisCard> createState() =>
      _LibraryAiSynthesisCardState();
}

class _LibraryAiSynthesisCardState
    extends ConsumerState<_LibraryAiSynthesisCard> {
  StreamSubscription<String>? _sub;
  bool _streaming = false;
  String _answer = '';
  String _error = '';

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _synthesize() {
    unawaited(_sub?.cancel());
    final apiKey = ref.read(aiApiKeyProvider).trim();
    if (apiKey.isEmpty) {
      return;
    }
    final settings = ref.read(settingsProvider);
    final endpoint = OpenAiEndpoint.forQa(settings, apiKey);
    final topHits = [
      for (final (idx, h) in widget.hits.take(8).indexed)
        (
          index: idx + 1,
          paper: widget.papers[h.item.passage.paperId],
          item: h.item,
        ),
    ];
    final messages = PaperQaPrompt.buildLibraryMessages(
      question: widget.question,
      hits: topHits,
    );
    final buf = StringBuffer();
    setState(() {
      _streaming = true;
      _answer = '';
      _error = '';
    });
    _sub = ref
        .read(openAiServiceProvider)
        .streamChat(
          endpoint: endpoint,
          thinkingLevel: settings.qaThinkingLevel,
          messages: messages,
        )
        .listen(
          (delta) {
            buf.write(delta);
            if (mounted) {
              setState(() => _answer = buf.toString());
            }
          },
          onError: (Object err) {
            if (mounted) {
              setState(() {
                _streaming = false;
                _error = '$err';
              });
            }
          },
          onDone: () {
            if (mounted) {
              setState(() {
                _streaming = false;
                _answer = buf.toString().trim();
              });
            }
          },
          cancelOnError: true,
        );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final model = ref.watch(
      settingsProvider.select((s) => s.effectiveAiQaModel),
    );
    return Block(
      radius: 18,
      padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Pill(label: 'AI 跨文献综合 · $model', glyph: AppGlyphs.sparkle),
              const AiQuickBar(target: AiQuickTarget.qa),
              if (_streaming)
                const SizedBox.square(
                  dimension: 15,
                  child: ActivityIndicator(),
                ),
              if (_answer.isEmpty && !_streaming)
                FilledButton(
                  onPressed: _synthesize,
                  child: const Text('生成 AI 综合解答'),
                )
              else ...[
                if (_answer.isNotEmpty)
                  TextAction(
                    '复制',
                    onPressed: () =>
                        unawaited(copyText(_answer, message: '综合解答已复制')),
                  ),
                TextAction(
                  _streaming ? '停止' : '重新生成',
                  onPressed: () {
                    if (_streaming) {
                      unawaited(_sub?.cancel());
                      setState(() => _streaming = false);
                    } else {
                      _synthesize();
                    }
                  },
                ),
              ],
            ],
          ),
          if (_error.isNotEmpty)
            Text(
              _error,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colorScheme.error),
            )
          else if (_answer.isNotEmpty)
            SelectableText(
              _answer,
              style: AppTextStyle.subheadline.of(context).copyWith(height: 1.5),
            )
          else if (!_streaming)
            Text(
              '基于下方检索到的 ${widget.hits.take(8).length} 条跨论文原文证据进行归纳与对比，并标注 [1]…[n] 引用来源。',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}
