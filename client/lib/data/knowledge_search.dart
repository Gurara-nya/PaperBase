import 'dart:async';
import 'dart:math' as math;

import '../model/model.dart';
import 'backend.dart';
import 'settings.dart';

/// Answers whatever can be answered from [knowledge] as it stands, without a
/// model: it finds, compares and quotes, but makes up no sentence of its own.
mixin KnowledgeAnswers implements PaperBackend {
  @override
  Future<SearchResult> search(SearchQuery query, KnowledgeBase within) =>
      KnowledgeSearch.of(within).search(query);

  @override
  Future<List<Similar>> similarTo(Paper paper, KnowledgeBase within) =>
      KnowledgeSearch.of(within).similarTo(paper);

  @override
  Stream<AnswerPart> ask(Paper paper, String question) async* {
    if (!knowledge.items.any((item) => item.passage.paperId == paper.id)) {
      throw const BackendMissing('这篇论文还没有整理出知识，答不了');
    }
    // Long enough to see that something is being looked up.
    await Future<void>.delayed(const Duration(milliseconds: 420));
    final chosen = await KnowledgeSearch.of(knowledge)
        .answersOf(paper.id, question);
    if (chosen.isEmpty) {
      yield const AnswerPart('这篇论文里没有找到能回答这个问题的段落。', done: true);
      return;
    }
    final full = [
      for (final (index, item) in chosen.indexed) '${item.text} [${index + 1}]',
    ].join('\n');
    final passages = [for (final item in chosen) item.passage];
    for (var end = 0; end < full.length; end += 3) {
      yield AnswerPart(full.substring(0, end), passages: passages);
      await Future<void>.delayed(const Duration(milliseconds: 22));
    }
    yield AnswerPart(full, passages: passages, done: true);
  }
}

/// Finds its way about a [KnowledgeBase] without a model: by the words of a
/// question, rare ones counting for more, and by the concepts it names. A
/// question in Chinese finds English passages too, since what is said about
/// them is in Chinese and the concepts have names in both.
class KnowledgeSearch {
  KnowledgeSearch._(this.base);

  /// The search over [base], made once for as long as that is around.
  factory KnowledgeSearch.of(KnowledgeBase base) =>
      _made[base] ??= KnowledgeSearch._(base);

  static final _made = Expando<KnowledgeSearch>();

  /// The words of an item, whichever part of the library it is looked up in.
  static final _termsIn = Expando<Set<String>>();

  static Set<String> _termsAt(KnowledgeItem item) =>
      _termsIn[item] ??= termsOf('${item.text} ${item.passage.quote}');

  /// A match below this is no more than chance.
  static const _least = 0.16;

  final KnowledgeBase base;

  final _spread = <String, int>{};

  /// How many texts have a character, and how many texts there are.
  final _signs = <int, int>{};
  var _texts = 0;
  final _names = <String, _Names>{};
  final _stated = <_Stated>[];
  final _papersOf = <String, int>{};
  final _sayers = <String, Set<KnowledgeItem>>{};
  var _papersIn = 0;
  Future<void>? _readying;

  /// Goes through a few hundred passages at a time, so that no frame waits.
  Future<void> _ready() => _readying ??= () async {
    void count(Set<String> terms) {
      final signs = <int>{};
      for (final term in terms) {
        _spread[term] = (_spread[term] ?? 0) + 1;
        if (_isChinese(term)) {
          signs.addAll(term.codeUnits);
        }
      }
      for (final sign in signs) {
        _signs[sign] = (_signs[sign] ?? 0) + 1;
      }
      _texts++;
    }

    for (final concept in base.concepts) {
      count((_names[concept.id] = _Names(concept)).explained);
    }
    for (final (index, claim) in base.claims.indexed) {
      if (index % 20 == 19) {
        await Future<void>.delayed(Duration.zero);
      }
      final stated = _Stated(claim, _names);
      _stated.add(stated);
      count(stated.own);
    }
    final speakers = <String, Set<String>>{};
    final papers = <String>{};
    for (final (index, item) in base.items.indexed) {
      if (index % 200 == 199) {
        await Future<void>.delayed(Duration.zero);
      }
      papers.add(item.passage.paperId);
      count(_termsAt(item));
      for (final id in item.concepts) {
        speakers.putIfAbsent(id, () => {}).add(item.passage.paperId);
      }
    }
    for (final MapEntry(key: id, value: papers) in speakers.entries) {
      _papersOf[id] = papers.length;
    }
    _papersIn = papers.length;
  }();

  /// How much it says that something is about the concept [id].
  double _rarityOf(String id) =>
      math.log(1 + _papersIn / math.max(1, _papersOf[id] ?? 0));

  /// How seldom [term] is: next to nothing for a word in every passage.
  double _rarenessOf(String term) =>
      math.log(1 + (base.items.length + 1) / ((_spread[term] ?? 0) + 0.5));

  /// How much finding [term] says.
  double _weightOf(String term) => _rarenessOf(term) * _bondOf(term);

  /// Whether two characters make a word or only happen to stand side by side,
  /// as at the border of two words: those are together less often than chance
  /// would have it.
  double _bondOf(String term) {
    if (!_isChinese(term) || term.length < 2) {
      return 1;
    }
    final a = _signs[term.codeUnitAt(0)] ?? 1;
    final b = _signs[term.codeUnitAt(1)] ?? 1;
    return ((_spread[term] ?? 0) * _texts / (a * b)).clamp(0.12, 1.0);
  }

  double _share(Set<String> asked, Set<String> own) {
    var all = 0.0;
    var found = 0.0;
    for (final term in asked) {
      final weight = _weightOf(term);
      all += weight;
      if (own.contains(term)) {
        found += weight;
      }
    }
    return all == 0 ? 0 : found / all;
  }

  /// How much of what is asked the library has ever heard of, from none to all
  /// of it. Pairs of characters across the border of two words are found
  /// nowhere, so that even a good question is not known altogether.
  double _trustIn(Set<String> all) {
    final asked = all.fold(0.0, (sum, term) => sum + _rarenessOf(term));
    final known = all
        .where(_spread.containsKey)
        .fold(0.0, (sum, term) => sum + _rarenessOf(term));
    return asked == 0 ? 0 : ((known / asked - 0.1) / 0.5).clamp(0.0, 1.0);
  }

  /// The rarest of the concepts [near], weighed together: what a passage could
  /// at best be about. It is two for a question; a whole statement names more,
  /// of which a passage should have about half.
  double _mostOf(Set<String> near) {
    final rarity = [for (final id in near) _rarityOf(id)]..sort();
    return rarity.reversed
        .take(math.max(2, (near.length * 0.6).ceil()))
        .fold(0.0, (sum, one) => sum + one);
  }

  /// The passages that speak of the concept [id] by name.
  Set<KnowledgeItem> _saying(String id) => _sayers[id] ??= {
    for (final item in base.items)
      if (_names[id]!.spansIn(item.text.toLowerCase()).isNotEmpty) item,
  };

  /// How far [item] is about the concept [id]. One that names it without being
  /// filed under it is so to a degree.
  double _aboutness(KnowledgeItem item, String id) => item.concepts.contains(id)
      ? 1
      : _saying(id).contains(item)
      ? 0.7
      : 0;

  /// The concepts [text] speaks of, by their name or another word for it. One
  /// whose name is but a part of a longer one there is not meant: "film
  /// cooling" is not about the film.
  Set<String> _namedIn(String text, Set<String> terms) {
    final plain = text.toLowerCase();
    final spans = [
      for (final MapEntry(key: id, value: names) in _names.entries)
        for (final (from, to) in names.spansIn(plain)) (id, from, to),
    ];
    final spelled = {
      for (final (id, from, to) in spans)
        if (!spans.any(
          (other) =>
              other.$1 != id &&
              other.$2 <= from &&
              other.$3 >= to &&
              other.$3 - other.$2 > to - from,
        ))
          id,
    };
    final covered = {for (final (id, _, _) in spans) id};
    return {
      ...spelled,
      for (final MapEntry(key: id, value: names) in _names.entries)
        if (!covered.contains(id) && names.isHintedAt(terms)) id,
    };
  }

  Future<SearchResult> search(SearchQuery query) async {
    final watch = Stopwatch()..start();
    await _ready();
    final all = termsOf(query.text);
    final terms = all.where(_spread.containsKey).toSet();
    final trust = _trustIn(all);
    final near = _namedIn(query.text, all);
    final most = _mostOf(near);
    final told = {
      for (final MapEntry(key: id, value: names) in _names.entries)
        id: _share(terms, names.explained),
    };
    final hits = <SearchHit>[];
    for (final item in base.items) {
      if (query.kinds.isNotEmpty && !query.kinds.contains(item.kind)) {
        continue;
      }
      final own = _termsAt(item);
      final literal = _share(terms, own) * trust;
      final topical = most == 0
          ? 0.0
          : math.min(
              1.0,
              near.fold(
                    0.0,
                    (sum, id) => sum + _rarityOf(id) * _aboutness(item, id),
                  ) /
                  most,
            );
      final related = item.concepts.fold(
        0.0,
        (most, id) => math.max(most, told[id] ?? 0),
      );
      final semantic = math.min(1.0, topical * 0.75 + related * 0.45 * trust);
      final score = switch (query.mode) {
        SearchMode.keyword => literal,
        SearchMode.semantic => semantic,
        SearchMode.hybrid => math.min(1.0, literal * 0.6 + semantic * 0.6),
      };
      if (score >= _least) {
        hits.add(
          SearchHit(
            item: item,
            score: score,
            matched: [
              for (final term in terms)
                if (own.contains(term)) term,
            ],
          ),
        );
      }
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    final claims = [
      for (final stated in _stated)
        (stated.claim, _claimScore(stated, terms, near) * trust),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    return SearchResult(
      query: query,
      hits: hits.take(query.limit).toList(),
      claims: [
        for (final (claim, score) in claims.take(3))
          if (score >= 0.34) claim,
      ],
      elapsed: watch.elapsed,
    );
  }

  /// How near a claim is to what is asked: by its words, and by whether both
  /// are about the same things. One found by what is quoted for it, such as in
  /// another language, counts for less.
  double _claimScore(_Stated stated, Set<String> terms, Set<String> near) {
    final shared = stated.about
        .where(near.contains)
        .fold(0.0, (sum, id) => sum + _rarityOf(id));
    final most = math.min(_mostOf(stated.about), _mostOf(near));
    final about = most == 0 ? 0.0 : math.min(1.0, shared / most);
    // A statement longer than the claim says more than the claim does.
    final said = math.max(
      _share(terms, stated.own),
      0.8 * _share(stated.own, terms),
    );
    final quoted = [for (final passage in stated.quoted) _share(terms, passage)]
        .fold(0.0, math.max);
    return 0.7 * math.max(said, 0.8 * quoted) + 0.5 * about;
  }

  /// The papers closest to [paper], best first: those somebody has set beside
  /// it, and those that are about the same things, a rare one counting for
  /// more.
  Future<List<Similar>> similarTo(Paper paper, {int limit = 6}) async {
    await _ready();
    final spoken = <String, Map<String, int>>{};
    for (final item in base.items) {
      final own = spoken.putIfAbsent(item.passage.paperId, () => {});
      for (final id in item.concepts) {
        own[id] = (own[id] ?? 0) + 1;
      }
    }
    final own = spoken[paper.id] ?? const <String, int>{};
    final cited = {for (final mention in paper.mentions) mention.paperId};
    final noted = <String, String>{};
    for (final tie in base.ties) {
      if (tie.besides(paper.id) case final other?) {
        // Told from this paper's side, if it was told from both.
        if (tie.from == paper.id) {
          noted[other] = tie.note;
        } else {
          noted.putIfAbsent(other, () => tie.note);
        }
      }
    }
    final out = <Similar>[];
    for (final id in {...spoken.keys, ...noted.keys}) {
      if (id == paper.id) {
        continue;
      }
      final its = spoken[id] ?? const <String, int>{};
      var shared = 0.0;
      var total = 0.0;
      final common = <String>[];
      for (final concept in {...own.keys, ...its.keys}) {
        final a = own[concept] ?? 0;
        final b = its[concept] ?? 0;
        final weight = _rarityOf(concept);
        shared += weight * math.min(a, b);
        total += weight * math.max(a, b);
        if (a > 0 && b > 0) {
          common.add(concept);
        }
      }
      common.sort(
        (a, b) => (_rarityOf(b) * math.min(own[b]!, its[b]!)).compareTo(
          _rarityOf(a) * math.min(own[a]!, its[a]!),
        ),
      );
      final close = total == 0 ? 0.0 : shared / total;
      final names = [for (final id in common.take(3)) ?_names[id]?.name];
      final note = noted[id];
      // What somebody has said of the two outweighs what they have in common.
      final score =
          (note == null ? close * 0.9 : 0.55 + close * 0.35) +
          (cited.contains(id) ? 0.05 : 0);
      if (score < 0.12 || (note == null && names.isEmpty)) {
        continue;
      }
      out.add((
        paperId: id,
        score: score,
        reason: note ?? '都谈到${names.join('、')}',
      ));
    }
    out.sort((a, b) => b.score.compareTo(a.score));
    return out.take(limit).toList();
  }

  /// What the paper [paperId] says to [question], best first.
  Future<List<KnowledgeItem>> answersOf(
    String paperId,
    String question, {
    int limit = 3,
  }) async {
    await _ready();
    final wanted = _kindsAskedFor(question);
    final all = termsOf(question);
    final terms = all.where(_spread.containsKey).toSet();
    final near = _namedIn(question, all);
    final ranked = [
      for (final item in base.items)
        if (item.passage.paperId == paperId)
          (
            item,
            _share(terms, _termsAt(item)) +
                0.6 *
                    near.fold(0.0, (sum, id) => sum + _aboutness(item, id)) /
                    math.max(1, near.length) +
                (wanted.contains(item.kind) ? 0.8 : 0),
          ),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    return [
      for (final (item, score) in ranked.take(limit))
        if (score > 0.2) item,
    ];
  }

  static Set<KnowledgeKind> _kindsAskedFor(String question) => {
    if (RegExp('局限|不足|缺点|限制|没有|limit').hasMatch(question))
      KnowledgeKind.limitation,
    if (RegExp('方法|怎么做|如何|步骤|method|how').hasMatch(question))
      KnowledgeKind.method,
    if (RegExp('数据|样本|规模|多少|data|sample').hasMatch(question))
      KnowledgeKind.data,
    if (RegExp('结果|结论|发现|提高|效果|result|find').hasMatch(question))
      KnowledgeKind.result,
    if (RegExp('什么是|定义|含义|define').hasMatch(question)) KnowledgeKind.definition,
  };
}

/// A claim, with its words and what it is about.
class _Stated {
  _Stated(this.claim, Map<String, _Names> names)
    : own = termsOf('${claim.text} ${claim.topic}'),
      quoted = [
        for (final entry in claim.evidence)
          termsOf('${entry.note} ${entry.passage.quote}'),
      ] {
    final plain = claim.text.toLowerCase();
    about = {
      for (final MapEntry(key: id, value: its) in names.entries)
        if (its.isIn(plain, own)) id,
    };
  }

  final Claim claim;
  final Set<String> own;
  final List<Set<String>> quoted;
  late final Set<String> about;
}

/// What a concept goes by.
class _Names {
  _Names(Concept concept)
    : name = concept.name,
      explained = termsOf(
        '${concept.name} ${concept.english} ${concept.definition}',
      ),
      _words = [
        for (final word in [concept.name, concept.english, ...concept.aliases])
          if (word.isNotEmpty) _Name(word.toLowerCase()),
      ];

  final String name;
  final Set<String> explained;
  final List<_Name> _words;

  /// Where [plain] has any of the names.
  Iterable<(int, int)> spansIn(String plain) sync* {
    for (final word in _words) {
      yield* word.spansIn(plain);
    }
  }

  /// Whether nearly all the words of a name are there, if not side by side.
  bool isHintedAt(Set<String> terms) => _words.any(
    (word) =>
        word.terms.length > 1 &&
        word.terms.where(terms.contains).length / word.terms.length >= 0.75,
  );

  bool isIn(String plain, Set<String> terms) =>
      _words.any((word) => word.spansIn(plain).isNotEmpty) || isHintedAt(terms);
}

/// One of the names, found where it stands for itself: "ICA" is no part of
/// "typical". Chinese has no such borders.
class _Name {
  _Name(String plain)
    : terms = termsOf(plain),
      _lead = plain.split(_gap).reduce((a, b) => b.length > a.length ? b : a),
      _whole = RegExp(
        '${_isLetter(plain.codeUnitAt(0)) ? r'(?<![a-z0-9])' : ''}'
        '${RegExp.escape(plain).replaceAll(_gap, r'[\s\-]+')}'
        '${_isLetter(plain.codeUnitAt(plain.length - 1)) ? r'(?:e?s)?(?![a-z0-9])' : ''}',
      );

  static final _gap = RegExp(r'[\s\-]+');

  final Set<String> terms;

  /// The longest part without a gap. Most texts do not even have that, which
  /// is far quicker to see.
  final String _lead;
  final RegExp _whole;

  Iterable<(int, int)> spansIn(String plain) => plain.contains(_lead)
      ? _whole.allMatches(plain).map((match) => (match.start, match.end))
      : const [];

  static bool _isLetter(int unit) =>
      unit >= 0x61 && unit <= 0x7A || unit >= 0x30 && unit <= 0x39;
}

final _word = RegExp(r'[a-z0-9@]{2,}|[\u4e00-\u9fff]+');

bool _isChinese(String term) => term.codeUnitAt(0) >= 0x4e00;

/// Say nothing about the matter, and join words that do not belong together.
/// Some of them are also part of a word that does, such as 对流 and 能量.
final _particles = RegExp(
  '如何|怎么样?|怎样|什么|哪些|哪个|哪种|多少|为何|是否|是不是|而不是|有没有|主要|由于|导致|可以|'
  '[的是了在和与或把被从吗呢]|对(?![流称照数比])|比(?![例热值较表])|能(?![量谱耗级])|会(?!议)',
);

const _stop = {
  'the', 'and', 'for', 'with', 'from', 'that', 'this', 'are', 'was', //
  'of', 'in', 'to', 'is', 'on', 'by', 'an', 'or', 'as', 'at', 'it', 'be',
  'how', 'does', 'do', 'what', 'which', 'why', 'were', 'has', 'have', 'its',
};

/// Latin words, and Chinese cut into pairs of characters.
Set<String> termsOf(String text) {
  final terms = <String>{};
  final plain = text.toLowerCase().replaceAll(_particles, ' ');
  for (final match in _word.allMatches(plain)) {
    final word = match.group(0)!;
    if (!_isChinese(word)) {
      if (!_stop.contains(word)) {
        // One droplet or many.
        final many =
            word.length > 4 && word.endsWith('s') && !word.endsWith('ss');
        terms.add(many ? word.substring(0, word.length - 1) : word);
      }
    } else if (word.length == 1) {
      terms.add(word);
    } else {
      for (var i = 0; i + 2 <= word.length; i++) {
        terms.add(word.substring(i, i + 2));
      }
    }
  }
  return terms;
}
