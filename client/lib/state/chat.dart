import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/backend.dart';
import '../data/importer.dart' show newId;
import '../data/nas_http.dart';
import '../model/model.dart';
import 'base.dart';
import 'library.dart';
import 'nas_sync.dart';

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
  final DateTime? createdAt;
  final bool done;
  final String error;

  ChatTurn copyWith({
    String? id,
    String? answer,
    List<Passage>? passages,
    String? actor,
    DateTime? createdAt,
    bool? done,
    String? error,
  }) => ChatTurn(
    id: id ?? this.id,
    question: question,
    answer: answer ?? this.answer,
    passages: passages ?? this.passages,
    actor: actor ?? this.actor,
    createdAt: createdAt ?? this.createdAt,
    done: done ?? this.done,
    error: error ?? this.error,
  );
}

/// Persisted & multi-device synced Q&A session for one paper.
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
    final turnId = newId('qa');
    final now = DateTime.now();
    final actor = defaultDeviceActorName(ref.read(settingsProvider));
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
      if (ref.mounted && index < state.length && !paper.demo) {
        final finished = state[index];
        if (finished.error.isEmpty && finished.answer.trim().isNotEmpty) {
          ref.read(qaRecordsProvider.notifier).upsert(
            PaperQaRecord(
              id: turnId,
              paperId: paperId,
              question: cleanQ,
              answer: finished.answer,
              passages: finished.passages,
              actor: actor,
              createdAt: now,
              updatedAt: DateTime.now(),
            ),
          );
        }
      }
    } on BackendMissing catch (error) {
      put((turn) => turn.copyWith(done: true, error: error.message));
    } on Object catch (error) {
      put((turn) => turn.copyWith(done: true, error: '没有得到回答：$error'));
    }
  }

  void removeTurn(String id) {
    if (isBusy || id.isEmpty) {
      return;
    }
    ref.read(qaRecordsProvider.notifier).remove(id);
    state = [for (final t in state) if (t.id != id) t];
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
