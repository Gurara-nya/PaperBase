import 'package:flutter/foundation.dart';

import 'json.dart';

/// Languages supported by the built-in AI translation tool (shared design with
/// Lumina PDF).
enum TranslationLanguage {
  zhHans('简体中文', 'Simplified Chinese', '中'),
  zhHant('繁體中文', 'Traditional Chinese', '繁'),
  en('English', 'English', 'EN'),
  ja('日本語', 'Japanese', '日'),
  ko('한국어', 'Korean', '韩'),
  fr('Français', 'French', 'FR'),
  de('Deutsch', 'German', 'DE'),
  es('Español', 'Spanish', 'ES'),
  ru('Русский', 'Russian', 'RU');

  const TranslationLanguage(this.label, this.englishName, this.short);

  final String label;
  final String englishName;
  final String short;

  /// Detects whether [text] is already predominantly written in this language's
  /// script, allowing automatic fallback to the secondary language.
  bool writes(String text) {
    var han = 0;
    var kana = 0;
    var hangul = 0;
    var cyrillic = 0;
    var latin = 0;
    for (final rune in text.runes) {
      if (rune >= 0x4E00 && rune <= 0x9FFF ||
          rune >= 0x3400 && rune <= 0x4DBF) {
        han++;
      } else if (rune >= 0x3040 && rune <= 0x30FF) {
        kana++;
      } else if (rune >= 0xAC00 && rune <= 0xD7AF ||
          rune >= 0x1100 && rune <= 0x11FF) {
        hangul++;
      } else if (rune >= 0x0400 && rune <= 0x04FF) {
        cyrillic++;
      } else if (rune >= 0x41 && rune <= 0x5A ||
          rune >= 0x61 && rune <= 0x7A ||
          rune >= 0xC0 && rune <= 0x24F) {
        latin++;
      }
    }
    final letters = han + kana + hangul + cyrillic + latin;
    if (letters == 0) {
      return false;
    }
    return switch (this) {
      zhHans || zhHant => kana == 0 && han / letters > 0.5,
      ja => kana > 0 && (kana + han) / letters > 0.5,
      ko => hangul / letters > 0.5,
      ru => cyrillic / letters > 0.5,
      _ => false,
    };
  }
}

/// How HTTP requests reach the OpenAI / ChatGPT compatible API endpoint.
enum AiProxyMode {
  system('跟随系统'),
  direct('直连'),
  custom('自定义');

  const AiProxyMode(this.label);

  final String label;
}

/// Controls whether reasoning / thinking is enabled and at what effort budget.
enum AiThinkingLevel {
  off('关', '关闭思考（极速流式直出）', 'none'),
  auto('默认', '跟随模型默认思考策略', ''),
  low('低', '轻量思考（Low）', 'low'),
  medium('中', '均衡思考（Medium）', 'medium'),
  high('高', '深度思考（High）', 'high'),
  xhigh('极高', '极限推理（XHigh）', 'xhigh');

  const AiThinkingLevel(this.label, this.detail, this.apiEffort);

  final String label;
  final String detail;
  final String apiEffort;

  bool get isEnabled => this != AiThinkingLevel.off;
}

/// Built-in quick-select model presets merged with dynamically fetched `/models`.
const kRecommendedAiModels = <String>[
  'gpt-5.4',
  'gpt-5.4-mini',
  'gpt-5.3-codex',
  'gpt-4.1',
  'gpt-4.1-mini',
  'gpt-4o',
  'gpt-4o-mini',
  'o4-mini',
  'o3',
];

/// A domain term and its required translation (`term = translation`).
@immutable
class GlossaryEntry {
  const GlossaryEntry(this.term, this.translation);

  factory GlossaryEntry.fromJson(Json json) =>
      GlossaryEntry(json.str('term'), json.str('translation'));

  final String term;
  final String translation;

  bool get isValid => term.trim().isNotEmpty && translation.trim().isNotEmpty;

  static final _latin = RegExp(r'^[\x20-\x7E\u00C0-\u024F]+$');

  /// Matches whole words (including `-s` / `-es` plurals) for Latin terms, or
  /// substring occurrence for CJK terms.
  bool appearsIn(String text) {
    final t = term.trim();
    if (t.isEmpty) {
      return false;
    }
    if (!_latin.hasMatch(t)) {
      return text.contains(t);
    }
    return RegExp(
      '(?<![A-Za-z0-9])${RegExp.escape(t)}(?:s|es)?(?![A-Za-z0-9])',
      caseSensitive: false,
    ).hasMatch(text);
  }

  Json toJson() => {'term': term, 'translation': translation};

  static List<GlossaryEntry> parseLines(String text) {
    final out = <GlossaryEntry>[];
    final split = RegExp(r'\s*(?:=|->|→|：|:|\t)\s*');
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }
      final m = split.firstMatch(line);
      if (m == null || m.start == 0) {
        continue;
      }
      final entry = GlossaryEntry(
        line.substring(0, m.start).trim(),
        line.substring(m.end).trim(),
      );
      if (entry.isValid) {
        out.add(entry);
      }
    }
    return out;
  }

  static String toLines(List<GlossaryEntry> entries) =>
      entries.map((e) => '${e.term} = ${e.translation}').join('\n');

  @override
  bool operator ==(Object other) =>
      other is GlossaryEntry &&
      other.term == term &&
      other.translation == translation;

  @override
  int get hashCode => Object.hash(term, translation);
}

/// One-tap prompt presets for academic PDF translation.
enum TranslationPreset {
  academic('学术严谨', '使用严谨的学术书面语，术语采用学科通行译法。'),
  termsWithSource('术语附原文', '关键专业术语首次出现时在译文后括号保留英文原词，例如：努塞尔数（Nusselt number）。'),
  keepFormat('保留公式与引用', '完整保留原文的公式符号、上下标、文献引用编号（如 [12]）与段落结构。'),
  plain('通俗直白', '译文自然流畅、简明易读，拆分过长的英文从句，避免生硬直译。'),
  thermalFluid('流体与传热', '文本属于计算流体力学（CFD）、传热学与热管理领域，采用该领域标准中文术语。'),
  computing('计算机与 AI', '文本属于计算机科学与人工智能领域，按业界与顶会惯用译法翻译。'),
  materials('材料与化学', '文本属于材料科学与化学化工领域，采用标准物质命名与表征术语。'),
  medicine('生物医学', '文本属于生命科学与医学领域，使用规范医学术语。');

  const TranslationPreset(this.label, this.text);

  final String label;
  final String text;
}

enum TranslationPhase { idle, waiting, streaming, done, failed }

/// State of the active translation request in the reader sidebar.
@immutable
class TranslationJob {
  const TranslationJob({
    required this.source,
    required this.target,
    this.paperId = '',
    this.page,
    this.phase = TranslationPhase.waiting,
    this.result = '',
    this.error = '',
    this.errorDetail = '',
    this.truncated = false,
    this.fromCache = false,
    this.isTerm = false,
    this.terms = const [],
  });

  static const idle = TranslationJob(
    source: '',
    target: TranslationLanguage.zhHans,
    phase: TranslationPhase.idle,
  );

  final String source;
  final TranslationLanguage target;
  final String paperId;
  final int? page;
  final TranslationPhase phase;
  final String result;
  final String error;
  final String errorDetail;
  final bool truncated;
  final bool fromCache;
  final bool isTerm;
  final List<GlossaryEntry> terms;

  bool get busy =>
      phase == TranslationPhase.waiting || phase == TranslationPhase.streaming;

  TranslationJob copyWith({
    TranslationPhase? phase,
    String? result,
    String? error,
    String? errorDetail,
    bool? fromCache,
  }) => TranslationJob(
    source: source,
    target: target,
    paperId: paperId,
    page: page,
    phase: phase ?? this.phase,
    result: result ?? this.result,
    error: error ?? this.error,
    errorDetail: errorDetail ?? this.errorDetail,
    truncated: truncated,
    fromCache: fromCache ?? this.fromCache,
    isTerm: isTerm,
    terms: terms,
  );
}
