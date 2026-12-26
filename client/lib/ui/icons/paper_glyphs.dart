import 'dart:ui' show Offset;

import 'package:prism_ui/icons/icons.dart';

/// Glyphs FlClash has no use for, drawn on the same 24 grid and stroke.
abstract final class PaperGlyphs {
  /// Two standing books and a leaning one.
  static const library = Glyph([
    GlyphBox(3, 3.5, 8, 20.5, 1.8),
    GlyphBox(8, 3.5, 13, 20.5, 1.8),
    GlyphPolyline([
      GlyphVertex(14.4, 6, 1.6),
      GlyphVertex(18.6, 4.9, 1.6),
      GlyphVertex(22, 18.9, 1.6),
      GlyphVertex(17.8, 20, 1.6),
    ], closed: true),
    GlyphPolyline([
      GlyphVertex(3.2, 8),
      GlyphVertex(7.8, 8),
    ], role: GlyphRole.detail),
    GlyphPolyline([
      GlyphVertex(8.2, 16),
      GlyphVertex(12.8, 16),
    ], role: GlyphRole.detail),
  ]);

  static const openBook = Glyph([
    GlyphPath(
      'M12 6.2C10.2 4.7 7.4 4 4.4 4C3.6 4 3 4.6 3 5.4V17.2C3 18 3.6 18.6 '
      '4.4 18.6C7.4 18.6 10.2 19.3 12 20.8C13.8 19.3 16.6 18.6 19.6 18.6'
      'C20.4 18.6 21 18 21 17.2V5.4C21 4.6 20.4 4 19.6 4C16.6 4 13.8 4.7 '
      '12 6.2Z',
    ),
    GlyphPolyline([
      GlyphVertex(12, 6.4),
      GlyphVertex(12, 20.4),
    ], role: GlyphRole.detail),
  ]);

  /// Linked nodes, for the knowledge base and its graph.
  static const graph = Glyph([
    GlyphCircle(12, 5.6, 2.7),
    GlyphCircle(5.4, 17, 2.7),
    GlyphCircle(18.6, 17, 2.7),
    GlyphLink(Offset(12, 5.6), Offset(5.4, 17), 2.7),
    GlyphLink(Offset(12, 5.6), Offset(18.6, 17), 2.7),
    GlyphLink(Offset(5.4, 17), Offset(18.6, 17), 2.7),
  ]);

  /// A page under a check mark: a manuscript being reviewed.
  static const review = Glyph([
    GlyphPath(
      'M19 11.2V5.5C19 4.1 17.9 3 16.5 3H6.5C5.1 3 4 4.1 4 5.5V18.5C4 19.9 '
      '5.1 21 6.5 21H10.5',
    ),
    GlyphPolyline([
      GlyphVertex(8, 7.8),
      GlyphVertex(15, 7.8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8, 11.8),
      GlyphVertex(12, 11.8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(13.2, 17.6),
      GlyphVertex(16, 20.4, 0.6),
      GlyphVertex(21, 14.6),
    ], role: GlyphRole.line),
  ]);

  static const quote = Glyph([
    GlyphPath(
      'M10 6.5C6.6 7.3 4.5 9.6 4.5 13.2V15.2C4.5 16.5 5.5 17.5 6.8 17.5'
      'C8.1 17.5 9.1 16.5 9.1 15.2C9.1 13.9 8.1 12.9 6.8 12.9H4.6',
      role: GlyphRole.line,
    ),
    GlyphPath(
      'M19.6 6.5C16.2 7.3 14.1 9.6 14.1 13.2V15.2C14.1 16.5 15.1 17.5 16.4 '
      '17.5C17.7 17.5 18.7 16.5 18.7 15.2C18.7 13.9 17.7 12.9 16.4 12.9H14.2',
      role: GlyphRole.line,
    ),
  ]);

  static const highlighter = Glyph([
    GlyphPolyline([
      GlyphVertex(8.4, 13, 1),
      GlyphVertex(16.2, 3.6, 1.4),
      GlyphVertex(20.8, 7.6, 1.4),
      GlyphVertex(12.8, 16.8, 1),
      GlyphVertex(9.4, 16.9, 0.8),
    ], closed: true),
    GlyphPolyline([
      GlyphVertex(9, 15.6),
      GlyphVertex(6.4, 18.2),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(4, 21),
      GlyphVertex(20, 21),
    ], role: GlyphRole.line),
  ]);

  static const note = Glyph([
    GlyphPath(
      'M4 6.5C4 5.1 5.1 4 6.5 4H17.5C18.9 4 20 5.1 20 6.5V13.5L13.5 20H6.5'
      'C5.1 20 4 18.9 4 17.5Z',
    ),
    GlyphPath(
      'M19.8 13.5H15.7C14.5 13.5 13.5 14.5 13.5 15.7V19.8',
      role: GlyphRole.detail,
    ),
    GlyphPolyline([
      GlyphVertex(8, 9),
      GlyphVertex(15, 9),
    ], role: GlyphRole.detail),
  ]);

  static const bookmark = Glyph([
    GlyphPath(
      'M6 5.6C6 4.2 7.1 3 8.6 3H15.4C16.9 3 18 4.2 18 5.6V20.3C18 20.9 17.3 '
      '21.2 16.8 20.8L12 17L7.2 20.8C6.7 21.2 6 20.9 6 20.3Z',
    ),
  ]);

  static const folder = Glyph([
    GlyphPath(
      'M3 7.2C3 5.6 4.2 4.5 5.7 4.5H8.7C9.4 4.5 10.1 4.8 10.6 5.3L12.1 7'
      'H18.3C19.8 7 21 8.2 21 9.7V16.8C21 18.3 19.8 19.5 18.3 19.5H5.7'
      'C4.2 19.5 3 18.3 3 16.8Z',
    ),
    GlyphPolyline([
      GlyphVertex(3.2, 10.8),
      GlyphVertex(20.8, 10.8),
    ], role: GlyphRole.detail),
  ]);

  static const tag = Glyph([
    GlyphPath(
      'M3.5 5.8C3.5 4.5 4.5 3.5 5.8 3.5H11.2C11.9 3.5 12.6 3.8 13.1 4.3'
      'L19.9 11.1C20.9 12.1 20.9 13.7 19.9 14.7L14.7 19.9C13.7 20.9 12.1 '
      '20.9 11.1 19.9L4.3 13.1C3.8 12.6 3.5 11.9 3.5 11.2Z',
    ),
    GlyphCircle(8.2, 8.2, 1.3, role: GlyphRole.detail),
  ]);

  /// A claim: a statement balanced between evidence for and against.
  static const balance = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 4),
      GlyphVertex(12, 20),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8, 20),
      GlyphVertex(16, 20),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5.5, 7),
      GlyphVertex(18.5, 7),
    ], role: GlyphRole.line),
    GlyphPath(
      'M2.8 13.6L5.5 7.2L8.2 13.6C7.6 15 6.6 15.6 5.5 15.6C4.4 15.6 3.4 15 2.8 13.6Z',
    ),
    GlyphPath(
      'M15.8 13.6L18.5 7.2L21.2 13.6C20.6 15 19.6 15.6 18.5 15.6C17.4 15.6 16.4 15 15.8 13.6Z',
    ),
  ]);

  static const grid = Glyph([
    GlyphBox(3.5, 3.5, 10.5, 10.5, 2),
    GlyphBox(13.5, 3.5, 20.5, 10.5, 2),
    GlyphBox(3.5, 13.5, 10.5, 20.5, 2),
    GlyphBox(13.5, 13.5, 20.5, 20.5, 2),
  ]);

  static const list = Glyph([
    GlyphCircle(4.6, 6, 1.1, solid: true),
    GlyphCircle(4.6, 12, 1.1, solid: true),
    GlyphCircle(4.6, 18, 1.1, solid: true),
    GlyphPolyline([
      GlyphVertex(9, 6),
      GlyphVertex(20.5, 6),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(9, 12),
      GlyphVertex(20.5, 12),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(9, 18),
      GlyphVertex(20.5, 18),
    ], role: GlyphRole.line),
  ]);

  static const outline = Glyph([
    GlyphPolyline([
      GlyphVertex(4, 6),
      GlyphVertex(20, 6),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8, 12),
      GlyphVertex(20, 12),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8, 18),
      GlyphVertex(16, 18),
    ], role: GlyphRole.line),
  ]);

  static const chat = Glyph([
    GlyphPath(
      'M12 4C16.7 4 20.5 7.2 20.5 11.3C20.5 15.4 16.7 18.6 12 18.6C11.1 18.6 '
      '10.2 18.5 9.4 18.2L5.6 20.2C5.1 20.4 4.6 20 4.7 19.5L5.2 16.3'
      'C4.1 15 3.5 13.3 3.5 11.3C3.5 7.2 7.3 4 12 4Z',
    ),
    GlyphPolyline([
      GlyphVertex(8.5, 11.3),
      GlyphVertex(15.5, 11.3),
    ], role: GlyphRole.detail),
  ]);

  static const zoomIn = Glyph([
    GlyphCircle(10.5, 10.5, 6.8),
    GlyphPolyline([
      GlyphVertex(15.6, 15.6),
      GlyphVertex(20.6, 20.6),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(10.5, 7.8),
      GlyphVertex(10.5, 13.2),
    ], role: GlyphRole.detail),
    GlyphPolyline([
      GlyphVertex(7.8, 10.5),
      GlyphVertex(13.2, 10.5),
    ], role: GlyphRole.detail),
  ]);

  static const zoomOut = Glyph([
    GlyphCircle(10.5, 10.5, 6.8),
    GlyphPolyline([
      GlyphVertex(15.6, 15.6),
      GlyphVertex(20.6, 20.6),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(7.8, 10.5),
      GlyphVertex(13.2, 10.5),
    ], role: GlyphRole.detail),
  ]);

  static const fitWidth = Glyph([
    GlyphBox(3, 5, 21, 19, 2.8),
    GlyphPolyline([
      GlyphVertex(9, 9),
      GlyphVertex(6, 12, 0.5),
      GlyphVertex(9, 15),
    ], role: GlyphRole.detail),
    GlyphPolyline([
      GlyphVertex(15, 9),
      GlyphVertex(18, 12, 0.5),
      GlyphVertex(15, 15),
    ], role: GlyphRole.detail),
  ]);

  static const panelRight = Glyph([
    GlyphBox(3, 4.5, 21, 19.5, 3),
    GlyphPolyline([
      GlyphVertex(14.5, 4.8),
      GlyphVertex(14.5, 19.2),
    ], role: GlyphRole.detail),
  ]);

  static const lightbulb = Glyph([
    GlyphPath(
      'M12 3C8.4 3 5.8 5.7 5.8 9C5.8 11.2 6.9 12.8 8.2 14C8.8 14.6 9.2 15.2 '
      '9.2 16H14.8C14.8 15.2 15.2 14.6 15.8 14C17.1 12.8 18.2 11.2 18.2 9'
      'C18.2 5.7 15.6 3 12 3Z',
    ),
    GlyphPolyline([
      GlyphVertex(9.8, 20.5),
      GlyphVertex(14.2, 20.5),
    ], role: GlyphRole.line),
  ]);

  static const flask = Glyph([
    GlyphPath(
      'M9.5 3.5V9L4.6 17.4C3.8 18.8 4.8 20.5 6.4 20.5H17.6C19.2 20.5 20.2 '
      '18.8 19.4 17.4L14.5 9V3.5',
    ),
    GlyphPolyline([
      GlyphVertex(8, 3.5),
      GlyphVertex(16, 3.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(7.4, 14.5),
      GlyphVertex(16.6, 14.5),
    ], role: GlyphRole.detail),
  ]);

  static const table = Glyph([
    GlyphBox(3, 4.5, 21, 19.5, 2.8),
    GlyphPolyline([
      GlyphVertex(3.2, 9.8),
      GlyphVertex(20.8, 9.8),
    ], role: GlyphRole.detail),
    GlyphPolyline([
      GlyphVertex(9.4, 10),
      GlyphVertex(9.4, 19.2),
    ], role: GlyphRole.detail),
  ]);

  static const question = Glyph([
    GlyphCircle(12, 12, 9),
    GlyphPath(
      'M9.4 9.6C9.4 8.1 10.6 7.1 12.1 7.1C13.6 7.1 14.7 8.1 14.7 9.4'
      'C14.7 11.4 12.1 11.5 12.1 13.4',
      role: GlyphRole.detail,
    ),
    GlyphCircle(12.1, 16.6, 1.05, role: GlyphRole.detail, solid: true),
  ]);

  static const robot = Glyph([
    GlyphBox(4, 8, 20, 19.5, 3.6),
    GlyphPolyline([
      GlyphVertex(12, 7.8),
      GlyphVertex(12, 4),
    ], role: GlyphRole.line),
    GlyphCircle(9, 13.4, 1.25, role: GlyphRole.detail, solid: true),
    GlyphCircle(15, 13.4, 1.25, role: GlyphRole.detail, solid: true),
    GlyphPolyline([
      GlyphVertex(1.8, 12.4),
      GlyphVertex(1.8, 15.4),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(22.2, 12.4),
      GlyphVertex(22.2, 15.4),
    ], role: GlyphRole.line),
  ]);

  /// Microphone capsule on a U-yoke and stand, for streaming voice input.
  static const mic = Glyph([
    GlyphBox(9, 3, 15, 13.2, 3),
    GlyphPath(
      'M5.6 10.6C5.6 14.1 8.5 17 12 17C15.5 17 18.4 14.1 18.4 10.6',
      role: GlyphRole.line,
    ),
    GlyphPolyline([
      GlyphVertex(12, 17.2),
      GlyphVertex(12, 20.8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8.8, 20.8),
      GlyphVertex(15.2, 20.8),
    ], role: GlyphRole.detail),
  ]);

  /// Stop recording square inside a ring.
  static const stopCircle = Glyph([
    GlyphCircle(12, 12, 8.8),
    GlyphBox(9.1, 9.1, 14.9, 14.9, 1.4, role: GlyphRole.detail),
  ]);

  /// Thinking / reasoning nodes inside a thought contour.
  static const thinking = Glyph([
    GlyphPath(
      'M9.2 4.2C6.4 4.2 4.3 6.3 4.3 9C4.3 10.5 4.9 11.7 5.9 12.6'
      'C5.4 13.4 5.2 14.2 5.2 15.1C5.2 17.6 7.2 19.6 9.8 19.6H14.2'
      'C16.8 19.6 18.8 17.6 18.8 15.1C18.8 14.2 18.6 13.4 18.1 12.6'
      'C19.1 11.7 19.7 10.5 19.7 9C19.7 6.3 17.6 4.2 14.8 4.2'
      'C13.8 4.2 12.8 4.5 12 5.1C11.2 4.5 10.2 4.2 9.2 4.2Z',
    ),
    GlyphCircle(9.5, 11.2, 1.1, role: GlyphRole.detail, solid: true),
    GlyphCircle(14.5, 11.2, 1.1, role: GlyphRole.detail, solid: true),
    GlyphPolyline([
      GlyphVertex(9.6, 15.2),
      GlyphVertex(14.4, 15.2),
    ], role: GlyphRole.detail),
  ]);

  /// Arrow descending into a tray, for in-app software updates.
  static const download = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 3.6),
      GlyphVertex(12, 14.8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8.2, 11.2),
      GlyphVertex(12, 15, 0.5),
      GlyphVertex(15.8, 11.2),
    ], role: GlyphRole.line),
    GlyphPath(
      'M4.2 15.6V18.2C4.2 19.5 5.2 20.5 6.5 20.5H17.5C18.8 20.5 19.8 19.5 19.8 18.2V15.6',
      role: GlyphRole.line,
    ),
  ]);
}
