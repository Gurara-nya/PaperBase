import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/liquid_glass.dart' show LiquidGlassFade;

/// How a spring pulls: [stiffness] sets the pace, [ratio] below 1 overshoots.
class SpringSpec {
  const SpringSpec(this.stiffness, this.ratio);

  final double stiffness;
  final double ratio;
}

abstract final class Springs {
  /// Cards and rows finding their new place.
  static const layout = SpringSpec(230, 0.84);

  /// Marks and badges that may bounce.
  static const lively = SpringSpec(300, 0.66);

  /// Sizes that carry other content along, which must not overshoot.
  static const size = SpringSpec(320, 1);

  /// Opacity and color.
  static const fade = SpringSpec(420, 1);

  /// A page or a pane crossing the window.
  static const page = SpringSpec(260, 0.9);
}

/// A render object that fades children as it paints them, so that nothing in
/// the tree but itself can tell how much of a child is to be seen.
abstract interface class FadesChildren {
  double opacityOf(RenderObject child);
}

/// The longest step a motion takes in one frame. A frame that took longer
/// slows it down instead of having it skip a stretch.
const longestStep = Duration(microseconds: 33333);

/// Clamps a ticker's elapsed time into spring steps.
class StepClock {
  Duration? _last;

  void reset() => _last = null;

  double advance(Duration elapsed) {
    final last = _last;
    _last = elapsed;
    if (last == null) {
      return 1 / 120;
    }
    final step = (elapsed - last).inMicroseconds;
    return step.clamp(0, longestStep.inMicroseconds) / 1e6;
  }
}

/// Hands out tickers whose time never leaps, for a motion that runs by the
/// clock: a frame that took longer slows it down as well.
class SteadyTickers implements TickerProvider {
  const SteadyTickers(this._inner);

  static const _longest = Duration(microseconds: 1000000 ~/ 30);

  final TickerProvider _inner;

  @override
  Ticker createTicker(TickerCallback onTick) {
    var seen = Duration.zero;
    var shown = Duration.zero;
    return _inner.createTicker((elapsed) {
      if (elapsed < seen) {
        // Started anew.
        seen = Duration.zero;
        shown = Duration.zero;
      }
      final step = elapsed - seen;
      seen = elapsed;
      shown += step > _longest ? _longest : step;
      onTick(shown);
    });
  }
}

/// A displacement decaying to zero. Moving the target adds to the displacement
/// and keeps the velocity, so a motion redirected midway never restarts.
class SpringScalar {
  SpringScalar([this.x = 0, this.v = 0]);

  double x;
  double v;

  bool get isAtRest => x == 0 && v == 0;

  void stop() {
    x = 0;
    v = 0;
  }

  /// Advances by [dt] seconds; true while still moving.
  bool step(double dt, SpringSpec spec, {double epsilon = 0.05}) {
    if (isAtRest) {
      return false;
    }
    final omega = math.sqrt(spec.stiffness);
    final zeta = spec.ratio;
    if (zeta >= 1) {
      final decay = math.exp(-omega * dt);
      final b = v + omega * x;
      final next = (x + b * dt) * decay;
      v = (b - omega * (x + b * dt)) * decay;
      x = next;
    } else {
      final damped = omega * math.sqrt(1 - zeta * zeta);
      final decay = math.exp(-zeta * omega * dt);
      final cos = math.cos(damped * dt);
      final sin = math.sin(damped * dt);
      final b = (v + zeta * omega * x) / damped;
      final next = decay * (x * cos + b * sin);
      v =
          decay *
          (v * cos - (zeta * omega * v + omega * omega * x) / damped * sin);
      x = next;
    }
    if (x.abs() < epsilon && v.abs() < epsilon * 20) {
      stop();
      return false;
    }
    return true;
  }
}

/// A number that follows [target] with a spring, for whoever paints from it
/// without being built anew.
class SpringValue extends ChangeNotifier implements ValueListenable<double> {
  SpringValue({
    required TickerProvider vsync,
    required double value,
    this.spring = Springs.fade,
    this.epsilon = 0.001,
  }) : _target = value {
    _ticker = vsync.createTicker(_tick);
  }

  final SpringSpec spring;
  final double epsilon;
  final _clock = StepClock();
  final _offset = SpringScalar();
  late final Ticker _ticker;

  double _target;

  @override
  double get value => _target + _offset.x;

  double get target => _target;

  /// Heads for [value] from where it is, at the speed it has.
  set target(double value) {
    if (value == _target) {
      return;
    }
    _offset.x += _target - value;
    _target = value;
    if (!_ticker.isActive) {
      _clock.reset();
      _ticker.start();
    }
  }

  /// Is at [value] at once, for a change nobody sees.
  void jumpTo(double value) {
    _offset.stop();
    _ticker.stop();
    if (value != _target) {
      _target = value;
      notifyListeners();
    }
  }

  void _tick(Duration elapsed) {
    final moving = _offset.step(
      _clock.advance(elapsed),
      spring,
      epsilon: epsilon,
    );
    if (!moving) {
      _ticker.stop();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

/// Follows [value] with a spring that keeps its speed when [value] changes
/// midway.
class SpringBuilder extends StatefulWidget {
  const SpringBuilder({
    super.key,
    required this.value,
    this.from,
    this.spring = Springs.layout,
    this.epsilon = 0.001,
    this.onRest,
    required this.builder,
    this.child,
  });

  final double value;

  /// Where the first build starts from; [value] itself when null.
  final double? from;
  final SpringSpec spring;
  final double epsilon;
  final VoidCallback? onRest;
  final Widget Function(BuildContext context, double value, Widget? child)
  builder;
  final Widget? child;

  @override
  State<SpringBuilder> createState() => _SpringBuilderState();
}

class _SpringBuilderState extends State<SpringBuilder>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _clock = StepClock();
  final _offset = SpringScalar();

  @override
  void initState() {
    super.initState();
    if (widget.from case final from? when from != widget.value) {
      _offset.x = from - widget.value;
      _start();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _offset.stop();
    }
  }

  @override
  void didUpdateWidget(SpringBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _offset.stop();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_ticker.isActive) {
            widget.onRest?.call();
          }
        });
      } else {
        _offset.x += oldWidget.value - widget.value;
        _start();
      }
    }
  }

  void _start() {
    if (!_ticker.isActive) {
      _clock.reset();
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final moving = _offset.step(
      _clock.advance(elapsed),
      widget.spring,
      epsilon: widget.epsilon,
    );
    if (!moving) {
      _ticker.stop();
    }
    setState(() {});
    if (!moving) {
      widget.onRest?.call();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, widget.value + _offset.x, widget.child);
}

/// Takes its child's size over time: a child that grows or shrinks moves its
/// neighbors along instead of throwing them.
class SpringSize extends StatefulWidget {
  const SpringSize({
    super.key,
    this.axis = Axis.vertical,
    this.alignment = AlignmentDirectional.topStart,
    this.spring = Springs.size,
    this.clips = true,
    required this.child,
  });

  final Axis axis;
  final AlignmentGeometry alignment;
  final SpringSpec spring;
  final bool clips;
  final Widget child;

  @override
  State<SpringSize> createState() => _SpringSizeState();
}

class _SpringSizeState extends State<SpringSize>
    with SingleTickerProviderStateMixin {
  @override
  Widget build(BuildContext context) => _SpringSizeBox(
    vsync: this,
    axis: widget.axis,
    alignment: widget.alignment.resolve(Directionality.of(context)),
    spring: widget.spring,
    clips: widget.clips,
    animates: !MediaQuery.disableAnimationsOf(context),
    child: widget.child,
  );
}

class _SpringSizeBox extends SingleChildRenderObjectWidget {
  const _SpringSizeBox({
    required this.vsync,
    required this.axis,
    required this.alignment,
    required this.spring,
    required this.clips,
    required this.animates,
    required super.child,
  });

  final TickerProvider vsync;
  final Axis axis;
  final Alignment alignment;
  final SpringSpec spring;
  final bool clips;
  final bool animates;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSpringSize(
    vsync: vsync,
    axis: axis,
    alignment: alignment,
    spring: spring,
    clips: clips,
    animates: animates,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSpringSize renderObject,
  ) {
    renderObject
      ..axis = axis
      ..alignment = alignment
      ..spring = spring
      ..clips = clips
      ..animates = animates;
  }
}

class _RenderSpringSize extends RenderProxyBox {
  _RenderSpringSize({
    required TickerProvider vsync,
    required this._axis,
    required this._alignment,
    required this.spring,
    required this.clips,
    required this.animates,
  }) {
    _ticker = vsync.createTicker(_tick);
  }

  late final Ticker _ticker;
  final _clock = StepClock();
  final _offset = SpringScalar();
  final _clip = LayerHandle<ClipRectLayer>();
  double? _extent;
  SpringSpec spring;
  bool clips;
  bool animates;

  Axis _axis;
  set axis(Axis value) {
    if (_axis != value) {
      _axis = value;
      _extent = null;
      markNeedsLayout();
    }
  }

  Alignment _alignment;
  set alignment(Alignment value) {
    if (_alignment != value) {
      _alignment = value;
      markNeedsPaint();
    }
  }

  void _tick(Duration elapsed) {
    if (!_offset.step(_clock.advance(elapsed), spring, epsilon: 0.1)) {
      _ticker.stop();
    }
    markNeedsLayout();
  }

  BoxConstraints _inner(BoxConstraints constraints) => _axis == Axis.vertical
      ? constraints.copyWith(minHeight: 0, maxHeight: double.infinity)
      : constraints.copyWith(minWidth: 0, maxWidth: double.infinity);

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    child?.getDryLayout(_inner(constraints)) ?? Size.zero,
  );

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => child?.getDryBaseline(_inner(constraints), baseline);

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_inner(constraints), parentUsesSize: true);
    final wanted = _axis == Axis.vertical
        ? child.size.height
        : child.size.width;
    // Wider than its place, a child makes do with that, as a line of text does
    // by an ellipsis. Coming to have less room is no change of its own.
    final limit = _axis == Axis.vertical
        ? double.infinity
        : constraints.maxWidth;
    if (wanted > limit) {
      child.layout(constraints.copyWith(minWidth: 0), parentUsesSize: true);
    }
    final extent = math.min(wanted, limit);
    final previous = _extent;
    _extent = wanted;
    if (previous != null && previous != wanted) {
      if (animates) {
        _offset.x += math.min(previous, limit) - extent;
        if (!_ticker.isActive) {
          _clock.reset();
          _ticker.start();
        }
      } else {
        _offset.stop();
      }
    }
    final shown = math.max(0.0, extent + _offset.x);
    size = constraints.constrain(
      _axis == Axis.vertical
          ? Size(child.size.width, shown)
          : Size(shown, child.size.height),
    );
  }

  Offset get _childOffset => _alignment.alongOffset(
    Offset(size.width - child!.size.width, size.height - child!.size.height),
  );

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      return;
    }
    if (clips && !_offset.isAtRest) {
      _clip.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        (context, offset) => context.paintChild(child!, offset + _childOffset),
        oldLayer: _clip.layer,
      );
    } else {
      _clip.layer = null;
      context.paintChild(child!, offset + _childOffset);
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final offset = _childOffset;
    transform.translateByDouble(offset.dx, offset.dy, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) {
      return false;
    }
    return result.addWithPaintOffset(
      offset: _childOffset,
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }

  @override
  void detach() {
    _ticker.stop();
    _offset.stop();
    super.detach();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clip.layer = null;
    super.dispose();
  }
}

/// [child] at [opacity], as [Opacity] shows it, but that glass in it goes on
/// showing what lies behind.
class Fade extends StatelessWidget {
  const Fade({super.key, required this.opacity, this.child});

  final double opacity;
  final Widget? child;

  @override
  Widget build(BuildContext context) =>
      LiquidGlassFade(opacity: AlwaysStoppedAnimation(opacity), child: child);
}

/// Opens and closes [child] along [axis] while it fades; the child stays in
/// the tree until it has gone.
class SpringReveal extends StatefulWidget {
  const SpringReveal({
    super.key,
    required this.visible,
    this.axis = Axis.vertical,
    this.alignment = AlignmentDirectional.topStart,
    this.spring = Springs.size,
    required this.child,
  });

  final bool visible;
  final Axis axis;
  final AlignmentGeometry alignment;
  final SpringSpec spring;
  final Widget child;

  @override
  State<SpringReveal> createState() => _SpringRevealState();
}

class _SpringRevealState extends State<SpringReveal> {
  late Widget _shown = widget.child;
  late bool _present = widget.visible;

  @override
  void didUpdateWidget(SpringReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) {
      _shown = widget.child;
      _present = true;
    }
  }

  void _handleRest() {
    if (!widget.visible && _present) {
      setState(() => _present = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SpringBuilder(
      value: widget.visible ? 1 : 0,
      spring: widget.spring,
      onRest: _handleRest,
      builder: (context, value, child) {
        if (!_present) {
          return const SizedBox.shrink();
        }
        final share = value.clamp(0.0, 1.0);
        return ClipRect(
          clipBehavior: share == 1 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: widget.alignment,
            widthFactor: widget.axis == Axis.horizontal ? share : null,
            heightFactor: widget.axis == Axis.vertical ? share : null,
            child: Fade(opacity: share, child: child),
          ),
        );
      },
      child: ExcludeFocus(
        excluding: !widget.visible,
        child: IgnorePointer(ignoring: !widget.visible, child: _shown),
      ),
    );
  }
}

/// Fades [child] in and out in place, growing a little from [scale]; what it
/// showed last stays until it has gone.
class SpringFade extends StatefulWidget {
  const SpringFade({
    super.key,
    required this.visible,
    this.scale = 1,
    this.alignment = Alignment.center,
    this.spring = Springs.fade,
    this.entersAtFirst = false,
    this.onGone,
    required this.child,
  });

  final bool visible;
  final double scale;
  final AlignmentGeometry alignment;
  final SpringSpec spring;

  /// Plays the entrance on the first build too.
  final bool entersAtFirst;

  /// After the last of it has faded.
  final VoidCallback? onGone;

  /// May be null once [visible] is off.
  final Widget? child;

  @override
  State<SpringFade> createState() => _SpringFadeState();
}

class _SpringFadeState extends State<SpringFade> {
  late Widget? _shown = widget.child;
  late bool _present = widget.visible;

  @override
  void didUpdateWidget(SpringFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) {
      _shown = widget.child;
      _present = true;
    }
  }

  void _handleRest() {
    if (!widget.visible && _present) {
      setState(() => _present = false);
      widget.onGone?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return SpringBuilder(
      from: widget.entersAtFirst ? 0 : null,
      value: widget.visible ? 1 : 0,
      spring: widget.spring,
      onRest: _handleRest,
      builder: (context, value, child) {
        if (!_present || child == null) {
          return const SizedBox.shrink();
        }
        final share = value.clamp(0.0, 1.0);
        return Fade(
          opacity: share,
          child: widget.scale == 1
              ? child
              : Transform.scale(
                  scale: widget.scale + (1 - widget.scale) * value,
                  alignment: widget.alignment.resolve(
                    Directionality.of(context),
                  ),
                  child: child,
                ),
        );
      },
      child: _shown == null
          ? null
          : IgnorePointer(ignoring: !widget.visible, child: _shown),
    );
  }
}

/// Swaps contents by cross-fading them while the box springs to the size of
/// the new one. Key the child to have it swapped.
class SpringSwap extends StatelessWidget {
  const SpringSwap({
    super.key,
    this.alignment = AlignmentDirectional.topStart,
    this.duration = const Duration(milliseconds: 260),
    this.resizes = true,
    this.axis = Axis.vertical,
    this.lift = 0,
    required this.child,
  });

  final AlignmentGeometry alignment;
  final Duration duration;

  /// Off where the parent gives a fixed size.
  final bool resizes;

  /// What of its size may change: its width where things stand beside it.
  final Axis axis;

  /// How far the incoming content rises into place.
  final double lift;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final switcher = AnimatedSwitcher(
      duration: still ? Duration.zero : duration,
      switchInCurve: const Interval(0.25, 1, curve: Curves.easeOutCubic),
      switchOutCurve: const Interval(0.45, 1, curve: Curves.easeInCubic),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: lift == 0
            ? child
            : AnimatedBuilder(
                animation: animation,
                builder: (_, child) => Transform.translate(
                  offset: Offset(0, lift * (1 - animation.value)),
                  child: child,
                ),
                child: child,
              ),
      ),
      layoutBuilder: (current, previous) =>
          _SwapStack(alignment: alignment, children: [...previous, ?current]),
      child: child,
    );
    return resizes
        ? SpringSize(axis: axis, alignment: alignment, child: switcher)
        : switcher;
  }
}

/// Lines of text one below the other. When one comes to need more or fewer
/// lines, as while a pane opens beside it, those below it glide along.
class TextColumn extends StatelessWidget {
  const TextColumn({super.key, this.spacing = 0, required this.children});

  final double spacing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    spacing: spacing,
    children: [
      for (final child in children) SpringSize(key: child.key, child: child),
    ],
  );
}

/// Text that may change while it is seen: the old one fades over to the new.
/// Where something stands right behind it, use [SwapText].
class ChangingText extends StatelessWidget {
  const ChangingText(
    this.text, {
    super.key,
    this.style,
    this.maxLines = 1,
    this.textAlign = TextAlign.start,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) => SpringSwap(
    alignment: textAlign == TextAlign.end
        ? AlignmentDirectional.topEnd
        : AlignmentDirectional.topStart,
    resizes: maxLines != 1,
    child: Text(
      text,
      key: ValueKey(text),
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      textAlign: textAlign,
      style: style,
    ),
  );
}

/// One line of text that fades over to the next, its width following along.
class SwapText extends StatelessWidget {
  const SwapText(
    this.text, {
    super.key,
    this.style,
    this.alignment = AlignmentDirectional.centerStart,
  });

  final String text;
  final TextStyle? style;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) => SpringSwap(
    axis: Axis.horizontal,
    alignment: alignment,
    child: Text(
      text,
      key: ValueKey(text),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: style,
    ),
  );
}

/// Takes the size of the last child, the one that stays. Those on their way
/// out keep the size and the state they had and hold nothing to it.
class _SwapStack extends MultiChildRenderObjectWidget {
  const _SwapStack({required this.alignment, super.children});

  final AlignmentGeometry alignment;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSwapStack(alignment.resolve(Directionality.maybeOf(context)));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSwapStack renderObject,
  ) => renderObject.alignment = alignment.resolve(
    Directionality.maybeOf(context),
  );
}

class _RenderSwapStack extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, MultiChildLayoutParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, MultiChildLayoutParentData> {
  _RenderSwapStack(this._alignment);

  Alignment _alignment;
  set alignment(Alignment value) {
    if (value != _alignment) {
      _alignment = value;
      markNeedsLayout();
    }
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! MultiChildLayoutParentData) {
      child.parentData = MultiChildLayoutParentData();
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      lastChild?.getMinIntrinsicWidth(height) ?? 0;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      lastChild?.getMaxIntrinsicWidth(height) ?? 0;

  @override
  double computeMinIntrinsicHeight(double width) =>
      lastChild?.getMinIntrinsicHeight(width) ?? 0;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      lastChild?.getMaxIntrinsicHeight(width) ?? 0;

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final child = lastChild;
    final distance = child?.getDistanceToActualBaseline(baseline);
    return distance == null
        ? null
        : distance +
              (child!.parentData! as MultiChildLayoutParentData).offset.dy;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    lastChild?.getDryLayout(constraints.loosen()) ?? Size.zero,
  );

  @override
  void performLayout() {
    final loose = constraints.loosen();
    for (var child = firstChild; child != null; child = childAfter(child)) {
      child.layout(loose, parentUsesSize: true);
    }
    size = constraints.constrain(lastChild?.size ?? Size.zero);
    for (var child = firstChild; child != null; child = childAfter(child)) {
      (child.parentData! as MultiChildLayoutParentData).offset = _alignment
          .alongOffset(size - child.size as Offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = lastChild;
    return child != null &&
        result.addWithPaintOffset(
          offset: (child.parentData! as MultiChildLayoutParentData).offset,
          position: position,
          hitTest: (result, position) =>
              child.hitTest(result, position: position),
        );
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (lastChild case final child?) {
      visitor(child);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
