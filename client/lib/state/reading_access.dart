import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/local_backend.dart';
import '../data/page_snapshot.dart';
import '../data/paper_reading.dart';
import '../data/reading_tools.dart';
import '../model/model.dart';
import 'base.dart';
import 'library.dart';
import 'nas_sync.dart';

/// Do not open the file, initialize the NAS route or touch the PDF cache until
/// the model has actually requested a page or a search.
ReadingTools readingAccess(
  Ref ref,
  LocalBackend backend,
  List<Paper> papers, {
  Iterable<Passage> seed = const [],
}) {
  final settings = ref.read(settingsProvider);
  bool current(Paper paper) {
    if (!ref.mounted) return false;
    final entry = ref.read(libraryProvider).papers[paper.id];
    return entry != null &&
        entry.file == paper.file &&
        entry.digest == paper.digest;
  }

  return ReadingTools(
    papers: papers,
    seed: seed,
    isCurrent: current,
    imagesAllowed: () =>
        ref.mounted &&
        settings.qaPageImages &&
        ref.read(settingsProvider).qaPageImages,
    load: (paper) async {
      if (!current(paper)) return null;
      if (paper.demo) {
        final pages = await backend.loadPages(paper);
        return pages == null ? null : PaperReading(paper, pages);
      }
      final nas = settings.nasEnabled && settings.hasNasEndpoint
          ? ref.read(nasHttpClientProvider)
          : null;
      return PaperReading.load(paper, backend, nas);
    },
    render: (paper, page, region) =>
        renderPaperPage(ref.read(pdfCacheManagerProvider), paper, page, region),
  );
}
