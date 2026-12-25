import 'package:collection/collection.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'spring.dart';

/// Digits that roll to their new value. A place that comes or goes opens or
/// closes its width as it fades.
class RollingNumber extends StatefulWidget {
  const RollingNumber(this.text, {super.key, required this.style});

  /// Digits roll; anything else fades in place.
  final String text;
  final TextStyle style;

  /// The room a number of so many [places] takes.
  static double widthOf(BuildContext context, int places, TextStyle style) =>
      _digitOf(context, style).size.width * places;

  @override
  State<RollingNumber> createState() => _RollingNumberState();
}

class _Place {
  _Place(this.position, this.character, {required this.enters});

  static List<_Place> of(String text, {required bool enters}) {
    final characters = text.split('');
    return [
      for (final (index, character) in characters.indexed)
        _Place(characters.length - index, character, enters: enters),
    ];
  }

  /// Counted from the right, so that ones stay ones as a number grows.
  final int position;
  final String character;
  final bool enters;
  bool leaves = false;

  late final int? digit = int.tryParse(character);
  late final Key key = ValueKey(
    digit == null ? '$position$character' : '$position',
  );
}

class _RollingNumberState extends State<RollingNumber> {
  late List<_Place> _places = _Place.of(widget.text, enters: false);

  @override
  void didUpdateWidget(RollingNumber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text == widget.text) {
      return;
    }
    final next = _Place.of(widget.text, enters: true);
    if (MediaQuery.disableAnimationsOf(context)) {
      _places = next;
      return;
    }
    final kept = {for (final place in next) place.key};
    _places = [
      for (final place in _places)
        if (!kept.contains(place.key)) place..leaves = true,
      ...next,
    ];
    mergeSort(_places, compare: (a, b) => b.position - a.position);
  }

  @override
  Widget build(BuildContext context) {
    final (size: digit, :baseline) = _digitOf(context, widget.style);
    return Semantics(
      label: widget.text,
      excludeSemantics: true,
      child: _SetBaseline(
        baseline: baseline,
        child: SizedBox(
          height: digit.height,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final place in _places)
                SpringBuilder(
                  key: place.key,
                  value: place.leaves ? 0 : 1,
                  from: place.enters ? 0 : 1,
                  spring: Springs.size,
                  onRest: () {
                    if (place.leaves && mounted) {
                      setState(() => _places.remove(place));
                    }
                  },
                  builder: (context, share, child) => ClipRect(
                    clipBehavior: share == 1 ? Clip.none : Clip.hardEdge,
                    child: Align(
                      alignment: Alignment.centerRight,
                      widthFactor: share.clamp(0.0, 1.0),
                      child: Opacity(
                        opacity: share.clamp(0.0, 1.0),
                        child: child,
                      ),
                    ),
                  ),
                  child: switch (place.digit) {
                    final value? => _RollingDigit(
                      value: value,
                      size: digit,
                      style: widget.style,
                    ),
                    null => Text(
                      place.character,
                      style: widget.style,
                      maxLines: 1,
                    ),
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

({Size size, double baseline}) _digitOf(
  BuildContext context,
  TextStyle? style,
) {
  final painter = TextPainter(
    text: TextSpan(text: '0', style: style),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final digit = (
    size: painter.size,
    baseline: painter.computeDistanceToActualBaseline(TextBaseline.alphabetic),
  );
  painter.dispose();
  return digit;
}

/// Stands on the baseline of a digit at rest. The one a digit rolling past
/// has would carry the words beside the number up and down with it.
class _SetBaseline extends SingleChildRenderObjectWidget {
  const _SetBaseline({required this.baseline, super.child});

  final double baseline;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSetBaseline(baseline);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSetBaseline renderObject,
  ) => renderObject.baseline = baseline;
}

class _RenderSetBaseline extends RenderProxyBox {
  _RenderSetBaseline(this._baseline);

  double _baseline;
  set baseline(double value) {
    if (value != _baseline) {
      _baseline = value;
      markNeedsLayout();
    }
  }

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) => _baseline;

  @override
  double computeDryBaseline(BoxConstraints constraints, TextBaseline _) =>
      _baseline;
}

/// A line of text whose numbers roll to their new value. Where the words
/// around them change, the whole line fades over. Of a line too long, the
/// longest of the words are cut short.
class RollingText extends StatelessWidget {
  const RollingText(
    this.text, {
    super.key,
    this.style,
    this.alignment = AlignmentDirectional.centerStart,
  });

  static final _part = RegExp(r'\d+|\D+');
  static final _digits = RegExp(r'\d+');

  final String text;
  final TextStyle? style;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(this.style);
    final parts = [for (final match in _part.allMatches(text)) match[0]!];
    final words = parts.where((part) => !part.startsWith(_digits)).toList();
    final longest = maxBy(words, (part) => part.length);
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: SpringSwap(
        alignment: alignment,
        resizes: false,
        // Digits are not as tall as the words of a script that takes another
        // font, so it is the baseline they share.
        child: Row(
          key: ValueKey(text.replaceAll(_digits, '0')),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            for (final part in parts)
              if (part.startsWith(_digits))
                RollingNumber(part, style: style)
              else if (identical(part, longest))
                Flexible(child: _word(part, style))
              else
                _word(part, style),
          ],
        ),
      ),
    );
  }

  static Widget _word(String word, TextStyle style) => Text(
    word,
    maxLines: 1,
    softWrap: false,
    overflow: TextOverflow.ellipsis,
    style: style,
  );
}

class _RollingDigit extends StatelessWidget {
  const _RollingDigit({
    required this.value,
    required this.size,
    required this.style,
  });

  final int value;
  final Size size;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return SpringBuilder(
      value: value.toDouble(),
      spring: Springs.layout,
      epsilon: 0.004,
      builder: (context, shown, _) {
        final base = shown.floor();
        final part = shown - base;
        Widget at(int digit, double offset) => Positioned(
          left: 0,
          top: offset * size.height,
          child: Opacity(
            opacity: (1 - offset.abs()).clamp(0.0, 1.0),
            child: Text('${(digit % 10 + 10) % 10}', style: style, maxLines: 1),
          ),
        );
        return SizedBox(
          width: size.width,
          height: size.height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              at(base, -part),
              if (part > 0.001) at(base + 1, 1 - part),
            ],
          ),
        );
      },
    );
  }
}
