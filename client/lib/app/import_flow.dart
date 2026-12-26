import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../data/backend.dart';
import '../data/identifiers.dart';
import '../data/importer.dart';
import '../data/local_backend.dart';
import '../model/model.dart';
import '../state/state.dart';
import 'files.dart';
import 'messages.dart';

/// How far an import has come; null while there is none.
class ImportProgress extends Notifier<(int, int)?> {
  Future<void> _before = Future.value();

  @override
  (int, int)? build() => null;

  void put((int, int)? value) => state = value;

  /// Runs [job] once those given before it are done.
  Future<void> inTurn(Future<void> Function() job) {
    final done = _before.then((_) => job());
    _before = done.then((_) {}, onError: (_) {});
    return done;
  }
}

final importProgressProvider = NotifierProvider<ImportProgress, (int, int)?>(
  ImportProgress.new,
);

Future<void> importPaths(WidgetRef ref, List<String> paths) async {
  if (paths.isEmpty) {
    return;
  }
  // Asked for now: the page may be gone when it is this one's turn.
  final progress = ref.read(importProgressProvider.notifier);
  final library = ref.read(libraryProvider.notifier);
  final collection = ref.read(filterProvider).collection;
  final queue = ref.read(queueProvider.notifier);
  final auto = ref.read(settingsProvider).autoIndex;
  await progress.inTurn(() async {
    progress.put((0, paths.length));
    try {
      final report = await library.importFiles(
        paths,
        collections: [?collection],
        onProgress: (done, total) => progress.put((done, total)),
      );
      final brought = report.added.length + report.completed.length;
      if (brought > 0 && auto) {
        queue.start();
      }
      showMessage(
        report.failed.isEmpty
            ? report.message
            : '${report.message}：${report.failed.first.name}，${report.failed.first.reason}',
        level: report.failed.isNotEmpty
            ? BannerLevel.warning
            : brought == 0
            ? BannerLevel.info
            : BannerLevel.success,
      );
    } finally {
      progress.put(null);
    }
  });
}

Future<void> pickAndImport(WidgetRef ref) async {
  final picked = await pickFiles('选择论文', const ['pdf', 'bib']);
  await importPaths(ref, picked);
  await dropCopies(picked);
}

/// Takes a PDF in as a manuscript, which is reviewed and never used as
/// evidence. Gives its id, or null where nothing was chosen.
Future<String?> pickManuscript(WidgetRef ref) async {
  final path = await pickFile('选择稿件', 'pdf');
  if (path == null) {
    return null;
  }
  final library = ref.read(libraryProvider.notifier);
  final report = await library.importFiles([path]);
  await dropCopies([path]);
  final id = [
    ...report.added,
    ...report.completed,
    ...report.known,
  ].firstOrNull;
  if (id == null) {
    showMessage(
      report.failed.isEmpty ? report.message : report.failed.first.reason,
      level: BannerLevel.warning,
    );
    return null;
  }
  if (report.added.isEmpty &&
      ref.read(libraryProvider).papers[id]?.kind != PaperKind.manuscript) {
    showMessage('这篇已在文库里，现在改为待审稿件，不再作为证据');
  }
  library.editPaper(id, (paper) => paper.copyWith(kind: PaperKind.manuscript));
  final backend = ref.read(backendProvider);
  final manuscript = ref.read(libraryProvider).papers[id];
  if (backend is LocalBackend && manuscript != null) {
    unawaited(
      backend
          .loadPages(manuscript)
          .then((_) => backend.scheduleManifestRefresh()),
    );
  }
  return id;
}

Future<void> pickFolderAndImport(WidgetRef ref) async {
  final folder = await pickFolder('选择文件夹');
  if (folder != null) {
    await importPaths(ref, [folder]);
  }
}

/// Adds a record known by its DOI or arXiv number only, for the backend to look
/// the rest of it up.
Future<void> importIdentifier(
  BuildContext context,
  WidgetRef ref, {
  String initial = '',
}) async {
  final text = await askText(
    context,
    title: '按编号添加',
    value: initial,
    label: 'DOI 或 arXiv 编号',
    validator: (value) => PaperIdentifier.fromCitation(value ?? '') != null
        ? null
        : '没有认出 DOI 或 arXiv 编号',
  );
  if (text == null || !context.mounted) {
    return;
  }
  final parsed = PaperIdentifier.fromCitation(text)!;
  final paper = Paper(
    id: newId('p'),
    title: parsed.isDoi ? parsed.value : 'arXiv:${parsed.value}',
    doi: parsed.isDoi ? parsed.value : '',
    arxiv: parsed.isDoi ? '' : parsed.value,
    kind: parsed.isDoi ? PaperKind.article : PaperKind.preprint,
    state: IndexState.noFile,
    stateNote: '题录和原文要等后端联网补全',
    addedAt: DateTime.now(),
  );
  if (ref.read(libraryProvider).twinOf(paper) case final known?) {
    showMessage('已在库中：${known.title}');
    ref.read(focusedPaperProvider.notifier).show(known.id);
    return;
  }
  final library = ref.read(libraryProvider.notifier)..addPapers([paper]);
  try {
    final found = await ref.read(backendProvider).lookUp(paper);
    if (found == null) {
      library.editPaper(paper.id, (own) => own.copyWith(stateNote: '没有查到这个编号'));
      showMessage('没有查到这个编号，先按编号记着', level: BannerLevel.warning);
      return;
    }
    library
      ..learn([found])
      ..editPaper(paper.id, (own) => own.copyWith(stateNote: ''));
    showMessage('已添加：${found.title}', level: BannerLevel.success);
  } on BackendMissing catch (error) {
    showMessage('已添加题录，${error.message}', level: BannerLevel.success);
  } on Object catch (error) {
    showMessage('已添加题录，联网补全没有成功：$error', level: BannerLevel.warning);
  }
}
