import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../data/citation.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import 'tools_page.dart';

/// How papers are read and quoted unless said otherwise.
class ReadingPage extends ConsumerWidget {
  const ReadingPage({super.key});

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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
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
