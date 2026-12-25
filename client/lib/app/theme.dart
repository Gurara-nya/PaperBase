import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../data/settings.dart';
import '../state/base.dart';

const appLocale = Locale('zh', 'CN');

/// A rebuilt ThemeData never equals the last one, and the theme cross fade
/// plays on every difference, so equal inputs return the same object.
final _themes = <Brightness, ({Object inputs, ThemeData theme})>{};
final _schemes = <(int, Brightness, ColorStyle, bool), ColorScheme>{};

ColorScheme colorSchemeFor(
  int seed,
  Brightness brightness,
  ColorStyle style, {
  bool pureBlack = false,
}) => _schemes.putIfAbsent(
  (seed, brightness, style, pureBlack),
  () => seededColorScheme(
    seedColor: Color(seed),
    brightness: brightness,
    style: style,
  ).toPureBlack(pureBlack),
);

ThemeData watchTheme(WidgetRef ref, Brightness brightness) {
  final (seed, style, pureBlack) = ref.watch(
    settingsProvider.select(
      (state) => (state.seed, state.colorStyle, state.pureBlack),
    ),
  );
  final inputs = (defaultTargetPlatform, seed, style, pureBlack);
  if (_themes[brightness] case (inputs: final known, :final theme)
      when known == inputs) {
    return theme;
  }
  final theme = ThemeData(
    colorScheme: colorSchemeFor(seed, brightness, style, pureBlack: pureBlack),
    fontFamilyFallback: appFontFamilyFallback(
      platform: defaultTargetPlatform,
      locales: const [appLocale],
    ),
  );
  _themes[brightness] = (inputs: inputs, theme: theme);
  return theme;
}

/// The color of a collection, tuned to read on the current surface.
Color collectionColorOf(BuildContext context, int index) {
  final seed = seedColors[index % seedColors.length];
  return colorSchemeFor(
    seed,
    context.colorScheme.brightness,
    ColorStyle.vivid,
  ).primary;
}

/// Marker colors over a page: yellow, green, blue, red.
const highlightColors = [
  Color(0xFFFFD43B),
  Color(0xFF69DB7C),
  Color(0xFF74C0FC),
  Color(0xFFFF8787),
];

const highlightNames = ['黄', '绿', '蓝', '红'];

/// For text a machine reads: replies, configuration, addresses.
TextStyle monospaceOf(BuildContext context) => AppTextStyle.footnote
    .of(context)
    .copyWith(
      fontFamily: 'Cascadia Mono',
      fontFamilyFallback: const [
        'Consolas',
        'Menlo',
        'Roboto Mono',
        'monospace',
        'Microsoft YaHei',
        'PingFang SC',
        'Noto Sans SC',
      ],
      height: 1.55,
    );
