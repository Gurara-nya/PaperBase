import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/files.dart';
import '../../app/messages.dart';
import '../../data/citation.dart';
import '../../data/importer.dart';
import '../../data/settings.dart';
import '../../model/model.dart' show Memo;
import '../../state/state.dart';
import '../../ui/ui.dart';

/// Takes the library out as files and back in.
class BackupPage extends ConsumerWidget {
  const BackupPage({super.key});

  static String _stamp() {
    final now = DateTime.now();
    return '${now.year}-${twoDigits(now.month)}-${twoDigits(now.day)}'
        ' ${twoDigits(now.hour)}${twoDigits(now.minute)}';
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    final path = await pickFile('选择备份', 'json');
    if (path == null) {
      return;
    }
    final Backup? backup;
    try {
      backup = readBackup(await File(path).readAsString());
    } on FileSystemException {
      showMessage('读不了这个文件', level: BannerLevel.error);
      return;
    }
    await dropCopies([path]);
    if (backup == null) {
      showMessage('这不是 PaperBase 的备份', level: BannerLevel.warning);
      return;
    }
    if (!context.mounted) {
      return;
    }
    final next = backup.library;
    final count = backup.memos?.length;
    final notebookSummary = count == null ? '保留现有随记。' : '随记将替换为备份中的 $count 条。';
    final made = backup.createdAt;
    final agreed = await confirm(
      context,
      title: '用备份替换现在的内容',
      message:
          '备份${made == null ? '' : '来自 ${dateTimeText(made)}，'}有 ${next.works.length} 篇论文、${next.collections.length} 个合集、${next.highlights.length} 条划线、${next.reviews.length} 次审阅。$notebookSummary\n现在的内容会被换掉${readsFolders ? '，先存一份到文库文件夹的 backups 里' : '，要留着就先存一份备份'}。',
      action: '恢复',
      destructive: true,
    );
    if (!agreed) {
      return;
    }
    final store = ref.read(storeProvider);
    final library = ref.read(libraryProvider);
    final settings = ref.read(settingsProvider);
    final oldMemos = ref.read(notebookProvider).notes.values;
    if (readsFolders) {
      try {
        final aside = File(
          p.join(store.root.path, 'backups', '恢复前 ${_stamp()}.json'),
        );
        await aside.parent.create(recursive: true);
        await aside.writeAsString(
          backupOf(library, settings, memos: oldMemos),
          flush: true,
        );
      } on FileSystemException {
        showMessage('现在的内容没能存下来，所以没有恢复', level: BannerLevel.error);
        return;
      }
    }
    final selection = ref.read(selectionProvider.notifier);
    final paper = ref.read(focusedPaperProvider.notifier);
    final knowledge = ref.read(knowledgeFocusProvider.notifier);
    final papers = ref.read(libraryProvider.notifier);
    final choices = ref.read(settingsProvider.notifier);
    final notebook = ref.read(notebookProvider.notifier);
    void put(Library next, AppSettings own, Iterable<Memo>? memos) {
      selection.clear();
      paper.show(null);
      knowledge.show(null);
      papers.replaceAll(next);
      if (memos != null) notebook.replaceAll(memos);
      choices.change((_) => own);
    }

    put(
      next,
      AppSettings.fromJson({
        ...settings.toJson(),
        ...?backup.settings,
        'window': settings.window?.toJson(),
        'watchedFolders': settings.watchedFolders,
      }),
      backup.memos,
    );
    showMessage(
      '已恢复 ${next.works.length} 篇，点这里撤销',
      level: BannerLevel.success,
      onTap: () => put(library, settings, count == null ? null : oldMemos),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final works = library.works.toList();
    return Scaffold(
      title: '备份与恢复',
      body: SectionsView(
        bottom: 24,
        children: [
          generateSection(
            title: '备份',
            footer:
                '包含题录、合集、标签、随记与引用、单篇笔记、划线、审阅和设置，不含 PDF 和整理出来的知识。${readsFolders ? '想连它们一起留着，或者要换电脑，就复制整个文库文件夹。' : '在别的设备上恢复以后，把 PDF 再导入一遍，会自动接到原来的题录上。'}',
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.export),
                title: const Text('存一份备份'),
                onTap: () => unawaited(
                  saveText(
                    backupOf(
                      library,
                      ref.read(settingsProvider),
                      memos: ref.read(notebookProvider).notes.values,
                    ),
                    name: 'PaperBase 备份 ${_stamp()}.json',
                    mimeType: 'application/json',
                    title: '备份存到哪里',
                    done: '备份已保存',
                  ),
                ),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.backupRestore),
                title: const Text('从备份恢复'),
                subtitle: Text(readsFolders ? '替换现在的内容，替换前自动另存一份' : '替换现在的内容'),
                onTap: () => unawaited(_restore(context, ref)),
              ),
            ],
          ),
          generateSection(
            title: '给别的软件用',
            footer: 'Zotero、JabRef、EndNote 都能读 BibTeX。',
            items: [
              ListItem(
                leading: const GlyphIcon(PaperGlyphs.quote),
                title: const Text('导出全部题录'),
                subtitle: ChangingText('${works.length} 篇，BibTeX'),
                onTap: works.isEmpty
                    ? null
                    : () => unawaited(
                        saveText(
                          bibtexFile(works),
                          name: 'PaperBase ${_stamp()}.bib',
                          mimeType: 'application/x-bibtex',
                          title: '题录存到哪里',
                          done: '导出了 ${works.length} 篇的题录',
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
