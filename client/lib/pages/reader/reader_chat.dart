import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/academic_markdown.dart';
import '../../widgets/answer_timeline.dart';
import '../../widgets/ai_quick_bar.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import '../../widgets/passages.dart';
import '../../widgets/voice_mic_button.dart';
import '../notes/memo_actions.dart';
import '../tools/ai_settings_page.dart' show showAiSetupDialog;

const _starters = ['用了什么方法？', '主要结果是什么？', '有哪些局限？', '数据规模有多大？'];

/// Questions to the paper, answered from its own passages.
class ReaderChat extends ConsumerStatefulWidget {
  const ReaderChat({super.key, required this.paper, this.controller});

  final Paper paper;

  /// The open reader holds an unsent question across panel and tab changes.
  final TextEditingController? controller;

  @override
  ConsumerState<ReaderChat> createState() => _ReaderChatState();
}

class _ReaderChatState extends ConsumerState<ReaderChat> {
  late final _local = TextEditingController();
  TextEditingController get _controller => widget.controller ?? _local;
  final _focus = FocusNode(debugLabel: 'chat');
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_focusDraft);
  }

  void _focusDraft() {
    if (_controller.text.isNotEmpty &&
        !_focus.hasFocus &&
        _controller.selection.baseOffset < 0) {
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    widget.controller?.removeListener(_focusDraft);
    if (widget.controller == null) _local.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _send([String? question]) {
    final text = question ?? _controller.text;
    final chat = ref.read(chatProvider(widget.paper.id).notifier);
    if (text.trim().isEmpty || chat.isBusy) {
      return;
    }
    unawaited(chat.ask(text));
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final turns = ref.watch(chatProvider(widget.paper.id));
    final colorScheme = context.colorScheme;
    final busy = turns.isNotEmpty && !turns.last.done;
    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnswerTimeline(
                key: ValueKey(widget.paper.id),
                controller: _scroll,
                active: turns.isNotEmpty,
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(
                    horizontal: ReadingLayout.section,
                    vertical: ReadingLayout.small,
                  ),
                  itemCount: turns.length,
                  itemBuilder: (context, at) {
                    final turn = turns[at];
                    return _Turn(
                      key: ValueKey(turn.id.isEmpty ? at : turn.id),
                      paperId: widget.paper.id,
                      turn: turn,
                    );
                  },
                ),
              ),
              SpringFade(
                visible: turns.isEmpty,
                child: turns.isNotEmpty
                    ? null
                    : _Starters(paper: widget.paper, onAsk: _send),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            ReadingLayout.section,
            6,
            ReadingLayout.section,
            context.bottomInset + ReadingLayout.gap,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              const AiQuickBar(target: AiQuickTarget.qa),
              FieldPlate(
                focusNode: _focus,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: SurfaceLevel.card.colorOf(colorScheme),
                    shape: AppShape.all(ReadingLayout.cardRadius),
                  ),
                  child: Padding(
                    padding: ReadingLayout.input,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      spacing: 4,
                      children: [
                        Expanded(
                          // A single line stands level with the button.
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: math.max(
                                Card.minimumSize.height,
                                Card.tapTargetOf(context).height,
                              ),
                            ),
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              heightFactor: 1,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: SpringSize(
                                  child: CallbackShortcuts(
                                    bindings: {
                                      const SingleActivator(
                                        LogicalKeyboardKey.enter,
                                      ): _send,
                                    },
                                    child: TextField(
                                      controller: _controller,
                                      focusNode: _focus,
                                      minLines: 1,
                                      maxLines: 5,
                                      style: AppTextStyle.subheadline.of(
                                        context,
                                      ),
                                      decoration:
                                          const InputDecoration.collapsed(
                                            hintText: '问这篇论文（支持语音输入）',
                                          ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        VoiceMicButton(controller: _controller),
                        IconButton.filled(
                          tooltip: '提问',
                          onPressed: busy ? null : _send,
                          icon: const GlyphIcon(AppGlyphs.arrowUp, size: 18),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Starters extends ConsumerWidget {
  const _Starters({required this.paper, required this.onAsk});

  final Paper paper;
  final ValueChanged<String> onAsk;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = context.colorScheme.onSurfaceVariant;
    final hasKey = ref.watch(
      aiApiKeyProvider.select((k) => k.trim().isNotEmpty),
    );
    final qaModel = ref.watch(
      settingsProvider.select((s) => s.effectiveAiQaModel),
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 14,
          children: [
            GlyphIcon(PaperGlyphs.chat, size: 28, color: color.opacity60),
            Text(
              hasKey ? '$qaModel 会按需查阅这篇论文。${ref.watch(settingsProvider.select((s)=>s.qaPageImages)) ? "遇到公式和图表时可以查看 PDF 原页。" : "已关闭原图查阅，仅使用文字。"}点击引用可回到原文。' : '回答从这篇论文已整理的知识里挑选，并附上原句。\n填入全局 ChatGPT / OpenAI API Key 后可开启 AI 多轮深度问答。',
              textAlign: TextAlign.center,
              style: AppTextStyle.footnote.of(context).copyWith(color: color),
            ),
            Chip(
              label: hasKey ? 'AI 模型：$qaModel · 设置' : '填写全局 API Key',
              onPressed: () => unawaited(showAiSetupDialog(context, ref)),
            ),
            MotionWrap(
              isCentered: true,
              children: [
                for (final question in _starters)
                  Chip(
                    key: ValueKey(question),
                    label: question,
                    onPressed: () => onAsk(question),
                  ),
              ],
            ),
            if (paper.demo) const DemoMark(),
          ],
        ),
      ),
    );
  }
}

class _Turn extends ConsumerWidget {
  const _Turn({super.key, required this.paperId, required this.turn});

  final String paperId;
  final ChatTurn turn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final paper = ref.watch(paperProvider(paperId));
    final knownPapers = ref.watch(libraryProvider.select((s) => s.papers));
    final waiting = !turn.done && turn.answer.isEmpty;
    final canManage = turn.done && turn.id.isNotEmpty && turn.error.isEmpty;
    final citations = <int, AcademicCitation>{
      for (final (idx, p) in turn.passages.indexed)
        idx + 1: AcademicCitation(index: idx + 1, passage: p, paper: paper),
    };
    final citedSet = extractCitedIndices(
      turn.answer,
      maxIndex: turn.passages.length,
    );
    return ContextMenuRegion(
      menuBuilder: (_) => canManage
          ? [
              PopupMenuItem(
                label: '复制问答',
                glyph: AppGlyphs.copy,
                onPressed: () => unawaited(
                  copyText('Q: ${turn.question}\n\nA: ${turn.answer}'),
                ),
              ),
              PopupMenuItem(
                label: '删除这条问答',
                glyph: AppGlyphs.delete,
                danger: true,
                onPressed: () => ref
                    .read(chatProvider(paperId).notifier)
                    .removeTurn(turn.id),
              ),
            ]
          : const [],
      child: SpringBuilder(
        from: 0,
        value: 1,
        spring: Springs.layout,
        builder: (context, value, child) => Opacity(
          opacity: value.clamp(0, 1),
          child: Transform.translate(
            offset: Offset(0, 18 * (1 - value)),
            child: child,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.only(top: ReadingLayout.gap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: Container(
                  margin: const EdgeInsets.only(left: 40),
                  padding: const EdgeInsets.symmetric(
                    horizontal: ReadingLayout.section,
                    vertical: ReadingLayout.small,
                  ),
                  decoration: ShapeDecoration(
                    color: colorScheme.primary,
                    shape: AppShape.all(ReadingLayout.cardRadius),
                  ),
                  child: SelectionArea(
                    child: Text(
                      turn.question,
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: colorScheme.onPrimary),
                    ),
                  ),
                ),
              ),
              SpringSwap(
                child: waiting
                    ? Padding(
                        key: const ValueKey('waiting'),
                        padding: const EdgeInsets.all(6),
                        child: Row(
                          spacing: 8,
                          children: [
                            const SizedBox.square(
                              dimension: 16,
                              child: ActivityIndicator(),
                            ),
                            Flexible(
                              child: Text(
                                turn.coverage.isNotEmpty
                                    ? turn.coverage
                                    : '在这篇论文里找依据…',
                                style: AppTextStyle.footnote
                                    .of(context)
                                    .copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : MotionColumn(
                        key: const ValueKey('answer'),
                        gap: 8,
                        children: [
                          Padding(
                            key: const ValueKey('text'),
                            padding: EdgeInsets.zero,
                            child: turn.error.isNotEmpty
                                ? SelectableText(
                                    turn.error,
                                    style: AppTextStyle.subheadline
                                        .of(context)
                                        .copyWith(color: colorScheme.error),
                                  )
                                : AcademicMarkdown(
                                    data: turn.answer,
                                    onExcerpt: (excerpt) => addAnswerToMemo(
                                      context,
                                      ref,
                                      excerpt,
                                      question: turn.question,
                                      paper: paper,
                                    ),
                                    citations: citations,
                                    knownPapers: knownPapers,
                                    namesPaperInBadge: false,
                                  ),
                          ),
                          if (turn.passages.isNotEmpty)
                            AnswerDetails(
                              key: const ValueKey('passages'),
                              label: '原文依据 · ${turn.passages.length} 条',
                              child: MotionColumn(
                                gap: 8,
                                children: [
                                  for (final (index, passage)
                                      in turn.passages.indexed)
                                    PassageTile(
                                      key: ValueKey(index),
                                      passage: passage,
                                      note: citedSet.contains(index + 1)
                                          ? '✓ 已引用 [${index + 1}]'
                                          : '参考依据 [${index + 1}]',
                                      namesPaper: false,
                                      level: SurfaceLevel.card,
                                    ),
                                ],
                              ),
                            ),
                          if (turn.done &&
                              (turn.actor.isNotEmpty || turn.createdAt != null))
                            Padding(
                              key: const ValueKey('meta'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      [
                                        if (turn.actor.isNotEmpty) turn.actor,
                                        if (turn.createdAt != null)
                                          relativeTime(turn.createdAt!),
                                      ].join(' · '),
                                      style: AppTextStyle.caption1
                                          .of(context)
                                          .toTabular
                                          .copyWith(
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                  if (turn.error.isEmpty &&
                                      turn.answer.isNotEmpty)
                                    TextAction(
                                      '复制回答',
                                      onPressed: () => unawaited(
                                        copyText(
                                          turn.answer,
                                          message: '已复制 Markdown 回答',
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
