import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../app/files.dart';
import '../../app/messages.dart';
import '../../app/platform_bridge.dart';
import '../../data/importer.dart';
import '../../data/local_backend.dart';
import '../../data/lumina_bridge.dart';
import '../../data/store.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/paper_actions.dart';
import 'backup_page.dart';

typedef _Usage = ({int papers, int data, List<File> loose, int looseBytes});

/// Where the library is and what it takes up.
class StoragePage extends ConsumerStatefulWidget {
  const StoragePage({super.key});

  @override
  ConsumerState<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends ConsumerState<StoragePage> {
  _Usage? _usage;
  (int, int)? _moving;

  @override
  void initState() {
    super.initState();
    unawaited(_measure());
  }

  Future<void> _measure() async {
    final store = ref.read(storeProvider);
    final loose = await ref.read(libraryProvider.notifier).orphans();
    final paths = {for (final file in loose) file.path};
    var papers = 0;
    var looseBytes = 0;
    var data = 0;
    await for (final entry in store.root.list(recursive: true)) {
      if (entry is! File) {
        continue;
      }
      final size = (await entry.stat()).size;
      if (paths.contains(entry.path)) {
        looseBytes += size;
      } else if (p.isWithin(store.papers.path, entry.path)) {
        papers += size;
      } else {
        data += size;
      }
    }
    if (mounted) {
      setState(
        () => _usage = (
          papers: papers,
          data: data,
          loose: loose,
          looseBytes: looseBytes,
        ),
      );
    }
  }

  Future<void> _clean(_Usage usage) async {
    final agreed = await confirm(
      context,
      title: '清理没有用到的 PDF',
      message:
          '文库里有 ${usage.loose.length} 个 PDF 不属于任何一篇论文，共 ${fileSize(usage.looseBytes)}。删除后不能恢复。',
      action: '删除 ${usage.loose.length} 个文件',
      destructive: true,
    );
    if (!agreed) {
      return;
    }
    final deleted = await ref.read(libraryProvider.notifier).deleteOrphans();
    showMessage('删除了 $deleted 个文件', level: BannerLevel.success);
    await _measure();
  }

  Future<void> _move() async {
    if (!readsFolders) {
      final granted = await PlatformBridge.ensureAndroidStorageAccess();
      if (!granted) {
        showMessage('请先在系统设置中授予文件访问权限，再重新选择同步目录');
        return;
      }
    }
    final folder = await pickFolder('选择文库的新位置');
    if (folder == null) {
      return;
    }
    final store = ref.read(storeProvider);
    final target = await LibraryStore.homeIn(folder);
    if (!mounted) {
      return;
    }
    if (p.equals(target, store.root.path)) {
      showMessage('文库就在这里');
      return;
    }
    if (p.isWithin(store.root.path, target)) {
      showMessage('选一个文库文件夹以外的位置', level: BannerLevel.warning);
      return;
    }
    final there = await LibraryStore.isLibrary(target);
    if (!mounted) {
      return;
    }
    if (there) {
      final agreed = await confirm(
        context,
        title: '那里已经有一个文库',
        message: '$target\n下次启动会打开那个文库。现在这个留在原处，不会合并过去。',
        action: '改用那一个',
      );
      if (agreed) {
        await LibraryStore.pointTo(target);
        showMessage('下次启动时打开那里的文库', level: BannerLevel.success);
      }
      return;
    }
    final agreed = await confirm(
      context,
      title: '搬到新位置',
      message: '会把整个文库复制到\n$target\n复制完就改用那里的。原来的文件夹保留，确认没问题后你可以自己删掉。',
      action: '复制过去',
    );
    if (!agreed) {
      return;
    }
    // Both stay where they are when this page is left meanwhile.
    final library = ref.read(libraryProvider.notifier);
    final settings = ref.read(settingsProvider.notifier);
    try {
      final copied = await store.moveTo(
        target,
        onProgress: (done, total) {
          if (mounted) {
            setState(() => _moving = (done, total));
          }
        },
      );
      library.save();
      settings.save();
      showMessage('搬好了，复制了 $copied 个文件', level: BannerLevel.success);
      if (mounted) {
        await _measure();
      }
    } on FileSystemException catch (error) {
      showMessage(
        '没有搬成：${reasonOf(error, otherwise: error.message)}',
        level: BannerLevel.error,
      );
    } finally {
      if (mounted) {
        setState(() => _moving = null);
      }
    }
  }

  Future<void> _reloadSyncedFiles() async {
    final backend = ref.read(backendProvider);
    final store = ref.read(storeProvider);
    final notifier = ref.read(libraryProvider.notifier);
    var changes = 0;
    if (backend is LocalBackend) {
      changes += await backend.reloadExternalChanges();
    }
    for (final paper in ref.read(libraryProvider).works) {
      if (paper.demo || !paper.hasFile || paper.file.startsWith('asset:')) {
        continue;
      }
      final highlights = await LuminaBridge.readEmbeddedHighlights(
        paper,
        store,
      );
      changes += notifier.syncEmbeddedHighlights(
        paper.id,
        highlights,
        replaceExistingEmbedded: true,
      );
    }
    showMessage(
      changes > 0 ? '已同步 $changes 处外部知识与 PDF 批注更新' : '文库与批注已是最新',
      level: changes > 0 ? BannerLevel.success : BannerLevel.info,
    );
    if (mounted) {
      await _measure();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(storeProvider);
    final works = ref.watch(
      libraryProvider.select((state) => state.works.length),
    );
    final usage = _usage;
    final colorScheme = context.colorScheme;
    final caption = AppTextStyle.footnote
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    final parts = [
      ('论文 PDF', usage?.papers ?? 0, colorScheme.primary),
      ('没有用到的 PDF', usage?.looseBytes ?? 0, colorScheme.warning),
      ('题录、笔记与设置', usage?.data ?? 0, colorScheme.onSurfaceVariant),
    ];
    final total = parts.fold(0, (sum, part) => sum + part.$2);
    final loose = usage?.loose ?? const <File>[];
    final moving = _moving;
    return Scaffold(
      title: '存储',
      body: Builder(
        builder: (context) => SectionsView(
          bottom: 24,
          banner: Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Block(
              radius: 24,
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RollingNumber(
                    usage == null ? '…' : fileSize(total),
                    style: AppTextStyle.largeTitle.of(
                      context,
                      emphasized: true,
                    ),
                  ),
                  ChangingText(
                    '$works 篇论文${readsFolders ? '，不含留在原处的 PDF' : ''}',
                    style: caption,
                  ),
                  const SizedBox(height: 16),
                  for (final (label, bytes, color) in parts)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _Share(
                        label: label,
                        bytes: bytes,
                        share: total == 0 ? 0 : bytes / total,
                        color: color,
                      ),
                    ),
                ],
              ),
            ),
          ),
          children: [
            SpringReveal(
              visible: loose.isNotEmpty,
              child: generateSection(
                title: '没有用到的 PDF',
                footer: '移出文库的论文会把 PDF 留在这里，方便反悔。确定不要了再清理。',
                items: [
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.broom),
                    title: ChangingText('清理 ${loose.length} 个文件'),
                    subtitle: ChangingText(
                      [
                        for (final file in loose.take(6)) p.basename(file.path),
                        if (loose.length > 6) '等 ${loose.length} 个',
                      ].join('\n'),
                      maxLines: null,
                    ),
                    onTap: usage == null
                        ? null
                        : () => unawaited(_clean(usage)),
                  ),
                ],
              ),
            ),
            if (!readsFolders) ...[
              generateSection(
                title: '换设备',
                footer: '可将整个文库打包成单个备份文件迁移，也可以在下方指定外部同步目录。',
                items: [
                  ListItem.open(
                    leading: const GlyphIcon(AppGlyphs.backupRestore),
                    title: const Text('备份与恢复'),
                    widget: const BackupPage(),
                  ),
                ],
              ),
              generateSection(
                title: '跨设备同步目录',
                footer:
                    '可指向 Syncthing、FolderSync 或 Obsidian 同步到本地存储的目录，方便在手机上直接查阅电脑端外部 Agent 抽好的知识图谱，并与 Lumina PDF 互通批注。',
                items: [
                  ListItem(
                    leading: const GlyphIcon(PaperGlyphs.folder),
                    title: const Text('当前文库路径'),
                    subtitle: ChangingText(store.root.path, maxLines: null),
                    trailing: const GlyphIcon(AppGlyphs.copy, size: 18),
                    onTap: () => unawaited(
                      copyText(store.root.path, message: '已复制当前文库路径'),
                    ),
                  ),
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.swap),
                    title: const Text('选择同步目录'),
                    subtitle: RollingText(switch (moving) {
                      (final done, final total) => '正在复制 $done / $total',
                      null => '切换到共享同步目录或将当前文库迁入该目录',
                    }),
                    onTap: moving != null ? null : () => unawaited(_move()),
                  ),
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.sync),
                    title: const Text('刷新外部同步数据'),
                    subtitle: const Text('重新扫描同步目录中的知识库、投递箱与 PDF 内嵌批注'),
                    onTap: () => unawaited(_reloadSyncedFiles()),
                  ),
                ],
              ),
            ] else
              generateSection(
                title: '文库文件夹',
                footer: switch (store.missing) {
                  final missing? =>
                    '上次的文库在 $missing，这次没有找到，先打开了这一个。如果它在移动硬盘或网盘上，接好以后重新启动就会回到那里。',
                  null => '题录、笔记和划线都是这个文件夹里的普通文件，拷走就能换电脑。',
                },
                items: [
                  ListItem(
                    leading: const GlyphIcon(PaperGlyphs.folder),
                    title: const Text('打开文件夹'),
                    subtitle: ChangingText(store.root.path, maxLines: null),
                    trailing: const GlyphIcon(AppGlyphs.openExternal, size: 18),
                    onTap: () => unawaited(openFolder(store.root.path)),
                  ),
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.swap),
                    title: const Text('换个位置'),
                    subtitle: RollingText(switch (moving) {
                      (final done, final total) => '正在复制 $done / $total',
                      null when store.given => '这次的文库由启动参数指定，在那里改',
                      null => '复制到新位置，原来的保留',
                    }),
                    onTap: moving != null || store.given
                        ? null
                        : () => unawaited(_move()),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// One part of the whole as a bar from a common start, its size in words.
class _Share extends StatelessWidget {
  const _Share({
    required this.label,
    required this.bytes,
    required this.share,
    required this.color,
  });

  final String label;
  final int bytes;
  final double share;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final style = AppTextStyle.footnote.of(context).toTabular;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        Row(
          children: [
            Expanded(child: Text(label, style: style)),
            Text(
              fileSize(bytes),
              style: style.copyWith(
                color: context.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        SpringBuilder(
          value: share,
          spring: Springs.size,
          epsilon: 0.001,
          builder: (context, value, _) => SizedBox(
            height: 6,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: SurfaceLevel.inset.colorOf(context.colorScheme),
                shape: AppShape.full,
              ),
              child: FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: value.clamp(0, 1),
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: color,
                    shape: AppShape.full,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
