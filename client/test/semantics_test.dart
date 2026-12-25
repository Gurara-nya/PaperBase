import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/semantics.dart';

/// Takes updates the way the engine's accessibility bridge does, and fails
/// where that would stop at an error or read past the end of a list.
class _Engine {
  Map<int, List<int>> children = {};

  Map<int, int> get parents => {
    for (final MapEntry(key: id, value: children) in children.entries)
      for (final child in children) child: id,
  };

  void take(Map<int, List<int>> update) {
    // Whatever has a new parent is taken from the old one first.
    final before = parents;
    for (final MapEntry(key: id, value: named) in update.entries) {
      for (final child in named) {
        final parent = before[child];
        if (parent == null || parent == id) {
          continue;
        }
        expect(
          children[parent]!.remove(child),
          isTrue,
          reason: '$child is taken from $parent twice: the engine crashes',
        );
      }
    }
    _sweep();
    children.addAll({
      for (final MapEntry(key: id, value: named) in update.entries)
        id: [...named],
    });
    final reached = _sweep();
    for (final id in update.keys) {
      expect(reached, contains(id), reason: '$id will not be in the tree');
    }
    for (final id in reached) {
      expect(children, contains(id), reason: '$id was left pending');
    }
  }

  /// Forgets what cannot be reached from the root any more.
  Set<int> _sweep() {
    final reached = <int>{};
    final open = [if (children.containsKey(0)) 0];
    while (open.isNotEmpty) {
      final id = open.removeLast();
      expect(reached.add(id), isTrue, reason: '$id stands under two');
      open.addAll(children[id] ?? const []);
    }
    children.removeWhere((id, _) => !reached.contains(id));
    return reached;
  }
}

void main() {
  test('what is sound is passed on as it is', () {
    final ledger = SemanticsLedger();
    final first = {
      0: [1, 2],
      1: [3],
      2: <int>[],
      3: <int>[],
    };
    expect(ledger.admit(first), first);
    final moved = {
      1: <int>[],
      2: [3],
      3: <int>[],
    };
    expect(ledger.admit(moved), moved);
    expect(ledger.knows(3), isTrue);
    expect(ledger.admit({2: <int>[]}), {2: <int>[]});
    expect(ledger.knows(3), isFalse);
  });

  test('a tooltip that no one names is kept back', () {
    final ledger = SemanticsLedger()
      ..admit({
        0: [1],
        1: <int>[],
      });
    // Flutter describes the tooltip 2 and its text 3, and names 2 nowhere.
    expect(
      ledger.admit({
        1: <int>[],
        2: [3],
        3: <int>[],
      }),
      {1: <int>[]},
    );
    // Named later without being described again, it stays unknown.
    expect(
      ledger.admit({
        1: [2],
      }),
      {1: <int>[]},
    );
    expect(ledger.knows(2), isFalse);
  });

  test('a child that two nodes name goes to one of them', () {
    final ledger = SemanticsLedger();
    expect(
      ledger.admit({
        0: [1, 2],
        1: [3],
        2: [3],
        3: <int>[],
      }),
      {
        0: [1, 2],
        1: [3],
        2: <int>[],
        3: <int>[],
      },
    );
  });

  test('the engine is left with a tree whatever it is told', () {
    for (var seed = 0; seed < 300; seed++) {
      final random = math.Random(seed);
      final ledger = SemanticsLedger();
      final engine = _Engine();
      final children = <int, List<int>>{0: []};
      final dirty = <int>{0};
      final hidden = <int>{};
      var last = 0;

      void soil(int id) {
        dirty.add(id);
        for (final child in children[id]!) {
          soil(child);
        }
      }

      bool isUnder(int id, int top) =>
          id == top || children[top]!.any((child) => isUnder(id, child));

      int pick() => children.keys.elementAt(random.nextInt(children.length));

      int parentOf(int id) =>
          children.keys.firstWhere((key) => children[key]!.contains(id));

      for (var step = 0; step < 40; step++) {
        for (var i = random.nextInt(6); i >= 0; i--) {
          final id = pick();
          switch (random.nextInt(6)) {
            case 0 || 1 || 2:
              children[++last] = [];
              children[id]!.insert(
                random.nextInt(children[id]!.length + 1),
                last,
              );
              dirty.addAll([id, last]);
              // Some are of the kind that Flutter may fail to name.
              if (random.nextInt(5) == 0) {
                hidden.add(last);
              }
            case 3 when id != 0:
              final parent = parentOf(id);
              children[parent]!.remove(id);
              dirty.add(parent);
              void drop(int id) => children.remove(id)!.forEach(drop);
              drop(id);
            case 4 when id != 0:
              final target = pick();
              if (!isUnder(target, id)) {
                final parent = parentOf(id);
                children[parent]!.remove(id);
                children[target]!.add(id);
                dirty.addAll([parent, target]);
                soil(id);
              }
            case 5:
              dirty.add(id);
          }
        }
        dirty.removeWhere((id) => !children.containsKey(id));
        if (random.nextBool()) {
          hidden.removeWhere((_) => random.nextInt(4) == 0);
        }
        final update = {
          for (final id in dirty.toList()..shuffle(random))
            id: [
              for (final child in children[id]!)
                if (!hidden.contains(child)) child,
            ],
        };
        dirty.clear();
        final told = ledger.admit(update);
        engine.take(told);
        if (hidden.isEmpty && step == 0) {
          expect(told, update);
        }
        for (final id in engine.children.keys) {
          expect(ledger.knows(id), isTrue);
        }
      }
    }
  });
}
