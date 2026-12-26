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
          gap: 16,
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
              title: '原文、笔记与批注',
              children: [
                for (final pdf in PdfFilter.values)
                  if (pdf != PdfFilter.any)
                    _Choice(
                      key: ValueKey(pdf),
                      label: pdf.label,
                      isOn: (filter) => filter.pdf == pdf,
                      toggle: (filter) => filter.copyWith(
                        pdf: filter.pdf == pdf ? PdfFilter.any : pdf,
                      ),
                    ),
                _Choice(
                  key: const ValueKey('notes'),
                  label: '只看有笔记的',
                  isOn: (filter) => filter.withNotes,
                  toggle: (filter) =>
                      filter.copyWith(withNotes: !filter.withNotes),
                ),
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
              _TagChoices(
                key: const ValueKey('tags'),
                names: names,
                counts: tags,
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
          .change((filter) => filter.withoutExtras),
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
  const _Section({
    super.key,
    required this.title,
    this.search,
    required this.children,
  });

  final String title;
  final Widget? search;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: _margin),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Row(
          spacing: 14,
          children: [
            Text(title, style: context.cardHeaderStyle),
            Expanded(
              child: SpringReveal(
                visible: search != null,
                child: search ?? const SizedBox.shrink(),
              ),
            ),
          ],
        ),
        MotionWrap(children: children),
      ],
    ),
  );
}

/// Bound the initial chip layout even in a library with hundreds of tags.
/// Include selected tags so they remain removable when the sheet reopens.
class _TagChoices extends ConsumerStatefulWidget {
  const _TagChoices({super.key, required this.names, required this.counts});
  final List<String> names;
  final Map<String, int> counts;

  @override
  ConsumerState<_TagChoices> createState() => _TagChoicesState();
}

class _TagChoicesState extends ConsumerState<_TagChoices> {
  static const _first = 9;
  var _limit = _first;
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final selected = ref.watch(filterProvider.select((f) => f.tags));
    final searchable = widget.names.length > _first;
    final matches = !searchable || _query.isEmpty
        ? widget.names
        : widget.names
              .where((tag) => tag.toLowerCase().contains(_query))
              .toList();
    final shown = {...matches.take(_limit), ...selected};
    final more = matches.where((tag) => !shown.contains(tag)).length;
    return _Section(
      title: '标签',
      search: !searchable
          ? null
          : SearchField(
              hintText: '搜索 ${widget.names.length} 个标签',
              height: 36,
              fill: SurfaceLevel.card.colorOf(context.colorScheme),
              onChanged: (text) => setState(() {
                _query = text.trim().toLowerCase();
                _limit = _first;
              }),
            ),
      children: [
        for (final tag in shown)
          _Choice(
            key: ValueKey(('tag', tag)),
            label: '$tag  ${widget.counts[tag] ?? 0}',
            isOn: (filter) => filter.tags.contains(tag),
            toggle: (filter) =>
                filter.copyWith(tags: _toggled(filter.tags, tag)),
          ),
        if (matches.isEmpty)
          Text(
            '没有匹配的标签',
            key: const ValueKey('empty'),
            style: AppTextStyle.footnote.of(context),
          ),
        if (more > 0 || _limit > _first)
          Chip(
            key: ValueKey(('more', more)),
            label: more > 0 ? '更多（$more）' : '收起',
            onPressed: () =>
                setState(() => _limit = more > 0 ? _limit + 24 : _first),
          ),
      ],
    );
  }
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
