import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/backend.dart';
import '../model/model.dart';
import 'base.dart';
import 'library.dart';

/// A question put to a paper and what came back so far.
@immutable
class ChatTurn {
  const ChatTurn({
    required this.question,
    this.answer = '',
    this.passages = const [],
    this.done = false,
    this.error = '',
  });

  final String question;
  final String answer;
  final List<Passage> passages;
  final bool done;
  final String error;

  ChatTurn copyWith({
    String? answer,
    List<Passage>? passages,
    bool? done,
    String? error,
  }) => ChatTurn(
    question: question,
    answer: answer ?? this.answer,
    passages: passages ?? this.passages,
    done: done ?? this.done,
    error: error ?? this.error,
  );
}

/// The questions put to one paper since the app started.
class ChatNotifier extends Notifier<List<ChatTurn>> {
  ChatNotifier(this.paperId);

  final String paperId;

  @override
  List<ChatTurn> build() => const [];

  bool get isBusy => state.isNotEmpty && !state.last.done;

  Future<void> ask(String question) async {
    final paper = ref.read(libraryProvider).papers[paperId];
    if (paper == null || isBusy || question.trim().isEmpty) {
      return;
    }
    final index = state.length;
    void put(ChatTurn Function(ChatTurn turn) edit) {
      if (ref.mounted && index < state.length) {
        state = [...state]..[index] = edit(state[index]);
      }
    }

    state = [...state, ChatTurn(question: question.trim())];
    try {
      await for (final part in ref.read(backendProvider).ask(paper, question)) {
        put(
          (turn) => turn.copyWith(
            answer: part.text,
            passages: part.passages,
            done: part.done,
          ),
        );
      }
      put((turn) => turn.copyWith(done: true));
    } on BackendMissing catch (error) {
      put((turn) => turn.copyWith(done: true, error: error.message));
    } on Object catch (error) {
      put((turn) => turn.copyWith(done: true, error: '没有得到回答：$error'));
    }
  }

  void clear() {
    if (!isBusy) {
      state = const [];
    }
  }
}

final chatProvider =
    NotifierProvider.family<ChatNotifier, List<ChatTurn>, String>(
      ChatNotifier.new,
    );
