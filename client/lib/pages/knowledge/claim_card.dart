import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../model/model.dart';
import '../../ui/ui.dart';
import '../../widgets/marks.dart';
import '../../widgets/passages.dart';

/// A claim with how the library stands on it, which opens to the evidence.
class ClaimCard extends StatefulWidget {
  const ClaimCard({super.key, required this.claim, this.open = false});

  final Claim claim;
  final bool open;

  @override
  State<ClaimCard> createState() => _ClaimCardState();
}

class _ClaimCardState extends State<ClaimCard> {
  late var _open = widget.open;

  @override
  Widget build(BuildContext context) {
    final claim = widget.claim;
    final colorScheme = context.colorScheme;
    final balance = claim.balance;
    final colors = balanceColorsOf(colorScheme, balance);
    // Agreement first, then what limits it, then what speaks against it.
    final evidence = [
      for (final stance in const [
        Stance.supports,
        Stance.qualifies,
        Stance.refutes,
      ])
        for (final entry in claim.evidence)
          if (entry.stance == stance) entry,
    ];
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.all(ReadingLayout.cardRadius),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(ReadingLayout.cardRadius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PressSurface(
              fill: Colors.transparent,
              shape: AppShape.all(ReadingLayout.cardRadius),
              childFills: true,
              onPressed: evidence.isEmpty
                  ? null
                  : () => setState(() => _open = !_open),
              child: Padding(
                padding: ReadingLayout.card,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: ReadingLayout.gap,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 12,
                      children: [
                        Expanded(
                          child: SpringSize(
                            child: Text(
                              claim.text,
                              style: AppTextStyle.body.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                          ),
                        ),
                        Pill(
                          label: balance.label,
                          fill: colors.fill,
                          foreground: colors.ink,
                          dot: true,
                        ),
                        SpringBuilder(
                          value: _open ? 0.5 : 0,
                          spring: Springs.lively,
                          builder: (context, turns, child) =>
                              RotationTransition(
                                turns: AlwaysStoppedAnimation(turns),
                                child: child,
                              ),
                          child: GlyphIcon(
                            AppGlyphs.chevronDown,
                            size: 20,
                            color: evidence.isEmpty
                                ? Colors.transparent
                                : colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    BalanceBar(claim: claim),
                  ],
                ),
              ),
            ),
            SpringReveal(
              visible: _open,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  spacing: 8,
                  children: [
                    for (final entry in evidence)
                      PassageTile(
                        passage: entry.passage,
                        stance: entry.stance,
                        note: entry.note,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How much of the evidence is for a claim, limits it and is against it, as
/// one bar with the counts named under it.
class BalanceBar extends StatelessWidget {
  const BalanceBar({super.key, required this.claim});

  final Claim claim;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    const order = [Stance.supports, Stance.qualifies, Stance.refutes];
    final total = math.max(1, claim.evidence.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 9,
      children: [
        _Shares(
          track: SurfaceLevel.inset.colorOf(colorScheme),
          colors: [
            for (final stance in order)
              stanceColorsOf(colorScheme, stance).mark,
          ],
          shares: [for (final stance in order) claim.countOf(stance) / total],
        ),
        DefaultTextStyle(
          style: AppTextStyle.caption1
              .of(context)
              .toTabular
              .copyWith(color: colorScheme.onSurfaceVariant),
          child: MotionWrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final stance in order)
                Row(
                  key: ValueKey(stance),
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    GlyphIcon(
                      stanceGlyphOf(stance),
                      size: 13,
                      color: claim.countOf(stance) == 0
                          ? colorScheme.onSurfaceVariant.opacity60
                          : stanceColorsOf(colorScheme, stance).mark,
                    ),
                    RollingText('${stance.label} ${claim.countOf(stance)}'),
                  ],
                ),
              if (claim.topic.isNotEmpty)
                Text(claim.topic, key: const ValueKey('topic')),
            ],
          ),
        ),
      ],
    );
  }
}

/// Parts of a whole side by side; when they change, their borders glide.
class _Shares extends StatelessWidget {
  const _Shares({
    required this.track,
    required this.colors,
    required this.shares,
  });

  /// Shows where there are no parts.
  final Color track;
  final List<Color> colors;
  final List<double> shares;

  @override
  Widget build(BuildContext context) => _sprung(const []);

  Widget _sprung(List<double> now) => now.length == shares.length
      ? CustomPaint(
          size: const Size(double.infinity, 6),
          painter: _SharesPainter(track, colors, now),
        )
      : SpringBuilder(
          value: shares[now.length],
          spring: Springs.size,
          builder: (_, value, _) => _sprung([...now, math.max(0, value)]),
        );
}

class _SharesPainter extends CustomPainter {
  const _SharesPainter(this.track, this.colors, this.shares);

  static const _gap = 2.0;

  final Color track;
  final List<Color> colors;
  final List<double> shares;

  @override
  void paint(Canvas canvas, Size size) {
    void bar(double from, double to, Color color) => canvas.drawRRect(
      RRect.fromLTRBR(
        from,
        0,
        to,
        size.height,
        Radius.circular(size.height / 2),
      ),
      Paint()..color = color,
    );
    final all = shares.fold(0.0, (sum, share) => sum + share);
    if (all < 0.999) {
      bar(0, size.width, track.withValues(alpha: track.a * (1 - all)));
    }
    var at = 0.0;
    for (final (index, share) in shares.indexed) {
      final width = share / math.max(1, all) * size.width;
      // The gap goes between two parts, not around them.
      final from = at + math.min(at, _gap / 2);
      final to = at + width - math.min(size.width - at - width, _gap / 2);
      if (to - from > 0.5) {
        bar(from, to, colors[index]);
      }
      at += width;
    }
  }

  @override
  bool shouldRepaint(_SharesPainter oldDelegate) =>
      oldDelegate.track != track ||
      !listEquals(oldDelegate.colors, colors) ||
      !listEquals(oldDelegate.shares, shares);
}
