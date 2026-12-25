import 'package:flutter/widgets.dart';

import 'motion_column.dart';
import 'spring.dart';

class _Slot {
  _Slot(this.child, {required this.enters}) : key = child.key!;

  final Key key;
  Widget child;

  /// Whether it came when the row stood already.
  final bool enters;
  bool leaving = false;
}

/// A row whose children may come and go, such as the buttons of a bar that
/// runs out of room. One that comes makes its own room and one that goes gives
/// it back, so that the others slide along.
class MotionRow extends StatefulWidget {
  const MotionRow({super.key, this.gap = 0, required this.children});

  /// Ahead of every child, the first one too, so that which one is first makes
  /// no difference to the others.
  final double gap;

  /// Every one needs a key.
  final List<Widget> children;

  @override
  State<MotionRow> createState() => _MotionRowState();
}

class _MotionRowState extends State<MotionRow> {
  late var _slots = [
    for (final child in widget.children) _Slot(child, enters: false),
  ];

  @override
  void didUpdateWidget(MotionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final known = {for (final slot in _slots) slot.key: slot};
    final next = [
      for (final child in widget.children)
        (known.remove(child.key) ?? _Slot(child, enters: true))
          ..child = child
          ..leaving = false,
    ];
    for (final slot in known.values) {
      slot.leaving = true;
    }
    _slots = withLeaving(_slots, next);
  }

  void _drop(_Slot slot) {
    if (slot.leaving && mounted) {
      setState(() => _slots = [..._slots]..remove(slot));
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final slot in _slots)
        SpringBuilder(
          key: slot.key,
          from: slot.enters ? 0 : null,
          value: slot.leaving ? 0 : 1,
          spring: Springs.size,
          onRest: () => _drop(slot),
          builder: (context, value, child) {
            final share = value.clamp(0.0, 1.0);
            return Align(
              widthFactor: share,
              heightFactor: 1,
              child: Fade(
                opacity: share * share,
                child: Transform.scale(scale: 0.6 + 0.4 * value, child: child),
              ),
            );
          },
          child: ExcludeFocus(
            excluding: slot.leaving,
            child: IgnorePointer(
              ignoring: slot.leaving,
              child: Padding(
                padding: EdgeInsetsDirectional.only(start: widget.gap),
                child: slot.child,
              ),
            ),
          ),
        ),
    ],
  );
}
