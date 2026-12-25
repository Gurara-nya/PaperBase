import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/button.dart';
import 'package:prism_ui/common_button.dart';
import 'package:prism_ui/context.dart';
import 'package:prism_ui/focus.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/l10n.dart';
import 'package:prism_ui/shape.dart';
import 'package:prism_ui/surface.dart';
import 'package:prism_ui/text_field.dart';
import 'package:prism_ui/theme_data.dart';
import 'package:prism_ui/typography.dart';

/// Below this many items a sheet is short enough to scan without a search.
const sheetSearchMinItemCount = 10;

const _maxLength = 256;

// As iOS 27 sets its field: the glyph's center 22 dp in, the clear button's 24.5.
const double _glyphInset = 12;
const double _textInset = 41;
const double _clearReach = 49;
const double _clearSize = 24;

/// A search field as iOS 27 draws one, on [fill] or on what stands behind it.
class SearchField extends StatefulWidget {
  final ValueChanged<String>? onChanged;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final double? height;
  final Color? fill;
  final Glyph glyph;
  final String? hintText;
  final VoidCallback? onSubmitted;
  final Widget? trailing;
  final bool autocorrect;
  final bool enableIMEPersonalizedLearning;

  const SearchField({
    super.key,
    this.onChanged,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.height,
    this.fill,
    this.glyph = Glyphs.search,
    this.hintText,
    this.onSubmitted,
    this.trailing,
    this.autocorrect = true,
    this.enableIMEPersonalizedLearning = true,
  });

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  TextEditingController? _ownedController;

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  void _handleClear() {
    _controller.clear();
    widget.onChanged?.call('');
  }

  @override
  Widget build(BuildContext context) {
    final localizations = UiLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final remote = RemoteFocusAdapter.isEnabledOf(context);
    final pill = AppShape.input.copyWith(borderRadius: AppRadius.full);
    final trailing = widget.trailing;
    return ListenableBuilder(
      listenable: Listenable.merge([_controller, FocusMovedByKey.instance]),
      builder: (_, _) {
        final empty = _controller.text.isEmpty;
        final ringed = remote || FocusMovedByKey.instance.value;
        return TextField(
          controller: _controller,
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          autocorrect: widget.autocorrect,
          enableIMEPersonalizedLearning: widget.enableIMEPersonalizedLearning,
          maxLines: 1,
          textAlignVertical: TextAlignVertical.center,
          textInputAction: TextInputAction.search,
          style: AppTextStyle.body.of(context),
          inputFormatters: [LengthLimitingTextInputFormatter(_maxLength)],
          onChanged: widget.onChanged,
          onSubmitted: (_) => widget.onSubmitted?.call(),
          // Not dense: a dense decorator fits its fill to the text and ignores
          // the minimum height.
          decoration: InputDecoration(
            constraints: BoxConstraints.tightFor(
              height: widget.height ?? TonalButtonSize.bar.button,
            ),
            filled: widget.fill != null,
            fillColor: widget.fill,
            hintText: widget.hintText ?? localizations.search,
            border: pill.copyWith(borderSide: BorderSide.none),
            enabledBorder: pill.copyWith(borderSide: BorderSide.none),
            focusedBorder: pill.copyWith(
              borderSide: ringed ? focusRingSide(colorScheme) : BorderSide.none,
            ),
            contentPadding: EdgeInsetsDirectional.only(
              end: empty && trailing == null ? 12 : 0,
            ),
            prefixIcon: Padding(
              padding: const EdgeInsetsDirectional.only(start: _glyphInset),
              child: GlyphIcon(widget.glyph, size: 20),
            ),
            prefixIconConstraints: const BoxConstraints.tightFor(
              width: _textInset,
            ),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?trailing,
                _ClearButton(
                  shown: !empty,
                  restWidth: trailing == null ? 0 : 8,
                  tooltip: localizations.clearSearch,
                  color: colorScheme.onSurface,
                  onPressed: _handleClear,
                ),
              ],
            ),
            suffixIconConstraints: const BoxConstraints(),
          ),
        );
      },
    );
  }
}

/// Grows out of the field's end with the first letter and back into it with the
/// last one.
class _ClearButton extends StatelessWidget {
  const _ClearButton({
    required this.shown,
    required this.restWidth,
    required this.tooltip,
    required this.color,
    required this.onPressed,
  });

  final bool shown;

  /// The room kept while there is nothing to clear.
  final double restWidth;
  final String tooltip;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: shown ? 1 : 0),
    duration: context.motionDuration(const Duration(milliseconds: 220)),
    curve: Easing.standard,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: ButtonStyle.from(foregroundColor: color),
      icon: const GlyphIcon(Glyphs.clearField, size: _clearSize, fill: 1),
    ),
    builder: (context, t, child) => SizedBox(
      width: restWidth + (_clearReach - restWidth) * t,
      child: t == 0
          ? null
          : ExcludeFocus(
              excluding: !shown,
              child: ExcludeSemantics(
                excluding: !shown,
                child: IgnorePointer(
                  ignoring: !shown,
                  child: OverflowBox(
                    minWidth: _clearReach,
                    maxWidth: _clearReach,
                    alignment: AlignmentDirectional.centerEnd,
                    fit: OverflowBoxFit.deferToChild,
                    child: Opacity(
                      opacity: t.clamp(0.0, 1.0),
                      child: Transform.scale(
                        scale: 0.5 + 0.5 * t,
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
    ),
  );
}
