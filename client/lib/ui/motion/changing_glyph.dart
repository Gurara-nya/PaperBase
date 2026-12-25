import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'spring.dart';

/// A glyph that may become another while it is seen: the old one fades over to
/// the new.
class ChangingGlyph extends StatelessWidget {
  const ChangingGlyph(
    this.glyph, {
    super.key,
    this.filled,
    this.size,
    this.color,
  });

  final Glyph glyph;

  /// For something that is on or off: an outline while it is off. As glyphs are
  /// around it when null.
  final bool? filled;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SpringSwap(
    alignment: Alignment.center,
    resizes: false,
    child: KeyedSubtree(
      key: ValueKey(glyph),
      child: IconTheme.merge(
        data: IconThemeData(size: size, color: color),
        child: switch (filled) {
          final filled? => AnimatedGlyph(glyph: glyph, filled: filled),
          null => GlyphIcon(glyph),
        },
      ),
    ),
  );
}

/// The same for the glyph on its plate that a row begins with.
class ChangingBadge extends StatelessWidget implements ListLeadingSpace {
  const ChangingBadge(this.glyph, {super.key});

  final Glyph glyph;

  @override
  ListLeadingFit leadingFitIn(BuildContext context) =>
      const ListLeadingFit.badge();

  @override
  Widget build(BuildContext context) => SpringSwap(
    alignment: Alignment.center,
    resizes: false,
    child: KeyedSubtree(
      key: ValueKey(glyph),
      child:
          ListLeadingStyle.maybeOf(context)?.apply(GlyphIcon(glyph)) ??
          GlyphIcon(glyph),
    ),
  );
}
