import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';

Future<void> showFilterSheet(BuildContext context) => showSheet<void>(
  context: context,
  props: const SheetProps(sideMaxWidth: 380),
  builder: (_) => const _FilterSheet(),
);

const _margin = 20.0;

/// Conditions beyond the chips of the library: all of them apply together.
///
/// Each part of the sheet watches no more of the filter than it shows. Pulling
/// at the years changes it many times a second, and there may be hundreds of
/// tags.
class _FilterSheet extends ConsumerWidget {
  const _FilterSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final tags = <String, int>{};
    final years = <int>{};
    final kinds = <PaperKind>{};
    for (final paper in library.works) {
      kinds.add(paper.kind);
      if (paper.year case final year?) {
        years.add(year);
      }
      for (final tag in paper.tags) {
        tags[tag] = (tags[tag] ?? 0) + 1;
      }
    }
    final names = [...tags.keys]
      ..sort((a, b) {
        final order = tags[b]!.compareTo(tags[a]!);
        return order != 0 ? order : a.compareTo(b);
      });
    return Scaffold(
      title: '筛选',
      actions: const [_Clear()],
      body: SingleChildScrollView(
        controller: sheetScrollController(context),
        padding: EdgeInsets.only(
          top: context.contentTopPadding + 4,
          bottom: context.bottomInset + 24,
        ),
        child: MotionColumn(
          gap: 22,
          children: [
            const _Found(key: ValueKey('found')),
            _Section(
              key: const ValueKey('kinds'),
              title: '类型',
              children: [
                for (final kind in PaperKind.values)
                  if (kinds.contains(kind))
                    _Choice(
                      key: ValueKey(kind),
                      label: kind.label,
                      isOn: (filter) => filter.kinds.contains(kind),
                      toggle: (filter) =>
                          filter.copyWith(kinds: _toggled(filter.kinds, kind)),
                    ),
              ],
            ),
            if (years.length > 1)
              _Years(key: const ValueKey('years'), years: [...years]..sort()),
            _Section(
              key: const ValueKey('marks'),
              title: '批注',
              children: [
                _Choice(
                  key: const ValueKey('marked'),
                  label: '只看有批注的',
                  isOn: (filter) => filter.withHighlights,
                  toggle: (filter) =>
                      filter.copyWith(withHighlights: !filter.withHighlights),
                ),
              ],
            ),
            if (names.isNotEmpty)
              _Section(
                key: const ValueKey('tags'),
                title: '标签',
                children: [
                  for (final tag in names)
                    _Choice(
                      key: ValueKey(tag),
                      label: '$tag  ${tags[tag]}',
                      isOn: (filter) => filter.tags.contains(tag),
                      toggle: (filter) =>
                          filter.copyWith(tags: _toggled(filter.tags, tag)),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

Set<T> _toggled<T>(Set<T> set, T value) =>
    set.contains(value) ? ({...set}..remove(value)) : {...set, value};

class _Clear extends ConsumerWidget {
  const _Clear();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SpringFade(
    visible: ref.watch(filterProvider.select((filter) => filter.extra > 0)),
    child: TextButton(
      onPressed: () => ref
          .read(filterProvider.notifier)
          .change(
            (filter) => LibraryFilter(
              query: filter.query,
              view: filter.view,
              collection: filter.collection,
            ),
          ),
      child: const Text('清除'),
    ),
  );
}

/// How many papers are left.
class _Found extends ConsumerWidget {
  const _Found({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final found = ref.watch(
      visiblePapersProvider.select((papers) => papers.length),
    );
    final style = AppTextStyle.footnote
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _margin),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text('符合条件 ', style: style),
          RollingNumber(
            '$found',
            style: AppTextStyle.footnote.of(context, emphasized: true),
          ),
          Text(' 篇', style: style),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: _margin),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Text(title, style: context.cardHeaderStyle),
        MotionWrap(children: children),
      ],
    ),
  );
}

/// Something to ask of a paper, on or off.
class _Choice extends ConsumerWidget {
  const _Choice({
    super.key,
    required this.label,
    required this.isOn,
    required this.toggle,
  });

  final String label;
  final bool Function(LibraryFilter filter) isOn;
  final LibraryFilter Function(LibraryFilter filter) toggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Chip(
    label: label,
    selected: ref.watch(filterProvider.select(isOn)),
    onPressed: () => ref.read(filterProvider.notifier).change(toggle),
  );
}

/// From which year to which. At either end of the [years] there are, that side
/// is left open.
class _Years extends ConsumerWidget {
  const _Years({super.key, required this.years});

  final List<int> years;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (from, to) = ref.watch(
      filterProvider.select((filter) => (filter.fromYear, filter.toYear)),
    );
    final last = years.length - 1;
    final after = years.indexWhere((year) => year >= (from ?? years.first));
    final start = after < 0 ? last : after;
    final end = math.max(
      start,
      years.lastIndexWhere((year) => year <= (to ?? years.last)),
    );
    final number = AppTextStyle.footnote.of(context, emphasized: true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: _margin),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text('年份', style: context.cardHeaderStyle)),
              RollingNumber('${years[start]}', style: number),
              Text(' – ', style: number),
              RollingNumber('${years[end]}', style: number),
            ],
          ),
        ),
        SpanSlider(
          margin: _margin,
          last: last,
          start: start,
          end: end,
          labelOf: (place) => '${years[place]}',
          onChanged: (start, end) => ref
              .read(filterProvider.notifier)
              .change(
                (filter) => filter.copyWith(
                  fromYear: () => start == 0 ? null : years[start],
                  toYear: () => end == last ? null : years[end],
                ),
              ),
        ),
      ],
    );
  }
}
