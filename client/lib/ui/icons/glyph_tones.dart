import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'app_glyphs.dart';
import 'paper_glyphs.dart';

/// The badge color of a settings row's glyph, by what the row is about.
final _glyphTones = <Glyph, GlyphTone>{
  AppGlyphs.importFile: GlyphTone.data,
  AppGlyphs.dataUsage: GlyphTone.data,
  AppGlyphs.backupRestore: GlyphTone.data,
  AppGlyphs.resources: GlyphTone.data,
  AppGlyphs.memory: GlyphTone.data,
  PaperGlyphs.folder: GlyphTone.data,
  PaperGlyphs.tag: GlyphTone.data,
  PaperGlyphs.library: GlyphTone.data,
  AppGlyphs.eye: GlyphTone.settings,
  AppGlyphs.paintbrush: GlyphTone.settings,
  AppGlyphs.keyboard: GlyphTone.settings,
  AppGlyphs.sliders: GlyphTone.settings,
  AppGlyphs.key: GlyphTone.settings,
  AppGlyphs.layers: GlyphTone.settings,
  AppGlyphs.settings: GlyphTone.settings,
  AppGlyphs.motion: GlyphTone.settings,
  PaperGlyphs.openBook: GlyphTone.settings,
  AppGlyphs.logs: GlyphTone.system,
  AppGlyphs.info: GlyphTone.system,
  AppGlyphs.clock: GlyphTone.system,
  AppGlyphs.warning: GlyphTone.system,
  AppGlyphs.copy: GlyphTone.system,
  AppGlyphs.gavel: GlyphTone.system,
  AppGlyphs.broom: GlyphTone.system,
  PaperGlyphs.flask: GlyphTone.system,
};

GlyphTone glyphToneOf(Glyph glyph) =>
    _glyphTones[glyph] ?? GlyphTone.connection;
