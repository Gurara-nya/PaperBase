import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/remote_analyze_sheet.dart';

/// Abstract, record, tags and collections of a paper, all of it editable.
class PaperInfo extends ConsumerWidget {
  const PaperInfo({super.key, required this.paper, this.onMerged});

  final Paper paper;

  /// Told the id of the paper that this one went into.
  final ValueChanged<String>? onMerged;

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    String label,
    String value,
    Paper Function(Paper paper, String text) apply, {
    String? Function(String? value)? validator,
  }) async {
    final text = await askText(
      context,
      title: '修改$label',
      label: label,
      value: value,
      validator: validator ?? (_) => null,
    );
    if (text != null) {
      ref
          .read(libraryProvider.notifier)
          .editPaper(paper.id, (own) => apply(own, text.trim()));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(libraryProvider.notifier);
    final collections = ref.watch(
      libraryProvider.select((state) => state.collections),
    );
    final colorScheme = context.colorScheme;
    return MotionColumn(
      gap: 18,
      children: [
        if (paper.duplicateOf.isNotEmpty)
          _Duplicate(
            key: const ValueKey('duplicate'),
            paper: paper,
            onMerged: onMerged,
          ),
        if (paper.stateNote.isNotEmpty || !paper.hasFile)
          Block(
            key: const ValueKey('note'),
            padding: paper.hasFile
                ? const EdgeInsets.all(14)
                : const EdgeInsetsDirectional.fromSTEB(14, 2, 4, 2),
            child: Row(
              spacing: 10,
              children: [
                GlyphIcon(
                  AppGlyphs.info,
                  size: 17,
                  color: colorScheme.onSurfaceVariant,
                ),
                Expanded(
                  child: ChangingText(
                    paper.stateNote.isEmpty ? '只有题录，没有 PDF' : paper.stateNote,
                    maxLines: null,
                    style: AppTextStyle.footnote.of(context),
                  ),
                ),
                if (!paper.hasFile)
                  TextButton(
                    onPressed: () =>
                        unawaited(attachPdf(ref, paper, context: context)),
                    child: const Text('补上 PDF'),
                  ),
              ],
            ),
          ),
        if (paper.summary.isNotEmpty || !paper.demo)
          Stretch(
            key: const ValueKey('summary'),
            title: '核心概括',
            trailing: paper.demo
                ? const DemoMark()
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      if (paper.kind != PaperKind.manuscript)
                        TextAction(
                          paper.summary.isEmpty ? 'Agent 生成' : 'Agent 重写',
                          onPressed: () => unawaited(
                            showRemoteAnalyzeSheet(
                              context,
                              ref,
                              [paper],
                              initialPresetId: paper.summary.isEmpty
                                  ? 'deep_full'
                                  : 'summary_rewrite',
                            ),
                          ),
                        ),
                      TextAction(
                        '编辑',
                        onPressed: () => unawaited(
                          _edit(
                            context,
                            ref,
                            '核心概括',
                            paper.summary,
                            (own, text) => own.copyWith(summary: text),
                          ),
                        ),
                      ),
                    ],
                  ),
            child: Block(
              child: paper.summary.isNotEmpty
                  ? ChangingText(
                      paper.summary,
                      maxLines: null,
                      style: AppTextStyle.subheadline.of(context),
                    )
                  : Text(
                      '尚未生成四要素核心概括（研究目标 / 研究对象 / 研究方法 / 效果与结论）。点击右上角「Agent 生成」或手动编辑。',
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
            ),
          ),
        if (paper.abstract.isNotEmpty)
          Stretch(
            key: const ValueKey('abstract'),
            title: '摘要',
            child: Block(child: FoldText(paper.abstract)),
          ),
        Stretch(
          key: const ValueKey('reading'),
          title: '阅读状态',
          child: SegmentedControl<ReadState>(
            segments: [
              for (final state in ReadState.values) (state, state.label),
            ],
            value: paper.reading,
            onChanged: (state) => setReading(ref, [paper.id], state),
          ),
        ),
        Stretch(
          key: const ValueKey('collections'),
          title: '合集',
          child: MotionWrap(
            children: [
              for (final entry in collections)
                Chip(
                  // A new name comes as a new chip, which fades in for the old.
                  key: ValueKey((entry.id, entry.name)),
                  label: entry.name,
                  selected: paper.collections.contains(entry.id),
                  onPressed: () => notifier.putInCollection(
                    [paper.id],
                    entry.id,
                    !paper.collections.contains(entry.id),
                  ),
                ),
              _AddChip(
                key: const ValueKey('+'),
                label: '新建',
                onPressed: () =>
                    unawaited(newCollection(context, ref, papers: [paper.id])),
              ),
            ],
          ),
        ),
        Stretch(
          key: const ValueKey('tags'),
          title: '标签',
          child: MotionWrap(
            children: [
              for (final tag in paper.tags)
                Chip(
                  key: ValueKey('#$tag'),
                  label: tag,
                  onPressed: () =>
                      browse(ref, (filter) => filter.copyWith(tags: {tag})),
                  onDeleted: () => notifier.setTag([paper.id], tag, false),
                ),
              _AddChip(
                key: const ValueKey('+'),
                label: '添加',
                onPressed: () => unawaited(addTag(context, ref, [paper.id])),
              ),
            ],
          ),
        ),
        Stretch(
          key: const ValueKey('record'),
          title: '题录',
          trailing: TextAction(
            '复制 ${ref.watch(settingsProvider.select((state) => state.citationStyle)).label}',
            onPressed: () => copyCitations(ref, [
              paper,
            ], ref.read(settingsProvider).citationStyle),
          ),
          child: Block(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                FactRow(
                  label: '标题',
                  value: paper.title,
                  maxLines: 3,
                  onPressed: () => _edit(
                    context,
                    ref,
                    '标题',
                    paper.title,
                    (own, text) => own.copyWith(title: text),
                    validator: (value) =>
                        value == null || value.trim().isEmpty ? '标题不能为空' : null,
                  ),
                ),
                FactRow(
                  label: '作者',
                  value: paper.authors.join('、'),
                  maxLines: 3,
                  onPressed: () => _edit(
                    context,
                    ref,
                    '作者',
                    paper.authors.join('; '),
                    (own, text) => own.copyWith(
                      authors: [
                        for (final name in text.split(RegExp('[;；、]')))
                          if (name.trim().isNotEmpty) name.trim(),
                      ],
                    ),
                  ),
                ),
                FactRow(
                  label: '年份',
                  value: paper.year?.toString() ?? '',
                  onPressed: () => _edit(
                    context,
                    ref,
                    '年份',
                    paper.year?.toString() ?? '',
                    (own, text) => text.isEmpty
                        ? own.copyWith(clearYear: true)
                        : own.copyWith(year: int.parse(text)),
                    validator: (value) =>
                        RegExp(r'^\s*(\d{4})?\s*$').hasMatch(value ?? '')
                        ? null
                        : '请填四位年份',
                  ),
                ),
                FactRow(
                  label: '来源',
                  value: paper.venue,
                  maxLines: 2,
                  onPressed: () => _edit(
                    context,
                    ref,
                    '来源',
                    paper.venue,
                    (own, text) => own.copyWith(venue: text),
                  ),
                ),
                PopupAnchor(
                  popupBuilder: (_) => PopupMenu(
                    items: [
                      for (final kind in PaperKind.values)
                        PopupMenuItem(
                          label: kind.label,
                          checked: paper.kind == kind,
                          onPressed: () => notifier.editPaper(
                            paper.id,
                            (own) => own.copyWith(kind: kind),
                          ),
                        ),
                    ],
                  ),
                  targetBuilder: (open) => FactRow(
                    label: '类型',
                    value: paper.kind.label,
                    onPressed: () => open(),
                    trailing: GlyphIcon(
                      AppGlyphs.picker,
                      size: 16,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                FactRow(
                  label: 'DOI',
                  value: paper.doi,
                  onPressed: () => _edit(
                    context,
                    ref,
                    'DOI',
                    paper.doi,
                    (own, text) => own.copyWith(doi: text),
                  ),
                ),
                FactRow(
                  label: 'arXiv',
                  value: paper.arxiv,
                  onPressed: () => _edit(
                    context,
                    ref,
                    'arXiv 编号',
                    paper.arxiv,
                    (own, text) => own.copyWith(arxiv: text),
                  ),
                ),
              ],
            ),
          ),
        ),
        Stretch(
          key: const ValueKey('file'),
          title: '文件',
          child: Block(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                FactRow(
                  label: '原文',
                  value: paper.hasFile
                      ? [
                          if (paper.pages > 0) '${paper.pages} 页',
                          if (paper.bytes > 0) fileSize(paper.bytes),
                          if (paper.linked) '链接到原位置' else '存放在论文库',
                        ].join(' · ')
                      : '',
                  hint: '没有 PDF，点这里补上',
                  trailing: !paper.demo
                      ? Text(
                          paper.hasFile ? '更新 PDF' : '补上',
                          style: AppTextStyle.caption1
                              .of(context, emphasized: true)
                              .copyWith(color: colorScheme.primary),
                        )
                      : null,
                  onPressed: paper.demo
                      ? null
                      : () => unawaited(
                          attachPdf(
                            ref,
                            paper,
                            context: context,
                            replace: paper.hasFile,
                          ),
                        ),
                ),
                FactRow(label: '入库', value: dateTimeText(paper.addedAt)),
                if (paper.openedAt case final time?)
                  FactRow(label: '上次阅读', value: relativeTime(time)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AddChip extends StatelessWidget {
  const _AddChip({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TonalChip(
    label: '＋ $label',
    color: SurfaceLevel.block.colorOf(context.colorScheme),
    foregroundColor: context.colorScheme.onSurfaceVariant,
    onPressed: onPressed,
  );
}

class _Duplicate extends ConsumerWidget {
  const _Duplicate({super.key, required this.paper, required this.onMerged});

  final Paper paper;
  final ValueChanged<String>? onMerged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final original = ref.watch(paperProvider(paper.duplicateOf));
    final colorScheme = context.colorScheme;
    return Block(
      color: colorScheme.warningContainer,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            '疑似重复',
            style: AppTextStyle.subheadline
                .of(context, emphasized: true)
                .copyWith(color: colorScheme.onWarningContainer),
          ),
          ChangingText(
            original == null
                ? '另一篇已不在库中'
                : '和“${original.title}”（${original.sourceLine}）是同一篇工作的两个版本',
            maxLines: null,
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: colorScheme.onWarningContainer),
          ),
          MotionWrap(
            spacing: 4,
            runSpacing: 0,
            children: [
              if (original != null)
                TextButton(
                  key: const ValueKey('other'),
                  onPressed: () => showPaper(context, ref, original.id),
                  child: const Text('看另一篇'),
                ),
              if (original != null)
                TextButton(
                  key: const ValueKey('merge'),
                  onPressed: () {
                    joinPapers(ref, [paper]);
                    onMerged?.call(original.id);
                  },
                  child: const Text('合并过去'),
                ),
              TextButton(
                key: const ValueKey('no'),
                onPressed: () => ref
                    .read(libraryProvider.notifier)
                    .editPaper(
                      paper.id,
                      (own) => own.copyWith(duplicateOf: ''),
                    ),
                child: const Text('不是重复'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
