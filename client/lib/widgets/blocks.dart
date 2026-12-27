import 'package:flutter/widgets.dart';

import '../ui/ui.dart';

/// A titled stretch of a pane or a page.
class Stretch extends StatelessWidget {
  const Stretch({
    super.key,
    required this.title,
    this.trailing,
    this.gap = 10,
    required this.child,
  }) : isSection = false;

  /// Under the kind of title that settings have, for the pages among them.
  const Stretch.section({
    super.key,
    required this.title,
    this.trailing,
    required this.child,
  }) : gap = 0,
       isSection = true;

  final String title;
  final Widget? trailing;
  final double gap;
  final bool isSection;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (isSection)
        // A `ListHeader`, had its title not to be a plain string.
        Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 14, trailing == null ? 8 : 6),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: trailing == null ? 0 : 36),
            child: Row(
              spacing: 12,
              children: [
                Expanded(
                  child: RollingText(
                    title,
                    style: ListTextScope.of(context).header
                        .of(context, emphasized: true)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
        )
      else
        SizedBox(
          height: 28 * MediaQuery.textScalerOf(context).scale(1),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                Expanded(
                  child: RollingText(
                    title,
                    style: AppTextStyle.footnote
                        .of(context, emphasized: true)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
        ),
      if (!isSection) SizedBox(height: gap - 4),
      child,
    ],
  );
}

/// What a [Stretch] offers at the end of its title.
class TextAction extends StatelessWidget {
  const TextAction(this.label, {super.key, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => PressSurface(
    fill: Colors.transparent,
    shape: AppShape.full,
    onPressed: onPressed,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: SwapText(
        label,
        alignment: AlignmentDirectional.centerEnd,
        style: AppTextStyle.footnote
            .of(context, emphasized: true)
            .copyWith(color: context.colorScheme.primary),
      ),
    ),
  );
}

/// The [first] few of what may be many, and the others a handful at a time.
class Unfolding extends StatefulWidget {
  const Unfolding({
    super.key,
    required this.first,
    this.step = 20,
    required this.children,
  });

  final int first;
  final int step;

  /// Every one needs a key.
  final List<Widget> children;

  @override
  State<Unfolding> createState() => _UnfoldingState();
}

class _UnfoldingState extends State<Unfolding> {
  late var _shown = widget.first;

  @override
  Widget build(BuildContext context) {
    // A button for one more would take up the room of that one.
    final left = widget.children.length - _shown;
    final all = left <= 1;
    return MotionColumn(
      gap: 8,
      children: [
        ...all ? widget.children : widget.children.take(_shown),
        if (!all)
          Center(
            key: const ValueKey('more'),
            child: TonalButton(
              label: '显示更多',
              onPressed: () => setState(() => _shown += widget.step),
            ),
          ),
      ],
    );
  }
}

/// Of papers that wait for something, the first ones will do.
const mostListed = 50;

/// Ends a list cut off at [mostListed] with how many it leaves out.
class MoreNote extends StatelessWidget {
  const MoreNote(this.count) : super(key: const ValueKey('more'));

  final int count;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(8),
    child: ChangingText(
      '还有 $count 篇，处理完上面的会接着列出',
      textAlign: TextAlign.center,
      style: AppTextStyle.footnote
          .of(context)
          .copyWith(color: context.colorScheme.onSurfaceVariant),
    ),
  );
}

/// A card-level surface within a pane.
class Block extends StatelessWidget {
  const Block({
    super.key,
    this.padding = ReadingLayout.card,
    this.color,
    this.radius = ReadingLayout.cardRadius,
    this.onPressed,
    required this.child,
  });

  final EdgeInsetsGeometry padding;
  final Color? color;
  final double radius;
  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final fill = color ?? SurfaceLevel.card.colorOf(context.colorScheme);
    final shape = AppShape.all(radius);
    final content = Padding(padding: padding, child: child);
    return onPressed == null
        ? DecoratedBox(
            decoration: ShapeDecoration(color: fill, shape: shape),
            child: content,
          )
        : PressSurface(
            fill: fill,
            shape: shape,
            childFills: true,
            onPressed: onPressed,
            child: content,
          );
  }
}

/// One line of facts: its name, its value, and what a tap does about it.
class FactRow extends StatelessWidget {
  const FactRow({
    super.key,
    required this.label,
    required this.value,
    this.hint = '未填写',
    this.maxLines = 1,
    this.onPressed,
    this.trailing,
  });

  final String label;
  final String value;
  final String hint;
  final int maxLines;
  final VoidCallback? onPressed;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final style = AppTextStyle.subheadline.of(context);
    return PressSurface(
      fill: Colors.transparent,
      shape: AppShape.all(12),
      childFills: true,
      onPressed: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 14,
          children: [
            SizedBox(
              width: 58 * MediaQuery.textScalerOf(context).scale(1),
              child: Text(
                label,
                style: style.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: SpringSwap(
                child: Text(
                  value.isEmpty ? hint : value,
                  key: ValueKey(value),
                  maxLines: maxLines,
                  overflow: TextOverflow.ellipsis,
                  style: value.isEmpty
                      ? style.copyWith(
                          color: colorScheme.onSurfaceVariant.opacity60,
                        )
                      : style,
                ),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// Text cut off after [lines] that opens to its full height.
class FoldText extends StatefulWidget {
  const FoldText(this.text, {super.key, this.lines = 6, this.style});

  final String text;
  final int lines;
  final TextStyle? style;

  @override
  State<FoldText> createState() => _FoldTextState();
}

class _FoldTextState extends State<FoldText> {
  var _open = false;

  @override
  Widget build(BuildContext context) {
    final style = widget.style ?? AppTextStyle.subheadline.of(context);
    final colorScheme = context.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final full = painter.height;
        final line = painter.preferredLineHeight;
        painter.dispose();
        final folded = line * widget.lines;
        final folds = full > folded + line;
        final text = SelectableText(widget.text, style: style);
        if (!folds) {
          return text;
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The whole text is always there; only the window on it opens.
            SpringBuilder(
              value: _open ? full : folded,
              spring: Springs.size,
              epsilon: 0.1,
              builder: (context, height, child) {
                final hidden = ((full - height) / line).clamp(0.0, 1.0);
                return ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black,
                      Colors.black.withValues(alpha: 1 - hidden * 0.9),
                    ],
                    stops: [(1 - line * 2 / bounds.height).clamp(0.0, 1.0), 1],
                  ).createShader(bounds),
                  child: SizedBox(
                    height: height.clamp(0.0, full).toDouble(),
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minHeight: full,
                        maxHeight: full,
                        child: child,
                      ),
                    ),
                  ),
                );
              },
              child: text,
            ),
            const SizedBox(height: 6),
            PressSurface(
              fill: Colors.transparent,
              shape: AppShape.full,
              onPressed: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 2,
                  children: [
                    SpringSwap(
                      child: Text(
                        _open ? '收起' : '展开全文',
                        key: ValueKey(_open),
                        style: AppTextStyle.footnote
                            .of(context, emphasized: true)
                            .copyWith(color: colorScheme.primary),
                      ),
                    ),
                    SpringBuilder(
                      value: _open ? 0.5 : 0,
                      spring: Springs.lively,
                      builder: (context, turns, child) => RotationTransition(
                        turns: AlwaysStoppedAnimation(turns),
                        child: child,
                      ),
                      child: GlyphIcon(
                        AppGlyphs.chevronDown,
                        size: 16,
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// What a text field lies on. A press anywhere on it starts writing, not only
/// one on the line of text.
class FieldPlate extends StatelessWidget {
  const FieldPlate({super.key, required this.focusNode, required this.child});

  final FocusNode focusNode;
  final Widget child;

  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
    child: MouseRegion(
      cursor: SystemMouseCursors.text,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: focusNode.requestFocus,
        child: child,
      ),
    ),
  );
}

/// Room to write, which grows with the text and hands on every change.
class TextArea extends StatefulWidget {
  const TextArea({
    super.key,
    required this.value,
    required this.hint,
    required this.onChanged,
    this.minLines = 3,
  });

  final String value;
  final String hint;
  final ValueChanged<String> onChanged;
  final int minLines;

  @override
  State<TextArea> createState() => _TextAreaState();
}

class _TextAreaState extends State<TextArea> {
  late final _controller = TextEditingController(text: widget.value);
  final _focus = FocusNode(debugLabel: 'text area');

  @override
  void didUpdateWidget(TextArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Written elsewhere, such as in the reader over this page.
    if (widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FieldPlate(
    focusNode: _focus,
    child: Block(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: SpringSize(
        child: TextField(
          controller: _controller,
          focusNode: _focus,
          minLines: widget.minLines,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          style: AppTextStyle.subheadline.of(context),
          decoration: InputDecoration.collapsed(hintText: widget.hint),
          onChanged: widget.onChanged,
        ),
      ),
    ),
  );
}
