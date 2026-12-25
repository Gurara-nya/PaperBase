import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../model/model.dart';
import 'backend.dart';
import 'knowledge_search.dart';

const demoAsset = 'assets/sample/library.json';

/// Papers of the sample library that start out unprocessed, so the queue has
/// something to do.
const _unprocessed = {'p-tables', 'p-concepts'};

/// The sample library as records of this app.
class DemoLibrary {
  const DemoLibrary({
    required this.papers,
    required this.collections,
    required this.highlights,
    required this.reviews,
    required this.keys,
  });

  final List<Paper> papers;
  final List<Collection> collections;
  final List<Highlight> highlights;
  final List<ReviewTask> reviews;
  final List<AgentKey> keys;
}

/// Answers from the bundled sample library, and plays processing and a review
/// with it. It never invents anything about papers the user brought: those wait
/// for a real backend.
class DemoBackend with KnowledgeAnswers {
  DemoBackend._(this._json, this.knowledge, this.recentCalls, this.dailyCalls);

  static Future<DemoBackend> load() async {
    final json = jsonDecode(
      await rootBundle.loadString(demoAsset),
    ) as Map<String, dynamic>;
    return DemoBackend.of(json);
  }

  factory DemoBackend.of(Json json) {
    final now = DateTime.now();
    return DemoBackend._(
      json,
      KnowledgeBase.fromJson(json),
      json.list(
        'calls',
        (call) => AgentCall(
          time: now.subtract(Duration(minutes: call.integer('minutesAgo'))),
          agent: call.str('agent'),
          tool: call.str('tool'),
          query: call.str('query'),
          hits: call.integer('hits'),
          duration: Duration(milliseconds: call.integer('ms')),
          ok: call.flag('ok', true),
          papers: call.strings('papers'),
          demo: true,
        ),
      ),
      [for (final value in json['dailyCalls'] as List) value as int],
    );
  }

  final Json _json;

  @override
  final KnowledgeBase knowledge;

  @override
  final List<AgentCall> recentCalls;

  @override
  final List<int> dailyCalls;

  @override
  Set<BackendPart> get missing => {...BackendPart.values};

  Json get _review => (_json['review'] as Map).cast<String, dynamic>();

  DemoLibrary library() {
    final now = DateTime.now();
    DateTime ago(num days, [int seed = 0]) => now.subtract(
      Duration(minutes: (days * 24 * 60).round() + 37 + seed * 53 % 400),
    );
    final papers = [
      for (final (index, json) in _json.list('papers', (json) => json).indexed)
        _paperOf(json, index, ago),
    ];
    return DemoLibrary(
      papers: papers,
      collections: _json.list(
        'collections',
        (json) => Collection.fromJson({...json, 'demo': true}),
      ),
      highlights: [
        for (final (index, json)
            in _json.list('highlights', (json) => json).indexed)
          Highlight.fromJson({
            ...json,
            'id': 'h-demo-$index',
            'createdAt': ago(json.number('daysAgo'), index).toIso8601String(),
            'demo': true,
          }),
      ],
      reviews: [
        ReviewTask(
          id: _review.str('id'),
          title: _review.str('title'),
          manuscriptId: _review.str('manuscriptId'),
          createdAt: ago(_review.number('daysAgo')),
          agent: _review.str('agent'),
          checks: const {
            ReviewCheck.claims,
            ReviewCheck.citations,
            ReviewCheck.numbers,
          },
          status: ReviewStatus.done,
          step: reviewSteps.length,
          elapsed: Duration(seconds: _review.integer('seconds')),
          findings: _review.list('findings', Finding.fromJson),
          demo: true,
        ),
      ],
      keys: _json.list(
        'keys',
        (json) => AgentKey.fromJson({
          ...json,
          'createdAt': ago(json.number('created')).toIso8601String(),
          'demo': true,
        }),
      ),
    );
  }

  static Paper _paperOf(
    Json json,
    int index,
    DateTime Function(num days, [int seed]) ago,
  ) {
    final asset = json.str('asset');
    final opened = json.numeric('openedDaysAgo');
    final progress = json.number('progress');
    final pages = json.integer('pages');
    return Paper.fromJson({
      ...json,
      'file': asset.isEmpty ? '' : 'asset:$asset',
      'state': switch (json.str('state')) {
        'nofile' => IndexState.noFile.name,
        final state =>
          _unprocessed.contains(json.str('id'))
              ? IndexState.waiting.name
              : state,
      },
      'lastPage': math.max(1, (progress * pages).ceil()),
      'addedAt': ago(json.number('addedDaysAgo'), index).toIso8601String(),
      if (opened != null && json.str('reading') != 'unread')
        'openedAt': ago(opened, index).toIso8601String(),
      'demo': true,
    });
  }

  @override
  bool canIndex(Paper paper) =>
      paper.demo && paper.kind != PaperKind.manuscript;

  @override
  Stream<IndexProgress> index(Paper paper) async* {
    if (!canIndex(paper)) {
      throw const BackendMissing('解析与索引要等后端接入，这篇先排在队里');
    }
    const stages = [
      (IndexState.parsing, '识别版面与阅读顺序', 1500),
      (IndexState.indexing, '分段并建立索引', 1300),
      (IndexState.extracting, '抽取概念、结果与论断', 1900),
    ];
    for (final (state, note, millis) in stages) {
      const ticks = 24;
      for (var tick = 0; tick <= ticks; tick++) {
        if (paper.id == 'p-scan' && tick == ticks ~/ 2) {
          throw const BackendMissing('扫描件没有文字层，需要先做 OCR');
        }
        yield IndexProgress(state, tick / ticks, note: note);
        await Future<void>.delayed(Duration(milliseconds: millis ~/ ticks));
      }
    }
    yield const IndexProgress(IndexState.ready, 1);
  }

  @override
  Future<Paper?> lookUp(Paper paper) async =>
      throw const BackendMissing('联网补全要等后端接入');

  @override
  bool canReview(Paper manuscript) =>
      manuscript.id == _review.str('manuscriptId');

  @override
  Stream<ReviewEvent> review(ReviewTask task) async* {
    if (task.manuscriptId != _review.str('manuscriptId')) {
      throw const BackendMissing('审阅要等后端接入，现在只能对演示稿件运行');
    }
    final findings = _review
        .list('findings', Finding.fromJson)
        .where((finding) => _covers(task.checks, finding))
        .map((finding) => finding.copyWith(decision: Decision.open))
        .toList();
    Future<void> pause(int millis) =>
        Future<void>.delayed(Duration(milliseconds: millis));
    AgentCall called(AgentTool tool, String query, int hits, int millis) =>
        AgentCall(
          time: DateTime.now(),
          agent: task.agent,
          tool: tool.id,
          query: query,
          hits: hits,
          duration: Duration(milliseconds: millis),
          demo: true,
        );
    yield ReviewStep(0, reviewSteps[0]);
    await pause(900);
    yield ReviewCalled(called(AgentTool.getPaper, task.manuscriptId, 1, 18));
    yield ReviewStep(1, reviewSteps[1]);
    await pause(1100);
    yield ReviewStep(2, reviewSteps[2]);
    for (final (index, finding) in findings.indexed) {
      if (index == (findings.length * 0.6).floor()) {
        yield ReviewStep(3, reviewSteps[3]);
      }
      await pause(420 + index % 3 * 240);
      if (finding.evidence.isNotEmpty) {
        yield ReviewCalled(
          called(
            AgentTool.searchEvidence,
            finding.passage.quote,
            finding.evidence.length,
            120 + index * 17,
          ),
        );
      }
      await pause(260);
      yield ReviewFound(finding);
    }
    yield ReviewStep(4, reviewSteps[4]);
    await pause(900);
  }

  static bool _covers(Set<ReviewCheck> checks, Finding finding) =>
      switch (finding.verdict) {
        Verdict.inconsistent => checks.contains(ReviewCheck.numbers),
        Verdict.uncited =>
          checks.contains(ReviewCheck.citations) ||
              checks.contains(ReviewCheck.novelty),
        _ =>
          checks.contains(ReviewCheck.claims) ||
              checks.contains(ReviewCheck.methods),
      };
}
