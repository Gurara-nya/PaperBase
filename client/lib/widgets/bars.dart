import 'dart:math' as math;

import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';

import '../ui/dash/dash.dart';
import '../ui/ui.dart';

/// One bar a day, today last and in the accent color. Every bar grows and
/// shrinks on its own spring, also when the scale changes.
class DailyBars extends StatefulWidget {
  const DailyBars({super.key, required this.values, required this.unit});

  final List<int> values;

  /// "篇", "次".
  final String unit;

  @override
  State<DailyBars> createState() => _DailyBarsState();
}

class _DailyBarsState extends State<DailyBars> {
  int? _over;

  /// The note fades out over the bar it was last at.
  int _last = 0;

  void _point(Offset? position, double width) {
    final count = widget.values.length;
    final next = position == null
        ? null
        : (position.dx / width * count).floor().clamp(0, count - 1);
    if (next != _over) {
      setState(() {
        _over = next;
        _last = next ?? _last;
      });
    }
  }

  String _dayOf(int index) {
    final ago = widget.values.length - 1 - index;
    if (ago < 2) {
      return ago == 0 ? '今天' : '昨天';
    }
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day - ago);
    return '${day.month} 月 ${day.day} 日';
  }

  @override
  Widget build(BuildContext context) {
    final colors = DashboardColors.of(context);
    final colorScheme = context.colorScheme;
    final values = widget.values;
    final top = math.max(1, values.fold(0, math.max));
    final over = _over;
    return Semantics(
      label: [
        for (final (index, value) in values.indexed)
          '${_dayOf(index)} $value ${widget.unit}',
      ].join('，'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final slot = constraints.maxWidth / values.length;
          final width = math.min(24.0, math.max(2.0, slot - 3));
          return MouseRegion(
            onHover: (event) =>
                _point(event.localPosition, constraints.maxWidth),
            onExit: (_) => _point(null, 1),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) =>
                  _point(details.localPosition, constraints.maxWidth),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (index, value) in values.indexed)
                          Expanded(
                            child: Align(
                              alignment: Alignment.bottomCenter,
                              child: SpringBuilder(
                                from: 0,
                                value: value / top,
                                spring: Springs.layout,
                                builder: (context, share, _) => _Bar(
                                  share: share,
                                  width: width,
                                  color: index == over
                                      ? colorScheme.onSurfaceVariant
                                      : index == values.length - 1
                                      ? colorScheme.primary
                                      : colors.track,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Positioned(
                    top: -30,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: SpringFade(
                        visible: over != null,
                        child: _BarNote(
                          center: slot * (_last + 0.5),
                          width: constraints.maxWidth,
                          text:
                              '${_dayOf(_last)} · ${values[_last]} ${widget.unit}',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.share, required this.width, required this.color});

  final double share;
  final double width;
  final Color color;

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    heightFactor: share.clamp(0.0, 1.0),
    alignment: Alignment.bottomCenter,
    child: AnimatedContainer(
      duration: context.motionDuration(midDuration),
      width: width,
      // A day without any keeps a mark on the baseline.
      constraints: const BoxConstraints(minHeight: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(math.min(4, width / 2)),
        ),
      ),
    ),
  );
}

/// Follows the pointed bar on a spring.
class _BarNote extends StatelessWidget {
  const _BarNote({
    required this.center,
    required this.width,
    required this.text,
  });

  final double center;
  final double width;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SpringBuilder(
      value: (center / width).clamp(0.0, 1.0) * 2 - 1,
      spring: Springs.page,
      builder: (context, x, child) =>
          Align(alignment: Alignment(x.clamp(-1, 1), 0), child: child),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: ShapeDecoration(
          color: colorScheme.inverseSurface,
          shape: AppShape.all(9),
        ),
        child: SwapText(
          text,
          alignment: Alignment.center,
          style: AppTextStyle.caption1
              .of(context)
              .toTabular
              .copyWith(color: colorScheme.onInverseSurface),
        ),
      ),
    );
  }
}

/// Named amounts on one baseline, each bar on its own spring.
class NamedBars extends StatelessWidget {
  const NamedBars({super.key, required this.rows, this.onTap});

  final List<({String name, int value})> rows;
  final void Function(int index)? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final colors = DashboardColors.of(context);
    final top = rows.fold(1, (most, row) => math.max(most, row.value));
    final style = AppTextStyle.caption1.of(context).toTabular;
    final numbers = AppTextStyle.caption1
        .of(context, emphasized: true)
        .toTabular;
    // All rows leave as much room as the longest number takes, so the bars
    // keep one measure.
    final room = RollingNumber.widthOf(
      context,
      math.max(3, '$top'.length),
      numbers,
    );
    return Column(
      children: [
        for (final (index, row) in rows.indexed)
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap == null ? null : () => onTap!(index),
              child: FittedRow(
                child: Row(
                  spacing: 10,
                  children: [
                    SizedBox(
                      width: 26 * MediaQuery.textScalerOf(context).scale(1),
                      child: Text(
                        row.name,
                        maxLines: 1,
                        softWrap: false,
                        style: style.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: SpringBuilder(
                        from: 0,
                        value: row.value / top,
                        spring: Springs.layout,
                        builder: (context, share, _) => FractionallySizedBox(
                          widthFactor: share.clamp(0.0, 1.0),
                          alignment: AlignmentDirectional.centerStart,
                          child: Container(
                            height: 6,
                            constraints: const BoxConstraints(minWidth: 2),
                            decoration: BoxDecoration(
                              color: row.value == 0
                                  ? colors.track
                                  : colorScheme.primary,
                              borderRadius: const BorderRadius.horizontal(
                                right: Radius.circular(3),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SpringBuilder(
                      value: room,
                      spring: Springs.layout,
                      builder: (context, width, child) =>
                          SizedBox(width: math.max(0, width), child: child),
                      child: OverflowBox(
                        alignment: AlignmentDirectional.centerEnd,
                        maxWidth: double.infinity,
                        fit: OverflowBoxFit.deferToChild,
                        child: RollingNumber('${row.value}', style: numbers),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Keeps a row's own height in a slot that may be a little lower, scaling it
/// down instead of overflowing.
class FittedRow extends StatelessWidget {
  const FittedRow({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(width: constraints.maxWidth, child: child),
    ),
  );
}
