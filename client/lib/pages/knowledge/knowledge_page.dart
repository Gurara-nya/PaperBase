import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/routes.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/open.dart';
import '../../widgets/plate.dart';
import '../../widgets/split_pane.dart';
import '../paper/paper_page.dart';
import 'claims_tab.dart';
import 'concept_detail.dart';
import 'concepts_tab.dart';
import 'graph_tab.dart';
import 'search_tab.dart';

/// What the library knows, four ways: asked, claimed, named and linked.
class KnowledgePage extends ConsumerWidget {
  const KnowledgePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(knowledgeTabProvider);
    final focus = ref.watch(knowledgeFocusProvider);
    final browses = tab == KnowledgeTab.concepts || tab == KnowledgeTab.graph;
    // What was picked may be removed since.
    final exists = switch (focus) {
      null => false,
      (isPaper: true, :final id) => ref.watch(
        paperProvider(id).select((paper) => paper != null),
      ),
      (isPaper: false, :final id) => ref.watch(
        knowledgeProvider.select(
          (base) => base.concepts.any((concept) => concept.id == id),
        ),
      ),
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= libraryPaneWidth;
        void show(KnowledgeFocus? next) {
          final notifier = ref.read(knowledgeFocusProvider.notifier);
          if (next == null || wide) {
            notifier.show(next);
          } else if (next.isPaper) {
            showPaper(context, ref, next.id);
          } else {
            pushPage<void>(context, ConceptPage(conceptId: next.id));
          }
        }

        return SplitPane(
          open: wide && browses && exists,
          onSystemBack: () => show(null),
          width: 420,
          page: Scaffold(
            title: '知识',
            titleInset: ReadingLayout.pageStart(context),
            // The insets are those the scaffold gives its body.
            body: Builder(
              builder: (context) => FloatingStrip(
                height: viewSwitcherHeight + ReadingLayout.gap,
                strip: Padding(
                  padding: EdgeInsetsDirectional.only(
                    start: ReadingLayout.pageStart(context),
                    top: ReadingLayout.gap,
                    end: context.listInsets.margin,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: SegmentedControl<KnowledgeTab>(
                        track: const Plate(
                          radius: null,
                          padding: EdgeInsets.zero,
                          child: SizedBox.expand(),
                        ),
                        segments: [
                          for (final entry in KnowledgeTab.values)
                            (entry, entry.label),
                        ],
                        value: tab,
                        onChanged: ref.read(knowledgeTabProvider.notifier).to,
                      ),
                    ),
                  ),
                ),
                body: PageStage(
                  index: tab.index,
                  itemCount: KnowledgeTab.values.length,
                  axis: Axis.horizontal,
                  pageBuilder: (context, index, active) =>
                      switch (KnowledgeTab.values[index]) {
                        KnowledgeTab.search => const SearchTab(),
                        KnowledgeTab.claims => const ClaimsTab(),
                        KnowledgeTab.concepts => ConceptsTab(
                          onConcept: (id) => show(
                            wide &&
                                    focus != null &&
                                    !focus.isPaper &&
                                    focus.id == id
                                ? null
                                : (isPaper: false, id: id),
                          ),
                        ),
                        KnowledgeTab.graph => GraphTab(onNode: show),
                      },
                ),
              ),
            ),
          ),
          pane: focus == null || !exists
              ? null
              : focus.isPaper
              ? PaperPane(paperId: focus.id, onClose: () => show(null))
              : PaneFrame(
                  contentKey: focus.id,
                  onClose: () => show(null),
                  child: ConceptDetail(
                    conceptId: focus.id,
                    onConcept: (id) => show((isPaper: false, id: id)),
                  ),
                ),
        );
      },
    );
  }
}
