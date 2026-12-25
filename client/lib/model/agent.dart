import 'package:flutter/foundation.dart';

import 'json.dart';

/// What an agent may call. The names are the tool names it will see.
enum AgentTool {
  searchEvidence(
    'search_evidence',
    '检索证据',
    '按问题找段落，返回原文、页码与论文',
    AgentScope.search,
  ),
  getClaim('get_claim', '查询论断', '返回支持、反驳与限定某论断的证据', AgentScope.claims),
  findSimilar('find_similar', '相似论文', '按论文或一段文字找相近的论文', AgentScope.search),
  listPapers('list_papers', '列出论文', '按合集、标签、年份筛选题录', AgentScope.search),
  getPaper('get_paper', '读取论文', '返回一篇论文的题录、摘要与知识条目', AgentScope.read),
  openPassage('open_passage', '打开原文', '返回某页某段的上下文', AgentScope.read),
  saveKnowledge(
    'save_paper_knowledge',
    '回写知识',
    '把外部 Agent 抽取的题录、概括、知识条目与论断写回文库',
    AgentScope.write,
  ),
  addNote('add_note', '写入笔记', '把结论写回论文笔记，由你确认', AgentScope.write),
  submitReview('submit_review', '提交审阅', '把外部审阅的逐条意见交回审阅页', AgentScope.write);

  const AgentTool(this.id, this.label, this.detail, this.scope);

  final String id;
  final String label;
  final String detail;

  /// What a key has to allow for this call.
  final AgentScope scope;

  static AgentTool? byId(String id) {
    for (final tool in values) {
      if (tool.id == id) {
        return tool;
      }
    }
    return null;
  }
}

enum AgentScope {
  search('检索'),
  read('读取全文'),
  claims('论断与概念'),
  write('写回笔记');

  const AgentScope(this.label);

  final String label;
}

@immutable
class AgentCall {
  const AgentCall({
    required this.time,
    required this.agent,
    required this.tool,
    this.query = '',
    this.hits = 0,
    this.duration = Duration.zero,
    this.ok = true,
    this.papers = const [],
    this.demo = false,
  });

  factory AgentCall.fromJson(Json json) => AgentCall(
    time: json.time('time') ?? DateTime.now(),
    agent: json.str('agent'),
    tool: json.str('tool'),
    query: json.str('query'),
    hits: json.integer('hits'),
    duration: Duration(milliseconds: json.integer('durationMs')),
    ok: json.flag('ok', true),
    papers: json.strings('papers'),
    demo: json.flag('demo'),
  );

  final DateTime time;
  final String agent;
  final String tool;
  final String query;
  final int hits;
  final Duration duration;
  final bool ok;
  final List<String> papers;
  final bool demo;

  Json toJson() => {
    'time': time.toIso8601String(),
    'agent': agent,
    'tool': tool,
    'query': query,
    'hits': hits,
    'durationMs': duration.inMilliseconds,
    'ok': ok,
    'papers': papers,
    'demo': demo,
  };
}

/// A note proposed by an agent through `add_note`, waiting for the user's say.
@immutable
class PendingNote {
  const PendingNote({
    required this.id,
    required this.paperId,
    required this.agent,
    required this.text,
    this.passages = const [],
    required this.createdAt,
  });

  factory PendingNote.fromJson(Json json) => PendingNote(
    id: json.str('id'),
    paperId: json.str('paperId'),
    agent: json.str('agent'),
    text: json.str('text'),
    passages: json.list('passages', NotePassage.fromJson),
    createdAt: json.time('createdAt') ?? DateTime.now(),
  );

  final String id;
  final String paperId;
  final String agent;
  final String text;
  final List<NotePassage> passages;
  final DateTime createdAt;

  Json toJson() => {
    'id': id,
    'paperId': paperId,
    'agent': agent,
    'text': text,
    'passages': [for (final entry in passages) entry.toJson()],
    'createdAt': createdAt.toIso8601String(),
  };
}

@immutable
class NotePassage {
  const NotePassage({required this.page, this.quote = ''});

  factory NotePassage.fromJson(Json json) =>
      NotePassage(page: json.integer('page', 1), quote: json.str('quote'));

  final int page;
  final String quote;

  Json toJson() => {'page': page, if (quote.isNotEmpty) 'quote': quote};
}

/// Whether the local MCP HTTP server is listening, turned off or blocked.
@immutable
class AgentServiceState {
  const AgentServiceState({
    this.running = false,
    this.port = 7423,
    this.error = '',
  });

  final bool running;
  final int port;
  final String error;
}

@immutable
class AgentKey {
  const AgentKey({
    required this.id,
    required this.name,
    this.prefix = '',
    this.digest = '',
    this.scopes = const {AgentScope.search, AgentScope.read},
    required this.createdAt,
    this.enabled = true,
    this.demo = false,
  });

  factory AgentKey.fromJson(Json json) => AgentKey(
    id: json.str('id'),
    name: json.str('name'),
    prefix: json.str('prefix'),
    digest: json.str('digest'),
    scopes: {
      for (final name in json.strings('scopes'))
        for (final scope in AgentScope.values)
          if (scope.name == name) scope,
    },
    createdAt: json.time('createdAt') ?? DateTime.now(),
    enabled: json.flag('enabled', true),
    demo: json.flag('demo'),
  );

  final String id;
  final String name;

  /// The part of the key that may be shown again.
  final String prefix;

  /// SHA-256 of the whole key, to check a caller by. The key itself is shown
  /// once and kept nowhere.
  final String digest;
  final Set<AgentScope> scopes;
  final DateTime createdAt;
  final bool enabled;
  final bool demo;

  AgentKey copyWith({String? name, Set<AgentScope>? scopes, bool? enabled}) =>
      AgentKey(
        id: id,
        name: name ?? this.name,
        prefix: prefix,
        digest: digest,
        scopes: scopes ?? this.scopes,
        createdAt: createdAt,
        enabled: enabled ?? this.enabled,
        demo: demo,
      );

  Json toJson() => {
    'id': id,
    'name': name,
    'prefix': prefix,
    'digest': digest,
    'scopes': [for (final scope in scopes) scope.name],
    'createdAt': createdAt.toIso8601String(),
    'enabled': enabled,
    'demo': demo,
  };
}
