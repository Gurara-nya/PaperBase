// Row heights, paddings and breakpoints come from FlClash
// (https://github.com/chen08209/FlClash), lib/views/dashboard/layout.dart.
// Copyright (C) chen08209 and contributors. Licensed under GPL-3.0; see /NOTICE.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../motion/motion.dart';

const _minDesktopWidth = 640.0;
const _minFourColumnWidth = 860.0;
const _minStandardFourColumnWidth = 1040.0;
const _minStandardHeight = 824.0;
const _mobileMaxWidth = 560.0;

bool dashIsPhone(double width) => width < _minDesktopWidth;

int dashColumnsOf(double width) => width < _minFourColumnWidth ? 2 : 4;

double dashPhoneSideOf(double width) =>
    math.max(16, (width - _mobileMaxWidth) / 2);

/// What every dashboard card sizes itself by. FlClash switches between three
/// fixed sets at its breakpoints; here they are the ends of a scale, so a
/// window crossing one moves along it instead of snapping.
@immutable
class DashMetrics {
  const DashMetrics({
    required this.roomy,
    required this.phone,
    required this.scale,
  });

  /// 0 compact … 1 standard.
  final double roomy;

  /// 0 desktop … 1 phone.
  final double phone;

  /// The text scale every fixed height grows by.
  final double scale;

  double pick(double compact, double standard, double phone) {
    final desktop = compact + (standard - compact) * roomy;
    return desktop + (phone - desktop) * this.phone;
  }

  TextStyle style(
    BuildContext context,
    TextStyle Function(AppTextStyle style) of,
    AppTextStyle compact,
    AppTextStyle standard,
    AppTextStyle phone,
  ) {
    final desktop = TextStyle.lerp(of(compact), of(standard), roomy)!;
    return TextStyle.lerp(desktop, of(phone), this.phone)!;
  }

  EdgeInsets get cardPadding => EdgeInsets.symmetric(
    horizontal: pick(20, 22, 20),
    vertical: pick(16, 20, 18),
  );

  double get cardRadius => pick(32, 32, 34);
  double get blockRadius => pick(20, 20, 22);
  double get gap => pick(12, 16, 12);
  double get topRow => pick(176, 208, 212) * scale;
  double get controlRow => pick(56, 64, 64) * scale;
  double get middleRow => pick(152, 176, 168) * scale;
  double get summaryRow => pick(112, 120, 116) * scale;

  static DashMetrics of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DashScope>()?.metrics ??
      const DashMetrics(roomy: 0, phone: 1, scale: 1);

  @override
  bool operator ==(Object other) =>
      other is DashMetrics &&
      other.roomy == roomy &&
      other.phone == phone &&
      other.scale == scale;

  @override
  int get hashCode => Object.hash(roomy, phone, scale);
}

class _DashScope extends InheritedWidget {
  const _DashScope({required this.metrics, required super.child});

  final DashMetrics metrics;

  @override
  bool updateShouldNotify(_DashScope oldWidget) => metrics != oldWidget.metrics;
}

/// Works the metrics out from the room there is and hands them down, moving
/// between breakpoints on a spring.
class DashMetricsScope extends StatelessWidget {
  const DashMetricsScope({
    super.key,
    required this.size,
    this.wantsRoom = true,
    required this.child,
  });

  final Size size;

  /// Off on pages that always use the compact set.
  final bool wantsRoom;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final phone = dashIsPhone(size.width);
    final narrow =
        dashColumnsOf(size.width) == 4 &&
        size.width < _minStandardFourColumnWidth;
    final roomy = wantsRoom && !narrow && size.height >= _minStandardHeight;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return SpringBuilder(
      value: roomy ? 1 : 0,
      spring: Springs.size,
      builder: (context, roomy, _) => SpringBuilder(
        value: phone ? 1 : 0,
        spring: Springs.size,
        builder: (context, phone, _) => SpringBuilder(
          value: scale,
          spring: Springs.size,
          builder: (context, scale, _) => _DashScope(
            metrics: DashMetrics(
              roomy: roomy.clamp(0, 1),
              phone: phone.clamp(0, 1),
              scale: scale,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
