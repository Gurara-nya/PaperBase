import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

import '../model/model.dart';
import 'pdf_cache_manager.dart';
import 'pdf_source.dart';

/// Render from the PDF, independent of the viewer's zoom, theme and overlays.
/// Clips overlap at the centre so a formula straddling the fold stays legible.
Future<Uint8List?> renderPaperPage(
  PdfCacheManager cache,
  Paper paper,
  int page,
  String region,
) async {
  if (!paper.hasFile ||
      page < 1 ||
      !const {'full', 'top', 'bottom'}.contains(region)) {
    return null;
  }
  final asset = paper.file.startsWith('asset:');
  final path = asset ? null : await cache.ensureLocalFile(paper);
  if (!asset && path == null) return null;
  final doc = asset
      ? await openPdfOf(paper, cache.store)
      : await PdfDocument.openFile(path!);
  try {
    if (page > doc.pages.length) return null;
    final source = await doc.pages[page - 1].ensureLoaded();
    return await renderOriginalPage(source, region);
  } finally {
    await doc.dispose();
  }
}

Future<Uint8List?> renderOriginalPage(PdfPage page, String region) async {
  final part = region != 'full';
  for (final edge in [1920, 1360, 960]) {
    final scale = edge / math.max(page.width, page.height * (part ? 0.6 : 1));
    final width = math.max(1, (page.width * scale).round());
    final height = math.max(1, (page.height * scale).round());
    final clipped = part ? (height * 0.6).ceil() : height;
    final image = await page.render(
      width: width,
      height: clipped,
      y: region == 'bottom' ? height - clipped : 0,
      fullWidth: width.toDouble(),
      fullHeight: height.toDouble(),
      annotationRenderingMode: PdfAnnotationRenderingMode.none,
      backgroundColor: 0xFFFFFFFF,
    );
    if (image == null) return null;
    try {
      final pixels = await image.createImage();
      try {
        final encoded = await pixels.toByteData(format: ui.ImageByteFormat.png);
        if (encoded != null && encoded.lengthInBytes <= 3000000) {
          return encoded.buffer.asUint8List(
            encoded.offsetInBytes,
            encoded.lengthInBytes,
          );
        }
      } finally {
        pixels.dispose();
      }
    } finally {
      image.dispose();
    }
  }
  return null;
}
