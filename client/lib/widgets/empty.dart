import 'package:flutter/widgets.dart';

import '../ui/ui.dart';

class _Art implements Illustration {
  const _Art(this.glyph, {this.isError = false});

  @override
  final Glyph glyph;

  @override
  final bool isError;
}

/// Passes from one state of a page to another, such as from a list to word
/// that there is nothing in it. Fills the room it has.
class StateSwap extends StatelessWidget {
  const StateSwap({super.key, required this.state, required this.child});

  final Object state;
  final Widget child;

  @override
  Widget build(BuildContext context) => SpringSwap(
    resizes: false,
    duration: const Duration(milliseconds: 340),
    child: SizedBox.expand(key: ValueKey(state), child: child),
  );
}

/// What a page or a pane shows while it has nothing to show.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.glyph,
    required this.title,
    this.detail,
    this.action,
    this.isError = false,
    this.clearsBar = false,
  });

  final Glyph glyph;
  final String title;
  final String? detail;
  final Widget? action;
  final bool isError;

  /// Centers itself in what the page's bar leaves of the room, not in all of
  /// it.
  final bool clearsBar;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: clearsBar ? context.appBarInset : 0),
    child: NullStatus(
      illustration: _Art(glyph, isError: isError),
      label: title,
      description: detail,
      action: action,
    ),
  );
}

/// The same within a card or a list, where a full page's status is too much.
class EmptyNote extends StatelessWidget {
  const EmptyNote({
    super.key,
    required this.glyph,
    required this.text,
    this.action,
  });

  final Glyph glyph;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final color = context.colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            GlyphIcon(glyph, size: 26, color: color.opacity60),
            Text(
              text,
              textAlign: TextAlign.center,
              style: AppTextStyle.footnote.of(context).copyWith(color: color),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}
