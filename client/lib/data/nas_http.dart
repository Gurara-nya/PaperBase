import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../model/model.dart';
import 'settings.dart';

enum NasRouteKind {
  offline('未连接'),
  lan('局域网直连'),
  publicRelay('日本 VPS 加密转发');

  const NasRouteKind(this.label);

  final String label;
}

class NasApiException implements Exception {
  const NasApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      statusCode == null ? message : 'HTTP $statusCode: $message';
}

/// Encodes NAS connection parameters into a compact one-paste JSON string for
/// setting up Mac, Windows, and Android devices without retyping URLs/tokens.
String encodeNasConnectionCode(AppSettings settings) => jsonEncode({
  'kind': 'paperbase-nas-connect',
  'publicUrl': settings.nasPublicUrl.trim(),
  'lanUrl': settings.nasLanUrl.trim(),
  'token': settings.nasToken.trim(),
});

/// Parses a connection code produced by [encodeNasConnectionCode], or returns
/// null if [raw] is not a valid connection payload.
({String publicUrl, String lanUrl, String token})? decodeNasConnectionCode(
  String raw,
) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      return null;
    }
    final map = decoded.cast<String, dynamic>();
    final pub = map.str('publicUrl', map.str('url')).trim();
    final lan = map.str('lanUrl').trim();
    final tok = map.str('token').trim();
    if (tok.isEmpty || (pub.isEmpty && lan.isEmpty)) {
      return null;
    }
    return (publicUrl: pub, lanUrl: lan, token: tok);
  } on FormatException {
    return null;
  }
}

String defaultDeviceActorName(AppSettings settings) {
  final custom = settings.deviceName.trim();
  if (custom.isNotEmpty) {
    return custom;
  }
  if (kIsWeb) {
    return 'Web';
  }
  if (Platform.isAndroid) {
    return 'Android';
  }
  if (Platform.isMacOS) {
    return 'macOS';
  }
  if (Platform.isWindows) {
    return 'Windows';
  }
  if (Platform.isIOS) {
    return 'iOS';
  }
  return 'Linux';
}

/// Pure `dart:io` HTTP/1.1 streaming client for PaperBase NAS & VPS relay.
class NasHttpClient {
  NasHttpClient({required this.readSettings});

  final AppSettings Function() readSettings;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 25)
    ..autoUncompress = true;

  Uri? _cachedBase;
  NasRouteKind _cachedRoute = NasRouteKind.offline;
  DateTime _resolvedAt = DateTime.fromMillisecondsSinceEpoch(0);

  NasRouteKind get activeRoute => _cachedRoute;
  Uri? get activeBaseUri => _cachedBase;

  void invalidateRoute() {
    _cachedBase = null;
    _cachedRoute = NasRouteKind.offline;
    _resolvedAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  static Uri? _normalizeBase(String raw) {
    var clean = raw.trim();
    if (clean.isEmpty) {
      return null;
    }
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    final uri = Uri.tryParse(clean);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return null;
    }
    return uri;
  }

  /// Probes [baseUri]/api/v1/ping within [timeout].
  Future<bool> probePing(
    Uri baseUri, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final probeClient = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await probeClient
          .getUrl(baseUri.replace(path: '${baseUri.path}/api/v1/ping'))
          .timeout(timeout);
      final resp = await req.close().timeout(timeout);
      final body = await utf8.decodeStream(resp).timeout(timeout);
      if (resp.statusCode != 200) {
        return false;
      }
      final json = jsonDecode(body);
      return json is Map && json['ok'] == true;
    } on Object {
      return false;
    } finally {
      probeClient.close(force: true);
    }
  }

  /// Auto-selects LAN direct (`http://192.168.31.31:7424`) when reachable within
  /// 900 ms, falling back seamlessly to the Japan VPS HTTPS relay
  /// (`https://64.83.35.203:7424`).
  Future<Uri> resolveBaseUri({bool forceProbe = false}) async {
    final settings = readSettings();
    if (!settings.hasNasEndpoint) {
      invalidateRoute();
      throw const NasApiException('尚未配置 NAS 服务器地址或同步令牌');
    }
    final now = DateTime.now();
    if (!forceProbe &&
        _cachedBase != null &&
        now.difference(_resolvedAt) < const Duration(seconds: 90)) {
      return _cachedBase!;
    }

    final lanUri = _normalizeBase(settings.nasLanUrl);
    final pubUri = _normalizeBase(settings.nasPublicUrl);

    if (lanUri != null) {
      final lanOk = await probePing(
        lanUri,
        timeout: const Duration(milliseconds: 900),
      );
      if (lanOk) {
        _cachedBase = lanUri;
        _cachedRoute = NasRouteKind.lan;
        _resolvedAt = now;
        return lanUri;
      }
    }

    if (pubUri != null) {
      final pubOk = await probePing(
        pubUri,
        timeout: const Duration(seconds: 6),
      );
      if (pubOk) {
        _cachedBase = pubUri;
        _cachedRoute = NasRouteKind.publicRelay;
        _resolvedAt = now;
        return pubUri;
      }
    }

    // Fall back to whichever URL is configured if transient probe timed out,
    // letting the actual request surface a precise network error.
    if (pubUri != null) {
      _cachedBase = pubUri;
      _cachedRoute = NasRouteKind.publicRelay;
      _resolvedAt = now;
      return pubUri;
    }
    if (lanUri != null) {
      _cachedBase = lanUri;
      _cachedRoute = NasRouteKind.lan;
      _resolvedAt = now;
      return lanUri;
    }
    invalidateRoute();
    throw const NasApiException('无效的 NAS 服务器 URL');
  }

  void _attachAuthHeaders(HttpClientRequest req) {
    final settings = readSettings();
    req.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${settings.nasToken.trim()}',
    );
    req.headers.set(
      'X-PaperBase-Device',
      Uri.encodeComponent(defaultDeviceActorName(settings)),
    );
  }

  Uri _endpoint(
    Uri base,
    String apiPath, [
    Map<String, String>? queryParameters,
  ]) => base.replace(
    path: '${base.path}$apiPath',
    queryParameters: (queryParameters == null || queryParameters.isEmpty)
        ? null
        : queryParameters,
  );

  Future<Json> getJson(
    String apiPath, {
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final base = await resolveBaseUri();
    try {
      final req = await _http
          .getUrl(_endpoint(base, apiPath, query))
          .timeout(timeout);
      _attachAuthHeaders(req);
      final resp = await req.close().timeout(timeout);
      final raw = await utf8.decodeStream(resp).timeout(timeout);
      return _decodeJsonResponse(resp.statusCode, raw);
    } on SocketException {
      invalidateRoute();
      rethrow;
    }
  }

  Future<Json> postJson(
    String apiPath,
    Json payload, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final base = await resolveBaseUri();
    try {
      final bytes = utf8.encode(jsonEncode(payload));
      final req = await _http.postUrl(_endpoint(base, apiPath)).timeout(timeout);
      _attachAuthHeaders(req);
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(timeout);
      final raw = await utf8.decodeStream(resp).timeout(timeout);
      return _decodeJsonResponse(resp.statusCode, raw);
    } on SocketException {
      invalidateRoute();
      rethrow;
    }
  }

  Future<Json> putJson(
    String apiPath,
    Json payload, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final base = await resolveBaseUri();
    try {
      final bytes = utf8.encode(jsonEncode(payload));
      final req = await _http.putUrl(_endpoint(base, apiPath)).timeout(timeout);
      _attachAuthHeaders(req);
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(timeout);
      final raw = await utf8.decodeStream(resp).timeout(timeout);
      return _decodeJsonResponse(resp.statusCode, raw);
    } on SocketException {
      invalidateRoute();
      rethrow;
    }
  }

  Future<Json> deleteJson(
    String apiPath, {
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final base = await resolveBaseUri();
    try {
      final req = await _http
          .deleteUrl(_endpoint(base, apiPath, query))
          .timeout(timeout);
      _attachAuthHeaders(req);
      final resp = await req.close().timeout(timeout);
      final raw = await utf8.decodeStream(resp).timeout(timeout);
      return _decodeJsonResponse(resp.statusCode, raw);
    } on SocketException {
      invalidateRoute();
      rethrow;
    }
  }

  static Json _decodeJsonResponse(int status, String raw) {
    Object? decoded;
    try {
      decoded = raw.isEmpty ? const <String, dynamic>{} : jsonDecode(raw);
    } on FormatException {
      throw NasApiException(
        raw.length > 160 ? raw.substring(0, 160) : raw,
        statusCode: status,
      );
    }
    if (status < 200 || status >= 300) {
      final msg = decoded is Map
          ? (decoded['error']?.toString() ?? '请求失败')
          : '请求失败';
      throw NasApiException(msg, statusCode: status);
    }
    if (decoded is Map) {
      return decoded.cast<String, dynamic>();
    }
    throw NasApiException('响应格式异常', statusCode: status);
  }

  Future<Json> fetchOverview({bool forceProbe = false}) async {
    if (forceProbe) {
      await resolveBaseUri(forceProbe: true);
    }
    return getJson('/api/v1/overview');
  }

  /// Streams `/api/v1/stream/bootstrap` progressively as NDJSON lines without
  /// buffering the whole library & knowledge base in one payload.
  Stream<Json> streamBootstrapNdjson() async* {
    final base = await resolveBaseUri();
    final req = await _http
        .getUrl(_endpoint(base, '/api/v1/stream/bootstrap'))
        .timeout(const Duration(seconds: 15));
    _attachAuthHeaders(req);
    final resp = await req.close().timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      final raw = await utf8.decodeStream(resp);
      _decodeJsonResponse(resp.statusCode, raw);
    }
    final lines = resp.transform(utf8.decoder).transform(const LineSplitter());
    await for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final parsed = jsonDecode(trimmed);
      if (parsed is Map) {
        yield parsed.cast<String, dynamic>();
      }
    }
  }

  Future<Json> fetchChanges(int sinceSeq, {int limit = 300}) => getJson(
    '/api/v1/changes',
    query: {'since': '$sinceSeq', 'limit': '$limit'},
  );

  Future<Json> pushMutations(Json payload) =>
      postJson('/api/v1/sync/push', payload);

  /// Connects to `GET /api/v1/events` (SSE) and yields server `seq` numbers
  /// live whenever any device or external Agent updates the NAS database.
  /// Also forwards `event: agent` payloads to [onAgentEvent] when provided.
  Stream<int> listenServerEvents({
    required bool Function() shouldRun,
    void Function(Json event)? onAgentEvent,
  }) async* {
    final sseClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(minutes: 5);
    try {
      while (shouldRun()) {
        try {
          final base = await resolveBaseUri();
          final req = await sseClient
              .getUrl(_endpoint(base, '/api/v1/events'))
              .timeout(const Duration(seconds: 12));
          _attachAuthHeaders(req);
          req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
          final resp = await req.close().timeout(const Duration(seconds: 15));
          if (resp.statusCode != 200) {
            await resp.drain<void>();
            await Future<void>.delayed(const Duration(seconds: 8));
            continue;
          }
          final lines = resp
              .transform(utf8.decoder)
              .transform(const LineSplitter());
          var currentEvent = '';
          await for (final line in lines) {
            if (!shouldRun()) {
              break;
            }
            if (line.isEmpty) {
              currentEvent = '';
              continue;
            }
            if (line.startsWith('event:')) {
              currentEvent = line.substring(6).trim();
              continue;
            }
            if (line.startsWith('data:')) {
              final dataStr = line.substring(5).trim();
              if (dataStr.isEmpty) {
                continue;
              }
              final parsed = jsonDecode(dataStr);
              if (parsed is Map) {
                final map = parsed.cast<String, dynamic>();
                if (currentEvent == 'agent') {
                  onAgentEvent?.call(map);
                } else if (map['seq'] is num) {
                  yield (map['seq'] as num).toInt();
                }
              }
            }
          }
        } on Object {
          invalidateRoute();
        }
        if (shouldRun()) {
          await Future<void>.delayed(const Duration(seconds: 5));
        }
      }
    } finally {
      sseClient.close(force: true);
    }
  }

  /// Fetches an exact byte slice `[start, endInclusive]` via RFC 9110
  /// `Range: bytes=start-end` (`206 Partial Content`).
  Future<Uint8List> fetchPdfRange(
    String paperId,
    int start,
    int endInclusive, {
    String? expectedSha256,
  }) async {
    final base = await resolveBaseUri();
    final encodedId = Uri.encodeComponent(paperId);
    final req = await _http
        .getUrl(_endpoint(base, '/api/v1/papers/$encodedId/pdf'))
        .timeout(const Duration(seconds: 15));
    _attachAuthHeaders(req);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$endInclusive');
    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      req.headers.set(HttpHeaders.ifRangeHeader, '"$expectedSha256"');
    }
    final resp = await req.close().timeout(const Duration(seconds: 20));
    if (resp.statusCode != HttpStatus.partialContent &&
        resp.statusCode != HttpStatus.ok) {
      final errText = await utf8.decodeStream(resp);
      throw NasApiException(
        'PDF 分片读取失败: $errText',
        statusCode: resp.statusCode,
      );
    }
    final expectedLen = endInclusive - start + 1;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp) {
      builder.add(chunk);
    }
    final all = builder.takeBytes();
    if (resp.statusCode == HttpStatus.ok && all.length > expectedLen) {
      // Server returned full 200 (e.g. If-Range digest changed); slice requested window.
      final safeEnd = (start + expectedLen).clamp(0, all.length);
      return Uint8List.sublistView(all, start.clamp(0, safeEnd), safeEnd);
    }
    return all;
  }

  Future<({int bytes, String sha256})?> headPdf(String paperId) async {
    final base = await resolveBaseUri();
    final encodedId = Uri.encodeComponent(paperId);
    final req = await _http
        .openUrl('HEAD', _endpoint(base, '/api/v1/papers/$encodedId/pdf'))
        .timeout(const Duration(seconds: 10));
    _attachAuthHeaders(req);
    final resp = await req.close().timeout(const Duration(seconds: 10));
    await resp.drain<void>();
    if (resp.statusCode != 200) {
      return null;
    }
    final len = resp.contentLength;
    final sha =
        resp.headers.value('x-paperbase-sha256') ??
        (resp.headers.value(HttpHeaders.etagHeader) ?? '').replaceAll('"', '');
    return len > 0 ? (bytes: len, sha256: sha) : null;
  }

  /// Streams a PDF file to [tempDest] in chunks while computing SHA-256 on the
  /// fly. Uses `If-None-Match` (`304 Not Modified`) unless [force] is true.
  Future<({bool notModified, String sha256, int bytes})> streamPdfToFile(
    String paperId,
    File tempDest, {
    String? cachedSha256,
    bool force = false,
    void Function(int received, int total)? onProgress,
  }) async {
    final base = await resolveBaseUri();
    final encodedId = Uri.encodeComponent(paperId);
    final req = await _http
        .getUrl(
          _endpoint(
            base,
            '/api/v1/papers/$encodedId/pdf',
            force ? const {'force': '1'} : null,
          ),
        )
        .timeout(const Duration(seconds: 15));
    _attachAuthHeaders(req);
    if (!force && cachedSha256 != null && cachedSha256.isNotEmpty) {
      req.headers.set(HttpHeaders.ifNoneMatchHeader, '"$cachedSha256"');
    }
    final resp = await req.close().timeout(const Duration(seconds: 30));
    if (resp.statusCode == HttpStatus.notModified) {
      await resp.drain<void>();
      return (notModified: true, sha256: cachedSha256 ?? '', bytes: 0);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final raw = await utf8.decodeStream(resp);
      _decodeJsonResponse(resp.statusCode, raw);
    }

    await tempDest.parent.create(recursive: true);
    final sink = tempDest.openWrite();
    final digestOut = _SingleDigestSink();
    final hasher = sha256.startChunkedConversion(digestOut);
    final total = resp.contentLength;
    var received = 0;
    try {
      await for (final chunk in resp) {
        sink.add(chunk);
        hasher.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      hasher.close();
      await sink.flush();
    } finally {
      await sink.close();
    }
    return (
      notModified: false,
      sha256: digestOut.digest.toString(),
      bytes: received,
    );
  }

  /// Streams a local PDF to NAS in 64 KiB chunks (`PUT /api/v1/papers/<id>/pdf`).
  Future<Json> uploadPdfStream(
    String paperId,
    File pdfFile, {
    required String expectedSha256,
  }) async {
    final base = await resolveBaseUri();
    final encodedId = Uri.encodeComponent(paperId);
    final length = await pdfFile.length();
    final req = await _http
        .putUrl(_endpoint(base, '/api/v1/papers/$encodedId/pdf'))
        .timeout(const Duration(seconds: 15));
    _attachAuthHeaders(req);
    req.headers.contentType = ContentType('application', 'pdf');
    req.headers.set('X-Expected-Sha256', expectedSha256);
    req.contentLength = length;
    await req.addStream(pdfFile.openRead());
    final resp = await req.close().timeout(const Duration(minutes: 3));
    final raw = await utf8.decodeStream(resp);
    return _decodeJsonResponse(resp.statusCode, raw);
  }

  Future<Json> uploadPaperText(String paperId, String rawText) async {
    final base = await resolveBaseUri();
    final encodedId = Uri.encodeComponent(paperId);
    final bytes = utf8.encode(rawText);
    final req = await _http
        .putUrl(_endpoint(base, '/api/v1/papers/$encodedId/text'))
        .timeout(const Duration(seconds: 15));
    _attachAuthHeaders(req);
    req.headers.contentType = ContentType.text;
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(const Duration(seconds: 30));
    final raw = await utf8.decodeStream(resp);
    return _decodeJsonResponse(resp.statusCode, raw);
  }

  Future<PaperQaRecord> askPaperRemote(
    String paperId,
    String question, {
    String? qaId,
    String? answer,
    List<Passage>? passages,
  }) async {
    final encodedId = Uri.encodeComponent(paperId);
    final res = await postJson('/api/v1/papers/$encodedId/qa', {
      if (qaId != null && qaId.isNotEmpty) 'id': qaId,
      'question': question,
      if (answer != null && answer.isNotEmpty) 'answer': answer,
      if (passages != null)
        'passages': [for (final p in passages) p.toJson()],
    });
    final rec = res.object('record');
    if (rec == null) {
      throw const NasApiException('NAS 未返回有效的问答记录');
    }
    return PaperQaRecord.fromJson(rec);
  }

  Future<List<PaperHistoryEntry>> fetchPaperHistory(
    String paperId, {
    int limit = 100,
  }) async {
    final path = paperId.isEmpty
        ? '/api/v1/history'
        : '/api/v1/papers/${Uri.encodeComponent(paperId)}/history';
    final res = await getJson(path, query: {'limit': '$limit'});
    return res.list('history', PaperHistoryEntry.fromJson);
  }

  Future<String?> fetchPaperPageText(String paperId, int pageNum) async {
    try {
      final encodedId = Uri.encodeComponent(paperId);
      final res = await getJson('/api/v1/papers/$encodedId/pages/$pageNum');
      final txt = res.str('text');
      return txt.isEmpty ? null : txt;
    } on NasApiException catch (e) {
      if (e.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  /// Fetches the complete per-page extracted text (`=== 第 N 页 ===`) of
  /// [paperId] for persistent offline indexing (`index/text/<id>.txt`).
  Future<String?> fetchPaperFullText(String paperId) async {
    try {
      final encodedId = Uri.encodeComponent(paperId);
      final res = await getJson(
        '/api/v1/papers/$encodedId/text',
        timeout: const Duration(seconds: 30),
      );
      final id = res.str('paper_id', res.str('paperId', paperId));
      if (id != paperId) {
        throw const NasApiException('返回的正文与当前文献不匹配');
      }
      final txt = res.str('text');
      return txt.isEmpty ? null : txt;
    } on NasApiException catch (e) {
      if (e.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  /// Queries NAS SQLite FTS5 (`knowledge_fts` + `paper_pages_fts`) on demand.
  Future<List<Passage>> searchFtsPassages(
    String query, {
    String paperId = '',
    int limit = 6,
  }) async {
    final res = await getJson(
      '/api/v1/search',
      query: {
        'q': query,
        if (paperId.isNotEmpty) 'paper_id': paperId,
        'limit': '$limit',
      },
    );
    final out = <Passage>[];
    for (final k in res.list('knowledge_hits', KnowledgeItem.fromJson)) {
      out.add(k.passage);
    }
    for (final pHit in res.list('page_hits', (m) => m)) {
      final pid = pHit.str('paperId', paperId);
      final pg = pHit.integer('page', 1);
      final snip = pHit
          .str('snippet')
          .replaceAll('«', '')
          .replaceAll('»', '')
          .trim();
      if (pid.isNotEmpty && snip.isNotEmpty) {
        out.add(Passage(paperId: pid, page: pg, quote: snip));
      }
    }
    return out;
  }

  /// Calls an MCP tool on the 24/7 NAS `/mcp` endpoint (`tools/call`), used so
  /// local `index/inbox/*.json` drops or desktop `:7423/mcp` calls automatically
  /// mirror enriched knowledge back into the 2TB NAS SQLite database.
  Future<Json> callMcpTool(String toolName, Json arguments) async {
    final rpc = await postJson('/mcp', {
      'jsonrpc': '2.0',
      'id': DateTime.now().millisecondsSinceEpoch,
      'method': 'tools/call',
      'params': {'name': toolName, 'arguments': arguments},
    });
    if (rpc.object('result')?.object('structuredContent') case final sc?) {
      return sc;
    }
    return rpc;
  }

  // ------------------------------------------------------------------ Remote Agent Config & Analysis Jobs

  Future<RemoteAgentConfig> fetchAgentConfig() async {
    final res = await getJson('/api/v1/agent/config');
    return RemoteAgentConfig.fromJson(res.object('config') ?? res);
  }

  Future<RemoteAgentConfig> updateAgentConfig(Json payload) async {
    final res = await putJson('/api/v1/agent/config', payload);
    return RemoteAgentConfig.fromJson(res.object('config') ?? res);
  }

  Future<({List<RemoteAnalysisJob> jobs, List<RemoteWorkerInfo> workers})>
  fetchAgentJobs({int limit = 50, String status = '', String paperId = ''}) async {
    final res = await getJson(
      '/api/v1/agent/jobs',
      query: {
        'limit': '$limit',
        if (status.trim().isNotEmpty) 'status': status.trim(),
        if (paperId.trim().isNotEmpty) 'paper_id': paperId.trim(),
      },
    );
    return (
      jobs: res.list('jobs', RemoteAnalysisJob.fromJson),
      workers: res.list('workers', RemoteWorkerInfo.fromJson),
    );
  }

  Future<RemoteAnalysisJob> fetchAgentJob(String jobId) async {
    final encoded = Uri.encodeComponent(jobId);
    final res = await getJson('/api/v1/agent/jobs/$encoded');
    final obj = res.object('job');
    if (obj == null) {
      throw const NasApiException('未返回有效的分析任务信息');
    }
    return RemoteAnalysisJob.fromJson(obj);
  }

  Future<RemoteAnalysisJob> createAgentJob(Json payload) async {
    final res = await postJson('/api/v1/agent/jobs', payload);
    final obj = res.object('job');
    if (obj == null) {
      throw const NasApiException('创建分析任务失败');
    }
    return RemoteAnalysisJob.fromJson(obj);
  }

  Future<RemoteAnalysisJob> cancelAgentJob(String jobId) async {
    final encoded = Uri.encodeComponent(jobId);
    final res = await postJson('/api/v1/agent/jobs/$encoded/cancel', const {});
    final obj = res.object('job');
    if (obj == null) {
      throw const NasApiException('取消分析任务失败');
    }
    return RemoteAnalysisJob.fromJson(obj);
  }

  Future<RemoteAnalysisJob> retryAgentJob(
    String jobId, {
    Json? overrides,
  }) async {
    final encoded = Uri.encodeComponent(jobId);
    final res = await postJson(
      '/api/v1/agent/jobs/$encoded/retry',
      overrides ?? const {},
    );
    final obj = res.object('job');
    if (obj == null) {
      throw const NasApiException('重试分析任务失败');
    }
    return RemoteAnalysisJob.fromJson(obj);
  }

  Future<void> deleteAgentJob(String jobId) async {
    final encoded = Uri.encodeComponent(jobId);
    await deleteJson('/api/v1/agent/jobs/$encoded');
  }

  Future<int> clearFinishedAgentJobs({String status = ''}) async {
    final res = await deleteJson(
      '/api/v1/agent/jobs',
      query: status.trim().isEmpty ? null : {'status': status.trim()},
    );
    return res.integer('deleted', 0);
  }

  void close() {
    _http.close(force: true);
  }
}

class _SingleDigestSink implements Sink<Digest> {
  late Digest digest;

  @override
  void add(Digest data) => digest = data;

  @override
  void close() {}
}
