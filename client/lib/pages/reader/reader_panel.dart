import 'package:flutter/widgets.dart';

import '../../model/model.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../paper/paper_knowledge.dart';
import '../paper/paper_notes.dart';
import 'reader_chat.dart';
import 'reader_controller.dart';
import 'reader_outline.dart';
import 'reader_translate.dart';

enum ReaderTab {
  knowledge('知识'),
  notes('批注'),
  outline('目录'),
  chat('问答'),
  translate('翻译');

  const ReaderTab(this.label);

  final String label;
}

/// What is known about the open paper, beside its pages.
class ReaderPanel extends StatelessWidget {
  const ReaderPanel({
    super.key,
    required this.paper,
    required this.reader,
    required this.tab,
    required this.onTab,
    required this.question,
    this.translateDraft = '',
    this.translatePage,
  });

  final Paper paper;
  final ReaderController reader;
  final ReaderTab tab;
  final ValueChanged<ReaderTab> onTab;
  final TextEditingController question;
  final String translateDraft;
  final int? translatePage;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: SegmentedControl<ReaderTab>(
          segments: [
            for (final entry in ReaderTab.values) (entry, entry.label),
          ],
          value: tab,
          onChanged: onTab,
        ),
      ),
      Expanded(
        child: SpringSwap(
          resizes: false,
          lift: 10,
          child: KeyedSubtree(
            key: ValueKey(tab),
            child: switch (tab) {
              ReaderTab.knowledge => _Scroll(
                child: Column(
                  spacing: 18,
                  children: [
                    if (paper.summary.isNotEmpty)
                      Stretch(
                        title: '核心概括',
                        child: Block(
                          child: SelectableText(
                            paper.summary,
                            style: AppTextStyle.subheadline.of(context),
                          ),
                        ),
                      ),
                    PaperKnowledge(paper: paper),
                    PaperRelations(paper: paper),
                  ],
                ),
              ),
              ReaderTab.notes => _Scroll(child: PaperNotes(paper: paper)),
              ReaderTab.outline => ListenableBuilder(
                listenable: reader,
                builder: (context, _) => SpringSwap(
                  resizes: false,
                  child: reader.document == null
                      ? const SizedBox.expand(key: ValueKey(false))
                      : ReaderOutline(
                          key: const ValueKey(true),
                          reader: reader,
                        ),
                ),
              ),
              ReaderTab.chat => ReaderChat(paper: paper, controller: question),
              ReaderTab.translate => ReaderTranslate(
                paper: paper,
                draft: translateDraft,
                draftPage: translatePage,
              ),
            },
          ),
        ),
      ),
    ],
  );
}

class _Scroll extends StatelessWidget {
  const _Scroll({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => PageScroll(
    padding: EdgeInsets.fromLTRB(16, 0, 16, context.bottomInset + 24),
    child: child,
  );
}
