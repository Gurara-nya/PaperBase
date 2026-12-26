import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/messages.dart';
import '../app/routes.dart';
import '../data/lumina_bridge.dart';
import '../model/model.dart';
import '../pages/paper/paper_page.dart';
import '../pages/reader/reader_page.dart';
import '../state/state.dart';
import 'paper_actions.dart' show launchInLumina;

/// Stands over what belongs to an open reader, where a passage of the same
/// paper is a place to go to rather than another page.
class ReaderScope extends InheritedWidget {
  const ReaderScope({
    super.key,
    required this.paperId,
    required this.jump,
    required super.child,
  });

  final String paperId;
  final void Function({Passage? passage, int? page}) jump;

  static ReaderScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ReaderScope>();

  @override
  bool updateShouldNotify(ReaderScope oldWidget) => false;
}

/// The width from which the library shows a paper beside its list.
const libraryPaneWidth = 940.0;

/// Shows a paper: in the pane of the library where there is room for it, on a
/// page of its own elsewhere.
void showPaper(BuildContext context, WidgetRef ref, String id) =>
    pushPage<void>(context, PaperPage(paperId: id));

/// Opens a paper to read, at [passage] or [page], else where it was left.
void readPaper(
  BuildContext context,
  WidgetRef ref,
  String id, {
  Passage? passage,
  int? page,
}) {
  final reader = ReaderScope.maybeOf(context);
  if (reader != null && reader.paperId == id) {
    reader.jump(passage: passage, page: page);
    return;
  }
  final paper = ref.read(libraryProvider).papers[id];
  if (paper == null) {
    return;
  }
  if (!paper.hasFile) {
    showMessage('这篇论文还没有原文，可以在详情里补上 PDF');
    return;
  }
  final settings = ref.read(settingsProvider);
  if (settings.preferLumina) {
    unawaited(
      LuminaBridge.isAvailable(settings).then((available) async {
        if (available) {
          final opened = await launchInLumina(
            ref,
            paper,
            page: passage?.page ?? page,
            quote: passage?.quote,
          );
          if (opened) {
            return;
          }
        }
        if (context.mounted) {
          unawaited(
            pushFullPage<void>(
              context,
              ReaderPage(paperId: id, passage: passage, page: page),
            ),
          );
        }
      }),
    );
    return;
  }
  pushFullPage<void>(
    context,
    ReaderPage(paperId: id, passage: passage, page: page),
  );
}

/// Goes to the library with [edit] applied to its filter.
void browse(WidgetRef ref, LibraryFilter Function(LibraryFilter filter) edit) {
  ref.read(focusedPaperProvider.notifier).show(null);
  ref.read(selectionProvider.notifier).clear();
  ref.read(filterProvider.notifier).change((_) => edit(const LibraryFilter()));
  ref.read(navProvider.notifier).to(AppTab.library);
}
