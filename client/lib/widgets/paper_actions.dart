import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../app/files.dart';
import '../app/messages.dart';
import '../app/platform_bridge.dart';
import '../app/window.dart';
import '../data/agent_workspace.dart';
import '../data/backend.dart';
import '../data/citation.dart';
import '../data/identifiers.dart';
import '../data/importer.dart';
import '../data/local_backend.dart';
import '../data/lumina_bridge.dart';
import '../data/pdf_extractor.dart';
import '../data/pdf_source.dart';
import '../data/settings.dart';
import '../model/model.dart';
import '../pages/notes/memo_actions.dart';
import '../pages/paper/paper_notes.dart' show notesMarkdown;
import '../state/state.dart';
import '../ui/ui.dart';
import 'open.dart';
import 'remote_analyze_sheet.dart';

/// What can be done with [papers], one or many, wherever they are shown.
List<PopupMenuItem> paperMenuItems(
  BuildContext context,
  WidgetRef ref,
  List<Paper> papers, {
  bool showsRead = true,
  bool showsDetail = true,
  bool allowSelection = false,
}) {
  final notifier = ref.read(libraryProvider.notifier);
  final one = papers.length == 1 ? papers.first : null;
  final link = one == null ? null : PaperIdentifier.of(one)?.link;
  final ids = [for (final paper in papers) paper.id];
  final starred = papers.every((paper) => paper.starred);
  return [
    if (one != null && allowSelection)
      PopupMenuItem(
        label: '多选文献',
        glyph: AppGlyphs.selectAll,
        onPressed: () => ref.read(selectionProvider.notifier).toggle(one.id),
      ),
    if (one != null && showsRead)
      PopupMenuItem(
        label: '阅读',
        glyph: PaperGlyphs.openBook,
        onPressed: one.hasFile ? () => readPaper(context, ref, one.id) : null,
      ),
    if (one != null &&
        showsDetail &&
        (!allowSelection || !context.isMobileView))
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
      subItems: collectionMenuItems(context, ref, papers),
    ),
    if (papers.isNotEmpty)
      PopupMenuItem(
        label: '引用到笔记',
        glyph: AppGlyphs.compose,
        onPressed: () => addToMemo(context, ref, [
          for (final p in papers) MemoSource.paper(p),
        ]),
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
        PopupMenuItem(
          label: 'Markdown 文献清单',
          section: const PopupMenuSection(),
          glyph: AppGlyphs.copy,
          onPressed: () => copyText(
            markdownReadingList(papers),
            message: '已复制 ${papers.length} 篇文献的 Markdown 清单',
          ),
        ),
        if (link != null)
          PopupMenuItem(
            label: '复制出版链接',
            glyph: AppGlyphs.link,
            onPressed: () => copyText(link.toString(), message: '已复制出版链接'),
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
    if (papers.any((p) => !p.demo && p.kind != PaperKind.manuscript))
      PopupMenuItem(
        label: papers.length == 1
            ? '远程 Agent 解析…'
            : '远程 Agent 批量解析（${papers.length} 篇）…',
        glyph: PaperGlyphs.robot,
        onPressed: () =>
            unawaited(showRemoteAnalyzeSheet(context, ref, papers)),
      ),
    if (one != null && !one.demo)
      PopupMenuItem(
        label: one.hasFile ? '替换 / 更新 PDF…' : '补上 PDF…',
        glyph: AppGlyphs.importFile,
        onPressed: () => unawaited(
          attachPdf(ref, one, context: context, replace: one.hasFile),
        ),
      ),
    if (one != null)
      PopupMenuItem(
        label: '外部与导出',
        glyph: AppGlyphs.export,
        subItems: [
          if (one.hasFile)
            PopupMenuItem(
              label: '用 Lumina PDF 打开',
              glyph: PaperGlyphs.openBook,
              onPressed: () => unawaited(launchInLumina(ref, one)),
            ),
          if (one.hasFile && !one.file.startsWith('asset:'))
            PopupMenuItem(
              label: '从 PDF 同步内嵌批注',
              glyph: PaperGlyphs.highlighter,
              onPressed: () => unawaited(syncPdfAnnotations(ref, one)),
            ),
          if (one.hasFile &&
              !one.demo &&
              !one.file.startsWith('asset:') &&
              ref.read(settingsProvider).nasEnabled &&
              ref.read(settingsProvider).hasNasEndpoint)
            PopupMenuItem(
              label: '强制从 NAS 重新拉取原文',
              glyph: AppGlyphs.sync,
              onPressed: () => unawaited(forceRefreshPaperFromNas(ref, one)),
            ),
          if (readsFolders)
            PopupMenuItem(
              label: '复制文件路径给 Agent',
              glyph: PaperGlyphs.robot,
              onPressed: () => unawaited(
                copyText(
                  AgentWorkspace.paperLocationBrief(
                    ref.read(storeProvider),
                    one,
                  ),
                  message: '已复制论文路径与抽取说明',
                ),
              ),
            ),
          if (!readsFolders && one.hasFile)
            PopupMenuItem(
              label: '分享或导出 PDF',
              glyph: AppGlyphs.export,
              onPressed: () => unawaited(sharePaperPdf(ref, one)),
            ),
          if (!readsFolders)
            PopupMenuItem(
              label: '分享笔记与批注',
              glyph: AppGlyphs.copy,
              onPressed: () => unawaited(
                PlatformBridge.shareText(
                  notesMarkdown(one, ref.read(highlightsProvider(one.id))),
                  title: one.title,
                ),
              ),
            ),
        ],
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

List<PopupMenuItem> collectionMenuItems(
  BuildContext context,
  WidgetRef ref,
  List<Paper> papers,
) {
  final library = ref.read(libraryProvider);
  final notifier = ref.read(libraryProvider.notifier);
  final ids = [for (final p in papers) p.id];
  return [
    for (final entry in library.collections)
      PopupMenuItem(
        label: entry.name,
        checked: papers.every((paper) => paper.collections.contains(entry.id)),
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
  if (backend.missing.contains(BackendPart.indexing)) {
    final able = papers.where(
      (paper) => paper.hasFile && backend.canIndex(paper),
    );
    if (able.isEmpty) {
      showMessage('你导入的论文要等后端接入后才能解析和索引', level: BannerLevel.warning);
      return;
    }
    ref.read(queueProvider.notifier).redo([for (final paper in able) paper.id]);
    return;
  }
  final withFiles = [
    for (final paper in papers)
      if (paper.hasFile && paper.kind != PaperKind.manuscript) paper.id,
  ];
  if (withFiles.isEmpty) {
    showMessage('这篇论文还没有 PDF 原文', level: BannerLevel.warning);
    return;
  }
  ref.read(queueProvider.notifier).redo(withFiles);
}

/// Opens [paper] in Lumina PDF (jumping to [page] / [quote] when provided and
/// passing native highlights for bidirectional mirroring) and watches for saves.
Future<bool> launchInLumina(
  WidgetRef ref,
  Paper paper, {
  int? page,
  String? quote,
}) async {
  final store = ref.read(storeProvider);
  final settings = ref.read(settingsProvider);
  final notifier = ref.read(libraryProvider.notifier);
  final cacheMgr = ref.read(pdfCacheManagerProvider);
  if (!paper.file.startsWith('asset:') &&
      !cacheMgr.isLocallyCurrent(paper) &&
      settings.nasEnabled &&
      settings.hasNasEndpoint) {
    showMessage('正在从 NAS 按需缓存原文到本地…');
    try {
      await cacheMgr.ensureLocalFile(paper);
    } on Object catch (error) {
      showMessage('从 NAS 拉取原文失败：$error', level: BannerLevel.error);
      return false;
    }
  }
  final nativeMarks = ref.read(highlightsProvider(paper.id));
  final opened = await LuminaBridge.openPaper(
    paper: paper,
    store: store,
    settings: settings,
    page: page,
    quote: quote,
    nativeHighlights: nativeMarks,
    onSavedInLumina:
        ({required newDigest, required newBytes, required luminaHighlights}) {
          final changed = notifier.syncEmbeddedHighlights(
            paper.id,
            luminaHighlights,
            newDigest: newDigest,
            newBytes: newBytes,
            replaceExistingEmbedded: true,
          );
          ref
              .read(pdfCacheManagerProvider)
              .recordLocalPdf(
                paperId: paper.id,
                sha256Hex: newDigest,
                bytes: newBytes,
              );
          unawaited(
            ref.read(nasSyncProvider.notifier).queuePdfUpload(paper.id),
          );
          if (changed > 0) {
            showMessage(
              '已同步 Lumina PDF 的 ${luminaHighlights.length} 条批注',
              level: BannerLevel.success,
            );
          }
        },
  );
  if (!opened) {
    showMessage(
      readsFolders
          ? '没有找到 Lumina PDF，可在“工具 → 阅读与引用”中指定路径或下载'
          : '手机上尚未安装 Lumina PDF，可先用“分享或导出 PDF”发送到其他阅读器',
      level: BannerLevel.warning,
    );
    return false;
  }
  notifier.editPaper(
    paper.id,
    (own) => own.copyWith(
      openedAt: DateTime.now(),
      reading: own.reading == ReadState.unread
          ? ReadState.reading
          : own.reading,
    ),
  );
  return true;
}

Future<void> syncPdfAnnotations(WidgetRef ref, Paper paper) async {
  final store = ref.read(storeProvider);
  final notifier = ref.read(libraryProvider.notifier);
  final found = await LuminaBridge.readEmbeddedHighlights(paper, store);
  final changed = notifier.syncEmbeddedHighlights(
    paper.id,
    found,
    replaceExistingEmbedded: true,
  );
  if (found.isEmpty && changed == 0) {
    showMessage('这份 PDF 里还没有内嵌的高亮或 Lumina 批注');
  } else if (changed == 0) {
    showMessage('PDF 内嵌的 ${found.length} 条批注已是最新');
  } else {
    showMessage('已从 PDF 同步 ${found.length} 条内嵌批注', level: BannerLevel.success);
  }
}

Future<void> forceRefreshPaperFromNas(WidgetRef ref, Paper paper) async {
  showMessage('正在从 NAS 强制重拉最新 PDF…');
  try {
    final ok = await ref
        .read(nasSyncProvider.notifier)
        .forcePullPaperPdf(paper);
    if (ok) {
      showMessage('已从 NAS 强制拉取并更新本地缓存', level: BannerLevel.success);
    } else {
      showMessage('尚未启用或连接 NAS 同步服务', level: BannerLevel.warning);
    }
  } on Object catch (error) {
    showMessage('强制拉取失败：$error', level: BannerLevel.error);
  }
}

Future<void> sharePaperPdf(WidgetRef ref, Paper paper) async {
  final store = ref.read(storeProvider);
  final settings = ref.read(settingsProvider);
  final cacheMgr = ref.read(pdfCacheManagerProvider);
  if (!paper.file.startsWith('asset:') &&
      !cacheMgr.isLocallyCurrent(paper) &&
      settings.nasEnabled &&
      settings.hasNasEndpoint) {
    showMessage('正在从 NAS 拉取 PDF 原文…');
    try {
      await cacheMgr.ensureLocalFile(paper);
    } on Object catch (error) {
      showMessage('拉取 PDF 失败：$error', level: BannerLevel.error);
      return;
    }
  }
  final path = await LuminaBridge.ensureLocalPdfPath(paper, store);
  if (path == null) {
    showMessage('找不到这份 PDF 原文', level: BannerLevel.warning);
    return;
  }
  final ok = await PlatformBridge.shareFile(path, title: paper.title);
  if (!ok) {
    showMessage('没能打开系统分享面板', level: BannerLevel.warning);
  }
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
    highlight.isBookmark
        ? '已移除书签，点这里撤销'
        : highlight.note.isEmpty
        ? '已删除划线，点这里撤销'
        : '已删除划线和批注，点这里撤销',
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
    showMessage(
      '已将 ${papers.length} 篇文献加入「${entry.name}」',
      level: BannerLevel.success,
    );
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

Future<void> attachPdf(
  WidgetRef ref,
  Paper paper, {
  BuildContext? context,
  bool replace = false,
}) async {
  final notifier = ref.read(libraryProvider.notifier);
  final path = await pickFile(
    replace ? '选择新的 PDF 替换当前原文' : '选择这篇论文的 PDF',
    'pdf',
  );
  if (path == null) {
    return;
  }
  final problem = await notifier.attachFile(paper.id, path);
  await dropCopies([path]);
  if (problem != null) {
    showMessage(problem, level: BannerLevel.error);
    return;
  }

  final store = ref.read(storeProvider);
  var updated = ref.read(libraryProvider).papers[paper.id] ?? paper;
  // Canonicalize copied (non-linked) PDFs to `papers/<id>.pdf` so replacing a
  // PDF never leaves stale bytes at `papers/<id>.pdf` or orphan copies behind.
  final canonicalRel = 'papers/${paper.id}.pdf';
  if (updated.hasFile && !updated.linked && updated.file != canonicalRel) {
    final srcPath = pdfPathOf(updated, store);
    if (srcPath != null) {
      final srcFile = File(srcPath);
      final destFile = File(p.join(store.root.path, canonicalRel));
      if (await srcFile.exists()) {
        try {
          await destFile.parent.create(recursive: true);
          if (await destFile.exists()) {
            await destFile.delete();
          }
          await srcFile.rename(destFile.path);
          notifier.editPaper(
            paper.id,
            (own) => own.copyWith(file: canonicalRel),
          );
          updated = ref.read(libraryProvider).papers[paper.id] ?? updated;
        } on FileSystemException {
          // Fall back cleanly to the imported relative path.
        }
      }
    }
  }
  // Clear stale cached extracted text so the updated PDF is freshly parsed,
  // and immediately extract the new per-page text so NAS upload & Q&A use it.
  final backend = ref.read(backendProvider);
  if (backend is LocalBackend) {
    backend.markForRedo([paper.id]);
  }
  final txtFile = textCacheFile(store, paper.id);
  if (await txtFile.exists()) {
    try {
      await txtFile.delete();
    } on FileSystemException {
      // Ignore if file is locked.
    }
  }
  final extractedPages = await loadOrExtractPages(
    updated,
    store,
    reader: backend is LocalBackend ? backend.pdfReader : null,
    forceExtract: true,
  );
  if (extractedPages != null && extractedPages.isNotEmpty) {
    if (backend is LocalBackend) {
      backend.markTextPrepared(updated.id);
    }
    if (updated.pages != extractedPages.length) {
      notifier.editPaper(
        updated.id,
        (own) => own.copyWith(pages: extractedPages.length),
      );
      updated = ref.read(libraryProvider).papers[updated.id] ?? updated;
    }
  }
  if (updated.digest.isNotEmpty) {
    ref.read(pdfCacheManagerProvider).recordLocalPdf(
      paperId: updated.id,
      sha256Hex: updated.digest,
      bytes: updated.bytes,
    );
  }
  final settings = ref.read(settingsProvider);
  if (settings.nasEnabled && settings.hasNasEndpoint) {
    unawaited(ref.read(nasSyncProvider.notifier).queuePdfUpload(updated.id));
    showMessage(
      replace
          ? '已更新 PDF 并上传至 NAS · 点此立即用远程 Agent 重新解析'
          : '已补上原文并上传至 NAS · 点此立即用远程 Agent 解析',
      level: BannerLevel.success,
      onTap: context != null && context.mounted
          ? () => unawaited(
              showRemoteAnalyzeSheet(
                context,
                ref,
                [updated],
                initialPresetId: 'pdf_updated',
              ),
            )
          : null,
    );
  } else {
    showMessage(replace ? '已更新原文 PDF' : '已补上原文', level: BannerLevel.success);
  }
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
  PaperIdentifier.of(paper)?.link ??
      (paper.doi.isNotEmpty
          ? Uri.https('doi.org', '/${paper.doi}')
          : Uri.https('arxiv.org', '/abs/${paper.arxiv}')),
  mode: LaunchMode.externalApplication,
);
