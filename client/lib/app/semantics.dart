import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

/// Keeps what the engine is told of the widgets a tree.
///
/// Flutter hangs what an `OverlayPortal` shows, such as a tooltip, under the
/// widget it belongs to. Where that widget is merged into another, as the label
/// of a button is, Flutter still describes the tooltip but names no parent for
/// it. The engine's accessibility bridge stops at this error and piles up every
/// later description, and once a widget has moved among those it reads past the
/// end of a list and takes the app down with it. Input methods and remote
/// desktops ask for the tree as well, so it takes no screen reader for that.
///
/// Seen with Flutter 3.50.1 on Windows. `tool/watch_semantics.dart` tells
/// whether a later version still needs this.
class SemanticsLedger {
  /// What the engine has been told so far.
  final _children = <int, List<int>>{};
  final _parents = <int, int>{};

  /// Whether the engine knows of the node [id].
  bool knows(int id) => id == 0 || _parents.containsKey(id);

  /// Chooses from [update], nodes with their children, what the engine can be
  /// told and still have a tree: no node without a way up to the root, and no
  /// child that it has not been told of.
  Map<int, List<int>> admit(Map<int, List<int>> update) {
    final told = {...update};
    late Map<int, int> claims;
    int? parentOf(int id) {
      final parent = claims[id] ?? _parents[id];
      return claims.containsKey(id) || !told.containsKey(parent)
          ? parent
          : null;
    }

    while (true) {
      claims = {};
      for (final MapEntry(key: id, value: children) in told.entries) {
        for (final child in children) {
          claims.putIfAbsent(child, () => id);
        }
      }
      final standing = {0: _children.containsKey(0) || told.containsKey(0)};
      bool stands(int id) {
        if (standing[id] case final known?) {
          return known;
        }
        // Should the way up lead back here.
        standing[id] = false;
        final parent = parentOf(id);
        return standing[id] = parent != null && stands(parent);
      }

      final lost = told.keys.whereNot(stands).toList();
      if (lost.isEmpty) {
        break;
      }
      lost.forEach(told.remove);
    }

    // The engine forgets all that is under a node when that moves.
    final resting = {0: true};
    bool rests(int id) =>
        resting[id] ??= parentOf(id) == _parents[id] && rests(_parents[id]!);
    for (final id in told.keys.toList()) {
      told[id] = [
        for (final child in told[id]!)
          if (claims[child] == id &&
              (told.containsKey(child) || _parents[child] == id && rests(id)))
            child,
      ];
    }
    _enter(told);
    return told;
  }

  void _enter(Map<int, List<int>> told) {
    final left = <int>{};
    for (final id in told.keys) {
      for (final child in _children[id] ?? const <int>[]) {
        _parents.remove(child);
        left.add(child);
      }
    }
    for (final MapEntry(key: id, value: children) in told.entries) {
      for (final child in children) {
        _children[_parents[child]]?.remove(child);
        _parents[child] = id;
      }
      _children[id] = children;
    }
    left.whereNot(_parents.containsKey).forEach(_forget);
  }

  void _forget(int id) {
    for (final child in _children.remove(id) ?? const <int>[]) {
      if (_parents[child] == id) {
        _parents.remove(child);
        _forget(child);
      }
    }
  }
}

/// Holds an update back until it is whole and passes on what [SemanticsLedger]
/// admits of it.
class GuardedSemantics implements ui.SemanticsUpdateBuilder {
  GuardedSemantics(this._builder, this._ledger);

  final ui.SemanticsUpdateBuilder _builder;
  final SemanticsLedger _ledger;
  final _children = <int, List<int>>{};
  final _tell = <int, ValueSetter<Int32List>>{};

  @override
  ui.SemanticsUpdate build() {
    _ledger
        .admit(_children)
        .forEach((id, children) => _tell[id]!(Int32List.fromList(children)));
    return _builder.build();
  }

  @override
  void updateCustomAction({
    required int id,
    String? label,
    String? hint,
    int overrideId = -1,
  }) => _builder.updateCustomAction(
    id: id,
    label: label,
    hint: hint,
    overrideId: overrideId,
  );

  @override
  void updateNode({
    required int id,
    required ui.SemanticsFlags flags,
    required int actions,
    required int maxValueLength,
    required int currentValueLength,
    required int textSelectionBase,
    required int textSelectionExtent,
    required int platformViewId,
    required int scrollChildren,
    required int scrollIndex,
    required int traversalParent,
    required double scrollPosition,
    required double scrollExtentMax,
    required double scrollExtentMin,
    required ui.Rect rect,
    required String identifier,
    required String label,
    required List<ui.StringAttribute> labelAttributes,
    required String value,
    required List<ui.StringAttribute> valueAttributes,
    required String increasedValue,
    required List<ui.StringAttribute> increasedValueAttributes,
    required String decreasedValue,
    required List<ui.StringAttribute> decreasedValueAttributes,
    required String hint,
    required List<ui.StringAttribute> hintAttributes,
    required String tooltip,
    required ui.TextDirection? textDirection,
    required Float64List transform,
    required Float64List hitTestTransform,
    required Int32List childrenInTraversalOrder,
    required Int32List childrenInHitTestOrder,
    required Int32List additionalActions,
    int headingLevel = 0,
    String linkUrl = '',
    ui.SemanticsRole role = ui.SemanticsRole.none,
    required List<String>? controlsNodes,
    ui.SemanticsValidationResult validationResult =
        ui.SemanticsValidationResult.none,
    ui.SemanticsHitTestBehavior hitTestBehavior =
        ui.SemanticsHitTestBehavior.defer,
    required ui.SemanticsInputType inputType,
    required ui.Locale? locale,
    required String minValue,
    required String maxValue,
  }) {
    _children[id] = childrenInTraversalOrder;
    _tell[id] = (children) => _builder.updateNode(
      id: id,
      flags: flags,
      actions: actions,
      maxValueLength: maxValueLength,
      currentValueLength: currentValueLength,
      textSelectionBase: textSelectionBase,
      textSelectionExtent: textSelectionExtent,
      platformViewId: platformViewId,
      scrollChildren: scrollChildren,
      scrollIndex: scrollIndex,
      traversalParent: traversalParent,
      scrollPosition: scrollPosition,
      scrollExtentMax: scrollExtentMax,
      scrollExtentMin: scrollExtentMin,
      rect: rect,
      identifier: identifier,
      label: label,
      labelAttributes: labelAttributes,
      value: value,
      valueAttributes: valueAttributes,
      increasedValue: increasedValue,
      increasedValueAttributes: increasedValueAttributes,
      decreasedValue: decreasedValue,
      decreasedValueAttributes: decreasedValueAttributes,
      hint: hint,
      hintAttributes: hintAttributes,
      tooltip: tooltip,
      textDirection: textDirection,
      transform: transform,
      hitTestTransform: hitTestTransform,
      childrenInTraversalOrder: children,
      childrenInHitTestOrder: Int32List.fromList(
        childrenInHitTestOrder.where(_ledger.knows).toList(),
      ),
      additionalActions: additionalActions,
      headingLevel: headingLevel,
      linkUrl: linkUrl,
      role: role,
      controlsNodes: controlsNodes,
      validationResult: validationResult,
      hitTestBehavior: hitTestBehavior,
      inputType: inputType,
      locale: locale,
      minValue: minValue,
      maxValue: maxValue,
    );
  }
}
