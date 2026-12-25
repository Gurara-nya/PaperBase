import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../model/model.dart';
import 'store.dart';

const _assetScheme = 'asset:';

/// Where the file of [paper] is; null for a bundled sample and for a record
/// without one.
String? pdfPathOf(Paper paper, LibraryStore store) {
  if (!paper.hasFile || paper.file.startsWith(_assetScheme)) {
    return null;
  }
  // The one kind of slash the system itself uses: Windows' Explorer would not
  // find a file by the other.
  return paper.linked
      ? paper.file
      : p.normalize(p.join(store.root.path, paper.file));
}

PdfDocumentRef? pdfRefOf(Paper paper, LibraryStore store) {
  if (!paper.hasFile) {
    return null;
  }
  if (paper.file.startsWith(_assetScheme)) {
    return PdfDocumentRefAsset(paper.file.substring(_assetScheme.length));
  }
  return PdfDocumentRefFile(pdfPathOf(paper, store)!);
}

Future<PdfDocument> openPdfOf(Paper paper, LibraryStore store) =>
    paper.file.startsWith(_assetScheme)
    ? PdfDocument.openAsset(paper.file.substring(_assetScheme.length))
    : PdfDocument.openFile(pdfPathOf(paper, store)!);
