import '../model/model.dart';
import '../ui/format.dart';

/// The review as text for the authors: [findings] by weight, each with the
/// sentence it is about, the opinion and the passages it rests on.
String reviewMarkdown(
  ReviewTask task,
  Iterable<Finding> findings,
  Map<String, Paper> papers, {
  Map<String, String> collections = const {},
}) {
  final out = StringBuffer('# ${task.title}\n\n');
  if (task.demo) {
    out.write('这是演示数据，不是真实的审阅结果。\n\n');
  }
  if (task.status != ReviewStatus.done) {
    out.write('这次审阅没有做完，意见可能不全。\n\n');
  }
  final manuscript = papers[task.manuscriptId];
  if (manuscript != null) {
    out.writeln('- 稿件：${manuscript.title}');
  }
  if (task.agent.isNotEmpty) {
    out.writeln('- 审阅：${task.agent}，${dateText(task.createdAt)}');
  }
  final scope = [for (final id in task.scope) ?collections[id]];
  out
    ..writeln('- 取证范围：${scope.isEmpty ? '全部文库' : scope.join('、')}')
    ..writeln(
      '- 检查：${[for (final check in task.checks) check.label].join('、')}',
    );
  for (final severity in Severity.values) {
    final group = findings.where((entry) => entry.severity == severity);
    if (group.isEmpty) {
      continue;
    }
    out.write(
      '\n## ${switch (severity) {
        Severity.major => '主要问题',
        Severity.minor => '次要问题',
        Severity.note => '备注',
      }}\n',
    );
    for (final (index, finding) in group.indexed) {
      out
        ..write('\n### ${index + 1}. ${finding.title}\n\n')
        ..write('${finding.verdict.label}，第 ${finding.passage.page} 页')
        ..write(
          finding.passage.section.isEmpty
              ? '\n\n'
              : '，${finding.passage.section}\n\n',
        );
      if (finding.passage.quote.isNotEmpty) {
        out.write('> ${finding.passage.quote.replaceAll('\n', ' ')}\n\n');
      }
      final opinion = finding.reply.trim().isEmpty
          ? finding.comment
          : finding.reply.trim();
      if (opinion.isNotEmpty) {
        out.write('$opinion\n\n');
      }
      if (finding.suggestion.isNotEmpty && finding.reply.trim().isEmpty) {
        out.write('建议：${finding.suggestion}\n\n');
      }
      for (final entry in finding.evidence) {
        final source = papers[entry.passage.paperId];
        out.write(
          '- ${entry.stance.label}：“${entry.passage.quote}”'
          '（${source == null ? '论文已不在库中' : source.shortName}，'
          '第 ${entry.passage.page} 页）\n',
        );
      }
    }
  }
  return out.toString();
}
