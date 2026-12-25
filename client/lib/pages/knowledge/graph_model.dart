import 'dart:math' as math;
import 'dart:ui';

import '../../model/model.dart';
import '../../state/nav.dart';

class GraphNode {
  GraphNode({
    required this.id,
    required this.isPaper,
    required this.label,
    required this.at,
  });

  final String id;
  final bool isPaper;
  String label;

  /// How much is said about it. Where names are short of room, those of more
  /// weight stay.
  int weight = 1;

  /// In the graph's own space, whose middle is 0, 0.
  Offset at;
  Offset velocity = Offset.zero;
  double radius = 8;

  /// Held by a finger or the pointer.
  bool held = false;

  /// 0 gone … 1 there.
  double presence = 0;
  bool leaving = false;

  /// 0 dimmed … 1 in full.
  double emphasis = 1;

  /// 0 as the others … 1 picked.
  double pick = 0;

  /// 0 without its name … 1 with it, and whether there is room for the name.
  double named = 0;
  bool hasRoom = true;
  final near = <String>{};

  /// Half of what it takes up together with the name below it, about [middle].
  late double halfWidth = radius;
  late double halfHeight = radius;

  Offset get middle => at + const Offset(0, 10);

  void measure() {
    var width = 0.0;
    for (final rune in label.runes) {
      width += rune > 0x2E7F ? 12 : 6.6;
    }
    halfWidth = math.max(radius, math.min(width, 170) / 2) + 6;
    halfHeight = radius + 13;
  }
}

class GraphEdge {
  GraphEdge(this.a, this.b, {this.label = '', this.weight = 1});

  final GraphNode a;
  final GraphNode b;
  final String label;
  final int weight;

  /// As [GraphNode.named], for what the link says.
  double named = 0;
  bool hasRoom = false;
}

/// Concepts and the papers that speak of them, laid out by springs along the
/// links and a push between all nodes.
class GraphModel {
  /// A picture of more than this is a cloud nobody reads.
  static const mostConcepts = 110;

  /// Of more papers than [fewPapers] only those of the picked concept are
  /// drawn, and at most [mostAround] of them.
  static const fewPapers = 40;
  static const mostAround = 12;

  /// The largest disc.
  static const _largest = 28.0;

  final nodes = <String, GraphNode>{};
  var edges = <GraphEdge>[];

  /// How far the layout is from having settled.
  double heat = 0;

  /// The room the net should fill, and whether it holds papers only around
  /// what is picked.
  Size _room = const Size(900, 500);
  var _isLarge = false;

  bool get isLarge => _isLarge;

  void fill(Size room) {
    if ((room.width - _room.width).abs() > _room.width * 0.02 ||
        (room.height - _room.height).abs() > _room.height * 0.02) {
      _room = Size(math.max(120, room.width), math.max(120, room.height));
      warm(0.5);
    }
  }

  /// Half of the space the nodes spread over. Where the room is too small for
  /// them it is larger and the view shrinks it.
  (Offset, double) _space() {
    var taken = 0.0;
    for (final node in nodes.values) {
      taken += 4 * node.halfWidth * node.halfHeight;
    }
    final crowd = taken * 1.7 / (_room.width * _room.height);
    final grow = math.sqrt(math.max(1.0, crowd));
    return (Offset(_room.width, _room.height) * (grow / 2), math.min(1, crowd));
  }

  static String paperKey(String id) => 'paper/$id';

  static String conceptKey(String id) => 'concept/$id';

  void update(
    KnowledgeBase base,
    Map<String, Paper> papers, {
    required bool showsPapers,
    KnowledgeFocus? focus,
  }) {
    final counts = <String, int>{};
    final pairs = <(String, String), int>{};
    for (final item in base.items) {
      for (final id in item.concepts) {
        counts[id] = (counts[id] ?? 0) + 1;
        final key = (item.passage.paperId, id);
        pairs[key] = (pairs[key] ?? 0) + 1;
      }
    }
    final concepts = [...base.concepts]
      ..sort((a, b) => (counts[b.id] ?? 0).compareTo(counts[a.id] ?? 0));
    final wanted =
        <String, ({bool isPaper, String label, double radius, int weight})>{};
    final most = math.max(1, counts.values.fold(0, math.max));
    final reach = math.min(3.4 * math.sqrt(most), _largest - 9);
    for (final concept in concepts.take(mostConcepts)) {
      final count = counts[concept.id] ?? 0;
      wanted[conceptKey(concept.id)] = (
        isPaper: false,
        label: concept.name,
        radius: 9 + reach * math.sqrt(count / most),
        weight: count,
      );
    }
    final sources = {for (final (paper, _) in pairs.keys) paper};
    _isLarge = sources.length > fewPapers;
    if (_isLarge) {
      sources.retainAll(_papersAt(focus, pairs));
    }
    if (showsPapers) {
      for (final id in sources) {
        if (papers[id] case final paper?) {
          wanted[paperKey(id)] = (
            isPaper: true,
            label: paper.shortName,
            radius: 8,
            weight: 0,
          );
        }
      }
    }
    final links = <(String, String, String, int)>[
      for (final link in base.links)
        (conceptKey(link.from), conceptKey(link.to), link.label, 1),
      if (showsPapers)
        for (final MapEntry(key: (paper, concept), value: weight)
            in pairs.entries)
          if (!_isLarge || focus?.isPaper == true || focus?.id == concept)
            (paperKey(paper), conceptKey(concept), '', weight),
    ];
    var changed = false;
    final isFirst = nodes.isEmpty;
    for (final node in nodes.values) {
      if (!wanted.containsKey(node.id) && !node.leaving) {
        node.leaving = true;
        changed = true;
      }
    }
    // Turned by the golden angle, the start is spread out and always the same.
    var index = nodes.length;
    for (final MapEntry(key: id, value: want) in wanted.entries) {
      final known = nodes[id];
      if (known != null) {
        changed = changed || known.leaving;
        known
          ..leaving = false
          ..label = want.label
          ..weight = want.weight
          ..radius = want.radius
          ..measure();
        continue;
      }
      changed = true;
      // A newcomer starts beside what it is linked to.
      Offset? beside;
      for (final (a, b, _, _) in links) {
        final other = a == id ? nodes[b] : (b == id ? nodes[a] : null);
        if (other != null && other.presence > 0.5) {
          beside = other.at;
          break;
        }
      }
      final turn = index * 2.399963;
      final reach = 26 * math.sqrt(index + 0.5);
      nodes[id] = GraphNode(
        id: id,
        isPaper: want.isPaper,
        label: want.label,
        at: beside == null
            ? Offset(math.cos(turn), math.sin(turn)) * reach
            : beside + Offset(math.cos(turn), math.sin(turn)) * 24,
      );
      nodes[id]!
        ..weight = want.weight
        ..radius = want.radius
        ..measure();
      index++;
    }
    for (final node in nodes.values) {
      node.near.clear();
    }
    final before = {
      for (final edge in edges)
        if (edge.named > 0) (edge.a, edge.b): edge,
    };
    edges = [
      // These go together with the node at their end.
      for (final edge in edges)
        if (edge.a.leaving || edge.b.leaving) edge,
      for (final (from, to, label, weight) in links)
        if ((nodes[from], nodes[to]) case (final a?, final b?)
            when !a.leaving && !b.leaving)
          GraphEdge(a, b, label: label, weight: weight),
    ];
    for (final edge in edges) {
      edge.a.near.add(edge.b.id);
      edge.b.near.add(edge.a.id);
      if (before[(edge.a, edge.b)] case final old? when old != edge) {
        edge
          ..named = old.named
          ..hasRoom = old.hasRoom;
      }
    }
    if (changed) {
      warm(1);
    }
    if (isFirst) {
      _untangle();
    }
  }

  /// A first place for every node: the more links lie between two of them, the
  /// further apart they are. Nodes whose links lead elsewhere count as further
  /// than those that share their neighbours, so a hub does not pull everything
  /// into one heap.
  void _untangle() {
    final all = nodes.values.toList();
    final count = all.length;
    if (count < 3) {
      return;
    }
    final index = {for (var i = 0; i < count; i++) all[i].id: i};
    final far = [
      for (var i = 0; i < count; i++)
        List.filled(count, double.infinity)..[i] = 0,
    ];
    for (final edge in edges) {
      final (a, b) = (index[edge.a.id]!, index[edge.b.id]!);
      final shared = edge.a.near.intersection(edge.b.near).length;
      final others = edge.a.near.length + edge.b.near.length - 2 * shared;
      far[a][b] = far[b][a] = 1 + 0.35 * math.sqrt(others);
    }
    for (var via = 0; via < count; via++) {
      final on = far[via];
      for (final from in far) {
        final start = from[via];
        if (start.isFinite) {
          for (var to = 0; to < count; to++) {
            from[to] = math.min(from[to], start + on[to]);
          }
        }
      }
    }
    var widest = 1.0;
    for (final row in far) {
      for (final way in row) {
        widest = way.isFinite ? math.max(widest, way) : widest;
      }
    }
    final x = [for (final node in all) node.at.dx];
    final y = [for (final node in all) node.at.dy];
    // Each in turn moves to where its distances to all others fit best.
    for (var round = 0; round < 90; round++) {
      for (var i = 0; i < count; i++) {
        var (sumX, sumY, sum) = (0.0, 0.0, 0.0);
        for (var k = 0; k < count; k++) {
          if (k == i) {
            continue;
          }
          final hops = far[i][k].isFinite ? far[i][k] : widest + 1;
          final (dx, dy) = (x[i] - x[k], y[i] - y[k]);
          final stretch = 90 * hops / math.max(1, math.sqrt(dx * dx + dy * dy));
          final weight = 1 / (hops * hops);
          sumX += weight * (x[k] + dx * stretch);
          sumY += weight * (y[k] + dy * stretch);
          sum += weight;
        }
        x[i] = sumX / sum;
        y[i] = sumY / sum;
      }
    }
    // The long side of the net along the long side of the room.
    final middle = Offset(
      x.reduce((a, b) => a + b) / count,
      y.reduce((a, b) => a + b) / count,
    );
    var (xx, xy, yy) = (0.0, 0.0, 0.0);
    for (var i = 0; i < count; i++) {
      final (dx, dy) = (x[i] - middle.dx, y[i] - middle.dy);
      xx += dx * dx;
      xy += dx * dy;
      yy += dy * dy;
    }
    final turn =
        (_room.width < _room.height ? math.pi / 2 : 0) -
        math.atan2(2 * xy, xx - yy) / 2;
    final (cos, sin) = (math.cos(turn), math.sin(turn));
    for (var i = 0; i < count; i++) {
      final (dx, dy) = (x[i] - middle.dx, y[i] - middle.dy);
      all[i].at = Offset(dx * cos - dy * sin, dx * sin + dy * cos);
    }
  }

  /// What a large net shows of the papers: the picked one, or those that say
  /// most about the picked concept.
  static Set<String> _papersAt(
    KnowledgeFocus? focus,
    Map<(String, String), int> pairs,
  ) {
    if (focus == null) {
      return {};
    }
    if (focus.isPaper) {
      return {focus.id};
    }
    final own = [
      for (final MapEntry(key: (paper, concept), value: weight)
          in pairs.entries)
        if (concept == focus.id) (paper, weight),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    return {for (final (paper, _) in own.take(mostAround)) paper};
  }

  void warm(double to) => heat = math.max(heat, to);

  /// Lets the layout find its place before anything is drawn.
  void settle([int steps = 320]) {
    for (var i = 0; i < steps && heat > 0; i++) {
      _push();
    }
  }

  void _push() {
    final all = nodes.values.toList();
    final (space, crowd) = _space();
    // At first the nodes slip past one another and find their neighbours, then
    // each of them takes the room it needs.
    final ends = math.min(1.0, heat * 12);
    final firm = (1 - 0.9 * heat) * ends;
    final gravity = 0.015 - 0.0125 * crowd;
    final shape = (space.dx / space.dy).clamp(0.55, 1.9);
    for (var i = 0; i < all.length; i++) {
      final a = all[i];
      for (var k = i + 1; k < all.length; k++) {
        final b = all[k];
        var gap = a.at - b.at;
        var distance = gap.distance;
        if (distance < 0.01) {
          gap = Offset(0.1 * (i - k), 0.1);
          distance = gap.distance;
        }
        var push = gap / distance * (6400 / (distance * distance + 60)) * heat;
        final beside = a.halfWidth + b.halfWidth - gap.dx.abs();
        final above =
            a.halfHeight + b.halfHeight - (a.middle.dy - b.middle.dy).abs();
        if (beside > 0 && above > 0) {
          push += beside < above
              ? Offset((gap.dx < 0 ? -beside : beside) * 0.2 * firm, 0)
              : Offset(0, (gap.dy < 0 ? -above : above) * 0.2 * firm);
        }
        a.velocity += push;
        b.velocity -= push;
      }
      a.velocity -= Offset(a.at.dx / shape, a.at.dy * shape) * gravity * heat;
      final over = a.middle.dx.abs() + a.halfWidth - space.dx;
      if (over > 0) {
        a.velocity -= Offset(over * a.middle.dx.sign * 0.12 * ends, 0);
      }
      final below = a.middle.dy.abs() + a.halfHeight - space.dy;
      if (below > 0) {
        a.velocity -= Offset(0, below * a.middle.dy.sign * 0.12 * ends);
      }
    }
    for (final edge in edges) {
      final gap = edge.b.at - edge.a.at;
      final distance = math.max(0.01, gap.distance);
      final rest =
          (edge.a.isPaper || edge.b.isPaper ? 78 : 118 - 48 * crowd) +
          edge.a.radius +
          edge.b.radius;
      final pull =
          gap /
          distance *
          (distance - rest) *
          0.035 *
          (1 + 0.25 * (math.min(edge.weight, 5) - 1)) *
          heat;
      edge.a.velocity += pull;
      edge.b.velocity -= pull;
    }
    for (final node in all) {
      if (node.held) {
        node.velocity = Offset.zero;
        continue;
      }
      node.velocity *= 0.82;
      final speed = node.velocity.distance;
      if (speed > 26) {
        node.velocity *= 26 / speed;
      }
      node.at += node.velocity;
    }
    heat *= 0.985;
    if (heat < 0.012 && !all.any((node) => node.held)) {
      heat = 0;
    }
  }

  /// Advances by [dt] seconds; true while anything still moves.
  bool step(double dt, Set<String>? lit, String? picked) {
    var moving = false;
    if (heat > 0) {
      _push();
      moving = true;
    }
    final quick = 1 - math.exp(-dt * 11);
    final slow = 1 - math.exp(-dt * 6);
    for (final edge in edges) {
      final named = edge.hasRoom ? 1.0 : 0.0;
      if (edge.named != named) {
        moving = true;
        edge.named += (named - edge.named) * quick;
        if ((edge.named - named).abs() < 0.004) {
          edge.named = named;
        }
      }
    }
    for (final node in nodes.values.toList()) {
      final presence = node.leaving ? 0.0 : 1.0;
      if (node.presence != presence) {
        moving = true;
        node.presence += (presence - node.presence) * slow;
        if ((node.presence - presence).abs() < 0.004) {
          node.presence = presence;
          if (node.leaving) {
            nodes.remove(node.id);
            edges = [
              for (final edge in edges)
                if (edge.a != node && edge.b != node) edge,
            ];
            continue;
          }
        }
      }
      final pick = node.id == picked ? 1.0 : 0.0;
      if (node.pick != pick) {
        moving = true;
        node.pick += (pick - node.pick) * quick;
        if ((node.pick - pick).abs() < 0.004) {
          node.pick = pick;
        }
      }
      final named = node.hasRoom ? 1.0 : 0.0;
      if (node.named != named) {
        moving = true;
        node.named += (named - node.named) * slow;
        if ((node.named - named).abs() < 0.004) {
          node.named = named;
        }
      }
      final emphasis = lit == null || lit.contains(node.id) ? 1.0 : 0.0;
      if (node.emphasis != emphasis) {
        moving = true;
        node.emphasis += (emphasis - node.emphasis) * quick;
        if ((node.emphasis - emphasis).abs() < 0.004) {
          node.emphasis = emphasis;
        }
      }
    }
    return moving;
  }

  /// The box around all nodes that stay, or around [one] and what it is linked
  /// to.
  Rect boundsOf([String? one]) {
    final near = nodes[one]?.near;
    Rect? box;
    for (final node in nodes.values) {
      if (!node.leaving &&
          (near == null || node.id == one || near.contains(node.id))) {
        final own = Rect.fromCenter(
          center: node.middle,
          width: 2 * node.halfWidth,
          height: 2 * node.halfHeight,
        );
        box = box?.expandToInclude(own) ?? own;
      }
    }
    return box ?? Rect.zero;
  }

  GraphNode? nodeAt(Offset place, double slack) {
    GraphNode? best;
    var nearest = double.infinity;
    for (final node in nodes.values) {
      final distance = (node.at - place).distance - node.radius;
      if (!node.leaving && distance < slack && distance < nearest) {
        nearest = distance;
        best = node;
      }
    }
    return best;
  }
}
