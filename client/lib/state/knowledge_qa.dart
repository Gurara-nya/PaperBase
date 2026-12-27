import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/backend.dart';
import '../data/importer.dart' show newId;
import '../data/local_backend.dart';
import '../data/openai_service.dart';
import '../data/reading_answer.dart';
import '../model/model.dart';
import '../widgets/academic_markdown.dart';
import 'ai_state.dart';
import 'base.dart';
import 'library.dart';
import 'nas_sync.dart';
import 'reading_access.dart';
import 'work.dart' show knowledgeRevisionProvider;

@immutable
class KnowledgeQaTurn {
  const KnowledgeQaTurn({
    required this.id,
    required this.question,
    this.answer = '',
    this.citations = const [],
    this.modelLabel = '',
    required this.createdAt,
    this.done = false,
    this.error = '',
  });

  final String id;
  final String question;
  final String answer;
  final List<AcademicCitation> citations;
  final String modelLabel;
  final DateTime createdAt;
  final bool done;
  final String error;

  Map<int, AcademicCitation> get citationMap => {
    for (final c in citations) c.index: c,
  };

  KnowledgeQaTurn copyWith({
    String? answer,
    List<AcademicCitation>? citations,
    String? modelLabel,
    bool? done,
    String? error,
  }) => KnowledgeQaTurn(
    id: id,
    question: question,
    answer: answer ?? this.answer,
    citations: citations ?? this.citations,
    modelLabel: modelLabel ?? this.modelLabel,
    createdAt: createdAt,
    done: done ?? this.done,
    error: error ?? this.error,
  );
}

/// Persistent in-memory multi-turn Cross-Literature AI Q&A session for the
/// Knowledge Page (`知识 -> 问答与查证`).
class KnowledgeQaNotifier extends Notifier<List<KnowledgeQaTurn>> {
  StreamSubscription<ReadingAnswer>? _sub;
  Completer<void>? _pending;
  int _gen = 0;

  @override
  List<KnowledgeQaTurn> build() {
    ref.onDispose(_cancelStream);
    return const [];
  }

  bool get isBusy => state.isNotEmpty && !state.last.done;

  void _cancelStream() {
    final active = _sub;
    _sub = null;
    if (active != null) {
      unawaited(active.cancel());
    }
    // A cancelled stream does not call onDone.
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  void stopStreaming() {
    _gen++;
    _cancelStream();
    if (state.isNotEmpty && !state.last.done) {
      final last = state.last;
      state = [
        ...state.sublist(0, state.length - 1),
        last.copyWith(
          done: true,
          error: last.answer.trim().isEmpty ? '已停止生成' : '',
        ),
      ];
    }
  }

  void clearSession() {
    stopStreaming();
    state = const [];
  }

  void removeTurn(String id) {
    if (state.isNotEmpty && state.last.id == id && !state.last.done) {
      stopStreaming();
    }
    state = [
      for (final t in state)
        if (t.id != id) t,
    ];
  }

  Future<void> regenerateTurn(
    String id, {
    List<String> collections = const [],
    Set<KnowledgeKind> kinds = const {},
  }) async {
    final idx = state.indexWhere((t) => t.id == id);
    if (idx < 0) {
      return;
    }
    final question = state[idx].question;
    stopStreaming();
    state = [
      for (var i = 0; i < state.length; i++)
        if (i != idx) state[i],
    ];
    await ask(question, collections: collections, kinds: kinds);
  }

  Future<void> ask(
    String rawQuestion, {
    List<String> collections = const [],
    Set<KnowledgeKind> kinds = const {},
    SearchResult? precomputedSearch,
  }) async {
    final question = rawQuestion.trim();
    if (question.isEmpty) {
      return;
    }
    stopStreaming();

    final apiKey = ref.read(aiApiKeyProvider).trim();
    final settings = ref.read(settingsProvider);
    if (apiKey.isEmpty) {
      state = [
        ...state,
        KnowledgeQaTurn(
          id: newId('kqa'),
          question: question,
          createdAt: DateTime.now(),
          done: true,
          error: '请先填写全局 ChatGPT / OpenAI API Key 后再使用跨文献 AI 深度问答',
        ),
      ];
      return;
    }

    final gen = ++_gen;
    final endpoint = OpenAiEndpoint.forQa(settings, apiKey);
    final thinkingLabel = settings.qaThinkingLevel == AiThinkingLevel.off
        ? '极速'
        : '思考:${settings.qaThinkingLevel.label}';
    final modelBadge = '${endpoint.model} ($thinkingLabel)';

    final priorTurns = [
      for (final t in state)
        if (t.done && t.error.isEmpty && t.answer.trim().isNotEmpty)
          (question: t.question, answer: t.answer),
    ];
    final lastPriorQuestion = priorTurns.isEmpty
        ? ''
        : priorTurns.last.question;
    final lastPriorCitations = <AcademicCitation>[
      for (final t in state.reversed)
        if (t.done && t.citations.isNotEmpty) ...t.citations,
    ];

    final turnId = newId('kqa');
    state = [
      ...state,
      KnowledgeQaTurn(
        id: turnId,
        question: question,
        modelLabel: modelBadge,
        createdAt: DateTime.now(),
      ),
    ];

    void updateTurn(KnowledgeQaTurn Function(KnowledgeQaTurn t) edit) {
      // Deleting an earlier question shifts the index of the live answer.
      if (ref.mounted && gen == _gen && state.lastOrNull?.id == turnId) {
        state = [...state]..last = edit(state.last);
      }
    }

    try {
      final backend = ref.read(backendProvider);
      final library = ref.read(libraryProvider);
      final eligible = library.papers.values
          .where(
            (p) =>
                p.kind != PaperKind.manuscript &&
                (collections.isEmpty ||
                    p.collections.any(collections.contains)),
          )
          .toList();
      final named = _mentionedPapers(question, eligible);
      if (named.isEmpty &&
          RegExp(
            '这篇|该文|此文|这两篇|上文|刚才|上述|前面提到|继续解释|this paper|these papers',
            caseSensitive: false,
          ).hasMatch(question)) {
        named.addAll(_mentionedPapers(lastPriorQuestion, eligible));
      }
      final scope = (named.isEmpty ? eligible : named).map((p) => p.id).toSet();
      final service = ref.read(openAiServiceProvider);
      List<AcademicCitation> citations = const [];
      final explicit =
          backend is LocalBackend &&
          kinds.isEmpty &&
          named.isNotEmpty &&
          named.length <= 3 &&
          named.any((p) => p.hasFile || backend.hasPreparedText(p.id));
      if (!explicit) {
        citations = await _collectCrossPaperEvidence(
          question: question,
          collections: collections,
          kinds: kinds,
          precomputed: precomputedSearch,
          priorQuestion: lastPriorQuestion,
          priorCitations: lastPriorCitations,
          allowedPapers: scope,
        );
        if (!ref.mounted || gen != _gen) {
          return;
        }

        if (citations.isEmpty) {
          updateTurn(
            (t) => t.copyWith(
              done: true,
              answer:
                  '在当前选定的文献范围与筛选条件下，库内未检索到直接相关的原文证据。请尝试放宽合集/类型筛选或换用更核心的物理术语检索。',
            ),
          );
          return;
        }
      }
      // Unscoped questions stay within papers cited by the ranked search.
      final matched = {for (final c in citations) c.passage.paperId};
      final papers = explicit
          ? named
          : [
              for (final p in eligible)
                if (matched.contains(p.id)) p,
            ];
      final useTools =
          backend is LocalBackend &&
          kinds.isEmpty &&
          papers.isNotEmpty &&
          papers.any((p) => p.hasFile || backend.hasPreparedText(p.id));
      late final Stream<ReadingAnswer> stream;
      if (useTools) {
        final access = readingAccess(
          ref,
          backend,
          papers,
          seed: citations.map((c) => c.passage),
        );
        stream = streamReadingAnswer(
          access: access,
          question: question,
          priorTurns: priorTurns,
          service: service,
          endpoint: endpoint,
          thinkingLevel: settings.qaThinkingLevel,
          related: lastPriorCitations.take(8).map((c) => c.passage),
        );
      } else {
        updateTurn((t) => t.copyWith(citations: citations));

        final messages = PaperQaPrompt.buildLibraryMessages(
          question: question,
          priorTurns: priorTurns,
          hits: [
            for (final c in citations)
              (
                index: c.index,
                paper: c.paper,
                passage: c.passage,
                summary: c.summary,
              ),
          ],
        );

        final buffer = StringBuffer();
        stream = service
            .streamChat(
              endpoint: endpoint,
              thinkingLevel: settings.qaThinkingLevel,
              messages: messages,
            )
            .map((delta) {
              buffer.write(delta);
              return (
                text: buffer.toString(),
                passages: const <Passage>[],
                coverage: '',
              );
            });
      }
      final completer = _pending = Completer<void>();
      _sub = stream.listen(
        (update) {
          updateTurn(
            (turn) => turn.copyWith(
              answer: update.text,
              modelLabel: update.coverage.isEmpty
                  ? null
                  : '$modelBadge · ${update.coverage}',
              citations: !useTools
                  ? null
                  : [
                      for (final (i, p) in update.passages.indexed)
                        AcademicCitation(
                          index: i + 1,
                          passage: p,
                          paper: library.papers[p.paperId],
                        ),
                    ],
            ),
          );
        },
        onError: (Object err) {
          _sub = null;
          updateTurn((t) => t.copyWith(done: true, error: '$err'));
          if (!completer.isCompleted) {
            completer.complete();
          }
        },
        onDone: () {
          _sub = null;
          updateTurn((t) => t.copyWith(answer: t.answer.trim(), done: true));
          if (!completer.isCompleted) {
            completer.complete();
          }
        },
        cancelOnError: true,
      );
      await completer.future;
      if (identical(_pending, completer)) _pending = null;
    } on Object catch (e) {
      updateTurn((t) => t.copyWith(done: true, error: '$e'));
    }
  }

  static List<Paper> _mentionedPapers(String question, List<Paper> papers) {
    final lower = question.toLowerCase();
    final ids = RegExp(r'[a-z0-9_]+(?:-[a-z0-9_]+)*')
        .allMatches(lower)
        .map((m) => m[0]!)
        .toSet();
    return [
      for (final p in papers)
        if (!p.demo &&
            (lower.contains('[${p.id.toLowerCase()}]') ||
                (p.id.length >= 2 &&
                    RegExp(r'[a-zA-Z]').hasMatch(p.id) &&
                    RegExp(r'\d').hasMatch(p.id) &&
                    ids.contains(p.id.toLowerCase())) ||
                (p.doi.length >= 8 && lower.contains(p.doi.toLowerCase())) ||
                (p.title.length >= 10 &&
                    lower.contains(p.title.toLowerCase()))))
          p,
    ];
  }

  /// Collects up to 12 cross-paper citations as initial search results:
  /// 1. Reconstructed `KnowledgeBase` (`items` + `claims` evidence), AND
  /// 2. Live NAS SQLite FTS5 `paper_pages_fts` (when online) for deep full-text recall.
  Future<List<AcademicCitation>> _collectCrossPaperEvidence({
    required String question,
    required List<String> collections,
    required Set<KnowledgeKind> kinds,
    SearchResult? precomputed,
    required Set<String> allowedPapers,
    String priorQuestion = '',
    List<AcademicCitation> priorCitations = const [],
  }) async {
    ref.read(knowledgeRevisionProvider);
    final library = ref.read(libraryProvider);
    final papers = library.papers;
    final settings = ref.read(settingsProvider);

    final kb = ref.read(backendProvider).knowledge.within(allowedPapers);

    final searchRes =
        precomputed ??
        await ref
            .read(backendProvider)
            .search(
              SearchQuery(
                text: question,
                mode: settings.searchMode,
                collections: collections,
                kinds: kinds,
              ),
              kb,
            );

    final seen = <(String, int, String)>{};
    final collected = <({Paper? paper, Passage passage, String summary})>[];
    const maxCitations = 12;

    void addCandidate(Passage p, String summary) {
      if (collected.length >= maxCitations) {
        return;
      }
      if (!allowedPapers.contains(p.paperId)) {
        return;
      }
      final q = p.quote.trim();
      if (q.isEmpty) {
        return;
      }
      final sig = (p.paperId, p.page, q.length > 44 ? q.substring(0, 44) : q);
      if (seen.add(sig)) {
        collected.add((
          paper: papers[p.paperId],
          passage: p,
          summary: summary.trim(),
        ));
      }
    }

    // 1. Primary ranked knowledge hits
    for (final hit in searchRes.hits) {
      addCandidate(hit.item.passage, hit.item.text);
    }

    // 2. Supporting / qualifying evidence from matched cross-paper scientific claims!
    for (final claim in searchRes.claims) {
      for (final ev in claim.evidence) {
        addCandidate(
          ev.passage,
          '【${ev.stance.label}论断：${claim.text}】${ev.note.isEmpty ? "" : " ${ev.note}"}',
        );
      }
    }

    // 2b. Multi-turn follow-up continuity: blend combined topic search & carry
    //     forward prior cited sources when the user asks a short follow-up!
    if (priorQuestion.trim().isNotEmpty && collected.length < 8) {
      final combinedRes = await ref
          .read(backendProvider)
          .search(
            SearchQuery(
              text: '$priorQuestion $question',
              mode: settings.searchMode,
              collections: collections,
              kinds: kinds,
            ),
            kb,
          );
      for (final hit in combinedRes.hits) {
        addCandidate(hit.item.passage, hit.item.text);
      }
      for (final c in priorCitations.take(4)) {
        addCandidate(c.passage, c.summary);
      }
    }

    // 3. Supplemental on-demand NAS SQLite FTS5 page search if online & < 10 hits;
    //    if offline (`断网`), fall back to locally pulled `index/text/<id>.txt`!
    var remoteSearched = false;
    if (collected.length < 10 &&
        settings.nasEnabled &&
        settings.hasNasEndpoint) {
      try {
        final remote = await ref
            .read(nasHttpClientProvider)
            .searchFtsPassages(question, limit: 8);
        remoteSearched = remote.any((p) => allowedPapers.contains(p.paperId));
        for (final p in remote) {
          if (!(papers[p.paperId]?.demo ?? false)) {
            addCandidate(p, '');
          }
        }
      } on Object {
        // Offline mode: fall back to local `index/text/<id>.txt` below!
      }
    }

    if (!remoteSearched && collected.length < 10) {
      final backend = ref.read(backendProvider);
      if (backend is LocalBackend) {
        final seedPapers = <Paper>[
          for (final c in collected)
            if (c.paper != null && !c.paper!.demo) c.paper!,
        ];
        final seenPaperIds = {for (final p in seedPapers) p.id};
        for (final p in papers.values) {
          if (seedPapers.length >= 6) {
            break;
          }
          if (!p.demo &&
              allowedPapers.contains(p.id) &&
              backend.hasPreparedText(p.id) &&
              seenPaperIds.add(p.id)) {
            seedPapers.add(p);
          }
        }
        for (final p in seedPapers.take(6)) {
          if (collected.length >= 10) {
            break;
          }
          final localHits = await backend.findLocalTextPassages(
            p,
            question,
            limit: 2,
          );
          for (final hit in localHits) {
            addCandidate(hit, '');
          }
        }
      }
    }

    return [
      for (final (i, entry) in collected.indexed)
        AcademicCitation(
          index: i + 1,
          paper: entry.paper,
          passage: entry.passage,
          summary: entry.summary,
        ),
    ];
  }
}

final knowledgeQaProvider =
    NotifierProvider<KnowledgeQaNotifier, List<KnowledgeQaTurn>>(
      KnowledgeQaNotifier.new,
    );
