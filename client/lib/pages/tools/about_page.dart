import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/routes.dart';
import '../../data/app_updater.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/update_banner.dart';

const appVersion = kCurrentAppVersion;

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    Widget link(Glyph glyph, String title, String detail, String url) =>
        ListItem(
          leading: GlyphIcon(glyph),
          title: Text(title),
          subtitle: Text(detail),
          trailing: const GlyphIcon(AppGlyphs.openExternal, size: 18),
          onTap: () => unawaited(
            launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
          ),
        );
    return Scaffold(
      title: '关于',
      body: SectionsView(
        bottom: 24,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
            child: Row(
              spacing: 16,
              children: [
                const _Icon(),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Text(
                        'PaperBase',
                        style: AppTextStyle.largeTitle.of(
                          context,
                          emphasized: true,
                        ),
                      ),
                      Text(
                        '自己的论文库，给人读，也给 Agent 查。\n版本 $appVersion',
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(
                              color: context.colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 8, bottom: 4),
            child: AppUpdateCard(),
          ),
          generateSection(
            title: '项目与联动',
            items: [
              link(
                AppGlyphs.code,
                'GitHub 仓库',
                'github.com/Gurara-nya/PaperBase',
                'https://github.com/Gurara-nya/PaperBase',
              ),
              link(
                AppGlyphs.export,
                '版本与下载',
                'github.com/Gurara-nya/PaperBase/releases',
                'https://github.com/Gurara-nya/PaperBase/releases',
              ),
              link(
                PaperGlyphs.openBook,
                'Lumina PDF（姊妹项目）',
                'github.com/Gurara-nya/Lumina-PDF · 全能 PDF 阅读、手写批注与划词翻译',
                'https://github.com/Gurara-nya/Lumina-PDF',
              ),
            ],
          ),
          generateSection(
            title: '来自',
            footer: '界面风格与部分组件移植自 FlClash，并使用它的组件库 prism_ui，两者都是 GPL-3.0，所以 PaperBase 也以 GPL-3.0 授权：自己用没有限制，发给别人时要一并提供源码。',
            items: [
              link(
                AppGlyphs.code,
                'FlClash',
                'github.com/chen08209/FlClash',
                'https://github.com/chen08209/FlClash',
              ),
              link(
                AppGlyphs.layers,
                'prism_ui',
                'pub.dev/packages/prism_ui',
                'https://pub.dev/packages/prism_ui',
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.gavel),
                title: const Text('开源许可'),
                trailing: const GlyphIcon(AppGlyphs.chevronForward),
                onTap: () =>
                    unawaited(pushPage<void>(context, const LicensesPage())),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Icon extends StatelessWidget {
  const _Icon();

  static const _size = 80.0;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/app_icon.png',
    width: _size,
    height: _size,
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
    // It is read from disk while the page comes in.
    frameBuilder: (context, child, frame, _) =>
        SpringFade(visible: frame != null, scale: 0.9, child: child),
  );
}

/// The licenses of all that is built in, as the packages register them.
class LicensesPage extends StatefulWidget {
  const LicensesPage({super.key});

  @override
  State<LicensesPage> createState() => _LicensesPageState();
}

class _LicensesPageState extends State<LicensesPage> {
  late final Future<List<(String, List<LicenseEntry>)>> _loaded = _load();

  static Future<List<(String, List<LicenseEntry>)>> _load() async {
    final byPackage = <String, List<LicenseEntry>>{};
    await for (final entry in LicenseRegistry.licenses) {
      for (final package in entry.packages) {
        byPackage.putIfAbsent(package, () => []).add(entry);
      }
    }
    final names = byPackage.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [for (final name in names) (name, byPackage[name]!)];
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _loaded,
    builder: (context, loaded) {
      final packages = loaded.data ?? const [];
      return Scaffold(
        title: '开源许可',
        isLoading: !loaded.hasData,
        body: Builder(
          builder: (context) => PrismListView(
            padding: context.listInsets.page(
              top: context.contentTopPadding,
              bottom: context.bottomInset + 24,
            ),
            itemCount: packages.length,
            itemBuilder: (context, index) {
              final (name, entries) = packages[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Block(
                  radius: 16,
                  padding: const EdgeInsets.fromLTRB(16, 11, 12, 11),
                  onPressed: () => unawaited(
                    pushPage<void>(
                      context,
                      _LicensePage(name: name, entries: entries),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          style: AppTextStyle.subheadline.of(context),
                        ),
                      ),
                      Text(
                        '${entries.length} 份',
                        style: context.listValueStyle.toTabular,
                      ),
                      const GlyphIcon(AppGlyphs.chevronForward),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );
}

class _LicensePage extends StatelessWidget {
  const _LicensePage({required this.name, required this.entries});

  final String name;
  final List<LicenseEntry> entries;

  @override
  Widget build(BuildContext context) {
    final paragraphs = [
      for (final (index, entry) in entries.indexed) ...[
        if (index > 0) const LicenseParagraph('———', 0),
        ...entry.paragraphs,
      ],
    ];
    return Scaffold(
      title: name,
      body: Builder(
        builder: (context) => PrismListView(
          padding: context.listInsets.page(
            top: context.contentTopPadding,
            bottom: context.bottomInset + 24,
          ),
          itemCount: paragraphs.length,
          itemBuilder: (context, index) {
            final LicenseParagraph(:text, :indent) = paragraphs[index];
            return Padding(
              padding: EdgeInsetsDirectional.only(
                start: indent > 0 ? 16.0 * indent : 4,
                bottom: 10,
              ),
              child: Text(
                text,
                textAlign: indent == LicenseParagraph.centeredIndent
                    ? TextAlign.center
                    : TextAlign.start,
                style: AppTextStyle.footnote.of(context),
              ),
            );
          },
        ),
      ),
    );
  }
}
