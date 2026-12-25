import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

/// Pages wider than this on screen are tiring to read.
const readerPageWidth = 900.0;

/// A page fitted to the width stays fitted while the window or the pane beside
/// it changes, with the same line at the top.
class ReaderSizing extends PdfViewerSizeDelegateProvider {
  const ReaderSizing();

  @override
  PdfViewerSizeDelegate create() => _ReaderSizing();

  @override
  bool operator ==(Object other) => other is ReaderSizing;

  @override
  int get hashCode => 7;
}

class _ReaderSizing extends PdfViewerSizeDelegateLegacy {
  _ReaderSizing()
    : super(
        maxScale: 6,
        minScale: 0.1,
        useAlternativeFitScaleAsMinScale: true,
        onePassRenderingScaleThreshold: 200 / 72,
        calculateInitialZoom: null,
      );

  PdfViewerController? _viewer;

  @override
  void init(PdfViewerController controller) {
    super.init(controller);
    _viewer = controller;
  }

  @override
  void dispose() {
    _viewer = null;
    super.dispose();
  }

  @override
  PdfViewerLayoutMetrics calculateMetrics({
    required Size viewSize,
    required PdfPageLayout? layout,
    required int? pageNumber,
    required double pageMargin,
    required EdgeInsets? boundaryMargin,
  }) {
    final own = super.calculateMetrics(
      viewSize: viewSize,
      layout: layout,
      pageNumber: pageNumber,
      pageMargin: pageMargin,
      boundaryMargin: boundaryMargin,
    );
    if (layout == null || layout.documentSize.width <= 0) {
      return own;
    }
    final home =
        math.min(viewSize.width, readerPageWidth) / layout.documentSize.width;
    return PdfViewerLayoutMetrics(
      minScale: math.min(own.minScale, home),
      maxScale: own.maxScale,
      coverScale: home,
      alternativeFitScale: own.alternativeFitScale,
    );
  }

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) {
    final viewer = _viewer;
    final fitted =
        (currentZoom - oldState.coverScale).abs() < oldState.coverScale * 0.01;
    if (viewer == null || isLayoutChanged || !fitted) {
      super.onLayoutUpdate(
        oldState: oldState,
        newState: newState,
        currentZoom: currentZoom,
        oldVisibleRect: oldVisibleRect,
        anchorPageNumber: anchorPageNumber,
        isLayoutChanged: isLayoutChanged,
        isViewSizeChanged: isViewSizeChanged,
      );
      return;
    }
    final zoom = newState.coverScale;
    final size = newState.viewSize;
    viewer.value = viewer.calcMatrixForClampedToNearestBoundary(
      viewer.calcMatrixFor(
        Offset(
          newState.layout!.documentSize.width / 2,
          oldVisibleRect.top + size.height / zoom / 2,
        ),
        zoom: zoom,
        viewSize: size,
      ),
      viewSize: size,
    );
  }
}
