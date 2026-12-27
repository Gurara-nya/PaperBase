import 'package:flutter/widgets.dart';

/// Geometry shared by reading, Q&A and notebook views. Page edges use
/// ListInsets so controls remain aligned with the app's adaptive toolbars.
abstract final class ReadingLayout {
  static const tight = 4.0;
  static const small = 8.0;
  static const gap = 12.0;
  static const section = 16.0;
  static const cardRadius = 20.0;
  static const insetRadius = 14.0;
  static const smallRadius = 10.0;
  static const card = EdgeInsets.all(section);
  static const inset = EdgeInsets.all(gap);
  static const row = EdgeInsets.symmetric(horizontal: section, vertical: gap);
  static const denseRow = EdgeInsets.symmetric(
    horizontal: gap,
    vertical: small,
  );
  static const input = EdgeInsets.fromLTRB(section, tight, small, tight);
  static const bottom = 24.0;
}
