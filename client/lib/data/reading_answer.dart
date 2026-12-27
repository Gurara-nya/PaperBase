import '../model/model.dart';
import 'openai_service.dart';
import 'paper_reading.dart';
import 'tex_syntax.dart';

typedef ReadingAnswer = ({
  String text,
  List<Passage> passages,
  String coverage,
});

/// Source IDs in the model context can number in the hundreds. Only keep
/// cited passages, in first-use order, in the UI, synced history and notes.
final _sourceOrLiteral = RegExp(
  r'`{3}[\s\S]*?(?:`{3}|$)|~{3}[\s\S]*?(?:~{3}|$)|`[^`\n]*`|'
  r'\\\[[\s\S]*?(?:\\\]|$)|\$\$[\s\S]*?(?:\$\$|$)|'
  r'\\begin\{(\w+\*?)\}[\s\S]*?(?:\\end\{\1\}|$)|'
  '$inlineDollarPattern|$inlineParenthesisPattern|'
  r'(?<![\\!])\[(?<source>\d{1,5}(?:\s*[,，、\-–—~]\s*\d{1,5})*)\](?!\()',
);

ReadingAnswer resolveReadingCitations(
  String raw,
  List<Passage> sources,
  String coverage,
) {
  final used = <int, int>{};
  final text = raw.replaceAllMapped(_sourceOrLiteral, (match) {
    final spec = (match as RegExpMatch).namedGroup('source');
    if (spec == null) return match[0]!;
    final numbers = expandNumberSpec(spec, maxIndex: sources.length);
    if (numbers.isEmpty) return match[0]!;
    return numbers
        .map((n) => '[${used.putIfAbsent(n, () => used.length + 1)}]')
        .join();
  });
  return (
    text: text,
    passages: [for (final i in used.keys) sources[i - 1]],
    coverage: coverage,
  );
}

/// A context rejection before the first token can be retried once with
/// relevant extracts. Never replay a partial answer or retry billing failures.
Stream<ReadingAnswer> streamReadingAnswer({
  required List<PaperReading> documents,
  required String question,
  required List<({String question, String answer})> priorTurns,
  required OpenAiService service,
  required OpenAiEndpoint endpoint,
  required AiThinkingLevel thinkingLevel,
  Iterable<Passage> related = const [],
}) async* {
  for (final budget in [
    PaperReading.normalBudget,
    PaperReading.compactBudget,
  ]) {
    final compact = budget == PaperReading.compactBudget;
    final selections = [
      for (final doc in documents)
        doc.select(
          question,
          budget: budget ~/ documents.length,
          relatedPages: related
              .where((p) => p.paperId == doc.paper.id)
              .map((p) => p.page),
        ),
    ];
    final sources = [for (final s in selections) ...s.passages];
    final label = selections.length == 1
        ? selections.single.label
        : [
            for (final (i, s) in selections.indexed)
              '${documents[i].paper.id} ${s.label}',
          ].join(' · ');
    final messages = PaperQaPrompt.buildReadingMessages(
      papers: [for (final d in documents) d.paper],
      passages: sources,
      question: question,
      coverage: label,
      priorTurns: priorTurns,
      compact: compact,
    );
    final buffer = StringBuffer();
    yield (text: '', passages: const <Passage>[], coverage: label);
    try {
      await for (final delta in service.streamChat(
        endpoint: endpoint,
        thinkingLevel: thinkingLevel,
        messages: messages,
      )) {
        buffer.write(delta);
        yield resolveReadingCitations(buffer.toString(), sources, label);
      }
      if (buffer.toString().trim().isEmpty) {
        throw const AiServiceException(
          AiFailureKind.badResponse,
          '模型未返回正文回答，请重试',
        );
      }
      return;
    } on AiServiceException catch (error) {
      final tooLarge =
          error.statusCode == 413 ||
          (const {400, 422}.contains(error.statusCode) &&
              RegExp(
                r'context[_ ](?:length|window)|maximum.{0,20}tokens|prompt.{0,20}too long|too many tokens|上下文.{0,10}(?:长|超)',
                caseSensitive: false,
              ).hasMatch(error.toString()));
      if (compact || !tooLarge || buffer.isNotEmpty) rethrow;
    }
  }
}
