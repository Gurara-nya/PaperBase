import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/theme.dart';
import '../model/model.dart';
import '../state/remote_agent.dart';
import '../ui/ui.dart';

/// A star that fills and takes its color as a paper is given it.
class StarGlyph extends StatelessWidget {
  const StarGlyph({super.key, required this.starred, this.size = 20});

  final bool starred;
  final double size;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<Color?>(
    tween: ColorTween(
      end: starred
          ? context.colorScheme.warning
          : context.colorScheme.onSurfaceVariant,
    ),
    duration: context.motionDuration(midDuration),
    curve: Easing.standard,
    builder: (context, color, child) => IconTheme(
      data: IconThemeData(size: size, color: color),
      child: child!,
    ),
    child: AnimatedGlyph(glyph: AppGlyphs.star, filled: starred),
  );
}

/// A small round-ended label. Its color says a state, never a category.
class Pill extends StatelessWidget {
  static const height = 22.0;

  const Pill({
    super.key,
    required this.label,
    this.glyph,
    this.fill,
    this.foreground,
    this.dot = false,
  });

  final String label;
  final Glyph? glyph;
  final Color? fill;
  final Color? foreground;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final ink = foreground ?? colorScheme.onSurfaceVariant;
    return AnimatedContainer(
      duration: context.motionDuration(midDuration),
      height: height * MediaQuery.textScalerOf(context).scale(1),
      padding: const EdgeInsets.symmetric(horizontal: 9),
      decoration: ShapeDecoration(
        color: fill ?? SurfaceLevel.block.colorOf(colorScheme),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 5,
        children: [
          if (dot)
            DecoratedBox(
              decoration: BoxDecoration(color: ink, shape: BoxShape.circle),
              child: const SizedBox.square(dimension: 6),
            ),
          if (glyph case final glyph?) GlyphIcon(glyph, size: 13, color: ink),
          Flexible(
            child: SwapText(
              label,
              style: AppTextStyle.caption1
                  .of(context, emphasized: true)
                  .toTabular
                  .copyWith(color: ink),
            ),
          ),
        ],
      ),
    );
  }
}

typedef MarkColors = ({Color fill, Color ink, Color mark});

MarkColors _good(ColorScheme scheme) => (
  fill: scheme.successContainer,
  ink: scheme.onSuccessContainer,
  mark: scheme.success,
);

MarkColors _wary(ColorScheme scheme) => (
  fill: scheme.warningContainer,
  ink: scheme.onWarningContainer,
  mark: scheme.warning,
);

MarkColors _bad(ColorScheme scheme) => (
  fill: scheme.errorContainer,
  ink: scheme.onErrorContainer,
  mark: scheme.error,
);

MarkColors _plain(ColorScheme scheme) => (
  fill: SurfaceLevel.block.colorOf(scheme),
  ink: scheme.onSurfaceVariant,
  mark: scheme.onSurfaceVariant,
);

MarkColors stanceColorsOf(ColorScheme scheme, Stance stance) =>
    switch (stance) {
      Stance.supports => _good(scheme),
      Stance.refutes => _bad(scheme),
      Stance.qualifies => _wary(scheme),
    };

Glyph stanceGlyphOf(Stance stance) => switch (stance) {
  Stance.supports => AppGlyphs.check,
  Stance.refutes => AppGlyphs.close,
  Stance.qualifies => PaperGlyphs.balance,
};

MarkColors balanceColorsOf(ColorScheme scheme, ClaimBalance balance) =>
    switch (balance) {
      ClaimBalance.supported => _good(scheme),
      ClaimBalance.mixed => _wary(scheme),
      ClaimBalance.refuted => _bad(scheme),
      ClaimBalance.bare => _plain(scheme),
    };

MarkColors verdictColorsOf(ColorScheme scheme, Verdict verdict) =>
    switch (verdict) {
      Verdict.contradicted => _bad(scheme),
      Verdict.inconsistent => _bad(scheme),
      Verdict.doubtful => _wary(scheme),
      Verdict.uncited => _wary(scheme),
      Verdict.supported => _good(scheme),
    };

Glyph verdictGlyphOf(Verdict verdict) => switch (verdict) {
  Verdict.contradicted => AppGlyphs.close,
  Verdict.inconsistent => AppGlyphs.split,
  Verdict.doubtful => PaperGlyphs.question,
  Verdict.uncited => PaperGlyphs.quote,
  Verdict.supported => AppGlyphs.check,
};

Glyph kindGlyphOf(KnowledgeKind kind) => switch (kind) {
  KnowledgeKind.problem => PaperGlyphs.question,
  KnowledgeKind.definition => PaperGlyphs.quote,
  KnowledgeKind.method => PaperGlyphs.flask,
  KnowledgeKind.data => PaperGlyphs.table,
  KnowledgeKind.result => PaperGlyphs.lightbulb,
  KnowledgeKind.limitation => AppGlyphs.warning,
};

/// How far a paper is on its way into the knowledge base (including live
/// remote Codex analysis queue/running state when connected to NAS).
class StatePill extends ConsumerWidget {
  const StatePill({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.colorScheme;
    final remoteStatus = ref.watch(
      remoteAgentProvider.select(
        (s) => paper.demo ? null : s.activeJobForPaper(paper.id)?.status,
      ),
    );
    final (label, keyVal, colors) = switch (remoteStatus) {
      RemoteJobStatus.running => (
        '解析中',
        'remote-running',
        (
          fill: scheme.primaryContainer,
          ink: scheme.onPrimaryContainer,
          mark: scheme.primary,
        ),
      ),
      RemoteJobStatus.queued => ('排队解析', 'remote-queued', _wary(scheme)),
      _ => (
        paper.state.label,
        paper.state,
        switch (paper.state) {
          IndexState.ready => _good(scheme),
          IndexState.failed => _bad(scheme),
          IndexState.noFile => _wary(scheme),
          IndexState.waiting => _plain(scheme),
          _ => (
            fill: scheme.primaryContainer,
            ink: scheme.onPrimaryContainer,
            mark: scheme.primary,
          ),
        },
      ),
    };
    return SpringSwap(
      axis: Axis.horizontal,
      alignment: AlignmentDirectional.centerStart,
      child: Pill(
        key: ValueKey(keyVal),
        label: label,
        dot: true,
        fill: colors.fill,
        foreground: colors.ink,
      ),
    );
  }
}

class CollectionDot extends StatelessWidget {
  const CollectionDot({super.key, required this.color, this.size = 9});

  /// Index into the app's seed colors.
  final int color;
  final double size;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: context.motionDuration(commonDuration),
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: collectionColorOf(context, color),
      shape: BoxShape.circle,
    ),
  );
}

/// How far a paper has been read: a wave over the part behind you, a plain
/// line over the part ahead.
///
/// The drawing follows FlClash (https://github.com/chen08209/FlClash),
/// lib/views/profiles/profiles.dart. Copyright (C) chen08209 and
/// contributors. Licensed under GPL-3.0; see /NOTICE.
class WaveProgress extends StatelessWidget {
  const WaveProgress({
    super.key,
    required this.value,
    this.color,
    this.amplitude = 3,
  });

  final double value;
  final Color? color;
  final double amplitude;

  @override
  Widget build(BuildContext context) => SpringBuilder(
    value: value,
    spring: Springs.size,
    builder: (context, value, _) => CustomPaint(
      size: Size(double.infinity, amplitude * 2 + 4),
      painter: _WavePainter(
        value: value.clamp(0, 1),
        color: color ?? context.colorScheme.primary,
        track: SurfaceLevel.inset.colorOf(context.colorScheme),
        amplitude: amplitude,
        direction: Directionality.of(context),
      ),
    ),
  );
}

class _WavePainter extends CustomPainter {
  const _WavePainter({
    required this.value,
    required this.color,
    required this.track,
    required this.amplitude,
    required this.direction,
  });

  static const _stroke = 4.0;
  static const _wavelength = 24.0;
  static const _gap = 6.0;

  final double value;
  final Color color;
  final Color track;
  final double amplitude;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    if (direction == TextDirection.rtl) {
      canvas
        ..translate(size.width, 0)
        ..scale(-1, 1);
    }
    final middle = size.height / 2;
    const cap = _stroke / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    final end = cap + (size.width - _stroke) * value;
    // The gap opens with the first bit read instead of being there at 0.
    final gap = (_gap + _stroke) * (value * 40).clamp(0.0, 1.0);
    final rest = end + gap;
    if (rest < size.width - cap) {
      canvas.drawLine(
        Offset(rest, middle),
        Offset(size.width - cap, middle),
        paint..color = track,
      );
    }
    if (value <= 0) {
      return;
    }
    // Flat at both ends of the scale, as nothing is under way there.
    final swing =
        amplitude *
        (value * 12).clamp(0.0, 1.0) *
        ((1 - value) * 12).clamp(0.0, 1.0);
    final path = Path()..moveTo(cap, middle);
    for (var x = cap; x < end; x += 1.5) {
      path.lineTo(
        x,
        middle - swing * math.sin((x - cap) / _wavelength * 2 * math.pi),
      );
    }
    path.lineTo(
      end,
      middle - swing * math.sin((end - cap) / _wavelength * 2 * math.pi),
    );
    canvas.drawPath(path, paint..color = color);
  }

  @override
  bool shouldRepaint(_WavePainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.color != color ||
      oldDelegate.track != track ||
      oldDelegate.amplitude != amplitude ||
      oldDelegate.direction != direction;
}

/// Backs every place that shows results of the sample backend.
class DemoMark extends StatelessWidget {
  const DemoMark({super.key, this.label = '演示'});

  final String label;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '由内置的演示后端生成，不是真实结果',
    child: Pill(label: label, glyph: PaperGlyphs.flask),
  );
}
