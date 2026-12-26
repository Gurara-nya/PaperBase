import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../app/version.dart';
import '../model/model.dart';
import '../state/library.dart' show Library;
import 'agent_view.dart';
import 'agent_workspace.dart';
import 'backend.dart';
import 'importer.dart' show newId;
import 'local_backend.dart';
import 'pdf_extractor.dart';
import 'pdf_source.dart';
import 'quotes.dart';
import 'settings.dart';
import 'store.dart';

typedef PageTextLoader = Future<List<String>?> Function(Paper paper);

/// Local Streamable HTTP MCP server (`http://127.0.0.1:<port>/mcp`).
///
/// Exposes exact local file paths (`library_root`, `pdf_path`, `text_path`,
/// `agents_guide`) alongside evidence search, page reading, knowledge
/// write-back (`save_paper_knowledge`), proposed notes (`add_note`), and
/// external review submission (`submit_review`).
class PaperMcpServer {
  PaperMcpServer({
    required this.store,
    required this.readLibrary,
    required this.readSettings,
    required this.readBackend,
    required this.loadPages,
    required this.onCall,
    required this.onPendingNote,
    required this.onExternalReview,
    required this.onStatus,
  });

  final LibraryStore store;
  final Library Function() readLibrary;
  final AppSettings Function() readSettings;
  final PaperBackend Function() readBackend;
  final PageTextLoader loadPages;
  final void Function(AgentCall call) onCall;
  final void Function(PendingNote note) onPendingNote;
  final void Function(ReviewTask task) onExternalReview;
  final void Function(AgentServiceState state) onStatus;

  HttpServer? _server;
  int? _boundPort;
  Future<void> _changing = Future.value();

  int? get boundPort => _boundPort;

  bool get isListening => _server != null;

  Future<void> sync({required bool enabled, required int port}) {
    return _changing = _changing.then((_) async {
      if (!enabled) {
        await _close();
        onStatus(AgentServiceState(port: port));
        return;
      }
      if (_server != null && _boundPort == port) {
        return;
      }
      await _close();
      try {
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        _server = server;
        _boundPort = server.port;
        onStatus(AgentServiceState(running: true, port: server.port));
        unawaited(_serve(server));
      } on SocketException catch (error) {
        onStatus(
          AgentServiceState(
            port: port,
            error: _portReason(error, port),
          ),
        );
      }
    });
  }

  Future<void> stop() => sync(enabled: false, port: _boundPort ?? 7423);

  Future<void> _close() async {
    final server = _server;
    _server = null;
    _boundPort = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  static String _portReason(SocketException error, int port) {
    final code = error.osError?.errorCode;
    final msg = (error.osError?.message ?? error.message).toLowerCase();
    if (code == 48 ||
        code == 98 ||
        code == 10048 ||
        msg.contains('address already in use') ||
        msg.contains('通常每个套接字地址')) {
      return '端口 $port 已被别的程序占用，换一个端口即可';
    }
    return '端口 $port 启动失败：${error.osError?.message ?? error.message}';
  }

  Future<void> _serve(HttpServer server) async {
    await for (final request in server) {
      unawaited(_handleHttp(request));
    }
  }

  Future<void> _handleHttp(HttpRequest request) async {
    final response = request.response;
    try {
      if (!_allowedOrigin(request.headers.value('origin'))) {
        response.statusCode = HttpStatus.forbidden;
        _writeJson(response, {'error': '拒绝来自网页浏览器的跨域请求'});
        return;
      }
      final path = request.uri.path;
      if (path == '/health' && request.method == 'GET') {
        response.statusCode = HttpStatus.ok;
        _writeJson(response, {'status': 'ok', 'service': 'paperbase-mcp'});
        return;
      }
      if (path != '/mcp' && path != '/mcp/') {
        response.statusCode = HttpStatus.notFound;
        _writeJson(response, {'error': '请连接 /mcp'});
        return;
      }
      if (!readSettings().agentAccess) {
        response.statusCode = HttpStatus.serviceUnavailable;
        _writeJson(response, {'error': 'PaperBase 已关闭 Agent 访问'});
        return;
      }
      if (request.method == 'OPTIONS') {
        response
          ..statusCode = HttpStatus.noContent
          ..headers.set('Allow', 'POST, DELETE, OPTIONS');
        await response.close();
        return;
      }
      if (request.method == 'GET') {
        response
          ..statusCode = HttpStatus.methodNotAllowed
          ..headers.set('Allow', 'POST, DELETE, OPTIONS');
        await response.close();
        return;
      }
      if (request.method == 'DELETE') {
        response.statusCode = HttpStatus.noContent;
        await response.close();
        return;
      }
      if (request.method != 'POST') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }

      final bodyText = await utf8.decoder.bind(request).join();
      final Object? parsed;
      try {
        parsed = jsonDecode(bodyText);
      } on FormatException {
        response.statusCode = HttpStatus.badRequest;
        _writeJson(response, _rpcError(null, -32700, '请求不是合法的 JSON'));
        return;
      }

      final auth = _authenticate(
        request.headers.value(HttpHeaders.authorizationHeader),
      );
      if (auth.key == null) {
        _logFailedAuth(parsed, auth.name, auth.reason);
        response.statusCode = HttpStatus.unauthorized;
        _writeJson(response, _rpcError(_idOf(parsed), -32001, auth.reason));
        return;
      }

      final key = auth.key!;
      if (parsed is List) {
        final replies = <Json>[];
        for (final item in parsed) {
          if (item is Map) {
            final reply = await _handleRpc(item.cast<String, dynamic>(), key);
            if (reply != null) {
              replies.add(reply);
            }
          }
        }
        if (replies.isEmpty) {
          response.statusCode = HttpStatus.accepted;
          await response.close();
        } else {
          response.statusCode = HttpStatus.ok;
          _writeRawJson(response, replies);
        }
        return;
      }

      if (parsed is! Map) {
        response.statusCode = HttpStatus.badRequest;
        _writeJson(response, _rpcError(null, -32600, '无效的 JSON-RPC 请求'));
        return;
      }

      final reply = await _handleRpc(parsed.cast<String, dynamic>(), key);
      if (reply == null) {
        response.statusCode = HttpStatus.accepted;
        await response.close();
      } else {
        response.statusCode = HttpStatus.ok;
        _writeJson(response, reply);
      }
    } on Object catch (error) {
      try {
        response.statusCode = HttpStatus.internalServerError;
        _writeJson(response, _rpcError(null, -32603, '内部错误：$error'));
      } on Object {
        // Client closed connection.
      }
    }
  }

  static bool _allowedOrigin(String? origin) {
    if (origin == null || origin.trim().isEmpty) {
      return true;
    }
    final uri = Uri.tryParse(origin.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' || host == 'localhost';
  }

  ({AgentKey? key, String name, String reason}) _authenticate(String? header) {
    final raw = (header ?? '').trim();
    if (!raw.toLowerCase().startsWith('bearer ')) {
      return (key: null, name: '未提供密钥', reason: '缺少 Bearer 密钥');
    }
    final secret = raw.substring('bearer '.length).trim();
    if (!secret.startsWith('pb_') || secret.length < 10) {
      return (key: null, name: '无效密钥', reason: '密钥格式无效，应以 pb_ 开头');
    }
    final digest = sha256.convert(utf8.encode(secret)).toString();
    final match = readLibrary().keys.firstWhereOrNull((k) => k.digest == digest);
    if (match == null) {
      return (
        key: null,
        name: '${secret.substring(0, 9)}…',
        reason: '密钥不存在或已删除',
      );
    }
    if (!match.enabled) {
      return (key: null, name: match.name, reason: '这把密钥已被停用');
    }
    return (key: match, name: match.name, reason: '');
  }

  void _logFailedAuth(Object? parsed, String agentName, String reason) {
    final map = parsed is Map ? parsed.cast<String, dynamic>() : null;
    if ((map?.str('method') ?? '') == 'tools/call') {
      final params = map?.object('params') ?? const <String, dynamic>{};
      onCall(
        AgentCall(
          time: DateTime.now(),
          agent: agentName,
          tool: params.str('name', 'unknown'),
          query: reason,
          ok: false,
        ),
      );
    }
  }

  static Object? _idOf(Object? parsed) => parsed is Map ? parsed['id'] : null;

  Future<Json?> _handleRpc(Json message, AgentKey key) async {
    final hasId = message.containsKey('id');
    final id = message['id'];
    final method = message.str('method');
    final params = message.object('params') ?? const <String, dynamic>{};

    if (!hasId) {
      return null;
    }

    switch (method) {
      case 'initialize':
        final requested = params.str('protocolVersion', '2025-03-26');
        final version = const {'2025-03-26', '2024-11-05'}.contains(requested)
            ? requested
            : '2025-03-26';
        return _rpcResult(id, {
          'protocolVersion': version,
          'capabilities': {
            'tools': {'listChanged': false},
          },
          'serverInfo': {'name': 'paperbase', 'version': kCurrentAppVersion},
          'instructions':
              '本地论文知识库位于 ${store.root.path}（详细文件说明见 ${AgentWorkspace.agentsGuideFile(store).path}，'
              '实时文件清单见 ${AgentWorkspace.manifestFile(store).path}）。'
              '每条证据附带论文编号、标题、PDF 物理页码（从 1 起算）与逐字原句；待审稿件不入知识库且不会出现在检索结果中。',
        });
      case 'ping':
        return _rpcResult(id, const <String, dynamic>{});
      case 'tools/list':
        return _rpcResult(id, {'tools': _toolSchemas});
      case 'tools/call':
        return _callTool(id, params, key);
      default:
        return _rpcError(id, -32601, '不支持的方法：$method');
    }
  }

  Future<Json> _callTool(Object? id, Json params, AgentKey key) async {
    final watch = Stopwatch()..start();
    final name = params.str('name');
    final args = params.object('arguments') ?? const <String, dynamic>{};
    final tool = AgentTool.byId(name);
    if (tool == null) {
      onCall(
        AgentCall(
          time: DateTime.now(),
          agent: key.name,
          tool: name.isEmpty ? 'unknown' : name,
          query: '调用了不存在的工具',
          duration: watch.elapsed,
          ok: false,
        ),
      );
      return _rpcError(id, -32602, '没有这个工具：$name');
    }
    if (!key.scopes.contains(tool.scope)) {
      onCall(
        AgentCall(
          time: DateTime.now(),
          agent: key.name,
          tool: tool.id,
          query: _querySummary(tool, args),
          duration: watch.elapsed,
          ok: false,
        ),
      );
      return _rpcError(
        id,
        -32003,
        '这把密钥没有“${tool.scope.label}”权限，不能调用 ${tool.id}',
      );
    }

    try {
      final outcome = await _executeTool(tool, args, key);
      onCall(
        AgentCall(
          time: DateTime.now(),
          agent: key.name,
          tool: tool.id,
          query: outcome.query,
          hits: outcome.hits,
          duration: watch.elapsed,
          ok: !outcome.isError,
          papers: outcome.papers,
        ),
      );
      final pretty = const JsonEncoder.withIndent('  ').convert(outcome.payload);
      return _rpcResult(id, {
        'content': [
          {'type': 'text', 'text': pretty},
        ],
        'structuredContent': outcome.payload,
        'isError': outcome.isError,
      });
    } on Object catch (error) {
      onCall(
        AgentCall(
          time: DateTime.now(),
          agent: key.name,
          tool: tool.id,
          query: _querySummary(tool, args),
          duration: watch.elapsed,
          ok: false,
        ),
      );
      return _rpcResult(id, {
        'content': [
          {'type': 'text', 'text': '调用失败：$error'},
        ],
        'isError': true,
      });
    }
  }

  static String _querySummary(AgentTool tool, Json args) => switch (tool) {
    AgentTool.searchEvidence => args.str('query'),
    AgentTool.findSimilar =>
      args.str('paper_id').isNotEmpty ? args.str('paper_id') : args.str('text'),
    AgentTool.listPapers => [
      if (args.str('state').isNotEmpty) '状态:${args.str('state')}',
      if (args.str('collection').isNotEmpty) '合集:${args.str('collection')}',
      if (args.str('tag').isNotEmpty) '标签:${args.str('tag')}',
      if (args.str('query').isNotEmpty) args.str('query'),
    ].join(' '),
    AgentTool.getPaper => args.str('paper_id'),
    AgentTool.openPassage =>
      '${args.str('paper_id')} 第 ${args.integer('page', 1)} 页',
    AgentTool.getClaim =>
      args.str('claim_id').isNotEmpty ? args.str('claim_id') : args.str('text'),
    AgentTool.saveKnowledge => args.str('paper_id'),
    AgentTool.addNote => args.str('paper_id'),
    AgentTool.submitReview =>
      args.str('title').isNotEmpty
          ? args.str('title')
          : args.str('manuscript_id'),
  };

  Future<_ToolOutcome> _executeTool(
    AgentTool tool,
    Json args,
    AgentKey key,
  ) async {
    final library = readLibrary();
    final backend = readBackend();
    final worksMap = <String, Paper>{
      for (final paper in library.works) paper.id: paper,
    };
    final readyIds = <String>{
      for (final paper in worksMap.values)
        if (paper.state == IndexState.ready) paper.id,
    };
    final activeBase = backend.knowledge.within(readyIds);

    switch (tool) {
      case AgentTool.searchEvidence:
        final queryText = args.str('query').trim();
        if (queryText.isEmpty) {
          return _errorOutcome('', '参数 query 不能为空');
        }
        final mode = args.choice(
          'mode',
          SearchMode.values,
          readSettings().searchMode,
        );
        final kinds = <KnowledgeKind>{
          for (final raw in args.strings('kinds'))
            for (final kind in KnowledgeKind.values)
              if (kind.name == raw) kind,
        };
        final collections = _resolveCollections(
          library,
          args.strings('collections'),
        );
        final limit = args.integer('limit', 10).clamp(1, 50);
        final scopedBase = collections.isEmpty
            ? activeBase
            : activeBase.within({
                for (final id in readyIds)
                  if (worksMap[id]?.collections.any(collections.contains) ??
                      false)
                    id,
              });
        final result = await backend.search(
          SearchQuery(
            text: queryText,
            mode: mode,
            collections: collections.toList(),
            kinds: kinds,
            limit: limit,
          ),
          scopedBase,
        );
        final payload = agentViewOf(result, worksMap);
        final papers = {
          for (final hit in result.hits) hit.item.passage.paperId,
        }.toList();
        return _ToolOutcome(
          query: queryText,
          hits: result.hits.length,
          papers: papers,
          payload: payload,
        );

      case AgentTool.findSimilar:
        final paperId = args.str('paper_id').trim();
        final text = args.str('text').trim();
        final limit = args.integer('limit', 6).clamp(1, 20);
        if (paperId.isNotEmpty) {
          final target = worksMap[paperId];
          if (target == null) {
            return _errorOutcome(paperId, '库内没有找到论文 $paperId');
          }
          final similar = (await backend.similarTo(target, activeBase))
              .where((entry) => worksMap.containsKey(entry.paperId))
              .take(limit)
              .toList();
          return _ToolOutcome(
            query: paperId,
            hits: similar.length,
            papers: [for (final entry in similar) entry.paperId],
            payload: {
              'paper_id': paperId,
              'similar': [
                for (final entry in similar)
                  _similarEntry(
                    worksMap[entry.paperId]!,
                    entry.score,
                    entry.reason,
                  ),
              ],
            },
          );
        }
        if (text.isEmpty) {
          return _errorOutcome('', '请提供 paper_id 或 text');
        }
        final searchResult = await backend.search(
          SearchQuery(text: text, limit: 40),
          activeBase,
        );
        final byPaper = <String, ({double score, List<String> snippets})>{};
        for (final hit in searchResult.hits) {
          final id = hit.item.passage.paperId;
          if (!worksMap.containsKey(id)) {
            continue;
          }
          final prev = byPaper[id];
          byPaper[id] = (
            score: prev == null
                ? hit.score
                : (prev.score > hit.score ? prev.score : hit.score),
            snippets: [...?prev?.snippets, hit.item.text],
          );
        }
        final ranked = byPaper.entries.toList()
          ..sort((a, b) => b.value.score.compareTo(a.value.score));
        final top = ranked.take(limit).toList();
        return _ToolOutcome(
          query: text,
          hits: top.length,
          papers: [for (final entry in top) entry.key],
          payload: {
            'text': text,
            'similar': [
              for (final entry in top)
                _similarEntry(
                  worksMap[entry.key]!,
                  entry.value.score,
                  entry.value.snippets.first,
                ),
            ],
          },
        );

      case AgentTool.listPapers:
        final collectionArg = args.str('collection').trim();
        final resolvedCols = collectionArg.isEmpty
            ? const <String>{}
            : _resolveCollections(library, [collectionArg]);
        final stateArg = args.str('state').trim().toLowerCase();
        final tag = args.str('tag').trim().toLowerCase();
        final query = args.str('query').trim().toLowerCase();
        final yearFrom = args.numeric('year_from')?.toInt();
        final yearTo = args.numeric('year_to')?.toInt();
        final offset = args.integer('offset').clamp(0, 100000);
        final limit = args.integer('limit', 50).clamp(1, 200);
        final colNames = {
          for (final col in library.collections) col.id: col.name,
        };
        final matched = [
          for (final paper in worksMap.values)
            if ((stateArg.isEmpty || paper.state.name.toLowerCase() == stateArg) &&
                (collectionArg.isEmpty ||
                    paper.collections.any(resolvedCols.contains)) &&
                (tag.isEmpty ||
                    paper.tags.any((t) => t.toLowerCase() == tag)) &&
                (yearFrom == null || (paper.year ?? 0) >= yearFrom) &&
                (yearTo == null || (paper.year ?? 9999) <= yearTo) &&
                (query.isEmpty ||
                    paper.title.toLowerCase().contains(query) ||
                    paper.authors.any((a) => a.toLowerCase().contains(query)) ||
                    paper.summary.toLowerCase().contains(query)))
              paper,
        ]..sort((a, b) => (b.year ?? 0).compareTo(a.year ?? 0));
        final slice = matched.skip(offset).take(limit).toList();
        return _ToolOutcome(
          query: _querySummary(tool, args),
          hits: slice.length,
          papers: [for (final paper in slice.take(10)) paper.id],
          payload: {
            'library_root': store.root.path,
            'agents_guide': AgentWorkspace.agentsGuideFile(store).path,
            'knowledge_json': p.join(store.root.path, 'index', 'knowledge.json'),
            'inbox_dir': AgentWorkspace.inboxDir(store).path,
            'total': matched.length,
            'offset': offset,
            'limit': limit,
            'collections': [
              for (final col in library.collections)
                {'id': col.id, 'name': col.name},
            ],
            'papers': [
              for (final paper in slice)
                {
                  'paper_id': paper.id,
                  'paper': paper.shortName,
                  'title': paper.title,
                  'authors': paper.authors,
                  if (paper.year != null) 'year': paper.year,
                  if (paper.venue.isNotEmpty) 'venue': paper.venue,
                  'kind': paper.kind.name,
                  if (paper.doi.isNotEmpty) 'doi': paper.doi,
                  if (paper.arxiv.isNotEmpty) 'arxiv': paper.arxiv,
                  'state': paper.state.name,
                  'has_pdf': paper.hasFile,
                  'pdf_path': ?pdfPathOf(paper, store),
                  if (!paper.demo)
                    'text_path': textCacheFile(store, paper.id).path,
                  if (paper.summary.isNotEmpty) 'summary': paper.summary,
                  'collections': [
                    for (final id in paper.collections) colNames[id] ?? id,
                  ],
                  if (paper.tags.isNotEmpty) 'tags': paper.tags,
                },
            ],
          },
        );

      case AgentTool.getPaper:
        final paperId = args.str('paper_id').trim();
        final paper = worksMap[paperId];
        if (paper == null) {
          return _errorOutcome(paperId, '库内没有找到论文 $paperId（待审稿件不对外提供证据读取）');
        }
        final items = [
          for (final item in activeBase.items)
            if (item.passage.paperId == paper.id)
              {
                'id': item.id,
                'kind': item.kind.name,
                'summary': item.text,
                'page': item.passage.page,
                if (item.passage.section.isNotEmpty)
                  'section': item.passage.section,
                'quote': item.passage.quote,
              },
        ];
        return _ToolOutcome(
          query: paperId,
          hits: items.isEmpty ? 1 : items.length,
          papers: [paper.id],
          payload: {
            'paper_id': paper.id,
            'paper': paper.shortName,
            'title': paper.title,
            'authors': paper.authors,
            if (paper.year != null) 'year': paper.year,
            if (paper.venue.isNotEmpty) 'venue': paper.venue,
            'kind': paper.kind.name,
            if (paper.doi.isNotEmpty) 'doi': paper.doi,
            if (paper.arxiv.isNotEmpty) 'arxiv': paper.arxiv,
            'state': paper.state.name,
            if (paper.stateNote.isNotEmpty) 'state_note': paper.stateNote,
            'pages': paper.pages,
            'pdf_path': ?pdfPathOf(paper, store),
            if (!paper.demo) 'text_path': textCacheFile(store, paper.id).path,
            if (paper.abstract.isNotEmpty) 'abstract': paper.abstract,
            if (paper.summary.isNotEmpty) 'summary': paper.summary,
            if (paper.note.isNotEmpty) 'user_note': paper.note,
            'mentions': [
              for (final mention in paper.mentions)
                {
                  'cited_paper_id': mention.paperId,
                  'cited_paper': worksMap[mention.paperId]?.shortName ?? '',
                  'page': mention.page,
                  'quote': mention.quote,
                },
            ],
            'items': items,
          },
        );

      case AgentTool.openPassage:
        final paperId = args.str('paper_id').trim();
        final page = args.integer('page', 1);
        final quote = args.str('quote').trim();
        final paper = worksMap[paperId];
        if (paper == null) {
          return _errorOutcome(paperId, '库内没有找到论文 $paperId');
        }
        final pages = await loadPages(paper);
        if (pages == null || pages.isEmpty) {
          final fallbackItems = [
            for (final item in activeBase.items)
              if (item.passage.paperId == paper.id && item.passage.page == page)
                item.passage.quote,
          ];
          if (fallbackItems.isEmpty) {
            return _errorOutcome(
              '$paperId 第 $page 页',
              '这篇论文没有可读取的 PDF 全文文字层',
            );
          }
          return _ToolOutcome(
            query: '$paperId 第 $page 页',
            hits: fallbackItems.length,
            papers: [paper.id],
            payload: {
              'paper_id': paper.id,
              'paper': paper.shortName,
              'title': paper.title,
              'page': page,
              'source': 'knowledge_quotes_only',
              'context': fallbackItems.join('\n\n'),
            },
          );
        }
        if (page < 1 || page > pages.length) {
          return _errorOutcome(
            '$paperId 第 $page 页',
            '页码超出范围：这篇论文共 ${pages.length} 页（从 1 数起）',
          );
        }
        final pageText = pages[page - 1];
        var matched = quote.isEmpty;
        var context = pageText;
        if (quote.isNotEmpty) {
          final found = locateQuote(pageText, quote);
          if (found != null) {
            matched = true;
            final from = (found.start - 420).clamp(0, pageText.length);
            final to = (found.end + 420).clamp(0, pageText.length);
            context = pageText.substring(from, to).trim();
          } else {
            matched = false;
          }
        }
        return _ToolOutcome(
          query: quote.isEmpty ? '$paperId 第 $page 页' : quote,
          hits: 1,
          papers: [paper.id],
          payload: {
            'paper_id': paper.id,
            'paper': paper.shortName,
            'title': paper.title,
            'page': page,
            'total_pages': pages.length,
            if (quote.isNotEmpty) 'quote_found_on_page': matched,
            'context': context,
          },
        );

      case AgentTool.getClaim:
        final claimId = args.str('claim_id').trim();
        final text = args.str('text').trim();
        List<Claim> matchedClaims;
        if (claimId.isNotEmpty) {
          final exact = activeBase.claims.firstWhereOrNull(
            (claim) => claim.id == claimId,
          );
          matchedClaims = [?exact];
        } else if (text.isNotEmpty) {
          final result = await backend.search(
            SearchQuery(text: text, limit: 10),
            activeBase,
          );
          final lower = text.toLowerCase();
          final bySub = [
            for (final claim in activeBase.claims)
              if (claim.text.toLowerCase().contains(lower) ||
                  claim.topic.toLowerCase().contains(lower))
                claim,
          ];
          final seen = <String>{};
          matchedClaims = [
            for (final claim in [...result.claims, ...bySub])
              if (seen.add(claim.id)) claim,
          ].take(5).toList();
        } else {
          matchedClaims = activeBase.claims.take(20).toList();
        }
        final papersUsed = <String>{
          for (final claim in matchedClaims)
            for (final ev in claim.evidence) ev.passage.paperId,
        }.toList();
        return _ToolOutcome(
          query: claimId.isNotEmpty ? claimId : text,
          hits: matchedClaims.length,
          papers: papersUsed,
          payload: {
            'claims': [
              for (final claim in matchedClaims)
                {
                  'claim_id': claim.id,
                  'text': claim.text,
                  if (claim.topic.isNotEmpty) 'topic': claim.topic,
                  'balance': claim.balance.name,
                  'supports': claim.countOf(Stance.supports),
                  'qualifies': claim.countOf(Stance.qualifies),
                  'refutes': claim.countOf(Stance.refutes),
                  'evidence': [
                    for (final ev in claim.evidence)
                      {
                        'stance': ev.stance.name,
                        if (ev.note.isNotEmpty) 'note': ev.note,
                        'paper_id': ev.passage.paperId,
                        'paper': worksMap[ev.passage.paperId]?.shortName ?? '',
                        'title': worksMap[ev.passage.paperId]?.title ?? '',
                        'page': ev.passage.page,
                        if (ev.passage.section.isNotEmpty)
                          'section': ev.passage.section,
                        'quote': ev.passage.quote,
                      },
                  ],
                },
            ],
            if (matchedClaims.isEmpty)
              'note': '库内没有找到对应的论断。这只说明论文库没有收录，不能当作结论不成立的依据。',
          },
        );

      case AgentTool.saveKnowledge:
        final paperId = args.str('paper_id').trim();
        if (paperId.isEmpty) {
          return _errorOutcome('', 'paper_id 不能为空');
        }
        if (backend is! LocalBackend) {
          return _errorOutcome(paperId, '当前后端不支持回写知识');
        }
        final saved = await backend.ingestAgentPaper(args);
        return _ToolOutcome(
          query: paperId,
          hits: saved.items,
          papers: [paperId],
          payload: {
            'status': 'saved',
            'paper_id': paperId,
            'verified_items': saved.items,
            'verified_claims': saved.claims,
            'message': '已校验原句并写入 index/knowledge.json，论文状态已更新为 ready。',
          },
        );

      case AgentTool.addNote:
        final paperId = args.str('paper_id').trim();
        final text = args.str('text').trim();
        final paper = worksMap[paperId];
        if (paper == null) {
          return _errorOutcome(paperId, '库内没有找到论文 $paperId');
        }
        if (text.isEmpty) {
          return _errorOutcome(paperId, '笔记内容 text 不能为空');
        }
        final notePages = paper.hasFile ? await loadPages(paper) : null;
        final verifiedPassages = AgentWorkspace.verifyNotePassages(
          args.list('passages', NotePassage.fromJson),
          notePages,
        );
        final pending = PendingNote(
          id: newId('pn'),
          paperId: paper.id,
          agent: key.name,
          text: text,
          passages: verifiedPassages,
          createdAt: DateTime.now(),
        );
        onPendingNote(pending);
        return _ToolOutcome(
          query: '${paper.shortName}：$text',
          hits: 1,
          papers: [paper.id],
          payload: {
            'status': 'pending_confirmation',
            'note_id': pending.id,
            'paper_id': paper.id,
            'verified_passages': verifiedPassages.length,
            'message': '已提交，等待用户在 PaperBase 中确认后写入论文笔记。',
          },
        );

      case AgentTool.submitReview:
        final referencedIds = <String>{};
        final msId = args.str('manuscript_id', args.str('manuscriptId')).trim();
        if (msId.isNotEmpty) {
          referencedIds.add(msId);
        } else {
          for (final pItem in library.papers.values) {
            if (pItem.kind == PaperKind.manuscript) {
              referencedIds.add(pItem.id);
              break;
            }
          }
        }
        for (final f in args.list('findings', (entry) => entry)) {
          for (final ev in f.list('evidence', (entry) => entry)) {
            final pid = ev.str('paperId', ev.str('paper_id')).trim();
            if (pid.isNotEmpty) {
              referencedIds.add(pid);
            }
          }
        }
        final pagesByPaper = <String, List<String>>{};
        for (final pid in referencedIds) {
          final targetPaper = library.papers[pid];
          if (targetPaper != null && targetPaper.hasFile) {
            final pages = await loadPages(targetPaper);
            if (pages != null && pages.isNotEmpty) {
              pagesByPaper[pid] = pages;
            }
          }
        }
        final task = AgentWorkspace.parseReviewSubmission(
          args,
          library,
          pagesByPaper: pagesByPaper,
          fallbackAgent: key.name,
        );
        if (task == null) {
          return _errorOutcome(args.str('manuscript_id'), 'findings 不能为空');
        }
        onExternalReview(task);
        final citedPapers = <String>{
          for (final f in task.findings)
            for (final ev in f.evidence) ev.passage.paperId,
        }.toList();
        return _ToolOutcome(
          query: task.title,
          hits: task.findings.length,
          papers: citedPapers,
          payload: {
            'status': 'recorded',
            'review_id': task.id,
            'findings_count': task.findings.length,
            'message': '审阅意见已通过原句核验并送达 PaperBase“审阅”页，用户可逐条核对原文并采纳或改写。',
          },
        );
    }
  }

  static Set<String> _resolveCollections(
    Library library,
    List<String> requested,
  ) {
    if (requested.isEmpty) {
      return const {};
    }
    final out = <String>{};
    for (final raw in requested) {
      final clean = raw.trim().toLowerCase();
      for (final col in library.collections) {
        if (col.id.toLowerCase() == clean || col.name.toLowerCase() == clean) {
          out.add(col.id);
        }
      }
    }
    return out;
  }

  static Json _similarEntry(Paper paper, double score, String reason) => {
    'paper_id': paper.id,
    'paper': paper.shortName,
    'title': paper.title,
    if (paper.year != null) 'year': paper.year,
    if (paper.venue.isNotEmpty) 'venue': paper.venue,
    'score': double.parse(score.toStringAsFixed(3)),
    'reason': reason,
  };

  static _ToolOutcome _errorOutcome(String query, String message) =>
      _ToolOutcome(
        query: query,
        hits: 0,
        papers: const [],
        payload: {'error': message},
        isError: true,
      );

  static Json _rpcResult(Object? id, Json result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  static Json _rpcError(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  static void _writeJson(HttpResponse response, Json body) =>
      _writeRawJson(response, body);

  static void _writeRawJson(HttpResponse response, Object body) {
    response.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );
    response.write(jsonEncode(body));
    unawaited(response.close());
  }

  static final List<Json> _toolSchemas = [
    {
      'name': AgentTool.searchEvidence.id,
      'description': '在本地论文知识库中检索与问题或论断相关的证据段落，返回逐字原句、PDF 页码（从 1 起算）、论文题录及相关跨论文论断。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '检索问题或待查证的一句论断（中英文皆可）'},
          'mode': {
            'type': 'string',
            'enum': ['hybrid', 'semantic', 'keyword'],
            'description': '检索模式：hybrid 混合（默认）、semantic 概念、keyword 关键词',
          },
          'collections': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '限定合集 ID 或合集名称',
          },
          'kinds': {
            'type': 'array',
            'items': {
              'type': 'string',
              'enum': [
                'problem',
                'definition',
                'method',
                'data',
                'result',
                'limitation',
              ],
            },
            'description': '限定知识条目类型',
          },
          'limit': {'type': 'integer', 'description': '最多返回条数（1-50，默认 10）'},
        },
        'required': ['query'],
      },
    },
    {
      'name': AgentTool.findSimilar.id,
      'description': '按库内论文 ID 或一段描述文字查找主题与概念最相近的论文及相近理由。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'paper_id': {'type': 'string', 'description': '库内论文 ID'},
          'text': {'type': 'string', 'description': '一段主题或摘要文字（未给 paper_id 时使用）'},
          'limit': {'type': 'integer', 'description': '最多返回篇数（默认 6）'},
        },
      },
    },
    {
      'name': AgentTool.listPapers.id,
      'description': '列出库内论文题录及其本地 PDF / 逐页纯文本文件路径，可按状态（如 waiting 待整理）、合集、标签、年份筛选。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'state': {
            'type': 'string',
            'description': '可选状态筛选，如 waiting（待抽取知识）或 ready（已入库）',
          },
          'collection': {'type': 'string', 'description': '合集 ID 或合集名称'},
          'tag': {'type': 'string', 'description': '标签名'},
          'query': {'type': 'string', 'description': '标题、作者或概括中的关键词'},
          'year_from': {'type': 'integer', 'description': '起始发表年份（含）'},
          'year_to': {'type': 'integer', 'description': '截止发表年份（含）'},
          'offset': {'type': 'integer', 'description': '分页偏移（默认 0）'},
          'limit': {'type': 'integer', 'description': '返回数量（默认 50，最大 200）'},
        },
      },
    },
    {
      'name': AgentTool.getPaper.id,
      'description': '读取单篇论文的完整题录、本地 PDF 与逐页文本路径、摘要、库内互引与全部已抽取知识条目。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'paper_id': {'type': 'string', 'description': '论文 ID'},
        },
        'required': ['paper_id'],
      },
    },
    {
      'name': AgentTool.openPassage.id,
      'description': '打开论文 PDF 指定页（从 1 数起）读取原文上下文，可选传入 quote 定位并截取其前后段落。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'paper_id': {'type': 'string', 'description': '论文 ID'},
          'page': {'type': 'integer', 'description': 'PDF 页码（从 1 数起）'},
          'quote': {'type': 'string', 'description': '可选：要核对定位的原句'},
        },
        'required': ['paper_id', 'page'],
      },
    },
    {
      'name': AgentTool.getClaim.id,
      'description': '查询跨论文论断及其支持（supports）、限定（qualifies）和反驳（refutes）的全部原文证据。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'claim_id': {'type': 'string', 'description': '论断 ID'},
          'text': {'type': 'string', 'description': '按文字匹配相关论断'},
        },
      },
    },
    {
      'name': AgentTool.saveKnowledge.id,
      'description': '回写外部 Agent 为某篇论文抽取的一句话概括、题录补全、知识条目（带页码与逐字原句）、概念与论断，逐句校验后将论文标为 ready。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'paper_id': {'type': 'string', 'description': '论文 ID'},
          'summary': {'type': 'string', 'description': '一句话中文概括'},
          'metadata': {'type': 'object', 'description': '可选题录补全（title/authors/year/venue/abstract）'},
          'concepts': {'type': 'array', 'items': {'type': 'object'}},
          'links': {'type': 'array', 'items': {'type': 'object'}},
          'items': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'kind': {
                  'type': 'string',
                  'enum': ['problem', 'definition', 'method', 'data', 'result', 'limitation'],
                },
                'text': {'type': 'string'},
                'quote': {'type': 'string'},
                'page': {'type': 'integer'},
                'section': {'type': 'string'},
                'concepts': {'type': 'array', 'items': {'type': 'string'}},
              },
              'required': ['kind', 'text', 'quote', 'page'],
            },
          },
          'claims': {'type': 'array', 'items': {'type': 'object'}},
        },
        'required': ['paper_id'],
      },
    },
    {
      'name': AgentTool.addNote.id,
      'description': '向某篇论文提交一条阅读/查证笔记建议；不会直接覆盖用户笔记，需用户在应用内确认后写入。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'paper_id': {'type': 'string', 'description': '论文 ID'},
          'text': {'type': 'string', 'description': '建议写入的笔记内容（中文 Markdown）'},
          'passages': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'page': {'type': 'integer'},
                'quote': {'type': 'string'},
              },
              'required': ['page'],
            },
          },
        },
        'required': ['paper_id', 'text'],
      },
    },
    {
      'name': AgentTool.submitReview.id,
      'description': '将外部 Agent 审阅稿件得到的逐条意见连同库内原文证据交回 PaperBase“审阅”页。',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'title': {'type': 'string', 'description': '本次审阅标题'},
          'manuscript_id': {
            'type': 'string',
            'description': '可选：库内待审稿件 ID；未填时关联最近导入的待审稿件',
          },
          'findings': {
            'type': 'array',
            'items': {'type': 'object'},
          },
        },
        'required': ['findings'],
      },
    },
  ];
}

class _ToolOutcome {
  const _ToolOutcome({
    required this.query,
    required this.hits,
    required this.papers,
    required this.payload,
    this.isError = false,
  });

  final String query;
  final int hits;
  final List<String> papers;
  final Json payload;
  final bool isError;
}
