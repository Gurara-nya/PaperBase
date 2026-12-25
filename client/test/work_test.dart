import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

/// Works on papers as a test tells it to.
class _Hands {
  final begun = <String>[];
  final _work = <String, StreamController<IndexProgress>>{};

  Stream<IndexProgress> take(Paper paper) {
    begun.add(paper.id);
    return (_work[paper.id] = StreamController()).stream;
  }

  Future<void> say(
    String id,
    IndexState state, [
    double share = 0,
    List<Paper> read = const [],
  ]) async {
    _work[id]!.add(IndexProgress(state, share, read: read));
    await pumpEventQueue();
  }

  Future<void> finish(String id) async {
    _work[id]!.add(const IndexProgress(IndexState.ready, 1));
    unawaited(_work[id]!.close());
    await pumpEventQueue();
  }

  Future<void> fail(String id, Object error) async {
    _work[id]!.addError(error);
    await pumpEventQueue();
  }

  bool isHeld(String id) => _work[id]!.isPaused;

  bool isWatched(String id) => _work[id]!.hasListener;
}

Paper _waiting(String id, int hour) => paper(
  id,
  file: 'papers/$id.pdf',
).copyWith(addedAt: DateTime(2026, 12, 25, hour));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the queue', () {
    late _Hands hands;
    late ProviderContainer state;

    setUp(() {
      hands = _Hands();
      state = stateOver(
        libraryOf([
          _waiting('second', 2),
          _waiting('first', 1),
          paper('without a file'),
        ]),
        backend: NoBackend(onIndex: hands.take),
      )..listen(queueProvider, (_, _) {});
    });

    QueueNotifier queue() => state.read(queueProvider.notifier);
    IndexState stateOf(String id) => state.library.papers[id]!.state;

    test('takes one after the other, the oldest first', () async {
      expect(hands.begun, isEmpty, reason: 'it was not started');
      queue().start();
      expect(hands.begun, ['first']);
      await hands.say('first', IndexState.parsing, 0.5);
      expect(stateOf('first'), IndexState.parsing);
      expect(state.read(queueProvider).share, closeTo(0.5 / 3, 1e-9));
      await hands.say('first', IndexState.extracting, 0.5);
      expect(state.read(queueProvider).share, closeTo(2.5 / 3, 1e-9));
      await hands.finish('first');
      expect(stateOf('first'), IndexState.ready);
      expect(hands.begun, ['first', 'second']);
      await hands.finish('second');
      expect(state.read(queueProvider).current, isNull);
      expect(state.read(queueProvider).running, isTrue);
      // It is on, so what comes in is taken up by itself.
      state.edits.addPapers([_waiting('third', 3)]);
      await pumpEventQueue();
      expect(hands.begun.last, 'third');
    });

    test('holds the paper in hand and goes on with it', () async {
      queue().start();
      await hands.say('first', IndexState.parsing, 0.5);
      queue().pause();
      expect(hands.isHeld('first'), isTrue);
      expect(state.read(queueProvider).current, 'first');
      expect(state.read(queueProvider).running, isFalse);
      queue().start();
      expect(hands.isHeld('first'), isFalse);
      await hands.finish('first');
      expect(hands.begun, ['first', 'second']);
    });

    test('writes down what is read off a paper on the way', () async {
      queue().start();
      await hands.say('first', IndexState.parsing, 0.5, [
        paper('first', title: '', authors: []).copyWith(summary: 'One line'),
        paper(
          'without a file',
          title: '',
          mentions: const [Mention(paperId: 'first', quote: 'see', page: 1)],
        ),
      ]);
      expect(state.library.papers['first']!.summary, 'One line');
      expect(
        state.library.papers['without a file']!.mentions.single.paperId,
        'first',
      );
      await hands.say('first', IndexState.indexing);
      expect(state.library.papers['first']!.summary, 'One line');
      expect(stateOf('first'), IndexState.indexing);
    });

    test('goes on after a failure, and can be asked to try again', () async {
      queue().start();
      await hands.fail('first', const BackendMissing('needs OCR'));
      expect(stateOf('first'), IndexState.failed);
      expect(state.library.papers['first']!.stateNote, 'needs OCR');
      await hands.finish('second');
      queue().redo(['first', 'without a file']);
      await pumpEventQueue();
      expect(hands.begun, ['first', 'second', 'first']);
      expect(state.library.papers['first']!.stateNote, isEmpty);
    });

    test('lets go of a paper that was removed', () async {
      queue().start();
      state.edits.removePapers(['first']);
      await hands.say('first', IndexState.parsing);
      expect(hands.isWatched('first'), isFalse);
      expect(state.library.papers.containsKey('first'), isFalse);
      expect(hands.begun, ['first', 'second']);
    });

    test('leaves alone what the backend cannot take', () async {
      final idle = stateOver(libraryOf([_waiting('a', 1)]));
      idle.read(queueProvider.notifier).start();
      await pumpEventQueue();
      expect(idle.read(queueProvider).current, isNull);
      expect(idle.library.papers['a']!.state, IndexState.waiting);
    });
  });

  group('a review', () {
    const passage = Passage(paperId: 'm', quote: 'claim', page: 1);
    late StreamController<ReviewEvent> events;
    late ProviderContainer state;
    final task = ReviewTask(
      id: 'r',
      title: 'R',
      manuscriptId: 'm',
      createdAt: DateTime(2026, 12, 25),
    );

    setUp(() {
      events = StreamController();
      state = stateOver(
        libraryOf([paper('m', kind: PaperKind.manuscript)]),
        backend: NoBackend(onReview: (_) => events.stream),
      )..listen(reviewRunnerProvider, (_, _) {});
      state.read(reviewRunnerProvider.notifier).start(task);
    });

    ReviewTask own() => state.library.reviews.single;

    Future<void> find(String id) async {
      events.add(
        ReviewFound(
          Finding(
            id: id,
            verdict: Verdict.doubtful,
            severity: Severity.major,
            title: id,
            passage: passage,
          ),
        ),
      );
      await pumpEventQueue();
    }

    test('fills up as it goes, and every call is logged', () async {
      expect(state.read(reviewRunnerProvider), {'r'});
      events.add(const ReviewStep(2, 'c'));
      await find('one');
      await find('two');
      events.add(
        ReviewCalled(
          AgentCall(time: DateTime.now(), agent: 'a', tool: 'get_paper'),
        ),
      );
      await pumpEventQueue();
      expect((own().step, own().findings.length), (2, 2));
      expect(own().status, ReviewStatus.running);
      expect(state.read(callsProvider).single.tool, 'get_paper');
      expect(state.read(dailyCallsProvider).last, 1);
      unawaited(events.close());
      await pumpEventQueue();
      expect(own().status, ReviewStatus.done);
      expect(own().step, reviewSteps.length);
      expect(state.read(reviewRunnerProvider), isEmpty);
    });

    test('can be stopped and keeps what it found', () async {
      await find('one');
      state.read(reviewRunnerProvider.notifier).stop('r');
      expect(own().status, ReviewStatus.stopped);
      expect(own().findings, hasLength(1));
      expect(events.hasListener, isFalse);
    });

    test('ends when it is deleted', () async {
      state.edits.removeReview('r');
      await find('one');
      expect(state.library.reviews, isEmpty);
      expect(state.read(reviewRunnerProvider), isEmpty);
    });

    test('is not done when the backend gave up, and says why', () async {
      await find('one');
      events.addError(const BackendMissing('gone'));
      await pumpEventQueue();
      expect((own().status, own().trouble), (ReviewStatus.stopped, 'gone'));
      events = StreamController();
      state.read(reviewRunnerProvider.notifier).start(own());
      expect((own().status, own().trouble), (ReviewStatus.running, ''));
    });
  });

  group('a question', () {
    test('is answered bit by bit, one at a time', () async {
      final parts = StreamController<AnswerPart>();
      final state = stateOver(
        libraryOf([paper('a')]),
        backend: NoBackend(onAsk: (_, _) => parts.stream),
      )..listen(chatProvider('a'), (_, _) {});
      final chat = state.read(chatProvider('a').notifier);
      unawaited(chat.ask('  why? '));
      unawaited(chat.ask('and how?'));
      parts.add(const AnswerPart('Bec'));
      await pumpEventQueue();
      expect(state.read(chatProvider('a')).single.question, 'why?');
      expect(state.read(chatProvider('a')).single.answer, 'Bec');
      expect(chat.isBusy, isTrue);
      parts.add(const AnswerPart('Because.', done: true));
      unawaited(parts.close());
      await pumpEventQueue();
      expect(chat.isBusy, isFalse);
      expect(state.read(chatProvider('a')).single.answer, 'Because.');
    });

    test('says why there is no answer', () async {
      final state = stateOver(
        libraryOf([paper('a')]),
        backend: NoBackend(
          onAsk: (_, question) => Stream.error(
            question == 'a'
                ? const BackendMissing('no index yet')
                : StateError('broken'),
          ),
        ),
      )..listen(chatProvider('a'), (_, _) {});
      final chat = state.read(chatProvider('a').notifier);
      await chat.ask('a');
      await chat.ask('b');
      final turns = state.read(chatProvider('a'));
      expect(turns.first.error, 'no index yet');
      expect(turns.last.error, contains('broken'));
      chat.clear();
      expect(state.read(chatProvider('a')), isEmpty);
    });
  });

  group('a followed folder', () {
    // Reading a PDF is tested with the import; here every file fails to be
    // one, which is enough to see whether it was looked at.
    late Directory folder;

    setUp(() => folder = scratch());
    onDesktop();

    ProviderContainer follow({Directory? home}) => stateOver(
      libraryOf([]),
      folder: home,
      settings: AppSettings(autoIndex: false, watchedFolders: [folder.path]),
    )..listen(folderWatchProvider, (_, _) {});

    WatchState? stateOf(ProviderContainer state) =>
        state.read(folderWatchProvider)[folder.path];

    Future<Set<String>> seenBy(ProviderContainer state) async {
      await state.store.flush();
      final seen = (await state.store.read('watch'))?['seen'] as Map?;
      return {for (final path in seen?.keys ?? const []) p.basename('$path')};
    }

    test('is gone through, and then listened to', () async {
      File(p.join(folder.path, 'old.pdf')).writeAsStringSync('x');
      final state = follow();
      await until(() => stateOf(state)?.checkedAt != null);
      expect(await seenBy(state), {'old.pdf'});
      Directory(p.join(folder.path, 'deeper')).createSync();
      File(p.join(folder.path, 'deeper', 'new.PDF')).writeAsStringSync('xy');
      File(p.join(folder.path, 'notes.txt')).writeAsStringSync('xy');
      for (var tries = 0; (await seenBy(state)).length < 2; tries++) {
        expect(tries, lessThan(100));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(await seenBy(state), {'old.pdf', 'new.PDF'});
    });

    test('is not taken in a second time after a start', () async {
      final home = scratch();
      File(p.join(folder.path, 'old.pdf')).writeAsStringSync('x');
      final first = follow(home: home);
      await until(() => stateOf(first)?.checkedAt != null);
      await first.store.flush();
      final file = File(p.join(home.path, 'watch.json'));
      final before = file.lastModifiedSync();
      final second = follow(home: home);
      await until(() => stateOf(second)?.checkedAt != null);
      await second.store.flush();
      expect(file.lastModifiedSync(), before);
    });

    test('that is not there is said to be so, and can come back', () async {
      folder.deleteSync();
      final state = follow();
      await until(() => stateOf(state)?.checkedAt != null);
      expect(stateOf(state)!.reachable, isFalse);
      folder.createSync();
      state.read(folderWatchProvider.notifier).check(folder.path);
      await until(() => stateOf(state)!.reachable && !stateOf(state)!.busy);
      state
          .read(settingsProvider.notifier)
          .change((own) => own.copyWith(watchedFolders: []));
      await pumpEventQueue();
      expect(state.read(folderWatchProvider), isEmpty);
    });
  });
}
