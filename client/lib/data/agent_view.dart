import 'dart:convert';

import '../model/model.dart';
import 'backend.dart';

/// What an agent is handed for a search, word for word. The page shows the
/// same, so a person can judge what the agent had to go on. Kept in step with
/// `search_evidence` in `docs/backend.md`.
Map<String, Object?> agentViewOf(
  SearchResult result,
  Map<String, Paper> papers,
) {
  Map<String, Object?> place(Passage passage) {
    final paper = papers[passage.paperId];
    return {
      'paper_id': passage.paperId,
      'paper': paper?.shortName ?? '',
      'title': paper?.title ?? '',
      'page': passage.page,
      if (passage.section.isNotEmpty) 'section': passage.section,
      'quote': passage.quote,
    };
  }

  return {
    'query': result.query.text,
    'mode': result.query.mode.name,
    'evidence': [
      for (final hit in result.hits)
        {
          ...place(hit.item.passage),
          'kind': hit.item.kind.name,
          'summary': hit.item.text,
          'score': double.parse(hit.score.toStringAsFixed(3)),
        },
    ],
    'claims': [
      for (final claim in result.claims)
        {
          'claim_id': claim.id,
          'text': claim.text,
          'supports': claim.countOf(Stance.supports),
          'qualifies': claim.countOf(Stance.qualifies),
          'refutes': claim.countOf(Stance.refutes),
        },
    ],
    if (result.hits.isEmpty) 'note': '库内没有找到证据。这只说明论文库没有收录，不能当作结论不成立的依据。',
  };
}

String agentJsonOf(SearchResult result, Map<String, Paper> papers) =>
    const JsonEncoder.withIndent('  ').convert(agentViewOf(result, papers));
