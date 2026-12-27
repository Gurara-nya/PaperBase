import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/backend.dart';
import '../data/importer.dart' show newId;
import '../data/knowledge_search.dart';
import '../data/local_backend.dart';
import '../data/nas_http.dart';
import '../data/openai_service.dart';
import '../data/reading_answer.dart';
import '../model/model.dart';
import 'ai_state.dart';
import 'base.dart';
import 'library.dart';
import 'nas_sync.dart';
import 'reading_access.dart';
import 'work.dart' show knowledgeRevisionProvider;

/// A question put to a paper and what came back so far (persisted in
/// `qa_records` once answered).
@immutable
class ChatTurn {
  const ChatTurn({
    this.id = '',
    required this.question,
    this.answer = '',
    this.passages = const [],
    this.actor = '',
    this.coverage = '',
    this.createdAt,
    this.done = false,
    this.error = '',
  });

  factory ChatTurn.fromRecord(PaperQaRecord r) => ChatTurn(
    id: r.id,
    question: r.question,
    answer: r.answer,
    passages: r.passages,
    actor: r.actor,
    createdAt: r.createdAt,
    done: true,
  );

  final String id;
  final String question;
  final String answer;
  final List<Passage> passages;
  final String actor;
  final String coverage;
  final DateTime? createdAt;
  final bool done;
  final String error;

  ChatTurn copyWith({
    String? id,
    String? answer,
    List<Passage>? passages,
    String? actor,
    String? coverage,
    DateTime? createdAt,
    bool? done,
    String? error,
  }) => ChatTurn(
    id: id ?? this.id,
    question: question,
    answer: answer ?? this.answer,
    passages: passages ?? this.passages,
    actor: actor ?? this.actor,
    coverage: coverage ?? this.coverage,
    createdAt: createdAt ?? this.createdAt,
    done: done ?? this.done,
    error: error ?? this.error,
  );
}

/// Persisted, multi-device synced, and OpenAI/ChatGPT RAG-powered Q&A session
/// for one paper.
class ChatNotifier extends Notifier<List<ChatTurn>> {
  ChatNotifier(this.paperId);

  final String paperId;

  @override
  List<ChatTurn> build() {
    ref.listen<List<PaperQaRecord>>(paperQaProvider(paperId), (_, next) {
      if (!isBusy) {
        state = [for (final r in next) ChatTurn.fromRecord(r)];
      }
    });
    final saved = ref.read(paperQaProvider(paperId));
    return [for (final r in saved) ChatTurn.fromRecord(r)];
  }

  bool get isBusy => state.isNotEmpty && !state.last.done;

  Future<void> ask(String question) async {
    final paper = ref.read(libraryProvider).papers[paperId];
    final cleanQ = question.trim();
    if (paper == null || isBusy || cleanQ.isEmpty) {
      return;
    }

    final apiKey = ref.read(aiApiKeyProvider).trim();
    final settings = ref.read(settingsProvider);
    final useAi = apiKey.isNotEmpty;
    final endpoint = OpenAiEndpoint.forQa(settings, apiKey);
    final baseActor = defaultDeviceActorName(settings);
    final actor = useAi ? '$baseActor · ${endpoint.model}' : baseActor;

    final priorTurns = [
      for (final t in state)
        if (t.done && t.error.isEmpty && t.answer.trim().isNotEmpty)
          (question: t.question, answer: t.answer),
    ];

    final turnId = newId('qa');
    final now = DateTime.now();
    final index = state.length;
    void put(ChatTurn Function(ChatTurn turn) edit) {
      if (ref.mounted && index < state.length) {
        state = [...state]..[index] = edit(state[index]);
      }
    }

    state = [
      ...state,
      ChatTurn(id: turnId, question: cleanQ, actor: actor, createdAt: now),
    ];

    try {
      if (useAi) {
        final backend = ref.read(backendProvider);
        final service = ref.read(openAiServiceProvider);
        if (backend is LocalBackend &&
            (paper.hasFile || backend.hasPreparedText(paper.id))) {
          final hits = await KnowledgeSearch.of(backend.knowledge)
              .answersOf(paper.id, cleanQ, limit: 3);
          if (!ref.mounted) return;
          final access = readingAccess(ref, backend, [
            paper,
          ], seed: hits.map((hit) => hit.passage));
          final related = state.reversed
              .skip(1)
              .take(1)
              .expand((t) => t.passages);
          await for (final update in streamReadingAnswer(
            access: access,
            question: cleanQ,
            priorTurns: priorTurns,
            service: service,
            endpoint: endpoint,
            thinkingLevel: settings.qaThinkingLevel,
            related: related,
          )) {
            if (!ref.mounted) return;
            put(
              (t) => t.copyWith(
                answer: update.text,
                passages: update.passages,
                coverage: update.coverage,
                actor: '$actor · ${update.coverage}',
              ),
            );
          }
          put((t) => t.copyWith(done: true, answer: t.answer.trim()));
        } else {
          final evidence = await _gatherPaperEvidence(paper, cleanQ);
          if (!ref.mounted) return;
          final passages = [for (final e in evidence) e.passage];
          final source = evidence.isNotEmpty ? '原文片段' : '仅题录与摘要';
          final messages = PaperQaPrompt.buildPaperMessages(
            paper: paper,
            question: cleanQ,
            evidence: evidence,
            priorTurns: priorTurns,
          );
          final buffer = StringBuffer();
          put((t) => t.copyWith(coverage: source, actor: '$actor · $source'));
          await for (final delta in service.streamChat(
            endpoint: endpoint,
            thinkingLevel: settings.qaThinkingLevel,
            messages: messages,
          )) {
            buffer.write(delta);
            put(
              (turn) =>
                  turn.copyWith(answer: buffer.toString(), passages: passages),
            );
          }
          put(
            (turn) => turn.copyWith(
              answer: buffer.toString().trim(),
              passages: passages,
              done: true,
            ),
          );
        }
      } else {
        await for (final part in ref.read(backendProvider).ask(paper, cleanQ)) {
          put(
            (turn) => turn.copyWith(
              answer: part.text,
              passages: part.passages,
              done: part.done,
            ),
          );
        }
        put((turn) => turn.copyWith(done: true));
      }

      if (ref.mounted && index < state.length && !paper.demo) {
        final finished = state[index];
        if (finished.error.isEmpty && finished.answer.trim().isNotEmpty) {
          ref
              .read(qaRecordsProvider.notifier)
              .upsert(
                PaperQaRecord(
                  id: turnId,
                  paperId: paperId,
                  question: cleanQ,
                  answer: finished.answer,
                  passages: finished.passages,
                  actor: finished.actor,
                  createdAt: now,
                  updatedAt: DateTime.now(),
                ),
              );
        }
      }
    } on AiServiceException catch (error) {
      put((turn) => turn.copyWith(done: true, error: error.toString()));
    } on BackendMissing catch (error) {
      put((turn) => turn.copyWith(done: true, error: error.message));
    } on Object catch (error) {
      put((turn) => turn.copyWith(done: true, error: '没有得到回答：$error'));
    }
  }

  /// Fallback when the full text is unavailable. Collects up to 8 passages for [paper]
  /// across extracted knowledge points, local page text, and on-demand NAS FTS5.
  Future<List<({int index, Passage passage, String summary})>>
  _gatherPaperEvidence(Paper paper, String question) async {
    ref.read(knowledgeRevisionProvider);
    final backend = ref.read(backendProvider);
    final kb = backend.knowledge;
    final seen = <(int, String)>{};
    final collected = <({Passage passage, String summary})>[];

    void addPassage(Passage p, [String summary = '']) {
      final cleanQuote = p.quote.trim();
      if (cleanQuote.isEmpty || collected.length >= 8) {
        return;
      }
      final sig = (
        p.page,
        cleanQuote.length > 48 ? cleanQuote.substring(0, 48) : cleanQuote,
      );
      if (seen.add(sig)) {
        collected.add((passage: p, summary: summary));
      }
    }

    // 1. Top query-matched knowledge items for this paper
    final matchedItems = await KnowledgeSearch.of(kb)
        .answersOf(paper.id, question);
    for (final item in matchedItems) {
      addPassage(item.passage, item.text);
    }

    // 2. Bundled sample documents use their existing citations.
    if (backend is LocalBackend && paper.demo && collected.length < 6) {
      final localPassages = await backend.findLocalTextPassages(
        paper,
        question,
        limit: 4,
      );
      for (final p in localPassages) {
        addPassage(p);
      }
    }

    // 3. On-demand NAS SQLite FTS5 search (for uncached remote papers!)
    final settings = ref.read(settingsProvider);
    if (collected.length < 6 &&
        !paper.demo &&
        settings.nasEnabled &&
        settings.hasNasEndpoint) {
      try {
        final remoteHits = await ref
            .read(nasHttpClientProvider)
            .searchFtsPassages(question, paperId: paper.id, limit: 5);
        for (final p in remoteHits) {
          if (p.paperId == paper.id) addPassage(p);
        }
      } on Object {
        // Offline fallback continues with local items.
      }
    }

    // 4. Broad overview fallback: include core knowledge items of this paper
    if (collected.length < 4) {
      for (final item in kb.items) {
        if (item.passage.paperId == paper.id) {
          addPassage(item.passage, item.text);
        }
        if (collected.length >= 6) {
          break;
        }
      }
    }

    return [
      for (final (idx, entry) in collected.indexed)
        (index: idx + 1, passage: entry.passage, summary: entry.summary),
    ];
  }

  void removeTurn(String id) {
    if (isBusy || id.isEmpty) {
      return;
    }
    ref.read(qaRecordsProvider.notifier).remove(id);
    state = [
      for (final t in state)
        if (t.id != id) t,
    ];
  }

  void clear() {
    if (!isBusy) {
      ref.read(qaRecordsProvider.notifier).clearForPaper(paperId);
      state = const [];
    }
  }
}

final chatProvider =
    NotifierProvider.family<ChatNotifier, List<ChatTurn>, String>(
      ChatNotifier.new,
    );
