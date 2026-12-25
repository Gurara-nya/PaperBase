import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

import 'json.dart';
import 'knowledge.dart';

/// What the library has to say about a statement in the manuscript.
enum Verdict {
  contradicted('与证据矛盾'),
  inconsistent('前后不一致'),
  doubtful('存疑'),
  uncited('缺少引用'),
  supported('有据');

  const Verdict(this.label);

  final String label;
}

enum Severity {
  major('主要'),
  minor('次要'),
  note('备注');

  const Severity(this.label);

  final String label;
}

enum Decision {
  open('待定'),
  accepted('采纳'),
  dismissed('忽略');

  const Decision(this.label);

  final String label;
}

enum ReviewCheck {
  claims('论断核查', '逐条陈述到库内找支持与反驳的证据'),
  citations('引用核对', '所引文献是否存在、是否真的这样说'),
  numbers('数字一致', '正文、摘要与表格的数字是否对得上'),
  novelty('相关工作', '库内有哪些工作没有被提到'),
  methods('方法检查', '对照库内同类研究找缺失的实验');

  const ReviewCheck(this.label, this.detail);

  final String label;
  final String detail;
}

enum ReviewStatus {
  running('进行中'),
  stopped('已停止'),
  done('已完成');

  const ReviewStatus(this.label);

  final String label;
}

@immutable
class Finding {
  const Finding({
    required this.id,
    required this.verdict,
    required this.severity,
    required this.title,
    required this.passage,
    this.comment = '',
    this.suggestion = '',
    this.evidence = const [],
    this.decision = Decision.open,
    this.reply = '',
  });

  factory Finding.fromJson(Json json) => Finding(
    id: json.str('id'),
    verdict: json.choice('verdict', Verdict.values, Verdict.doubtful),
    severity: json.choice('severity', Severity.values, Severity.note),
    title: json.str('title'),
    passage: Passage.fromJson(json),
    comment: json.str('comment'),
    suggestion: json.str('suggestion'),
    evidence: json.list('evidence', Evidence.fromJson),
    decision: json.choice('decision', Decision.values, Decision.open),
    reply: json.str('reply'),
  );

  final String id;
  final Verdict verdict;
  final Severity severity;
  final String title;

  /// The statement in the manuscript.
  final Passage passage;
  final String comment;
  final String suggestion;
  final List<Evidence> evidence;
  final Decision decision;

  /// The user's own words, which replace [comment] in the report.
  final String reply;

  Finding copyWith({
    List<Evidence>? evidence,
    Decision? decision,
    String? reply,
  }) => Finding(
    id: id,
    verdict: verdict,
    severity: severity,
    title: title,
    passage: passage,
    comment: comment,
    suggestion: suggestion,
    evidence: evidence ?? this.evidence,
    decision: decision ?? this.decision,
    reply: reply ?? this.reply,
  );

  Json toJson() => {
    ...passage.toJson(),
    'id': id,
    'verdict': verdict.name,
    'severity': severity.name,
    'title': title,
    'comment': comment,
    'suggestion': suggestion,
    'evidence': [for (final entry in evidence) entry.toJson()],
    'decision': decision.name,
    'reply': reply,
  };
}

@immutable
class ReviewTask {
  const ReviewTask({
    required this.id,
    required this.title,
    required this.manuscriptId,
    required this.createdAt,
    this.agent = '',
    this.scope = const [],
    this.checks = const {ReviewCheck.claims, ReviewCheck.citations},
    this.status = ReviewStatus.running,
    this.step = 0,
    this.elapsed = Duration.zero,
    this.trouble = '',
    this.findings = const [],
    this.demo = false,
  });

  factory ReviewTask.fromJson(Json json) => ReviewTask(
    id: json.str('id'),
    title: json.str('title'),
    manuscriptId: json.str('manuscriptId'),
    createdAt: json.time('createdAt') ?? DateTime.now(),
    agent: json.str('agent'),
    scope: json.strings('scope'),
    checks: {
      for (final name in json.strings('checks'))
        for (final check in ReviewCheck.values)
          if (check.name == name) check,
    },
    status: switch (json.choice(
      'status',
      ReviewStatus.values,
      ReviewStatus.stopped,
    )) {
      // Nothing keeps running while the app is closed.
      ReviewStatus.running => ReviewStatus.stopped,
      final status => status,
    },
    step: json.integer('step'),
    elapsed: Duration(milliseconds: json.integer('elapsed')),
    trouble: json.str('trouble'),
    findings: json.list('findings', Finding.fromJson),
    demo: json.flag('demo'),
  );

  final String id;
  final String title;
  final String manuscriptId;
  final DateTime createdAt;
  final String agent;

  /// Collections to draw evidence from; the whole library when empty.
  final List<String> scope;
  final Set<ReviewCheck> checks;
  final ReviewStatus status;
  final int step;
  final Duration elapsed;

  /// What broke it off, unless that was the user.
  final String trouble;
  final List<Finding> findings;
  final bool demo;

  /// With the evidence from the paper [gone] credited to the paper [to].
  ReviewTask credited(String gone, {required String to}) => copyWith(
    findings: [
      for (final finding in findings)
        finding.copyWith(
          evidence: [
            for (final entry in finding.evidence)
              entry.passage.paperId == gone ? entry.from(to) : entry,
          ],
        ),
    ],
  );

  /// With its evidence credited as in [old], this review from before.
  ReviewTask creditedAs(ReviewTask old) => copyWith(
    findings: [
      for (final finding in findings)
        finding.copyWith(
          evidence: old.findings
              .firstWhereOrNull(
                (own) =>
                    own.id == finding.id &&
                    own.passage.quote == finding.passage.quote,
              )
              ?.evidence,
        ),
    ],
  );

  int countOf(Decision decision) =>
      findings.where((finding) => finding.decision == decision).length;

  ReviewTask copyWith({
    String? title,
    ReviewStatus? status,
    int? step,
    Duration? elapsed,
    String? trouble,
    List<Finding>? findings,
  }) => ReviewTask(
    id: id,
    title: title ?? this.title,
    manuscriptId: manuscriptId,
    createdAt: createdAt,
    agent: agent,
    scope: scope,
    checks: checks,
    status: status ?? this.status,
    step: step ?? this.step,
    elapsed: elapsed ?? this.elapsed,
    trouble: trouble ?? this.trouble,
    findings: findings ?? this.findings,
    demo: demo,
  );

  Json toJson() => {
    'id': id,
    'title': title,
    'manuscriptId': manuscriptId,
    'createdAt': createdAt.toIso8601String(),
    'agent': agent,
    'scope': scope,
    'checks': [for (final check in checks) check.name],
    'status': status.name,
    'step': step,
    'elapsed': elapsed.inMilliseconds,
    'trouble': trouble,
    'findings': [for (final finding in findings) finding.toJson()],
    'demo': demo,
  };
}
