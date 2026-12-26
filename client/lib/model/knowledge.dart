import 'package:flutter/foundation.dart';

import 'json.dart';

/// Where a statement can be checked: a sentence on a page of a paper.
@immutable
class Passage {
  const Passage({
    required this.paperId,
    required this.quote,
    required this.page,
    this.section = '',
    this.at,
  });

  factory Passage.fromJson(Json json) => Passage(
    paperId: json.str('paperId'),
    quote: json.str('quote'),
    page: json.integer('page', 1),
    section: json.str('section'),
    at: json.numeric('at')?.toInt(),
  );

  final String paperId;
  final String quote;
  final int page;
  final String section;

  /// The selected occurrence when the same passage occurs twice on a page.
  final int? at;

  Json toJson() => {
    'paperId': paperId,
    'quote': quote,
    'page': page,
    'section': section,
    'at': ?at,
  };
}

enum KnowledgeKind {
  problem('问题'),
  definition('定义'),
  method('方法'),
  data('数据'),
  result('结果'),
  limitation('局限');

  const KnowledgeKind(this.label);

  final String label;
}

/// One thing a paper says, in the reader's words, tied to the passage.
@immutable
class KnowledgeItem {
  const KnowledgeItem({
    required this.id,
    required this.kind,
    required this.text,
    required this.passage,
    this.concepts = const [],
  });

  factory KnowledgeItem.fromJson(Json json) => KnowledgeItem(
    id: json.str('id'),
    kind: json.choice('kind', KnowledgeKind.values, KnowledgeKind.result),
    text: json.str('text'),
    passage: Passage.fromJson(json),
    concepts: json.strings('concepts'),
  );

  final String id;
  final KnowledgeKind kind;
  final String text;
  final Passage passage;
  final List<String> concepts;

  KnowledgeItem forPaper(String paperId, {String? itemId}) => KnowledgeItem(
    id: itemId ?? id,
    kind: kind,
    text: text,
    passage: Passage(
      paperId: paperId,
      quote: passage.quote,
      page: passage.page,
      section: passage.section,
    ),
    concepts: concepts,
  );

  Json toJson() => {
    'id': id,
    'kind': kind.name,
    'text': text,
    ...passage.toJson(),
    'concepts': concepts,
  };
}

@immutable
class Concept {
  const Concept({
    required this.id,
    required this.name,
    this.english = '',
    this.definition = '',
    this.aliases = const [],
  });

  factory Concept.fromJson(Json json) => Concept(
    id: json.str('id'),
    name: json.str('name'),
    english: json.str('english'),
    definition: json.str('definition'),
    aliases: json.strings('aliases'),
  );

  final String id;
  final String name;
  final String english;
  final String definition;

  /// Other words for it, to find it by.
  final List<String> aliases;

  Json toJson() => {
    'id': id,
    'name': name,
    'english': english,
    'definition': definition,
    'aliases': aliases,
  };
}

@immutable
class ConceptLink {
  const ConceptLink({required this.from, required this.to, this.label = ''});

  factory ConceptLink.fromJson(Json json) => ConceptLink(
    from: json.str('from'),
    to: json.str('to'),
    label: json.str('label'),
  );

  final String from;
  final String to;
  final String label;

  Json toJson() => {'from': from, 'to': to, 'label': label};
}

/// Two papers somebody has set side by side, and why.
@immutable
class PaperTie {
  const PaperTie({required this.from, required this.to, required this.note});

  factory PaperTie.fromJson(Json json) => PaperTie(
    from: json.str('from'),
    to: json.str('to'),
    note: json.str('note'),
  );

  final String from;
  final String to;
  final String note;

  /// The one of the two that is not [id], or null where [id] is neither.
  String? besides(String id) => id == from
      ? to
      : id == to
      ? from
      : null;

  Json toJson() => {'from': from, 'to': to, 'note': note};
}

enum Stance {
  supports('支持'),
  refutes('反驳'),
  qualifies('限定');

  const Stance(this.label);

  final String label;
}

@immutable
class Evidence {
  const Evidence({required this.passage, required this.stance, this.note = ''});

  factory Evidence.fromJson(Json json) => Evidence(
    passage: Passage.fromJson(json),
    stance: json.choice('stance', Stance.values, Stance.qualifies),
    note: json.str('note'),
  );

  final Passage passage;
  final Stance stance;
  final String note;

  /// The same, standing in another paper.
  Evidence from(String paperId) => Evidence(
    passage: Passage(
      paperId: paperId,
      quote: passage.quote,
      page: passage.page,
      section: passage.section,
    ),
    stance: stance,
    note: note,
  );

  Json toJson() => {...passage.toJson(), 'stance': stance.name, 'note': note};
}

/// What the evidence for a claim adds up to.
enum ClaimBalance {
  supported('有据'),
  mixed('有争议'),
  refuted('被反驳'),
  bare('无证据');

  const ClaimBalance(this.label);

  final String label;
}

/// A statement several papers speak to.
@immutable
class Claim {
  const Claim({
    required this.id,
    required this.text,
    this.topic = '',
    this.evidence = const [],
  });

  factory Claim.fromJson(Json json) => Claim(
    id: json.str('id'),
    text: json.str('text'),
    topic: json.str('topic'),
    evidence: json.list('evidence', Evidence.fromJson),
  );

  final String id;
  final String text;
  final String topic;
  final List<Evidence> evidence;

  int countOf(Stance stance) =>
      evidence.where((entry) => entry.stance == stance).length;

  ClaimBalance get balance {
    final supports = countOf(Stance.supports);
    final refutes = countOf(Stance.refutes);
    return switch ((supports, refutes)) {
      (0, 0) => ClaimBalance.bare,
      (_, 0) => ClaimBalance.supported,
      (0, _) => ClaimBalance.refuted,
      _ => ClaimBalance.mixed,
    };
  }

  Json toJson() => {
    'id': id,
    'text': text,
    'topic': topic,
    'evidence': [for (final entry in evidence) entry.toJson()],
  };
}

/// Everything the backend has worked out from the papers.
@immutable
class KnowledgeBase {
  const KnowledgeBase({
    this.items = const [],
    this.concepts = const [],
    this.links = const [],
    this.claims = const [],
    this.ties = const [],
  });

  factory KnowledgeBase.fromJson(Json json) => KnowledgeBase(
    items: json.list('items', KnowledgeItem.fromJson),
    concepts: json.list('concepts', Concept.fromJson),
    links: json.list('links', ConceptLink.fromJson),
    claims: json.list('claims', Claim.fromJson),
    ties: json.list('ties', PaperTie.fromJson),
  );

  final List<KnowledgeItem> items;
  final List<Concept> concepts;
  final List<ConceptLink> links;
  final List<Claim> claims;
  final List<PaperTie> ties;

  bool get isEmpty => items.isEmpty && claims.isEmpty;

  KnowledgeBase and(KnowledgeBase other) => KnowledgeBase(
    items: [...items, ...other.items],
    concepts: [...concepts, ...other.concepts],
    links: [...links, ...other.links],
    claims: [...claims, ...other.claims],
    ties: [...ties, ...other.ties],
  );

  /// What remains when only [paperIds] count.
  KnowledgeBase within(Set<String> paperIds) {
    final kept = [
      for (final item in items)
        if (paperIds.contains(item.passage.paperId)) item,
    ];
    final used = {for (final item in kept) ...item.concepts};
    return KnowledgeBase(
      items: kept,
      concepts: [
        for (final concept in concepts)
          if (used.contains(concept.id)) concept,
      ],
      links: [
        for (final link in links)
          if (used.contains(link.from) && used.contains(link.to)) link,
      ],
      claims: [
        for (final claim in claims)
          if (claim.evidence.any(
            (entry) => paperIds.contains(entry.passage.paperId),
          ))
            Claim(
              id: claim.id,
              text: claim.text,
              topic: claim.topic,
              evidence: [
                for (final entry in claim.evidence)
                  if (paperIds.contains(entry.passage.paperId)) entry,
              ],
            ),
      ],
      ties: [
        for (final tie in ties)
          if (paperIds.contains(tie.from) && paperIds.contains(tie.to)) tie,
      ],
    );
  }

  /// Replaces everything drawn from [paperId] while merging shared concepts,
  /// links, claims and ties cleanly.
  KnowledgeBase mergedForPaper(String paperId, KnowledgeBase incoming) {
    final keptItems = [
      for (final item in items)
        if (item.passage.paperId != paperId) item,
      ...incoming.items,
    ];
    final byConcept = <String, Concept>{
      for (final concept in concepts) concept.id: concept,
    };
    for (final concept in incoming.concepts) {
      final existing = byConcept[concept.id];
      if (existing == null) {
        byConcept[concept.id] = concept;
      } else {
        byConcept[concept.id] = Concept(
          id: existing.id,
          name: existing.name.isEmpty ? concept.name : existing.name,
          english: existing.english.isEmpty
              ? concept.english
              : existing.english,
          definition: existing.definition.isEmpty
              ? concept.definition
              : existing.definition,
          aliases: {...existing.aliases, ...concept.aliases}.toList(),
        );
      }
    }
    final seenLinks = <(String, String, String)>{};
    final mergedLinks = <ConceptLink>[];
    for (final link in [...links, ...incoming.links]) {
      if (byConcept.containsKey(link.from) &&
          byConcept.containsKey(link.to) &&
          seenLinks.add((link.from, link.to, link.label))) {
        mergedLinks.add(link);
      }
    }
    final byClaimText = <String, Claim>{};
    final mergedClaims = <Claim>[];
    for (final claim in claims) {
      final remaining = [
        for (final entry in claim.evidence)
          if (entry.passage.paperId != paperId) entry,
      ];
      if (remaining.isNotEmpty) {
        final next = Claim(
          id: claim.id,
          text: claim.text,
          topic: claim.topic,
          evidence: remaining,
        );
        mergedClaims.add(next);
        byClaimText[claim.text.trim()] = next;
      }
    }
    for (final claim in incoming.claims) {
      final key = claim.text.trim();
      final existing = byClaimText[key];
      if (existing == null) {
        mergedClaims.add(claim);
        byClaimText[key] = claim;
      } else {
        final idx = mergedClaims.indexOf(existing);
        final updated = Claim(
          id: existing.id,
          text: existing.text,
          topic: existing.topic.isEmpty ? claim.topic : existing.topic,
          evidence: [...existing.evidence, ...claim.evidence],
        );
        mergedClaims[idx] = updated;
        byClaimText[key] = updated;
      }
    }
    final keptTies = [
      for (final tie in ties)
        if (tie.from != paperId && tie.to != paperId) tie,
      ...incoming.ties,
    ];
    return KnowledgeBase(
      items: keptItems,
      concepts: byConcept.values.toList(),
      links: mergedLinks,
      claims: mergedClaims,
      ties: keptTies,
    );
  }

  Json toJson() => {
    'items': [for (final item in items) item.toJson()],
    'concepts': [for (final concept in concepts) concept.toJson()],
    'links': [for (final link in links) link.toJson()],
    'claims': [for (final claim in claims) claim.toJson()],
    'ties': [for (final tie in ties) tie.toJson()],
  };
}
