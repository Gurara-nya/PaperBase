import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/empty.dart';
import '../../widgets/plate.dart';
import 'concept_detail.dart';

/// Every concept the papers speak of, the most spoken of first.
class ConceptsTab extends ConsumerStatefulWidget {
  const ConceptsTab({super.key, required this.onConcept});

  final ValueChanged<String> onConcept;

  @override
  ConsumerState<ConceptsTab> createState() => _ConceptsTabState();
}

class _ConceptsTabState extends ConsumerState<ConceptsTab> {
  final _controller = ScrollController();
  var _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(knowledgeProvider.select((state) => state.concepts));
    final counts = ref.watch(conceptCountsProvider);
    return StateSwap(
      state: all.isEmpty,
      child: all.isEmpty
          ? const EmptyState(
              clearsBar: true,
              glyph: PaperGlyphs.graph,
              title: '还没有概念',
              detail: '论文整理完成后，反复出现的术语会归并成概念，附上定义和出处',
            )
          : _list(context, all, counts),
    );
  }

  Widget _list(
    BuildContext context,
    List<Concept> all,
    Map<String, int> counts,
  ) {
    final query = _query.trim().toLowerCase();
    final shown = [
      for (final concept in all)
        if (query.isEmpty ||
            [
              concept.name,
              concept.english,
              concept.definition,
              ...concept.aliases,
            ].any((text) => text.toLowerCase().contains(query)))
          concept,
    ]..sort((a, b) => (counts[b.id] ?? 0).compareTo(counts[a.id] ?? 0));
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return FloatingStrip(
      height: 40 + ReadingLayout.gap,
      strip: Padding(
        padding: EdgeInsets.fromLTRB(
          ReadingLayout.pageStart(context),
          ReadingLayout.gap,
          context.listInsets.margin,
          0,
        ),
        child: Plate(
          radius: null,
          padding: EdgeInsets.zero,
          child: SearchField(
            height: 40,
            hintText: '在 ${all.length} 个概念里找',
            onChanged: (text) => setState(() => _query = text),
          ),
        ),
      ),
      body: Builder(
        builder: (context) => Stack(
          fit: StackFit.expand,
          children: [
            MotionGrid<Concept>(
              controller: _controller,
              items: shown,
              keyOf: (concept) => concept.id,
              specOf: (width) {
                const gap = ReadingLayout.gap;
                final room =
                    width -
                    ReadingLayout.pageStart(context) -
                    context.listInsets.margin;
                return GridSpec(
                  columns: math.max(1, ((room + gap) / (250 + gap)).floor()),
                  itemHeight: 46 + 92 * scale,
                  gap: gap,
                  rowGap: gap,
                  padding: EdgeInsets.fromLTRB(
                    ReadingLayout.pageStart(context),
                    context.contentTopPadding + ReadingLayout.gap,
                    context.listInsets.margin,
                    context.bottomInset + 32,
                  ),
                );
              },
              builder: (context, concept, index) => _ConceptCard(
                concept: concept,
                count: counts[concept.id] ?? 0,
                onPressed: () => widget.onConcept(concept.id),
              ),
            ),
            SpringFade(
              visible: shown.isEmpty,
              child: shown.isNotEmpty
                  ? null
                  : Padding(
                      padding: EdgeInsets.only(top: context.appBarInset),
                      child: EmptyNote(
                        glyph: AppGlyphs.search,
                        text: '没有叫“${_query.trim()}”的概念',
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConceptCard extends ConsumerWidget {
  const _ConceptCard({
    required this.concept,
    required this.count,
    required this.onPressed,
  });

  final Concept concept;
  final int count;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final focused = ref.watch(
      knowledgeFocusProvider.select(
        (state) => state != null && !state.isPaper && state.id == concept.id,
      ),
    );
    final caption = AppTextStyle.caption1
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    return PressSurface(
      fill: SurfaceLevel.card.colorOf(colorScheme),
      shape: AppShape.all(ReadingLayout.cardRadius),
      side: BorderSide(
        color: colorScheme.primary.withValues(alpha: focused ? 1 : 0),
        width: 2.5,
      ),
      childFills: true,
      onPressed: onPressed,
      child: Padding(
        padding: ReadingLayout.row,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              concept.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.subheadline.of(context, emphasized: true),
            ),
            Text(
              concept.english,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: caption,
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Text(
                concept.definition,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.footnote.of(context),
              ),
            ),
            Text('$count 条知识', style: caption),
          ],
        ),
      ),
    );
  }
}
