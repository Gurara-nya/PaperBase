import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/files.dart';
import '../../app/theme.dart';
import '../../data/citation.dart';
import '../../data/importer.dart';
import '../../data/lumina_bridge.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import 'tools_page.dart';

/// How papers are read and quoted unless said otherwise.
class ReadingPage extends ConsumerStatefulWidget {
  const ReadingPage({super.key});

  @override
  ConsumerState<ReadingPage> createState() => _ReadingPageState();
}

class _ReadingPageState extends ConsumerState<ReadingPage> {
  static final _example = Paper(
    id: 'example',
    title: 'A Paper About Papers',
    authors: const ['Mei Lin', 'Jonas Weber'],
    year: 2025,
    venue: 'Journal of Examples',
    volume: '12',
    issue: '3',
    pagesRange: '45-61',
    addedAt: DateTime(2025),
  );

  bool? _androidLumina;

  @override
  void initState() {
    super.initState();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(
        LuminaBridge.isAvailable(ref.read(settingsProvider)).then((found) {
          if (mounted) {
            setState(() => _androidLumina = found);
          }
        }),
      );
    }
  }

  Future<void> _pickLuminaPath() async {
    final notifier = ref.read(settingsProvider.notifier);
    if (!kIsWeb && Platform.isMacOS) {
      final folder = await pickFolder('选择 Lumina PDF.app');
      if (folder != null) {
        notifier.change((state) => state.copyWith(luminaPath: folder));
      }
      return;
    }
    final exe = await pickFile('选择 lumina_pdf.exe', 'exe');
    if (exe != null) {
      notifier.change((state) => state.copyWith(luminaPath: exe));
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final desktopLumina = readsFolders
        ? LuminaBridge.resolveDesktopPath(settings.luminaPath)
        : null;
    final luminaSummary = readsFolders
        ? (desktopLumina ?? '未检测到，点此选择程序位置（或前往下方下载）')
        : (_androidLumina == true
              ? '已安装 Lumina PDF，可一键跳转阅读'
              : '如果已安装 Lumina PDF，可在论文菜单直接用它打开');

    return Scaffold(
      title: '阅读与引用',
      body: Builder(
        builder: (context) => SectionsView(
          bottom: 24,
          children: [
            generateSection(
              title: '阅读器',
              items: [
                ListItem<ReaderTint>.options(
                  leading: const GlyphIcon(PaperGlyphs.openBook),
                  title: const Text('页面颜色'),
                  options: ReaderTint.values,
                  value: settings.readerTint,
                  textBuilder: (value) => value.label,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(readerTint: value),
                  ),
                ),
                ListItem(
                  leading: const GlyphIcon(PaperGlyphs.highlighter),
                  title: const Text('默认划线颜色'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      for (final (index, color) in highlightColors.indexed)
                        _Dot(
                          color: color,
                          name: highlightNames[index],
                          selected: index == settings.highlightColor,
                          onPressed: () => notifier.change(
                            (state) => state.copyWith(highlightColor: index),
                          ),
                        ),
                    ],
                  ),
                ),
                ListItem.toggle(
                  leading: const GlyphIcon(PaperGlyphs.panelRight),
                  title: const Text('打开论文时显示侧栏'),
                  value: settings.readerPanel,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(readerPanel: value),
                  ),
                ),
              ],
            ),
            generateSection(
              title: 'Lumina PDF 联动',
              footer:
                  '姊妹开源项目 Lumina PDF 支持压感钢笔手写、图形框选、划词翻译与标准 PDF 批注增量写入。在 Lumina PDF 中保存批注后，划线与批注会自动同步回 PaperBase。',
              items: [
                ListItem.toggle(
                  leading: const GlyphIcon(PaperGlyphs.openBook),
                  title: const Text('默认用 Lumina PDF 打开论文'),
                  subtitle: const Text('点知识或审阅原句时也会直接跳到 Lumina PDF 对应页并定位原句，划线双向互通'),
                  value: settings.preferLumina,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(preferLumina: value),
                  ),
                ),
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.link),
                  title: Text(readsFolders ? 'Lumina PDF 位置' : 'Lumina PDF 状态'),
                  subtitle: ChangingText(luminaSummary, maxLines: 2),
                  trailing: readsFolders && settings.luminaPath.isNotEmpty
                      ? IconButton(
                          tooltip: '改回自动检测',
                          onPressed: () => notifier.change(
                            (state) => state.copyWith(luminaPath: ''),
                          ),
                          icon: const GlyphIcon(AppGlyphs.refresh, size: 18),
                        )
                      : null,
                  onTap: readsFolders ? () => unawaited(_pickLuminaPath()) : null,
                ),
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.code),
                  title: const Text('获取 Lumina PDF'),
                  subtitle: const Text('github.com/Gurara-nya/Lumina-PDF'),
                  trailing: const GlyphIcon(AppGlyphs.openExternal, size: 18),
                  onTap: () => unawaited(
                    launchUrl(
                      Uri.parse(luminaRepoUrl),
                      mode: LaunchMode.externalApplication,
                    ),
                  ),
                ),
              ],
            ),
            generateSection(
              title: '引用格式',
              items: [
                Choices(
                  child: SegmentedControl<CitationStyle>(
                    segments: [
                      for (final style in CitationStyle.values)
                        (style, style.label),
                    ],
                    value: settings.citationStyle,
                    onChanged: (value) => notifier.change(
                      (state) => state.copyWith(citationStyle: value),
                    ),
                  ),
                ),
                SectionRow(
                  child: SpringSwap(
                    child: Text(
                      citationOf(_example, settings.citationStyle),
                      key: ValueKey(settings.citationStyle),
                      style: monospaceOf(
                        context,
                      ).copyWith(color: context.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({
    required this.color,
    required this.name,
    required this.selected,
    required this.onPressed,
  });

  final Color color;
  final String name;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: name,
    child: Semantics(
      selected: selected,
      child: PressSurface(
        fill: Colors.transparent,
        shape: AppShape.circle,
        side: BorderSide(
          color: context.colorScheme.onSurfaceVariant.withValues(
            alpha: selected ? 1 : 0,
          ),
          width: 2,
        ),
        onPressed: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: DecoratedBox(
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: const SizedBox.square(dimension: 18),
          ),
        ),
      ),
    ),
  );
}
