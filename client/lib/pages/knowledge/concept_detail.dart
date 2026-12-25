import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_cover.dart';
import '../paper/paper_knowledge.dart';

/// How often each concept is spoken of, by id.
final conceptCountsProvider = Provider<Map<String, int>>((ref) {
  final counts = <String, int>{};
  for (final item in ref.watch(knowledgeProvider).items) {
    for (final id in item.concepts) {
      counts[id] = (counts[id] ?? 0) + 1;
    }
  }
  return counts;
});

/// A concept: what it means, what it hangs together with and what the papers
/// say about it.
class ConceptDetail extends ConsumerWidget {
  const ConceptDetail({
    super.key,
    required this.conceptId,
    required this.onConcept,
  });

  final String conceptId;

  /// Goes on to a related concept.
  final ValueChanged<String> onConcept;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final concept = ref.watch(
      knowledgeProvider.select(
        (base) =>
            base.concepts.where((entry) => entry.id == conceptId).firstOrNull,
      ),
    );
    return SpringSwap(
      child: concept == null
          ? const EmptyNote(
              key: ValueKey('gone'),
              glyph: PaperGlyphs.graph,
              text: '这个概念已不在知识库里',
            )
          : _Concept(
              key: ValueKey(conceptId),
              concept: concept,
              onConcept: onConcept,
            ),
    );
  }
}

class _Concept extends ConsumerWidget {
  const _Concept({super.key, required this.concept, required this.onConcept});

  final Concept concept;
  final ValueChanged<String> onConcept;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final base = ref.watch(knowledgeProvider);
    final papers = ref.watch(libraryProvider.select((state) => state.papers));
    final names = {for (final entry in base.concepts) entry.id: entry.name};
    final items = [
      for (final item in base.items)
        if (item.concepts.contains(concept.id)) item,
    ];
    final spoken = <Paper, int>{};
    for (final item in items) {
      if (papers[item.passage.paperId] case final paper?) {
        spoken[paper] = (spoken[paper] ?? 0) + 1;
      }
    }
    // Those with the most to say come first.
    final sources = spoken.keys.sorted(
      (a, b) => spoken[b]!.compareTo(spoken[a]!),
    );
    final related = [
      for (final link in base.links)
        if (link.from == concept.id && names[link.to] != null)
          (link: link, to: link.to, label: '${link.label} → ${names[link.to]}')
        else if (link.to == concept.id && names[link.from] != null)
          (
            link: link,
            to: link.from,
            label: '${names[link.from]} → ${link.label}',
          ),
    ];
    final caption = AppTextStyle.footnote
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    return MotionColumn(
      gap: 18,
      children: [
        Column(
          key: const ValueKey('concept'),
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text(
              concept.name,
              style: AppTextStyle.title2.of(context, emphasized: true),
            ),
            if (concept.english.isNotEmpty)
              SelectableText(concept.english, style: caption),
            if (concept.definition.isNotEmpty) ...[
              const SizedBox(height: 6),
              SelectableText(
                concept.definition,
                style: AppTextStyle.subheadline.of(context),
              ),
            ],
          ],
        ),
        if (related.isNotEmpty)
          Stretch(
            key: const ValueKey('related'),
            title: '相关概念',
            child: MotionWrap(
              children: [
                for (final (:link, :to, :label) in related)
                  Chip(
                    key: ObjectKey(link),
                    label: label,
                    onPressed: () => onConcept(to),
                  ),
              ],
            ),
          ),
        if (sources.isNotEmpty)
          Stretch(
            key: const ValueKey('sources'),
            title: '出现在 ${sources.length} 篇论文',
            child: Unfolding(
              first: 5,
              children: [
                for (final paper in sources)
                  Block(
                    key: ValueKey(paper.id),
                    radius: 18,
                    padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
                    onPressed: () => showPaper(context, ref, paper.id),
                    child: Row(
                      spacing: 12,
                      children: [
                        SizedBox(
                          width: 34,
                          height: 44,
                          child: PaperCover(paper: paper, radius: 7),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 2,
                            children: [
                              Text(
                                paper.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.footnote.of(
                                  context,
                                  emphasized: true,
                                ),
                              ),
                              Text(
                                '${paper.shortName} · ${spoken[paper]} 条',
                                style: caption,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        for (final kind in KnowledgeKind.values)
          if (items.where((item) => item.kind == kind).toList() case final own
              when own.isNotEmpty)
            Stretch(
              key: ValueKey(kind),
              title: '${kind.label} ${own.length}',
              trailing:
                  own.any((item) => papers[item.passage.paperId]?.demo ?? false)
                  ? const DemoMark()
                  : null,
              child: Unfolding(
                first: 6,
                children: [
                  for (final item in own)
                    KnowledgeTile(
                      key: ValueKey(item.id),
                      item: item,
                      names: names,
                      namesPaper: true,
                    ),
                ],
              ),
            ),
      ],
    );
  }
}

/// The same on a page of its own.
class ConceptPage extends StatefulWidget {
  const ConceptPage({super.key, required this.conceptId});

  final String conceptId;

  @override
  State<ConceptPage> createState() => _ConceptPageState();
}

class _ConceptPageState extends State<ConceptPage> {
  late var _id = widget.conceptId;

  @override
  Widget build(BuildContext context) => Scaffold(
    title: '概念',
    body: Builder(
      builder: (context) => PageScroll(
        padding: EdgeInsets.fromLTRB(
          20,
          context.contentTopPadding + 4,
          20,
          context.bottomInset + 32,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ConceptDetail(
              conceptId: _id,
              onConcept: (id) => setState(() => _id = id),
            ),
          ),
        ),
      ),
    ),
  );
}
