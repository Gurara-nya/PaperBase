import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/theme.dart';
import '../../data/memo_tools.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/academic_markdown.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/open.dart';
import '../../widgets/plate.dart';
import '../../widgets/split_pane.dart';
import 'memo_actions.dart';
import 'polish_sheet.dart';
import 'source_picker.dart';

class MemoPage extends ConsumerStatefulWidget {
  const MemoPage({super.key, required this.memo, required this.editing});

  final Memo memo;
  final bool editing;

  @override
  ConsumerState<MemoPage> createState() => _MemoPageState();
}

class _MemoPageState extends ConsumerState<MemoPage> {
  late final _title = TextEditingController(text: widget.memo.title);
  late final _body = _BodyController(widget.memo);
  final _bodyFocus = FocusNode(debugLabel: 'notebook body');
  final _pageFocus = FocusNode(debugLabel: 'notebook preview');
  late bool _editing = widget.editing;
  late bool _saved = !widget.memo.isEmpty;
  String? _prior;
  String? _applied;
  String get _id => widget.memo.id;

  @override
  void dispose() {
    _pageFocus.dispose();
    _bodyFocus.dispose();
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  Memo? get _current =>
      ref.read(memoProvider(_id)) ?? (_saved ? null : widget.memo);

  void _put(Memo memo, {bool touch = true}) {
    if (memo.isEmpty && !_saved) return;
    if (memo.isEmpty && widget.memo.isEmpty) {
      _saved = false;
      ref.read(notebookProvider.notifier).remove(memo.id);
      return;
    }
    _saved = true;
    ref.read(notebookProvider.notifier).put(memo, touch: touch);
  }

  void _typed(String _) {
    final memo = _current;
    if (memo == null) return;
    _put(memo.copyWith(title: _title.text, body: _body.text));
  }

  void _replace(Memo memo, TextSelection selection) {
    _body.value = TextEditingValue(text: memo.body, selection: selection);
    _put(memo);
  }

  void _switchMode() {
    _pageFocus.requestFocus();
    setState(() => _editing = !_editing);
    if (_editing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _editing) _bodyFocus.requestFocus();
      });
    }
  }

  Future<void> _insert([MemoSource? source]) async {
    final held = _body.selection;
    final before = _body.text;
    final picked = source ?? await chooseSource(context);
    if (!mounted || picked == null) return;
    final current = _current;
    if (current == null) return;
    final selection = before == current.body
        ? held
        : const TextSelection.collapsed(offset: -1);
    final (memo, next) = insertSources(current, [picked], selection);
    _replace(memo, next);
    if (!_editing) setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing) _bodyFocus.requestFocus();
    });
  }

  Future<void> _remove(MemoSource s) async {
    final approved = await confirm(
      context,
      title: '移除引用 ${s.marker}？',
      message: '同时移除这条笔记中对应的引用编号。原文献和批注会保留。',
      action: '移除',
    );
    if (!mounted || !approved) return;
    final current = _current;
    if (current == null ||
        !current.sources.any(
          (src) => src.number == s.number && src.sameLocation(s),
        )) {
      return;
    }
    final next = current.withoutSource(s.number);
    _replace(next, TextSelection.collapsed(offset: next.body.length));
  }

  Future<void> _polish() async {
    FocusScope.of(context).unfocus();
    final before = _body.text;
    final suggestion = await polishNote(context, ref, before);
    if (!mounted || suggestion == null) return;
    final current = _current;
    if (current == null || current.body != before) {
      showMessage('笔记在润色期间有更新，已保留最新正文', level: BannerLevel.warning);
      return;
    }
    _prior = before;
    _applied = suggestion;
    _replace(
      current.copyWith(body: suggestion),
      TextSelection.collapsed(offset: suggestion.length),
    );
  }

  void _undo() {
    if (!mounted) return;
    final current = _current;
    final previous = _prior;
    if (current == null || previous == null || _applied != current.body) {
      showMessage('正文已更新，未覆盖新内容');
      return;
    }
    _prior = null;
    _applied = null;
    _replace(
      current.copyWith(body: previous),
      TextSelection.collapsed(offset: previous.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = memoProvider(_id);
    ref.listen(provider, (_, next) {
      if (next == null) return;
      if (next.title != _title.text) _title.text = next.title;
      _body.numbers = {for (final s in next.sources) s.number};
      if (next.body != _body.text) {
        _body.value = TextEditingValue(
          text: next.body,
          selection: TextSelection.collapsed(offset: next.body.length),
        );
      }
    });
    final saved = ref.watch(provider);
    final memo = saved ?? widget.memo;
    final gone = _saved && saved == null;
    final actions = !gone
        ? [
            IconButtonData(
              glyph: AppGlyphs.pin,
              tooltip: memo.pinned ? '取消置顶' : '置顶笔记',
              isSelected: memo.pinned,
              onPressed: memo.isEmpty
                  ? null
                  : () {
                      final current = _current;
                      if (current != null) {
                        _put(
                          current.copyWith(pinned: !current.pinned),
                          touch: false,
                        );
                      }
                    },
            ),
            IconButtonData(
              glyph: AppGlyphs.more,
              tooltip: '笔记操作',
              onPressed: null,
              menuItems: () => [
                if (_prior != null && _applied == memo.body)
                  PopupMenuItem(
                    label: '撤销润色',
                    glyph: AppGlyphs.undo,
                    onPressed: _undo,
                  ),
                ...memoMenu(context, ref, memo, close: true),
              ],
            ),
          ]
        : const <IconButtonData>[];
    return CallbackShortcuts(
      bindings: {
        if (!gone) ...{
          controlSingleActivator(LogicalKeyboardKey.keyE): _switchMode,
          controlSingleActivator(LogicalKeyboardKey.keyK): () =>
              unawaited(_insert()),
        },
      },
      child: Focus(
        focusNode: _pageFocus,
        autofocus: !widget.editing,
        child: Scaffold(
          title: '随记',
          iconActions: actions,
          body: Builder(
            builder: (context) {
              if (gone) {
                return const EmptyState(
                  glyph: PaperGlyphs.note,
                  title: '笔记已被移除',
                  clearsBar: true,
                );
              }
              return LayoutBuilder(
                builder: (context, box) {
                  final wide = box.maxWidth >= 880;
                  final split = wide && memo.sources.isNotEmpty;
                  final side = context.listInsets.margin;
                  final sources = _Sources(
                    memo: memo,
                    wide: wide,
                    insert: (s) => unawaited(_insert(s)),
                    remove: (s) => unawaited(_remove(s)),
                  );
                  return SplitPane(
                    open: split,
                    width: 386,
                    minWidth: 320,
                    maxShare: 0.46,
                    page: FloatingStrip(
                      height: 60,
                      strip: Padding(
                        padding: EdgeInsets.symmetric(horizontal: side),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 394),
                            child: _EditorBar(
                              editing: _editing,
                              insert: () => unawaited(_insert()),
                              polish: () => unawaited(_polish()),
                              switchMode: _switchMode,
                            ),
                          ),
                        ),
                      ),
                      body: Builder(
                        builder: (context) => PageScroll(
                          padding: EdgeInsets.fromLTRB(
                            side,
                            context.contentTopPadding + ReadingLayout.tight,
                            side,
                            context.bottomInset + ReadingLayout.bottom,
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.topStart,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 860),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Block(
                                    padding: ReadingLayout.card,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        _MemoMeta(
                                          memo: memo,
                                          saved: saved != null,
                                        ),
                                        const SizedBox(height: 14),
                                        SpringReveal(
                                          visible:
                                              _prior != null &&
                                              _applied == memo.body,
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  '已采用润色建议',
                                                  style: AppTextStyle.footnote
                                                      .of(context)
                                                      .copyWith(
                                                        color: context
                                                            .colorScheme
                                                            .primary,
                                                      ),
                                                ),
                                              ),
                                              TextAction(
                                                '撤销',
                                                onPressed: _undo,
                                              ),
                                            ],
                                          ),
                                        ),
                                        SpringSwap(
                                          lift: 6,
                                          child: _editing
                                              ? _write(context)
                                              : _Preview(
                                                  key: const ValueKey(
                                                    'preview',
                                                  ),
                                                  memo: memo,
                                                ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  SpringReveal(
                                    visible: !wide && memo.sources.isNotEmpty,
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        top: ReadingLayout.section,
                                      ),
                                      child: sources,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    pane: split
                        ? PageScroll(
                            padding: EdgeInsets.fromLTRB(
                              0,
                              0,
                              side,
                              context.bottomInset + ReadingLayout.bottom,
                            ),
                            child: sources,
                          )
                        : null,
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _write(BuildContext context) {
    final scheme = context.colorScheme;
    return Column(
      key: const ValueKey('writing'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('memo-title'),
          maxLines: 3,
          minLines: 1,
          keyboardType: TextInputType.text,
          inputFormatters: [FilteringTextInputFormatter.singleLineFormatter],
          controller: _title,
          onChanged: _typed,
          textInputAction: TextInputAction.next,
          onSubmitted: (_) => _bodyFocus.requestFocus(),
          decoration: const InputDecoration.collapsed(hintText: '标题（选填）'),
          style: AppTextStyle.title2.of(context, emphasized: true),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Container(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        FieldPlate(
          focusNode: _bodyFocus,
          child: SpringSize(
            child: TextField(
              key: const ValueKey('memo-body'),
              focusNode: _bodyFocus,
              controller: _body,
              autofocus: widget.editing && widget.memo.title.isEmpty,
              minLines: 7,
              maxLines: null,
              onChanged: _typed,
              keyboardType: TextInputType.multiline,
              style: AppTextStyle.body.of(context).copyWith(height: 1.65),
              decoration: const InputDecoration.collapsed(
                hintText: '写下想法，或插入一段原文…',
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _BodyController extends TextEditingController {
  _BodyController(Memo memo)
    : numbers = {for (final s in memo.sources) s.number},
      super.fromValue(
        TextEditingValue(
          text: memo.body,
          selection: TextSelection.collapsed(offset: memo.body.length),
        ),
      );
  Set<int> numbers;
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (numbers.isEmpty ||
        (withComposing &&
            value.composing.isValid &&
            !value.composing.isCollapsed)) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final spans = <InlineSpan>[];
    var from = 0;
    for (final m in memoReferences(text)) {
      if (!numbers.contains(int.parse(m[1]!))) continue;
      spans.add(TextSpan(text: text.substring(from, m.start)));
      spans.add(
        TextSpan(
          text: m[0],
          style: TextStyle(
            color: context.colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      from = m.end;
    }
    spans.add(TextSpan(text: text.substring(from)));
    return TextSpan(style: style, children: spans);
  }
}

class _MemoMeta extends ConsumerWidget {
  const _MemoMeta({required this.memo, required this.saved});
  final Memo memo;
  final bool saved;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = AppTextStyle.caption1
        .of(context)
        .toTabular
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    final pending = ref.watch(
      notebookProvider.select((s) => s.pending.containsKey(memo.id)),
    );
    final enabled = ref.watch(
      settingsProvider.select((s) => s.nasEnabled && s.hasNasEndpoint),
    );
    final remote = ref.watch(
      nasSyncProvider.select(
        (s) => (s.remoteStats.containsKey('notebook_seq'), s.lastSyncedAt),
      ),
    );
    final status = !enabled
        ? '本机自动保存'
        : remote.$2 != null && !remote.$1
        ? '本机保存 · NAS 需升级'
        : pending
        ? '等待同步'
        : saved
        ? '已同步'
        : '自动保存';
    return Row(
      spacing: 6,
      children: [
        GlyphIcon(
          PaperGlyphs.note,
          size: 16,
          color: context.colorScheme.primary,
        ),
        Expanded(
          child: Tooltip(
            message: saved ? dateTimeText(memo.updatedAt.toLocal()) : '新建笔记',
            child: SwapText(
              saved ? relativeTime(memo.updatedAt.toLocal()) : '新建笔记',
              style: style,
            ),
          ),
        ),
        Flexible(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: SwapText(
              status,
              style: style,
              alignment: AlignmentDirectional.centerEnd,
            ),
          ),
        ),
      ],
    );
  }
}

class _EditorBar extends StatelessWidget {
  const _EditorBar({
    required this.editing,
    required this.insert,
    required this.polish,
    required this.switchMode,
  });
  final bool editing;
  final VoidCallback insert, polish, switchMode;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    Widget button(
      Glyph glyph,
      String text,
      VoidCallback onTap, {
      bool accent = false,
    }) {
      final ink = accent ? scheme.primary : scheme.onSurface;
      return Expanded(
        child: PressSurface(
          onPressed: onTap,
          fill: accent
              ? scheme.primary.withValues(alpha: 0.10)
              : Colors.transparent,
          shape: AppShape.full,
          childFills: true,
          child: SizedBox(
            height: 40,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 5,
                    children: [
                      SpringSwap(
                        axis: Axis.horizontal,
                        alignment: Alignment.center,
                        child: GlyphIcon(
                          glyph,
                          key: ValueKey(text),
                          size: 16,
                          color: ink,
                        ),
                      ),
                      SwapText(
                        text,
                        style: AppTextStyle.footnote
                            .of(context, emphasized: true)
                            .copyWith(color: ink),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Plate(
      radius: null,
      padding: const EdgeInsets.all(4),
      child: Row(
        children: [
          button(AppGlyphs.link, '插入引用', insert, accent: true),
          button(AppGlyphs.sparkle, 'AI 润色', polish),
          button(
            editing ? AppGlyphs.eye : AppGlyphs.edit,
            editing ? '预览' : '编辑',
            switchMode,
          ),
        ],
      ),
    );
  }
}

class _Preview extends ConsumerWidget {
  const _Preview({super.key, required this.memo});
  final Memo memo;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final papers = ref.watch(libraryProvider.select((lib) => lib.papers));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: ReadingLayout.gap,
      children: [
        if (memo.title.trim().isNotEmpty)
          SelectableText(
            memo.title,
            style: AppTextStyle.title2.of(context, emphasized: true),
          ),
        if (memo.body.trim().isEmpty)
          Text(
            '还没有正文',
            style: AppTextStyle.body
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          )
        else
          AcademicMarkdown(
            data: memo.body,
            baseStyle: AppTextStyle.body.of(context).copyWith(height: 1.65),
            knownPapers: papers,
            citations: {
              for (final s in memo.sources)
                s.number: AcademicCitation(
                  index: s.number,
                  passage: s.passage,
                  paper: papers[s.paperId],
                  customLabel: s.page == null
                      ? s.marker
                      : '[${s.number} · 第 ${s.page} 页]',
                  customTooltip: [
                    s.title,
                    s.caption,
                    s.quote,
                  ].where((t) => t.isNotEmpty).join('\n'),
                ),
            },
            onTapCitation: (citation) => openMemoSource(
              context,
              ref,
              memo.sources.firstWhere((s) => s.number == citation.index),
            ),
          ),
      ],
    );
  }
}

class _Sources extends ConsumerWidget {
  const _Sources({
    required this.memo,
    required this.wide,
    required this.insert,
    required this.remove,
  });
  final Memo memo;
  final bool wide;
  final ValueChanged<MemoSource> insert, remove;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final papers = ref.watch(libraryProvider.select((lib) => lib.papers));
    final marks = ref.watch(libraryProvider.select((lib) => lib.highlights));
    final scheme = context.colorScheme;
    final muted = AppTextStyle.caption1
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: wide ? 64 : 36,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: RollingText(
                '引用来源 · ${memo.sources.length}',
                style: AppTextStyle.footnote
                    .of(context, emphasized: true)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        ),
        MotionColumn(
          gap: ReadingLayout.gap,
          children: [
            for (final s in memo.sources)
              Block(
                key: ValueKey(s.number),
                onPressed: () => openMemoSource(context, ref, s),
                padding: ReadingLayout.row,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            s.marker,
                            style: AppTextStyle.footnote
                                .of(context, emphasized: true)
                                .toTabular
                                .copyWith(color: scheme.primary),
                          ),
                        ),
                        Expanded(
                          child: TextColumn(
                            spacing: 4,
                            children: [
                              Text(
                                s.title,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.subheadline.of(
                                  context,
                                  emphasized: true,
                                ),
                              ),
                              Text(
                                [
                                  if (s.page != null) '第 ${s.page} 页',
                                  s.author,
                                  if (s.year != null) '${s.year}',
                                ].where((t) => t.isNotEmpty).join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: muted,
                              ),
                            ],
                          ),
                        ),
                        PopupAnchor(
                          targetBuilder: (open) => IconButton(
                            tooltip: '引用 ${s.number} 操作',
                            onPressed: open,
                            icon: const GlyphIcon(AppGlyphs.more, size: 18),
                          ),
                          popupBuilder: (_) => PopupMenu(
                            items: [
                              PopupMenuItem(
                                label: '插入编号到正文',
                                glyph: AppGlyphs.link,
                                onPressed: () => insert(s),
                              ),
                              if (papers.containsKey(s.paperId))
                                PopupMenuItem(
                                  label: '文献详情',
                                  glyph: PaperGlyphs.library,
                                  onPressed: () =>
                                      showPaper(context, ref, s.paperId),
                                ),
                              if (s.quote.isNotEmpty)
                                PopupMenuItem(
                                  label: '复制原句',
                                  glyph: AppGlyphs.copy,
                                  onPressed: () => copyText(s.quote),
                                ),
                              PopupMenuItem(
                                label: '移除引用',
                                glyph: AppGlyphs.delete,
                                danger: true,
                                onPressed: () => remove(s),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (s.quote.isNotEmpty)
                      Container(
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(
                              width: 3,
                              color: s.color == null
                                  ? scheme.primary
                                  : highlightColors[s.color! %
                                        highlightColors.length],
                            ),
                          ),
                        ),
                        padding: const EdgeInsets.only(left: 10, right: 4),
                        child: FoldText(
                          s.quote,
                          lines: 4,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(height: 1.55),
                        ),
                      ),
                    if (s.annotation.isNotEmpty)
                      Text('批注 · ${s.annotation}', style: muted),
                    if (!papers.containsKey(s.paperId))
                      Text('文献已移出，已保留引用内容', style: muted)
                    else if (s.highlightId.isNotEmpty &&
                        !marks.any((h) => h.id == s.highlightId))
                      Text('原批注已移除，仍可按原句定位', style: muted)
                    else if (s.page != null && !papers[s.paperId]!.hasFile)
                      Text('缺少 PDF，点此查看题录', style: muted)
                    else
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextAction(
                          s.page == null ? '查看文献' : '回到第 ${s.page} 页',
                          onPressed: () => openMemoSource(context, ref, s),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}
