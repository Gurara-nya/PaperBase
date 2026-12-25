// Follows what the app tells the engine for screen readers and says when that
// does not make a tree. The engine drops such an update and every one after it,
// so from then on a screen reader is left with a picture of the past.
// ignore_for_file: avoid_print

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

final _children = <int, List<int>>{};

/// Hands everything on to [_builder], the engine's.
class SemanticsWatch implements ui.SemanticsUpdateBuilder {
  SemanticsWatch(this._builder);

  final ui.SemanticsUpdateBuilder _builder;
  final _update = <int, List<int>>{};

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
    _update[id] = childrenInTraversalOrder.toList();
    _builder.updateNode(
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
      childrenInTraversalOrder: childrenInTraversalOrder,
      childrenInHitTestOrder: childrenInHitTestOrder,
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
  ui.SemanticsUpdate build() {
    _check();
    return _builder.build();
  }

  void _check() {
    final next = {..._children, ..._update};
    final reached = <int, int>{0: -1};
    final open = [0];
    while (open.isNotEmpty) {
      final id = open.removeLast();
      for (final child in next[id] ?? const <int>[]) {
        if (reached.containsKey(child)) {
          print(
            'SEMANTICS ${_named(child)} stands under two: '
            '${_named(reached[child]!)} and ${_named(id)}',
          );
          continue;
        }
        reached[child] = id;
        open.add(child);
        if (!next.containsKey(child)) {
          print(
            'SEMANTICS ${_named(child)} under ${_named(id)} was never told of',
          );
        }
      }
    }
    for (final id in _update.keys) {
      if (!reached.containsKey(id)) {
        print('SEMANTICS ${_named(id)} is told of and stands nowhere');
      }
    }
    _children
      ..clear()
      ..addAll({for (final id in reached.keys) id: ?next[id]});
  }

  /// The way down to a node in the framework's own tree.
  String _named(int id) {
    final way = <SemanticsNode>[];
    bool find(SemanticsNode node) {
      way.add(node);
      if (node.id == id) {
        return true;
      }
      var found = false;
      node.visitChildren((child) => !(found = found || find(child)));
      if (!found) {
        way.removeLast();
      }
      return found;
    }

    for (final view in RendererBinding.instance.renderViews) {
      final root = view.owner?.semanticsOwner?.rootSemanticsNode;
      if (root != null && find(root)) {
        final data = way.last.getSemanticsData();
        return '#$id "${_short(data.label.isEmpty ? data.tooltip : data.label)}" '
            '${data.rect.width.round()}×${data.rect.height.round()}'
            '${data.traversalChildIdentifier == null ? '' : ' child of ${data.traversalChildIdentifier}'}'
            '${data.traversalParentIdentifier == null ? '' : ' parent as ${data.traversalParentIdentifier}'}'
            ' [${way.reversed.skip(1).take(12).map((node) => '${node.id}${node.label.isEmpty ? '' : ' "${_short(node.label)}"'}').join(' < ')}]';
      }
    }
    return '#$id (not in the tree)';
  }

  String _short(String text) {
    final line = text.replaceAll('\n', ' ');
    return line.length > 24 ? '${line.substring(0, 24)}…' : line;
  }
}
