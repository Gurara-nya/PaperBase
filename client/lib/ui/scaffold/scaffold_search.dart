// Ported from FlClash (https://github.com/chen08209/FlClash), lib/ui/scaffold/scaffold_search.dart
// Copyright (C) chen08209 and contributors. Licensed under GPL-3.0; see /NOTICE.

part of 'scaffold.dart';

const double _searchFieldGap = 12;
const double _regularSearchWidth = 280;
const double _searchBlur = 6;

double _shownAt(double t) => ((t - 0.5) / 0.4).clamp(0.0, 1.0);

Rect _lifted(Rect rect, double lift) {
  final scale = 1 + lift * ElasticPress.growthOf(rect.longestSide);
  return Rect.fromCenter(
    center: rect.center,
    width: rect.width * scale,
    height: rect.height * scale,
  );
}

Widget _blurredIn(double opacity, Widget? child) {
  final sigma = _searchBlur * (1 - opacity);
  return Opacity(
    opacity: opacity,
    child: ImageFiltered(
      enabled: sigma > 0,
      imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      child: child,
    ),
  );
}

Widget _buildDockedSearch(
  BuildContext context, {
  required AppBarSearchState searchState,
  required TextEditingController controller,
  required FocusNode focusNode,
  required VoidCallback onCancel,
}) {
  final colorScheme = context.colorScheme;
  final glass = LiquidGlassScope.of(context);
  const height = BottomInsetScope.dockedSearchHeight;
  final rtl = Directionality.of(context) == TextDirection.rtl;
  final field = ElasticPress(
    child: GooPane(
      child: SearchField(
        height: height,
        controller: controller,
        focusNode: focusNode,
        onChanged: searchState.onSearch,
      ),
    ),
  );
  final cancel = TextFieldTapRegion(
    child: TonalButtonTheme(
      size: TonalButtonSize.docked,
      child: _barButton(
        IconButtonData(
          glyph: Glyphs.close,
          tooltip: UiLocalizations.of(context).cancel,
          onPressed: onCancel,
        ),
      ),
    ),
  );
  return Padding(
    padding: const EdgeInsets.only(
      left: BottomInsetScope.dockedSearchMargin,
      right: BottomInsetScope.dockedSearchMargin,
      bottom: BottomInsetScope.dockedSearchMargin,
    ),
    // A surface of its own, so the list runs under it, not a sheet-wide band.
    child: SafeArea(
      left: false,
      top: false,
      right: false,
      child: GooSurface(
        glass: glass ? LiquidGlassStyle.pill(colorScheme) : null,
        color: SurfaceLevel.floatingOf(colorScheme).colorOf(colorScheme),
        shadows: glass ? const [] : dockShadows(colorScheme),
        child: ListenableBuilder(
          listenable: Listenable.merge([focusNode, controller]),
          builder: (context, _) {
            final active = focusNode.hasFocus || controller.text.isNotEmpty;
            // iOS 27 offers the cancel button while its bottom field is in
            // use, drawn out of the field's end.
            return TweenAnimationBuilder<double>(
              tween: Tween(end: active ? 1 : 0),
              duration: context.motionDuration(_searchSettleDuration),
              curve: _searchCurve,
              builder: (_, t, _) {
                final grown = math.max(t, 0.0);
                return SizedBox(
                  height: height,
                  child: Stack(
                    children: [
                      PositionedDirectional(
                        top: 0,
                        end: 0,
                        width: height,
                        height: height,
                        child: ExcludeFocus(
                          excluding: !active,
                          child: ExcludeSemantics(
                            excluding: !active,
                            child: IgnorePointer(
                              ignoring: !active,
                              child: Transform(
                                alignment: AlignmentDirectional.centerStart,
                                transform: Matrix4.translationValues(
                                  (rtl ? -1 : 1) * height / 2 * (1 - t),
                                  0,
                                  0,
                                )..scaleByDouble(grown, grown, 1, 1),
                                child: Opacity(
                                  opacity: _shownAt(t),
                                  child: cancel,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      PositionedDirectional(
                        top: 0,
                        bottom: 0,
                        start: 0,
                        end: (height + _searchFieldGap) * grown,
                        child: field,
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    ),
  );
}

/// The search button of a bar's button group, which gives its place up while
/// the search is open.
class _SearchLead extends StatelessWidget {
  const _SearchLead({super.key, required this.motion, required this.child});

  final _SearchMotion motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: motion.listenable,
      builder: (_, child) {
        final frame = motion.frame;
        return ClipRect(
          clipBehavior: frame.slotCollapse > 0 ? Clip.hardEdge : Clip.none,
          child: Align(
            widthFactor: 1 - frame.slotCollapse,
            heightFactor: 1,
            child: _blurredIn(frame.glyphOpacity, child),
          ),
        );
      },
      child: child,
    );
  }
}

/// A button a bar's search grows from or into, swelling as a press does.
class _SearchSwell extends StatelessWidget {
  const _SearchSwell({
    required this.motion,
    required this.width,
    this.slotWidth = 0,
    this.droplet,
    required this.liftOf,
    required this.child,
  });

  final _SearchMotion motion;
  final double width;
  final double slotWidth;

  /// Where a lone button re-forms out of a droplet from.
  final ValueListenable<_SearchOrigin?>? droplet;
  final double Function(_SearchFrame frame) liftOf;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final droplet = this.droplet;
    return AnimatedBuilder(
      animation: Listenable.merge([motion.listenable, ?droplet]),
      builder: (_, child) {
        final frame = motion.frame;
        final width = this.width - slotWidth * frame.slotCollapse;
        final origin = droplet?.value;
        final scale =
            (1 + liftOf(frame) * ElasticPress.growthOf(width)) *
            (origin == null ? 1 : frame.dropletSize);
        final shift = origin == null
            ? 0.0
            : origin.toField * frame.dropletOffset;
        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.translationValues(shift, 0, 0)
            ..scaleByDouble(scale, scale, 1, 1),
          child: child,
        );
      },
      child: child,
    );
  }
}

/// The glyph of a lone search button, which fades back in as it re-forms.
class _SearchGlyph extends StatelessWidget {
  const _SearchGlyph({required this.motion, required this.child});

  final _SearchMotion motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: motion.listenable,
      builder: (_, child) => _blurredIn(motion.frame.glyphOpacity, child),
      child: child,
    );
  }
}

/// What a bar's search covers: faded out as the field opens over it, and out
/// of reach while it is open.
class _UnderBarSearch extends StatelessWidget {
  const _UnderBarSearch({
    required this.opacity,
    required this.searching,
    required this.child,
  });

  final Animation<double> opacity;
  final bool searching;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: opacity,
      child: ExcludeFocus(
        excluding: searching,
        child: ExcludeSemantics(
          excluding: searching,
          child: IgnorePointer(ignoring: searching, child: child),
        ),
      ),
    );
  }
}

/// What only a field that has the whole bar covers, its title and the button
/// ahead of it: seen again as far as the field leaves the bar to them.
class _UnderField extends StatelessWidget {
  const _UnderField({
    required this.opacity,
    required this.fill,
    required this.covered,
    required this.child,
  });

  final Animation<double> opacity;
  final ValueListenable<double> fill;
  final bool covered;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([opacity, fill]),
      builder: (_, child) => Opacity(
        opacity: 1 - (1 - opacity.value) * fill.value.clamp(0.0, 1.0),
        child: child,
      ),
      child: ExcludeFocus(
        excluding: covered,
        child: ExcludeSemantics(
          excluding: covered,
          child: IgnorePointer(ignoring: covered, child: child),
        ),
      ),
    );
  }
}

/// A title a bar's field opens over the end of, as the ones here can be as long
/// as a paper's: it ends softly ahead of the field, however far that is.
class _TitleAheadOfField extends SingleChildRenderObjectWidget {
  const _TitleAheadOfField({
    required this.motion,
    required this.fill,
    required this.fieldKey,
    required Widget super.child,
  });

  final _SearchMotion motion;
  final Listenable fill;
  final GlobalKey fieldKey;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTitleAheadOfField(
        motion,
        Listenable.merge([motion.listenable, fill]),
        fieldKey,
        Directionality.of(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTitleAheadOfField renderObject,
  ) => renderObject.direction = Directionality.of(context);
}

class _RenderTitleAheadOfField extends RenderProxyBox {
  _RenderTitleAheadOfField(
    this._motion,
    this._moves,
    this._fieldKey,
    this._direction,
  );

  static const double _gap = 6;
  static const double _fade = 40;

  final _SearchMotion _motion;
  final Listenable _moves;
  final GlobalKey _fieldKey;

  TextDirection _direction;
  set direction(TextDirection value) {
    if (value != _direction) {
      _direction = value;
      markNeedsPaint();
    }
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _moves.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _moves.removeListener(markNeedsPaint);
    super.detach();
  }

  /// How far from the start of this box the field begins, null without one.
  double? _room() {
    final field = _fieldKey.currentContext?.findRenderObject();
    if (field is! RenderBox || !field.attached || !field.hasSize) {
      return null;
    }
    final left = globalToLocal(field.localToGlobal(Offset.zero)).dx;
    return _direction == TextDirection.ltr
        ? left
        : size.width - left - field.size.width;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // The field starts out as its button, which the title is clear of. A field
    // folded away is on its way out of the tree and has no place to ask for.
    final strength = (_motion.frame.fieldGrowth / 0.2).clamp(0.0, 1.0);
    final room = strength == 0 ? null : _room();
    if (room == null || room - _gap >= size.width) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final ltr = _direction == TextDirection.ltr;
    final end = room - _gap;
    double at(double place) => ltr ? place : size.width - place;
    final mask = (layer as ShaderMaskLayer?) ?? ShaderMaskLayer();
    layer = mask
      ..shader = ui.Gradient.linear(
        Offset(at(end - _fade), 0),
        Offset(at(end), 0),
        [
          const Color(0xFFFFFFFF),
          const Color(0xFFFFFFFF).withValues(alpha: 1 - strength),
        ],
      )
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(mask, super.paint, offset);
  }
}

/// The field a bar's search button opens into, grown out of that button on
/// [motion]: across the bar to a [cancel] button as far as [fill] says, as iOS
/// 27 opens one over a page above a tab bar, else at the bar's end, as iPadOS
/// does. The [actions] that still apply while searching lead the field. The
/// buttons beside it grow out of its ends and flow into it under a press, as
/// iOS's do.
class _BarSearch extends StatelessWidget {
  const _BarSearch({
    required this.motion,
    required this.fill,
    required this.opacity,
    required this.origin,
    required this.fieldKey,
    required this.searching,
    required this.actions,
    required this.actionsWidth,
    required this.cancel,
    required this.glass,
    required this.color,
    required this.field,
  });

  final _SearchMotion motion;
  final ValueListenable<double> fill;
  final Animation<double> opacity;
  final ValueListenable<_SearchOrigin?> origin;
  final GlobalKey fieldKey;
  final bool searching;
  final List<Widget> actions;
  final double actionsWidth;
  final Widget cancel;
  final LiquidGlassStyle? glass;
  final Color color;
  final Widget field;

  Widget _buildFlank({
    required Rect rest,
    required Widget child,
    required Rect fieldRect,
    required _SearchFrame frame,
    required double height,
    required double grown,
    required bool leads,
    required bool rtl,
    double share = 1,
    Rect? home,
  }) {
    final facesRight = leads != rtl;
    final reach = lerpDouble(height / 2, -_searchFieldGap, grown)!;
    final anchor = facesRight
        ? fieldRect.left + reach
        : fieldRect.right - reach;
    final size = rest.size * grown;
    var rect = Rect.fromLTWH(
      facesRight ? anchor - size.width : anchor,
      rest.center.dy - size.height / 2,
      size.width,
      size.height,
    );
    if (home != null) {
      rect = Rect.lerp(
        rect,
        Rect.lerp(home, rest, grown),
        frame.towardLeading,
      )!;
    }
    rect = _lifted(rect, frame.glassLift);
    rect = Rect.fromCenter(
      center: rect.center,
      width: rect.width * frame.flankScale,
      height: rect.height * frame.flankScale,
    );
    final scale = rect.width / rest.width;
    return Positioned.fromRect(
      rect: rest,
      child: Transform(
        transform: Matrix4.translationValues(
          rect.left - rest.left,
          rect.top - rest.top,
          0,
        )..scaleByDouble(scale, scale, 1, 1),
        child: _blurredIn(frame.flankOpacity * share.clamp(0.0, 1.0), child),
      ),
    );
  }

  Widget _buildSearchFrame({
    required Widget? content,
    required Widget glyph,
    required Rect slot,
    required Rect actionsRect,
    required Rect fallbackGroup,
    required Rect cancelRect,
    required double height,
    required double share,
    required bool rtl,
  }) {
    if (!searching && !motion.isAnimating) {
      return const SizedBox.shrink();
    }
    final frame = motion.frame;
    final growth = frame.fieldGrowth;
    final grown = math.max(0.0, growth);
    final measured = origin.value;
    final group = measured?.at(frame.slotCollapse) ?? fallbackGroup;
    final leading = measured?.leading;
    final from = leading == null
        ? group
        : Rect.lerp(group, leading, frame.towardLeading)!;
    final fieldRect = _lifted(
      Rect.lerp(from, slot, growth)!,
      frame.glassLift + frame.fieldSwell,
    );
    return TextFieldTapRegion(
      child: Stack(
        children: [
          Positioned.fromRect(
            rect: fieldRect,
            child: ElasticPress(
              key: fieldKey,
              child: GooPane(
                child: ClipRSuperellipse(
                  borderRadius: AppRadius.full,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      _blurredIn(frame.contentOpacity, content),
                      if (frame.fieldGlyphOpacity > 0)
                        _blurredIn(frame.fieldGlyphOpacity, glyph),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (actions.isNotEmpty)
            _buildFlank(
              rest: actionsRect,
              child: Row(
                children: [
                  ...separatedBy(actions, const SizedBox(width: barButtonGap)),
                ],
              ),
              fieldRect: fieldRect,
              frame: frame,
              height: height,
              grown: grown,
              leads: true,
              rtl: rtl,
            ),
          if (share > 0)
            _buildFlank(
              rest: cancelRect,
              child: cancel,
              fieldRect: fieldRect,
              frame: frame,
              height: height,
              grown: grown * share,
              share: share,
              leads: false,
              rtl: rtl,
              home: leading == null ? null : measured?.withoutSearch,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final insetAtEnd = appBarActionInset(context, false);
    final insetAcross = appBarActionInset(context, true);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final height = TonalButtonSize.bar.button;
    final glyph = GlyphIcon(
      Glyphs.search,
      fill: 1,
      size: TonalButtonSize.bar.icon,
      color: context.colorScheme.onSurface,
    );
    return ExcludeFocus(
      excluding: !searching,
      child: IgnorePointer(
        ignoring: !searching,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final top =
                constraints.maxHeight - (pageToolbarHeight + height) / 2;
            final actionsRoom = actionsWidth > 0
                ? actionsWidth + _searchFieldGap
                : 0.0;
            Rect place(double from, double to) => Rect.fromLTRB(
              rtl ? width - to : from,
              top,
              rtl ? width - from : to,
              top + height,
            );
            Widget searchAt(double share, Widget? field) {
              final inset = lerpDouble(insetAtEnd, insetAcross, share)!;
              final start = (rtl ? padding.right : padding.left) + inset;
              final end = width - (rtl ? padding.left : padding.right) - inset;
              final fieldEnd = end - (height + _searchFieldGap) * share;
              final fieldStart = lerpDouble(
                math.max(start + actionsRoom, end - _regularSearchWidth),
                start + actionsRoom,
                share,
              )!;
              final actionsStart = fieldStart - actionsRoom;
              final slot = place(fieldStart, math.max(fieldStart, fieldEnd));
              return _buildSearchFrame(
                content: OverflowBox(
                  alignment: AlignmentDirectional.centerStart,
                  minWidth: slot.width,
                  maxWidth: slot.width,
                  child: field,
                ),
                glyph: glyph,
                slot: slot,
                actionsRect: place(actionsStart, actionsStart + actionsWidth),
                fallbackGroup: place(fieldEnd - height, fieldEnd),
                cancelRect: place(end - height, end),
                height: height,
                share: share,
                rtl: rtl,
              );
            }

            final search = AnimatedBuilder(
              animation: Listenable.merge([motion.listenable, origin, fill]),
              child: field,
              builder: (_, field) => searchAt(fill.value, field),
            );
            return LiquidGlassFade(
              opacity: opacity,
              child: GooSurface(
                glass: glass,
                color: color,
                child: TonalButtonTheme(glass: glass != null, child: search),
              ),
            );
          },
        ),
      ),
    );
  }
}
