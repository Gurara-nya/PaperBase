import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/files.dart';
import '../../app/import_flow.dart';
import '../../data/importer.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/paper_actions.dart';

/// How papers get in.
class IntakePage extends ConsumerWidget {
  const IntakePage({super.key});

  static String get title => readsFolders ? '导入与监视' : '导入';

  Future<void> _add(WidgetRef ref) async {
    final folder = await pickFolder('选择要监视的文件夹');
    if (folder == null) {
      return;
    }
    ref
        .read(settingsProvider.notifier)
        .change(
          (state) => state.watchedFolders.contains(folder)
              ? state
              : state.copyWith(
                  watchedFolders: [...state.watchedFolders, folder],
                ),
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final watch = ref.watch(folderWatchProvider);
    final notifier = ref.read(settingsProvider.notifier);
    return Scaffold(
      title: title,
      body: SectionsView(
        bottom: 24,
        children: [
          generateSection(
            title: '导入',
            footer: readsFolders && settings.linkFiles
                ? 'PDF 留在原处，文库只记住位置。移动或改名后就打不开了，要重新指给它。'
                : 'PDF 会复制一份到文库里，原文件移走也不影响。',
            items: [
              if (readsFolders)
                ListItem.toggle(
                  leading: const GlyphIcon(AppGlyphs.link),
                  title: const Text('不复制，只记住原位置'),
                  value: settings.linkFiles,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(linkFiles: value),
                  ),
                ),
              ListItem.toggle(
                leading: const GlyphIcon(AppGlyphs.sparkle),
                title: const Text('导入后自动排队解析'),
                value: settings.autoIndex,
                onChanged: (value) => notifier.change(
                  (state) => state.copyWith(autoIndex: value),
                ),
              ),
              ListItem.toggle(
                leading: const GlyphIcon(PaperGlyphs.quote),
                title: const Text('按 DOI 或 arXiv 编号联网查题录'),
                subtitle: const Text('只向 Crossref 与 arXiv 查询登记题录，不上传论文正文'),
                value: settings.onlineLookup,
                onChanged: (value) => notifier.change(
                  (state) => state.copyWith(onlineLookup: value),
                ),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.importFile),
                title: const Text('选择 PDF 或 BibTeX'),
                subtitle: Text(
                  readsFolders
                      ? '也可以把文件或整个文件夹直接拖进窗口。BibTeX 里写了 PDF 路径的会一起收进来'
                      : '可以一次选多个',
                ),
                onTap: () => unawaited(pickAndImport(ref)),
              ),
              if (readsFolders)
                ListItem(
                  leading: const GlyphIcon(PaperGlyphs.folder),
                  title: const Text('导入整个文件夹'),
                  onTap: () => unawaited(pickFolderAndImport(ref)),
                ),
            ],
          ),
          if (readsFolders)
            generateAnimatedSection(
              title: '监视文件夹',
              footer: '文件夹里新出现的 PDF 会自动入库，包括子文件夹。移出文库的论文不会再被拉回来。',
              items: [
                for (final folder in settings.watchedFolders)
                  _FolderRow(
                    key: ValueKey(folder),
                    folder: folder,
                    state: watch[folder],
                  ),
                ListItem(
                  key: const ValueKey('add'),
                  leading: const GlyphIcon(AppGlyphs.add),
                  title: const Text('添加文件夹'),
                  onTap: () => unawaited(_add(ref)),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _FolderRow extends ConsumerWidget {
  const _FolderRow({super.key, required this.folder, required this.state});

  final String folder;
  final WatchState? state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = state;
    final status = now == null || now.busy
        ? '正在查看'
        : !now.reachable
        ? '找不到这个文件夹'
        : '已跟上，${relativeTime(now.checkedAt ?? DateTime.now())}查看过';
    return ListItem(
      leading: ChangingBadge(
        now != null && !now.reachable ? AppGlyphs.warning : PaperGlyphs.folder,
      ),
      title: Text(p.basename(folder)),
      subtitle: ChangingText('$folder\n$status', maxLines: null),
      trailing: PopupAnchor(
        popupBuilder: (_) => PopupMenu(
          items: [
            PopupMenuItem(
              label: '现在查看一遍',
              glyph: AppGlyphs.refresh,
              onPressed: () =>
                  ref.read(folderWatchProvider.notifier).check(folder),
            ),
            PopupMenuItem(
              label: '打开文件夹',
              glyph: PaperGlyphs.folder,
              onPressed: () => unawaited(openFolder(folder)),
            ),
            PopupMenuItem(
              label: '不再监视',
              glyph: AppGlyphs.remove,
              onPressed: () => ref
                  .read(settingsProvider.notifier)
                  .change(
                    (state) => state.copyWith(
                      watchedFolders: [
                        for (final entry in state.watchedFolders)
                          if (entry != folder) entry,
                      ],
                    ),
                  ),
            ),
          ],
        ),
        targetBuilder: (open) => IconButton(
          tooltip: '更多',
          onPressed: open,
          icon: const GlyphIcon(AppGlyphs.more, size: 20),
        ),
      ),
    );
  }
}
