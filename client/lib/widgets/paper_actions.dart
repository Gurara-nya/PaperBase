import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../app/files.dart';
import '../app/messages.dart';
import '../app/window.dart';
import '../data/backend.dart';
import '../data/citation.dart';
import '../data/pdf_source.dart';
import '../data/settings.dart';
import '../model/model.dart';
import '../state/state.dart';
import '../ui/ui.dart';
import 'open.dart';

/// What can be done with [papers], one or many, wherever they are shown.
List<PopupMenuItem> paperMenuItems(
  BuildContext context,
  WidgetRef ref,
  List<Paper> papers, {
  bool showsRead = true,
  bool showsDetail = true,
}) {
  final library = ref.read(libraryProvider);
  final notifier = ref.read(libraryProvider.notifier);
  final one = papers.length == 1 ? papers.first : null;
  final ids = [for (final paper in papers) paper.id];
  final starred = papers.every((paper) => paper.starred);
  return [
    if (one != null && showsRead)
      PopupMenuItem(
        label: '阅读',
        glyph: PaperGlyphs.openBook,
        onPressed: one.hasFile ? () => readPaper(context, ref, one.id) : null,
      ),
    if (one != null && showsDetail)
      PopupMenuItem(
        label: '在新页面查看详情',
        glyph: AppGlyphs.info,
        onPressed: () => showPaper(context, ref, one.id),
      ),
    PopupMenuItem(
      label: starred ? '取消星标' : '加星标',
      glyph: AppGlyphs.star,
      onPressed: () => notifier.editPapers(
        ids,
        (paper) => paper.copyWith(starred: !starred),
      ),
    ),
    PopupMenuItem(
      label: '阅读状态',
      glyph: PaperGlyphs.bookmark,
      subItems: [
        for (final state in ReadState.values)
          PopupMenuItem(
            label: state.label,
            checked: papers.every((paper) => paper.reading == state),
            onPressed: () => setReading(ref, ids, state),
          ),
      ],
    ),
    PopupMenuItem(
      label: '合集',
      glyph: PaperGlyphs.folder,
      subItems: [
        for (final entry in library.collections)
          PopupMenuItem(
            label: entry.name,
            checked: papers.every(
              (paper) => paper.collections.contains(entry.id),
            ),
            keepsOpen: true,
            onPressed: () => notifier.putInCollection(
              ids,
              entry.id,
              !papers.every(
                (paper) =>
                    ref
                        .read(libraryProvider)
                        .papers[paper.id]
                        ?.collections
                        .contains(entry.id) ??
                    false,
              ),
            ),
          ),
        PopupMenuItem(
          label: '新建合集…',
          glyph: AppGlyphs.add,
          onPressed: () => unawaited(newCollection(context, ref, papers: ids)),
        ),
      ],
    ),
    PopupMenuItem(
      label: '添加标签…',
      glyph: PaperGlyphs.tag,
      onPressed: () => unawaited(addTag(context, ref, ids)),
    ),
    PopupMenuItem(
      label: '复制引用',
      glyph: PaperGlyphs.quote,
      subItems: [
        for (final style in CitationStyle.values)
          PopupMenuItem(
            label: style.label,
            checked: ref.read(settingsProvider).citationStyle == style,
            onPressed: () => copyCitations(ref, papers, style),
          ),
      ],
    ),
    PopupMenuItem(
      label: papers.every((paper) => paper.state == IndexState.ready)
          ? '重新整理'
          : '现在整理',
      glyph: AppGlyphs.sync,
      onPressed: papers.any((paper) => paper.hasFile)
          ? () => processPapers(ref, papers)
          : null,
    ),
    if (one != null && !one.hasFile)
      PopupMenuItem(
        label: '补上 PDF…',
        glyph: AppGlyphs.importFile,
        onPressed: () => unawaited(attachPdf(ref, one)),
      ),
    if (one != null &&
        isDesktop &&
        pdfPathOf(one, ref.read(storeProvider)) != null)
      PopupMenuItem(
        label: '在文件夹中显示',
        glyph: AppGlyphs.openExternal,
        onPressed: () =>
            unawaited(revealFile(pdfPathOf(one, ref.read(storeProvider))!)),
      ),
    if (one != null && (one.doi.isNotEmpty || one.arxiv.isNotEmpty))
      PopupMenuItem(
        label: '打开出版页面',
        glyph: AppGlyphs.link,
        onPressed: () => unawaited(openSource(one)),
      ),
    PopupMenuItem(
      label: one == null ? '移出 ${papers.length} 篇' : '移出论文库',
      glyph: AppGlyphs.delete,
      danger: true,
      onPressed: () => removePapers(ref, ids),
    ),
  ];
}

void setReading(WidgetRef ref, Iterable<String> ids, ReadState state) => ref
    .read(libraryProvider.notifier)
    .editPapers(
      ids,
      (paper) => paper.copyWith(
        reading: state,
        progress: switch (state) {
          ReadState.unread => 0,
          ReadState.read => 1,
          ReadState.reading => paper.progress >= 1 ? 0 : paper.progress,
        },
        lastPage: state == ReadState.unread ? 1 : null,
        lastSpot: state == ReadState.unread ? 0 : null,
      ),
    );

void copyCitations(WidgetRef ref, List<Paper> papers, CitationStyle style) {
  ref
      .read(settingsProvider.notifier)
      .change((state) => state.copyWith(citationStyle: style));
  unawaited(
    copyText(
      style == CitationStyle.bibtex
          ? bibtexFile(papers)
          : [for (final paper in papers) citationOf(paper, style)].join('\n\n'),
      message: papers.length == 1
          ? '已复制 ${style.label} 引用'
          : '已复制 ${papers.length} 条 ${style.label} 引用',
    ),
  );
}

void processPapers(WidgetRef ref, List<Paper> papers) {
  final backend = ref.read(backendProvider);
  final able = papers.where(
    (paper) => paper.hasFile && backend.canIndex(paper),
  );
  if (able.isEmpty) {
    showMessage(
      backend.missing.contains(BackendPart.indexing)
          ? '你导入的论文要等后端接入后才能解析和索引'
          : '请先到“工具 → 模型与题录”配置大模型',
      level: BannerLevel.warning,
    );
    return;
  }
  ref.read(queueProvider.notifier).redo([for (final paper in able) paper.id]);
}

void removePapers(WidgetRef ref, Iterable<String> ids) {
  final gone = ids.toList();
  final notifier = ref.read(libraryProvider.notifier);
  final focus = ref.read(focusedPaperProvider.notifier);
  if (gone.contains(ref.read(focusedPaperProvider))) {
    focus.show(null);
  }
  ref.read(selectionProvider.notifier).clear();
  final before = notifier.removePapers(gone);
  showMessage(
    '已移出 ${gone.length} 篇，点这里撤销',
    onTap: () => notifier.restore(before, gone),
  );
}

void removeCollection(WidgetRef ref, Collection collection) {
  final library = ref.read(libraryProvider.notifier);
  ref
      .read(filterProvider.notifier)
      .change(
        (state) => state.collection == collection.id
            ? state.copyWith(collection: () => null)
            : state,
      );
  final before = library.removeCollection(collection.id);
  showMessage(
    '已删除合集“${collection.name}”，点这里撤销',
    onTap: () => library.restoreCollection(before, collection.id),
  );
}

void removeHighlight(WidgetRef ref, Highlight highlight) {
  final library = ref.read(libraryProvider.notifier);
  library.removeHighlight(highlight.id);
  showMessage(
    highlight.note.isEmpty ? '已删除划线，点这里撤销' : '已删除划线和批注，点这里撤销',
    onTap: () => library.restoreHighlight(highlight),
  );
}

/// Makes one record of each of [papers] and the one it repeats.
void joinPapers(WidgetRef ref, List<Paper> papers) {
  final library = ref.read(libraryProvider.notifier);
  final before = ref.read(libraryProvider);
  final touched = <String>[];
  for (final paper in papers) {
    // Read again each time: what it repeats may itself have been folded into
    // another just now.
    final kept = ref.read(libraryProvider).papers[paper.id]?.duplicateOf ?? '';
    if (!before.papers.containsKey(kept)) {
      continue;
    }
    if (ref.read(focusedPaperProvider) == paper.id) {
      ref.read(focusedPaperProvider.notifier).show(kept);
    }
    library.mergePapers(kept, paper.id);
    touched.addAll([kept, paper.id]);
  }
  showMessage(
    papers.length == 1 ? '已合并，点这里撤销' : '合并了 ${papers.length} 篇，点这里撤销',
    level: BannerLevel.success,
    onTap: () => library.restore(before, touched),
  );
}

Future<void> newCollection(
  BuildContext context,
  WidgetRef ref, {
  List<String> papers = const [],
}) async {
  final notifier = ref.read(libraryProvider.notifier);
  final used = {
    for (final entry in ref.read(libraryProvider).collections) entry.color,
  };
  final name = await askText(context, title: '新建合集', label: '名称');
  if (name == null) {
    return;
  }
  final color = [
    for (var i = 0; i < seedColors.length; i++)
      if (!used.contains(i)) i,
  ].firstOrNull;
  final entry = notifier.addCollection(
    name.trim(),
    color ?? used.length % seedColors.length,
  );
  if (papers.isNotEmpty) {
    notifier.putInCollection(papers, entry.id, true);
  }
}

Future<void> addTag(
  BuildContext context,
  WidgetRef ref,
  Iterable<String> ids,
) async {
  final notifier = ref.read(libraryProvider.notifier);
  final text = await askText(context, title: '添加标签', label: '标签，用逗号分开');
  if (text == null) {
    return;
  }
  for (final tag in text.split(RegExp('[,，、]'))) {
    if (tag.trim().isNotEmpty) {
      notifier.setTag(ids, tag.trim(), true);
    }
  }
}

Future<void> attachPdf(WidgetRef ref, Paper paper) async {
  final notifier = ref.read(libraryProvider.notifier);
  final path = await pickFile('选择这篇论文的 PDF', 'pdf');
  if (path == null) {
    return;
  }
  final problem = await notifier.attachFile(paper.id, path);
  await dropCopies([path]);
  showMessage(
    problem ?? '已补上原文',
    level: problem == null ? BannerLevel.success : BannerLevel.error,
  );
}

/// Opens the system's file manager with [path] picked out.
Future<void> revealFile(String path) async {
  if (Platform.isWindows) {
    await Process.start('explorer.exe', ['/select,', path]);
  } else if (Platform.isMacOS) {
    await Process.start('open', ['-R', path]);
  } else {
    await Process.start('xdg-open', [p.dirname(path)]);
  }
}

Future<void> openFolder(String path) => Platform.isWindows
    ? Process.start('explorer.exe', [path])
    : Process.start(Platform.isMacOS ? 'open' : 'xdg-open', [path]);

Future<void> openSource(Paper paper) => launchUrl(
  paper.doi.isNotEmpty
      ? Uri.https('doi.org', '/${paper.doi}')
      : Uri.https('arxiv.org', '/abs/${paper.arxiv}'),
  mode: LaunchMode.externalApplication,
);
