import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/importer.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import 'queue_page.dart';

/// Papers that want a hand, each with the one thing that helps.
class UpkeepPage extends ConsumerWidget {
  const UpkeepPage({super.key});

  Future<void> _joinAll(BuildContext context, WidgetRef ref) async {
    final twins = ref.read(troublesProvider).twins;
    final agreed = await confirm(
      context,
      title: '全部合并',
      message:
          '${twins.length} 篇会并入各自较早的那一篇，标签、笔记和划线都保留。多出来的 PDF 留在文库里，可以到“存储”清理。',
      action: '合并 ${twins.length} 篇',
    );
    if (agreed) {
      joinPapers(ref, [for (final (:paper, original: _) in twins) paper]);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final troubles = ref.watch(troublesProvider);
    return Scaffold(
      title: '整理与查重',
      body: Builder(
        builder: (context) => PageScroll(
          padding: EdgeInsets.fromLTRB(
            context.listInsets.margin,
            context.contentTopPadding + 4,
            context.listInsets.margin,
            context.bottomInset + 28,
          ),
          child: MotionColumn(
            gap: 20,
            children: [
              if (troubles.total == 0)
                const Padding(
                  key: ValueKey('fine'),
                  padding: EdgeInsets.only(top: 48),
                  child: EmptyNote(
                    glyph: AppGlyphs.checkDouble,
                    text: '没有重复、缺题录或打不开的论文',
                  ),
                ),
              if (troubles.twins.isNotEmpty)
                Stretch.section(
                  key: const ValueKey('twins'),
                  title: '疑似重复 ${troubles.twins.length}',
                  trailing: SpringFade(
                    visible: troubles.twins.length > 1,
                    child: TextAction(
                      '全部合并',
                      onPressed: () => unawaited(_joinAll(context, ref)),
                    ),
                  ),
                  child: MotionColumn(
                    gap: 8,
                    children: [
                      for (final (:paper, :original) in troubles.twins.take(
                        mostListed,
                      ))
                        _Twins(
                          key: ValueKey(paper.id),
                          paper: paper,
                          original: original,
                        ),
                      if (troubles.twins.length > mostListed)
                        MoreNote(troubles.twins.length - mostListed),
                    ],
                  ),
                ),
              if (troubles.failed.isNotEmpty)
                _Group(
                  key: const ValueKey('failed'),
                  title: '解析没有成功',
                  papers: troubles.failed,
                  detailOf: (paper) =>
                      paper.stateNote.isEmpty ? '没有说明原因' : paper.stateNote,
                  action: '重试',
                  onAction: (paper) =>
                      ref.read(queueProvider.notifier).redo([paper.id]),
                ),
              if (troubles.nameless.isNotEmpty)
                _Group(
                  key: const ValueKey('nameless'),
                  title: '题录不全',
                  hint: readsFolders
                      ? '从 Zotero、EndNote 等导出 BibTeX 拖进窗口，对得上的论文会自动补全。'
                      : '从 Zotero、EndNote 等导出 BibTeX 再导入，对得上的论文会自动补全。',
                  papers: troubles.nameless,
                  detailOf: (paper) =>
                      '缺${[if (paper.authors.isEmpty) '作者', if (paper.year == null) '年份', if (paper.venue.isEmpty) '出处'].join('、')}',
                  action: '补全',
                  onAction: (paper) => showPaper(context, ref, paper.id),
                ),
              if (troubles.fileless.isNotEmpty)
                _Group(
                  key: const ValueKey('fileless'),
                  title: '只有题录，没有 PDF',
                  hint: readsFolders
                      ? '把 PDF 拖进窗口，对得上的会自动补到这里的题录上。'
                      : '导入它们的 PDF，对得上的会自动补到这里的题录上。',
                  papers: troubles.fileless,
                  detailOf: (paper) => paper.sourceLine,
                  action: '选择 PDF',
                  onAction: (paper) =>
                      unawaited(attachPdf(ref, paper, context: context)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({
    super.key,
    required this.title,
    this.hint = '',
    required this.papers,
    required this.detailOf,
    required this.action,
    required this.onAction,
  });

  final String title;

  /// How to be done with all of them at once.
  final String hint;
  final List<Paper> papers;
  final String Function(Paper paper) detailOf;
  final String action;
  final ValueChanged<Paper> onAction;

  @override
  Widget build(BuildContext context) => Stretch.section(
    title: '$title ${papers.length}',
    child: MotionColumn(
      gap: 8,
      children: [
        if (hint.isNotEmpty)
          Padding(
            key: const ValueKey('hint'),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              hint,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: context.colorScheme.onSurfaceVariant),
            ),
          ),
        for (final paper in papers.take(mostListed))
          PaperLine(
            key: ValueKey(paper.id),
            paper: paper,
            detail: detailOf(paper),
            action: TextAction(action, onPressed: () => onAction(paper)),
          ),
        if (papers.length > mostListed) MoreNote(papers.length - mostListed),
      ],
    ),
  );
}

class _Twins extends ConsumerWidget {
  const _Twins({super.key, required this.paper, required this.original});

  final Paper paper;
  final Paper original;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget side(Paper own, String role) => PaperLine(
      paper: own,
      isNested: true,
      detail: [
        role,
        own.sourceLine,
        own.hasFile ? '${own.pages} 页' : '没有 PDF',
      ].where((part) => part.isNotEmpty).join(' · '),
    );
    return Block(
      padding: const EdgeInsets.all(8),
      radius: ReadingLayout.cardRadius,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          side(original, '较早入库'),
          side(paper, '后来的'),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextAction(
                '不是重复',
                onPressed: () => ref
                    .read(libraryProvider.notifier)
                    .editPaper(
                      paper.id,
                      (own) => own.copyWith(duplicateOf: ''),
                    ),
              ),
              TextAction('合并', onPressed: () => joinPapers(ref, [paper])),
            ],
          ),
        ],
      ),
    );
  }
}
