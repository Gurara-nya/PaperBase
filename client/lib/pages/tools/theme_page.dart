import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/settings.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import 'glass_choice.dart';
import 'tools_page.dart';

const _styleNames = {
  ColorStyle.vivid: '鲜明',
  ColorStyle.tinted: '染色',
  ColorStyle.soft: '柔和',
  ColorStyle.monochrome: '黑白',
};

class ThemePage extends ConsumerWidget {
  const ThemePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final scale =
        settings.textScale ??
        MediaQuery.textScalerOf(context).scale(1).clamp(0.8, 1.4);
    return Scaffold(
      title: '主题',
      body: SectionsView(
        bottom: 24,
        children: [
          // First, so that no text above it grows and pushes it away from the
          // finger.
          generateSection(
            title: '文字大小',
            actions: [
              IconButtonData(
                glyph: AppGlyphs.reset,
                tooltip: '跟随系统',
                onPressed: settings.textScale == null
                    ? null
                    : () => notifier.change(
                        (state) => state.copyWith(clearTextScale: true),
                      ),
              ),
            ],
            items: [
              SectionRow(
                child: Row(
                  spacing: 14,
                  children: [
                    Text('小', style: AppTextStyle.footnote.of(context)),
                    Expanded(
                      child: Slider(
                        value: scale.toDouble(),
                        min: 0.8,
                        max: 1.4,
                        divisions: 12,
                        label: '${(scale * 100).round()}%',
                        onChanged: (value) => notifier.change(
                          (state) => state.copyWith(textScale: value),
                        ),
                      ),
                    ),
                    Text('大', style: AppTextStyle.title3.of(context)),
                  ],
                ),
              ),
            ],
          ),
          generateSection(
            title: '明暗',
            items: [
              Choices(
                child: SegmentedControl<ThemeMode>(
                  segments: const [
                    (ThemeMode.system, '跟随系统'),
                    (ThemeMode.light, '浅色'),
                    (ThemeMode.dark, '深色'),
                  ],
                  value: settings.themeMode,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(themeMode: value),
                  ),
                ),
              ),
              ListItem.toggle(
                leading: const GlyphIcon(AppGlyphs.pureBlack),
                title: const Text('深色时用纯黑背景'),
                subtitle: const Text('适合 OLED 屏幕'),
                value: settings.pureBlack,
                onChanged: (value) => notifier.change(
                  (state) => state.copyWith(pureBlack: value),
                ),
              ),
            ],
          ),
          generateSection(
            title: '主题色',
            items: [
              SectionRow(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: MotionWrap(
                  spacing: 14,
                  runSpacing: 14,
                  children: [
                    for (final color in seedColors)
                      _Swatch(
                        key: ValueKey(color),
                        color: color,
                        selected: color == settings.seed,
                        onPressed: () => notifier.change(
                          (state) => state.copyWith(seed: color),
                        ),
                      ),
                  ],
                ),
              ),
              Choices(
                child: SegmentedControl<ColorStyle>(
                  segments: [
                    for (final style in ColorStyle.values)
                      (style, _styleNames[style]!),
                  ],
                  value: settings.colorStyle,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(colorStyle: value),
                  ),
                ),
              ),
            ],
          ),
          generateSection(
            title: '液态玻璃',
            items: [
              ...glassItems(
                value: settings.glass,
                onChanged: (value) =>
                    notifier.change((state) => state.copyWith(glass: value)),
              ),
              if (settings.glass != GlassLook.opaque)
                ListItem.toggle(
                  leading: const GlyphIcon(AppGlyphs.sparkle),
                  title: const Text('轻量玻璃着色加速'),
                  subtitle: const Text(
                    '保留全部折光高光与弹簧动效，合并双层模糊与色散采样以降低核显与手机帧率开销',
                  ),
                  value: settings.lightGlassShader,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(lightGlassShader: value),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A seed color, with a ring that grows around the one in use.
class _Swatch extends StatelessWidget {
  const _Swatch({
    super.key,
    required this.color,
    required this.selected,
    required this.onPressed,
  });

  final int color;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: PressSurface(
      fill: Colors.transparent,
      shape: AppShape.circle,
      onPressed: onPressed,
      child: SpringBuilder(
        value: selected ? 1 : 0,
        spring: Springs.lively,
        builder: (context, t, _) => CustomPaint(
          size: const Size.square(44),
          painter: _SwatchPainter(Color(color), t),
        ),
      ),
    ),
  );
}

class _SwatchPainter extends CustomPainter {
  const _SwatchPainter(this.color, this.picked);

  final Color color;
  final double picked;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    canvas.drawCircle(center, radius - 2 - 5 * picked, Paint()..color = color);
    if (picked > 0.01) {
      canvas.drawCircle(
        center,
        radius - 1.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3 * picked.clamp(0.0, 1.0)
          ..color = color.withValues(alpha: picked.clamp(0.0, 1.0)),
      );
    }
  }

  @override
  bool shouldRepaint(_SwatchPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.picked != picked;
}
