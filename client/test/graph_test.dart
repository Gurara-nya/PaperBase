import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/knowledge/graph_model.dart';

/// A net of [concepts], each linked to a few before it, and [papers] that
/// speak of three of them each.
(KnowledgeBase, Map<String, Paper>) _net(int concepts, int papers) {
  final chance = math.Random(7);
  return (
    KnowledgeBase(
      items: [
        for (var i = 0; i < papers * 3; i++)
          KnowledgeItem(
            id: 'i$i',
            kind: KnowledgeKind.result,
            text: '第 $i 条',
            passage: Passage(paperId: 'p${i ~/ 3}', quote: 'q', page: 1),
            concepts: ['c${chance.nextInt(concepts)}'],
          ),
        // One that every paper speaks of.
        for (var i = 0; i < papers; i++)
          KnowledgeItem(
            id: 'all$i',
            kind: KnowledgeKind.result,
            text: '都谈到',
            passage: Passage(paperId: 'p$i', quote: 'q', page: 1),
            concepts: const ['c0'],
          ),
      ],
      concepts: [
        for (var i = 0; i < concepts; i++)
          Concept(id: 'c$i', name: '概念名称$i', english: 'Concept $i'),
      ],
      links: [
        for (var i = 1; i < concepts; i++) ...[
          ConceptLink(from: 'c$i', to: 'c${chance.nextInt(i)}', label: '影响'),
          if (i.isEven)
            ConceptLink(from: 'c$i', to: 'c${chance.nextInt(i)}', label: '决定'),
        ],
      ],
    ),
    {
      for (var i = 0; i < papers; i++)
        'p$i': Paper(id: 'p$i', title: 'Paper $i', addedAt: DateTime(2026)),
    },
  );
}

Iterable<GraphNode> _papersIn(GraphModel net) =>
    net.nodes.values.where((node) => node.isPaper && !node.leaving);

void main() {
  test('a small net has all its papers', () {
    final (base, papers) = _net(8, 12);
    final net = GraphModel()..update(base, papers, showsPapers: true);
    expect(net.isLarge, isFalse);
    expect(_papersIn(net), hasLength(12));
    net.update(base, papers, showsPapers: false);
    expect(_papersIn(net), isEmpty);
  });

  test('a large one has papers only around the concept picked', () {
    final (base, papers) = _net(40, 60);
    final net = GraphModel()
      ..update(base, papers, showsPapers: true)
      ..settle();
    expect(net.isLarge, isTrue);
    expect(_papersIn(net), isEmpty);

    net.update(
      base,
      papers,
      showsPapers: true,
      focus: (isPaper: false, id: 'c0'),
    );
    expect(_papersIn(net), hasLength(GraphModel.mostAround));
    net.update(base, papers, showsPapers: true);
    expect(_papersIn(net), isEmpty);
  });

  test('no name covers another once the net has settled', () {
    final (base, papers) = _net(40, 60);
    for (final room in const [Size(950, 540), Size(330, 470)]) {
      final net = GraphModel()
        ..fill(room)
        ..update(base, papers, showsPapers: true)
        ..settle();
      final nodes = net.nodes.values.toList();
      for (final (index, node) in nodes.indexed) {
        for (final other in nodes.skip(index + 1)) {
          final apart = node.middle - other.middle;
          final beside = apart.dx.abs() - node.halfWidth - other.halfWidth;
          final above = apart.dy.abs() - node.halfHeight - other.halfHeight;
          expect(
            math.max(beside, above),
            greaterThan(-3),
            reason: '${node.label} and ${other.label} in $room',
          );
        }
      }
    }
  });

  test('what is known keeps its place as knowledge comes in', () {
    final (base, papers) = _net(20, 30);
    final (more, _) = _net(24, 30);
    final net = GraphModel()
      ..update(base, papers, showsPapers: false)
      ..settle();
    final before = {for (final node in net.nodes.values) node.id: node.at};
    net.update(more, papers, showsPapers: false);
    for (final MapEntry(key: id, value: at) in before.entries) {
      expect(net.nodes[id]!.at, at);
    }
  });
}
