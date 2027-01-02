import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../app/version.dart';
import '../model/model.dart';
import '../state/backup.dart' show backupOf;
import '../state/library.dart' show Library;
import '../state/notebook.dart' show Notebook;
import 'citation.dart' show bibtexFile;
import 'importer.dart' show newId;
import 'local_backend.dart';
import 'nas_http.dart' show defaultDeviceActorName;
import 'pdf_extractor.dart';
import 'pdf_source.dart';
import 'settings.dart';
import 'store.dart';

final _safeIdRe = RegExp(r'^[A-Za-z0-9._-]{1,120}$');
final _safeMemoTokenRe = RegExp(r'^[A-Za-z0-9._-]{1,160}$');
final _rangeRe = RegExp(r'^bytes=(\d*)-(\d*)$');
const int _maxUploadBytes = 512 * 1024 * 1024;
const int _maxRetainedEvents = 2000;
const String _lanCookieName = 'pb_lan_token';

/// Generates a cryptographically strong bearer token (`pbs_<48-hex>`) for the
/// built-in desktop LAN sync & browser download server.
String generateLanHostToken() {
  final rnd = math.Random.secure();
  final bytes = List<int>.generate(24, (_) => rnd.nextInt(256));
  final buf = StringBuffer('pbs_');
  for (final b in bytes) {
    buf.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Discovers usable LAN IPv4 addresses on this computer, ordering physical
/// Wi-Fi / Ethernet RFC1918 subnets ahead of virtual/tunnel adapters (such as
/// VirtualBox `.56.1`, WSL/Hyper-V, Docker, or Clash/Mihomo TUN `198.18.*`).
Future<List<String>> discoverLanIpv4Addresses() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    final scored = <({String ip, int score})>[];
    final seen = <String>{};
    for (final iface in interfaces) {
      final nameLower = iface.name.toLowerCase();
      final isVirtualIface =
          nameLower.contains('virtual') ||
          nameLower.contains('vbox') ||
          nameLower.contains('vmware') ||
          nameLower.contains('vethernet') ||
          nameLower.contains('wsl') ||
          nameLower.contains('docker') ||
          nameLower.contains('hyper-v') ||
          nameLower.contains('mihomo') ||
          nameLower.contains('clash') ||
          nameLower.contains('tun') ||
          nameLower.contains('tap') ||
          nameLower.contains('loopback') ||
          nameLower.contains('bluetooth') ||
          nameLower.contains('蓝牙');
      final isPreferredWifiOrEth =
          !isVirtualIface &&
          (nameLower.contains('wlan') ||
              nameLower.contains('wi-fi') ||
              nameLower.contains('wifi') ||
              nameLower.startsWith('en') ||
              nameLower.startsWith('eth') ||
              nameLower.contains('以太网'));

      for (final addr in iface.addresses) {
        final ip = addr.address.trim();
        if (ip.isEmpty || !seen.add(ip)) continue;
        final parts = ip.split('.');
        if (parts.length != 4) continue;
        final o0 = int.tryParse(parts[0]) ?? -1;
        final o1 = int.tryParse(parts[1]) ?? -1;
        final o2 = int.tryParse(parts[2]) ?? -1;
        final o3 = int.tryParse(parts[3]) ?? -1;
        if (o0 <= 0 || o0 == 127) continue;
        // Skip link-local APIPA (169.254.x.x) & Clash/Mihomo benchmark TUN (198.18-19.x.x)
        if (o0 == 169 && o1 == 254) continue;
        if (o0 == 198 && (o1 == 18 || o1 == 19)) continue;

        var score = 0;
        if (o0 == 192 && o1 == 168) {
          // VirtualBox Host-Only default is 192.168.56.1
          score = (o2 == 56 && o3 == 1) ? 25 : 100;
        } else if (o0 == 10) {
          score = 90;
        } else if (o0 == 172 && o1 >= 16 && o1 <= 31) {
          score = 75;
        } else if (o0 == 100 && o1 >= 64 && o1 <= 127) {
          // Tailscale / CGNAT mesh IP: keep available after direct LAN Wi-Fi!
          score = 40;
        } else {
          score = 30;
        }
        if (isPreferredWifiOrEth) score += 20;
        if (isVirtualIface) score -= 50;
        scored.add((ip: ip, score: score));
      }
    }
    scored.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.ip.compareTo(b.ip);
    });
    return [for (final s in scored) s.ip];
  } on Object {
    return const [];
  }
}

@immutable
class LanHostStatus {
  const LanHostStatus({
    this.running = false,
    this.port = 7424,
    this.lanIps = const [],
    this.connectedClients = 0,
    this.error = '',
  });

  final bool running;
  final int port;
  final List<String> lanIps;
  final int connectedClients;
  final String error;

  String get primaryHost => lanIps.isNotEmpty ? lanIps.first : '127.0.0.1';

  String get primaryBaseUrl => 'http://$primaryHost:$port';

  List<String> get allBaseUrls => lanIps.isEmpty
      ? ['http://127.0.0.1:$port']
      : [for (final ip in lanIps) 'http://$ip:$port'];

  String portalUrlWithToken(String token) =>
      '$primaryBaseUrl/?token=${Uri.encodeQueryComponent(token.trim())}';

  String connectionCodeFor(String token) => jsonEncode({
    'kind': 'paperbase-nas-connect',
    'publicUrl': '',
    'lanUrl': primaryBaseUrl,
    'token': token.trim(),
  });
}

class _LanAuthLimiter {
  final Map<String, List<int>> _failures = {};
  static const int maxFailures = 10;
  static const int windowMs = 300 * 1000;

  bool isBlocked(String ip) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final entries = _failures[ip];
    if (entries == null) return false;
    entries.removeWhere((t) => now - t >= windowMs);
    if (entries.isEmpty) {
      _failures.remove(ip);
      return false;
    }
    return entries.length >= maxFailures;
  }

  void recordFailure(String ip) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final list = _failures.putIfAbsent(ip, () => []);
    list.removeWhere((t) => now - t >= windowMs);
    list.add(now);
  }

  void clear(String ip) => _failures.remove(ip);
}

class _MemoRevEntry {
  _MemoRevEntry({
    required this.id,
    required this.revision,
    required this.seq,
    required this.data,
  });

  final String id;
  String revision;
  int seq;
  Json? data;

  Json toJson() => {
    'id': id,
    'revision': revision,
    'seq': seq,
    'data': data,
  };

  factory _MemoRevEntry.fromJson(Json j) => _MemoRevEntry(
    id: j.str('id'),
    revision: j.str('revision'),
    seq: j.integer('seq'),
    data: j.object('data'),
  );
}

/// Built-in Desktop LAN HTTP/1.1 Sync & Browser Download Server.
///
/// Implements the complete PaperBase `/api/v1/*` bidirectional sync & RFC 9110
/// `206 Partial Content` PDF streaming protocol directly against the desktop's
/// local `LibraryStore`, plus a responsive mobile browser download portal (`/`)
/// so phones, tablets, e-readers, and secondary computers can sync or download
/// papers over Wi-Fi without requiring a separate NAS device.
class PaperLanSyncServer {
  PaperLanSyncServer({
    required this.store,
    required this.readSettings,
    required this.readLibrary,
    required this.readQaRecords,
    required this.readHistory,
    required this.readNotebook,
    required this.readBackend,
    required this.applyLibraryUpdate,
    required this.applyQaUpsertsAndDeletes,
    required this.recordHistoryEntry,
    required this.applyNotebookPeerEntry,
    this.onStatus,
    this.bindAddress,
  });

  final LibraryStore store;
  final AppSettings Function() readSettings;
  final Library Function() readLibrary;
  final List<PaperQaRecord> Function() readQaRecords;
  final List<PaperHistoryEntry> Function() readHistory;
  final Notebook Function() readNotebook;
  final LocalBackend Function() readBackend;
  final void Function(Library Function(Library current) transform)
  applyLibraryUpdate;
  final void Function(List<PaperQaRecord> upserts, List<String> deletedIds)
  applyQaUpsertsAndDeletes;
  final void Function(PaperHistoryEntry entry) recordHistoryEntry;
  final void Function(String id, String revision, Memo? incoming)
  applyNotebookPeerEntry;
  final ValueChanged<LanHostStatus>? onStatus;
  final InternetAddress? bindAddress;

  HttpServer? _server;
  int? _boundPort;
  String _activeToken = '';
  List<String> _lanIps = const [];
  Future<void> _lifecycle = Future.value();
  bool _applyingPeerMutation = false;

  final _limiter = _LanAuthLimiter();
  final Set<StreamController<String>> _sseClients = {};
  Timer? _sseKeepaliveTimer;

  // Monotonic sequence & compact delta ring buffer persisted under index/
  int _seq = 1;
  int _minRetainedSeq = 1;
  final List<PaperHistoryEntry> _events = [];
  final Set<String> _deletedPapers = {};
  final Set<String> _deletedCollections = {};
  final Set<String> _deletedHighlights = {};
  final Set<String> _deletedReviews = {};
  final Set<String> _deletedQa = {};
  final Map<String, _MemoRevEntry> _memoTable = {};
  final Map<String, ({int size, int mtimeMs, String sha256})> _digestCache = {};

  bool get isRunning => _server != null;
  int get boundPort => _boundPort ?? readSettings().lanHostPort;
  bool get isApplyingPeerMutation => _applyingPeerMutation;

  Future<void> sync({
    required bool enabled,
    required int port,
    required String token,
  }) => _lifecycle = _lifecycle.then((_) async {
    final cleanToken = token.trim();
    if (!enabled || cleanToken.isEmpty) {
      await _closeServer();
      onStatus?.call(LanHostStatus(port: port));
      return;
    }
    _activeToken = cleanToken;
    if (_server != null && _boundPort == port) {
      _lanIps = await discoverLanIpv4Addresses();
      _emitStatus();
      return;
    }
    await _closeServer();
    await _loadPersistedHostState();
    _seedNotebookFromLocal();
    try {
      final server = await HttpServer.bind(
        bindAddress ?? InternetAddress.anyIPv4,
        port,
      );
      _server = server;
      _boundPort = server.port;
      _lanIps = await discoverLanIpv4Addresses();
      _sseKeepaliveTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        _broadcastRawSse(': keepalive\n\n');
      });
      server.listen(
        (req) => unawaited(_handleRequest(req)),
        onError: (_) {},
      );
      _emitStatus();
    } on SocketException catch (e) {
      final msg = e.osError?.message ?? e.message;
      onStatus?.call(
        LanHostStatus(
          port: port,
          lanIps: await discoverLanIpv4Addresses(),
          error: '局域网端口 $port 无法开启（$msg），可换一个端口',
        ),
      );
    }
  });

  Future<void> stop() => sync(enabled: false, port: boundPort, token: '');

  Future<void> refreshLanAddresses() async {
    if (_server == null) return;
    _lanIps = await discoverLanIpv4Addresses();
    _emitStatus();
  }

  Future<void> _closeServer() async {
    _sseKeepaliveTimer?.cancel();
    _sseKeepaliveTimer = null;
    for (final c in _sseClients.toList()) {
      await c.close();
    }
    _sseClients.clear();
    final srv = _server;
    _server = null;
    _boundPort = null;
    if (srv != null) {
      await srv.close(force: true);
    }
  }

  void _emitStatus() {
    if (_server == null) return;
    onStatus?.call(
      LanHostStatus(
        running: true,
        port: _server!.port,
        lanIps: _lanIps,
        connectedClients: _sseClients.length,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // State Persistence & Local Desktop Diff Recording
  // ---------------------------------------------------------------------------

  Future<void> _loadPersistedHostState() async {
    final saved = await store.read('index/lan_host_state');
    if (saved == null) {
      _seq = 1;
      _minRetainedSeq = 1;
      return;
    }
    _seq = math.max(1, saved.integer('seq', 1));
    _minRetainedSeq = math.max(1, saved.integer('minRetainedSeq', 1));
    _events
      ..clear()
      ..addAll(saved.list('events', PaperHistoryEntry.fromJson));
    _deletedPapers
      ..clear()
      ..addAll(saved.strings('deletedPapers'));
    _deletedCollections
      ..clear()
      ..addAll(saved.strings('deletedCollections'));
    _deletedHighlights
      ..clear()
      ..addAll(saved.strings('deletedHighlights'));
    _deletedReviews
      ..clear()
      ..addAll(saved.strings('deletedReviews'));
    _deletedQa
      ..clear()
      ..addAll(saved.strings('deletedQa'));
    _memoTable.clear();
    for (final row in saved.list('memos', _MemoRevEntry.fromJson)) {
      if (row.id.isNotEmpty) {
        _memoTable[row.id] = row;
      }
    }
  }

  void _persistHostState() {
    store.write(
      'index/lan_host_state',
      () => {
        'seq': _seq,
        'minRetainedSeq': _minRetainedSeq,
        'events': [for (final e in _events) e.toJson()],
        'deletedPapers': _deletedPapers.toList(),
        'deletedCollections': _deletedCollections.toList(),
        'deletedHighlights': _deletedHighlights.toList(),
        'deletedReviews': _deletedReviews.toList(),
        'deletedQa': _deletedQa.toList(),
        'memos': [for (final m in _memoTable.values) m.toJson()],
      },
    );
  }

  void _seedNotebookFromLocal() {
    final nb = readNotebook();
    var touched = false;
    for (final entry in nb.notes.entries) {
      final existing = _memoTable[entry.key];
      final json = entry.value.toJson();
      if (existing == null) {
        final rev = nb.pending[entry.key] ?? nb.accepted[entry.key] ?? newId('rev');
        _seq++;
        _memoTable[entry.key] = _MemoRevEntry(
          id: entry.key,
          revision: rev,
          seq: _seq,
          data: json,
        );
        touched = true;
      } else if (!const DeepCollectionEquality().equals(existing.data, json)) {
        final rev = nb.pending[entry.key] ?? newId('rev');
        _seq++;
        existing
          ..revision = rev
          ..seq = _seq
          ..data = json;
        touched = true;
      }
    }
    if (touched) {
      _persistHostState();
    }
  }

  int _recordEvent({
    required String paperId,
    required String entityType,
    required String entityId,
    required String action,
    required String summary,
    required String actor,
    bool broadcast = true,
  }) {
    _seq++;
    final entry = PaperHistoryEntry(
      seq: _seq,
      paperId: paperId,
      entityType: entityType,
      entityId: entityId,
      action: action,
      summary: summary,
      actor: actor,
      createdAt: DateTime.now(),
    );
    _events.add(entry);
    if (_events.length > _maxRetainedEvents) {
      final overflow = _events.length - _maxRetainedEvents;
      _events.removeRange(0, overflow);
      _minRetainedSeq = _events.first.seq;
    }
    if (entityType != 'memo') {
      recordHistoryEntry(entry);
    }
    _persistHostState();
    if (broadcast) {
      _broadcastSseEvent('change', {'seq': _seq});
    }
    return _seq;
  }

  /// Called by `LanHostNotifier` whenever the desktop user modifies local
  /// papers, collections, highlights, reviews, Q&A, notebook memos, or knowledge.
  void notifyLocalLibraryDiff(Library? prev, Library next) {
    if (_applyingPeerMutation || prev == null) return;
    final actor = defaultDeviceActorName(readSettings());
    var changed = false;

    for (final entry in next.papers.entries) {
      final paper = entry.value;
      if (paper.demo) continue;
      final old = prev.papers[entry.key];
      if (identical(old, paper)) continue;
      if (old == null ||
          !const DeepCollectionEquality().equals(old.toJson(), paper.toJson())) {
        _deletedPapers.remove(paper.id);
        _recordEvent(
          paperId: paper.id,
          entityType: 'paper',
          entityId: paper.id,
          action: old == null ? 'create' : 'update',
          summary: old == null ? '新增文献《${_clip(paper.title, 36)}》' : '更新文献记录',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }
    for (final oldEntry in prev.papers.entries) {
      if (!oldEntry.value.demo && !next.papers.containsKey(oldEntry.key)) {
        _deletedPapers.add(oldEntry.key);
        _recordEvent(
          paperId: oldEntry.key,
          entityType: 'paper',
          entityId: oldEntry.key,
          action: 'delete',
          summary: '删除文献 ${oldEntry.key}',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }

    final prevCols = {
      for (final c in prev.collections)
        if (!c.demo) c.id: c,
    };
    final nextCols = {
      for (final c in next.collections)
        if (!c.demo) c.id: c,
    };
    for (final e in nextCols.entries) {
      final old = prevCols[e.key];
      if (old == null ||
          old.name != e.value.name ||
          old.color != e.value.color ||
          old.note != e.value.note) {
        _deletedCollections.remove(e.key);
        _recordEvent(
          paperId: '',
          entityType: 'collection',
          entityId: e.key,
          action: 'update',
          summary: '更新合集「${e.value.name}」',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }
    for (final cid in prevCols.keys) {
      if (!nextCols.containsKey(cid)) {
        _deletedCollections.add(cid);
        _recordEvent(
          paperId: '',
          entityType: 'collection',
          entityId: cid,
          action: 'delete',
          summary: '删除合集 $cid',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }

    final prevHl = {
      for (final h in prev.highlights)
        if (!h.demo) h.id: h,
    };
    final nextHl = {
      for (final h in next.highlights)
        if (!h.demo) h.id: h,
    };
    for (final e in nextHl.entries) {
      final old = prevHl[e.key];
      if (old == null ||
          old.page != e.value.page ||
          old.quote != e.value.quote ||
          old.note != e.value.note ||
          old.color != e.value.color ||
          old.at != e.value.at) {
        _deletedHighlights.remove(e.key);
        _recordEvent(
          paperId: e.value.paperId,
          entityType: 'highlight',
          entityId: e.key,
          action: 'update',
          summary: '更新第 ${e.value.page} 页批注',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }
    for (final hid in prevHl.keys) {
      if (!nextHl.containsKey(hid)) {
        _deletedHighlights.add(hid);
        _recordEvent(
          paperId: prevHl[hid]?.paperId ?? '',
          entityType: 'highlight',
          entityId: hid,
          action: 'delete',
          summary: '删除批注',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }

    final prevRev = {
      for (final r in prev.reviews)
        if (!r.demo) r.id: r,
    };
    final nextRev = {
      for (final r in next.reviews)
        if (!r.demo) r.id: r,
    };
    for (final e in nextRev.entries) {
      final old = prevRev[e.key];
      if (old == null ||
          !const DeepCollectionEquality().equals(old.toJson(), e.value.toJson())) {
        _deletedReviews.remove(e.key);
        _recordEvent(
          paperId: e.value.manuscriptId,
          entityType: 'review',
          entityId: e.key,
          action: 'update',
          summary: '更新审阅报告',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }
    for (final rid in prevRev.keys) {
      if (!nextRev.containsKey(rid)) {
        _deletedReviews.add(rid);
        _recordEvent(
          paperId: prevRev[rid]?.manuscriptId ?? '',
          entityType: 'review',
          entityId: rid,
          action: 'delete',
          summary: '删除审阅报告',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }

    if (changed) {
      _broadcastSseEvent('change', {'seq': _seq});
    }
  }

  void notifyLocalQaDiff(List<PaperQaRecord>? prev, List<PaperQaRecord> next) {
    if (_applyingPeerMutation || prev == null) return;
    final actor = defaultDeviceActorName(readSettings());
    final prevMap = {for (final r in prev) r.id: r};
    final nextMap = {for (final r in next) r.id: r};
    var changed = false;
    for (final e in nextMap.entries) {
      final old = prevMap[e.key];
      if (old == null || old.answer != e.value.answer || old.question != e.value.question) {
        _deletedQa.remove(e.key);
        _recordEvent(
          paperId: e.value.paperId,
          entityType: 'qa',
          entityId: e.key,
          action: 'ask',
          summary: '问答：${_clip(e.value.question, 36)}',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }
    for (final qid in prevMap.keys) {
      if (!nextMap.containsKey(qid)) {
        _deletedQa.add(qid);
        _recordEvent(
          paperId: prevMap[qid]?.paperId ?? '',
          entityType: 'qa',
          entityId: qid,
          action: 'delete',
          summary: '删除问答',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    }
    if (changed) {
      _broadcastSseEvent('change', {'seq': _seq});
    }
  }

  void notifyLocalNotebookDiff(Notebook? prev, Notebook next) {
    if (_applyingPeerMutation) return;
    final actor = defaultDeviceActorName(readSettings());
    var changed = false;
    for (final e in next.notes.entries) {
      final json = e.value.toJson();
      final cur = _memoTable[e.key];
      if (cur == null || !const DeepCollectionEquality().equals(cur.data, json)) {
        final rev = next.pending[e.key] ?? newId('rev');
        final s = _recordEvent(
          paperId: '',
          entityType: 'memo',
          entityId: e.key,
          action: 'update',
          summary: '更新随记',
          actor: actor,
          broadcast: false,
        );
        _memoTable[e.key] = _MemoRevEntry(
          id: e.key,
          revision: rev,
          seq: s,
          data: json,
        );
        changed = true;
      }
    }
    for (final id in _memoTable.keys.toList()) {
      final cur = _memoTable[id]!;
      if (cur.data != null && !next.notes.containsKey(id)) {
        final rev = next.pending[id] ?? newId('rev');
        final s = _recordEvent(
          paperId: '',
          entityType: 'memo',
          entityId: id,
          action: 'delete',
          summary: '删除随记',
          actor: actor,
          broadcast: false,
        );
        cur
          ..revision = rev
          ..seq = s
          ..data = null;
        changed = true;
      }
    }
    if (changed) {
      _persistHostState();
      _broadcastSseEvent('change', {'seq': _seq});
    }
  }

  void notifyLocalKnowledgeChanged() {
    if (_applyingPeerMutation) return;
    _recordEvent(
      paperId: '',
      entityType: 'knowledge',
      entityId: 'knowledge',
      action: 'update',
      summary: '更新本地知识图谱',
      actor: defaultDeviceActorName(readSettings()),
    );
  }

  // ---------------------------------------------------------------------------
  // HTTP Routing & Auth
  // ---------------------------------------------------------------------------

  static bool _constantTimeEquals(String a, String b) {
    final ab = utf8.encode(a);
    final bb = utf8.encode(b);
    var diff = ab.length ^ bb.length;
    final len = math.min(ab.length, bb.length);
    for (var i = 0; i < len; i++) {
      diff |= ab[i] ^ bb[i];
    }
    return diff == 0 && ab.isNotEmpty;
  }

  void _addCommonHeaders(HttpResponse resp) {
    resp.headers
      ..set('X-PaperBase-Protocol', '1')
      ..set('Access-Control-Allow-Origin', '*')
      ..set(
        'Access-Control-Allow-Headers',
        'Authorization, Content-Type, Range, If-None-Match, If-Range, X-PaperBase-Device, X-Expected-Sha256',
      )
      ..set('Access-Control-Allow-Methods', 'GET, HEAD, POST, PUT, DELETE, OPTIONS')
      ..set(
        'Access-Control-Expose-Headers',
        'ETag, Content-Length, Content-Range, Accept-Ranges, X-PaperBase-Protocol, X-PaperBase-Sha256',
      );
  }

  Future<void> _sendJson(
    HttpRequest req,
    int status,
    Object data, {
    Map<String, String>? extraHeaders,
  }) async {
    final body = utf8.encode(jsonEncode(data));
    final resp = req.response..statusCode = status;
    _addCommonHeaders(resp);
    resp.headers
      ..contentType = ContentType.json
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..contentLength = body.length;
    extraHeaders?.forEach(resp.headers.set);
    if (req.method != 'HEAD') {
      resp.add(body);
    }
    await resp.close();
  }

  Future<void> _sendHtml(
    HttpRequest req,
    int status,
    String html, {
    List<Cookie>? cookies,
  }) async {
    final body = utf8.encode(html);
    final resp = req.response..statusCode = status;
    _addCommonHeaders(resp);
    if (cookies != null) {
      resp.cookies.addAll(cookies);
    }
    resp.headers
      ..contentType = ContentType.html
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..contentLength = body.length;
    if (req.method != 'HEAD') {
      resp.add(body);
    }
    await resp.close();
  }

  String _clientIp(HttpRequest req) =>
      req.connectionInfo?.remoteAddress.address ?? 'unknown';

  String _deviceActor(HttpRequest req) {
    final raw = req.headers.value('X-PaperBase-Device')?.trim() ?? '';
    if (raw.isEmpty) return 'LAN-Device';
    try {
      final dec = Uri.decodeComponent(raw);
      return dec.length > 48 ? dec.substring(0, 48) : (dec.isEmpty ? 'LAN-Device' : dec);
    } on Object {
      return raw.length > 48 ? raw.substring(0, 48) : raw;
    }
  }

  String _extractBearerToken(HttpRequest req) {
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (auth.toLowerCase().startsWith('bearer ')) {
      return auth.substring(7).trim();
    }
    return '';
  }

  String _extractCookieToken(HttpRequest req) {
    for (final c in req.cookies) {
      if (c.name == _lanCookieName) {
        return c.value.trim();
      }
    }
    return '';
  }

  Future<bool> _checkApiAuth(HttpRequest req) async {
    final ip = _clientIp(req);
    if (_limiter.isBlocked(ip)) {
      await _sendJson(req, HttpStatus.tooManyRequests, {
        'ok': false,
        'error': '鉴权失败次数过多，请 5 分钟后再试',
      });
      return false;
    }
    final tok = _extractBearerToken(req);
    if (!_constantTimeEquals(tok, _activeToken)) {
      _limiter.recordFailure(ip);
      await _sendJson(
        req,
        HttpStatus.unauthorized,
        {'ok': false, 'error': '需要有效的局域网同步令牌 (Bearer Token)'},
        extraHeaders: {
          HttpHeaders.wwwAuthenticateHeader: 'Bearer realm="PaperBase-LAN"',
        },
      );
      return false;
    }
    _limiter.clear(ip);
    return true;
  }

  bool _hasPortalAuth(HttpRequest req) {
    final ip = _clientIp(req);
    if (_limiter.isBlocked(ip)) return false;
    final bearer = _extractBearerToken(req);
    if (bearer.isNotEmpty && _constantTimeEquals(bearer, _activeToken)) {
      _limiter.clear(ip);
      return true;
    }
    final cookieTok = _extractCookieToken(req);
    if (cookieTok.isNotEmpty && _constantTimeEquals(cookieTok, _activeToken)) {
      _limiter.clear(ip);
      return true;
    }
    return false;
  }

  Cookie _makeAuthCookie(String token) => Cookie(_lanCookieName, token)
    ..httpOnly = true
    ..path = '/'
    ..sameSite = SameSite.lax;

  Future<Uint8List?> _readBodyBytes(HttpRequest req, int maxBytes) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in req) {
      total += chunk.length;
      if (total > maxBytes) {
        await _sendJson(req, HttpStatus.requestEntityTooLarge, {
          'ok': false,
          'error': '请求体超出限制',
        });
        return null;
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<Json?> _readJsonBody(HttpRequest req, {int maxBytes = 16 * 1024 * 1024}) async {
    final raw = await _readBodyBytes(req, maxBytes);
    if (raw == null) return null;
    try {
      final parsed = raw.isEmpty
          ? const <String, dynamic>{}
          : jsonDecode(utf8.decode(raw));
      if (parsed is Map) {
        return parsed.cast<String, dynamic>();
      }
      await _sendJson(req, HttpStatus.badRequest, {
        'ok': false,
        'error': 'JSON 顶层必须是对象',
      });
      return null;
    } on Object catch (e) {
      await _sendJson(req, HttpStatus.badRequest, {
        'ok': false,
        'error': '无效的 JSON 请求体: $e',
      });
      return null;
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      if (req.method == 'OPTIONS') {
        final resp = req.response..statusCode = HttpStatus.noContent;
        _addCommonHeaders(resp);
        resp.headers
          ..set(HttpHeaders.allowHeader, 'GET, HEAD, POST, PUT, DELETE, OPTIONS')
          ..contentLength = 0;
        await resp.close();
        return;
      }

      var path = req.uri.path;
      if (path.length > 1 && path.endsWith('/')) {
        path = path.substring(0, path.length - 1);
      }

      // 1. Public health probe for NasHttpClient LAN auto-discovery
      if ((req.method == 'GET' || req.method == 'HEAD') &&
          path == '/api/v1/ping') {
        await _sendJson(req, HttpStatus.ok, {
          'ok': true,
          'service': 'paperbase-lan-host',
          'version': kCurrentAppVersion,
          'protocol': 1,
        });
        return;
      }

      // 2. Mobile Browser LAN Download Portal (/, /login, /download/*)
      if (!path.startsWith('/api/') && path != '/mcp') {
        await _handleBrowserPortal(req, path);
        return;
      }

      // 3. Strict Bearer Token Auth for all /api/v1/* endpoints
      if (!await _checkApiAuth(req)) {
        return;
      }

      if (req.method == 'GET' || req.method == 'HEAD') {
        await _handleApiGetOrHead(req, path);
      } else if (req.method == 'POST') {
        await _handleApiPost(req, path);
      } else if (req.method == 'PUT') {
        await _handleApiPut(req, path);
      } else if (req.method == 'DELETE') {
        await _sendJson(req, HttpStatus.ok, {'ok': true, 'deleted': 0});
      } else {
        await _sendJson(req, HttpStatus.methodNotAllowed, {
          'ok': false,
          'error': '不支持的 HTTP 方法',
        });
      }
    } on Object {
      try {
        await req.response.close();
      } on Object {
        // Client already disconnected.
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Browser LAN Download Portal (Phone / Tablet / E-Reader without App)
  // ---------------------------------------------------------------------------

  Future<void> _handleBrowserPortal(HttpRequest req, String path) async {
    final ip = _clientIp(req);
    if (_limiter.isBlocked(ip)) {
      await _sendHtml(
        req,
        HttpStatus.tooManyRequests,
        _renderLoginHtml(error: '令牌尝试次数过多，请 5 分钟后再试'),
      );
      return;
    }

    if (path == '/login' && req.method == 'POST') {
      final raw = await _readBodyBytes(req, 16 * 1024);
      if (raw == null) return;
      final form = Uri.splitQueryString(utf8.decode(raw, allowMalformed: true));
      final submitted = (form['token'] ?? '').trim();
      if (_constantTimeEquals(submitted, _activeToken)) {
        _limiter.clear(ip);
        final resp = req.response..statusCode = HttpStatus.found;
        resp.cookies.add(_makeAuthCookie(_activeToken));
        resp.headers.set(HttpHeaders.locationHeader, '/');
        await resp.close();
      } else {
        _limiter.recordFailure(ip);
        await _sendHtml(
          req,
          HttpStatus.unauthorized,
          _renderLoginHtml(error: '访问令牌不正确，请从电脑端复制完整的局域网下载链接或令牌'),
        );
      }
      return;
    }

    // One-click pairing link: `http://<LAN-IP>:<port>/?token=pbs_...`
    final queryToken = (req.uri.queryParameters['token'] ?? '').trim();
    if (queryToken.isNotEmpty) {
      if (_constantTimeEquals(queryToken, _activeToken)) {
        _limiter.clear(ip);
        final cleanParams = Map<String, String>.from(req.uri.queryParameters)
          ..remove('token');
        final target = Uri(
          path: path.isEmpty ? '/' : path,
          queryParameters: cleanParams.isEmpty ? null : cleanParams,
        ).toString();
        final resp = req.response..statusCode = HttpStatus.found;
        resp.cookies.add(_makeAuthCookie(_activeToken));
        resp.headers.set(HttpHeaders.locationHeader, target);
        await resp.close();
        return;
      } else {
        _limiter.recordFailure(ip);
        await _sendHtml(
          req,
          HttpStatus.unauthorized,
          _renderLoginHtml(error: '链接中的访问令牌已失效或不匹配'),
        );
        return;
      }
    }

    if (!_hasPortalAuth(req)) {
      if (path == '/' || path.isEmpty) {
        await _sendHtml(req, HttpStatus.unauthorized, _renderLoginHtml());
      } else {
        await _sendJson(req, HttpStatus.unauthorized, {
          'ok': false,
          'error': '未授权访问，请先通过带令牌的局域网链接打开网页',
        });
      }
      return;
    }

    if (path == '/' || path.isEmpty) {
      await _sendHtml(req, HttpStatus.ok, _renderPortalHtml());
      return;
    }

    if (path == '/download/backup.json') {
      final lib = _nonDemoLibrary();
      final nb = readNotebook();
      final text = backupOf(lib, readSettings(), memos: nb.notes.values);
      final bytes = utf8.encode(text);
      final resp = req.response..statusCode = HttpStatus.ok;
      _addCommonHeaders(resp);
      resp.headers
        ..contentType = ContentType.json
        ..set(
          'Content-Disposition',
          'attachment; filename="PaperBase-backup.json"',
        )
        ..contentLength = bytes.length;
      if (req.method != 'HEAD') resp.add(bytes);
      await resp.close();
      return;
    }

    if (path == '/download/library.bib') {
      final works = [
        for (final pItem in readLibrary().works)
          if (!pItem.demo) pItem,
      ];
      final bytes = utf8.encode(bibtexFile(works));
      final resp = req.response..statusCode = HttpStatus.ok;
      _addCommonHeaders(resp);
      resp.headers
        ..contentType = ContentType('application', 'x-bibtex', charset: 'utf-8')
        ..set(
          'Content-Disposition',
          'attachment; filename="PaperBase-library.bib"',
        )
        ..contentLength = bytes.length;
      if (req.method != 'HEAD') resp.add(bytes);
      await resp.close();
      return;
    }

    final pdfMatch = RegExp(r'^/download/pdf/([^/]+?)(?:\.pdf)?$').firstMatch(path);
    if (pdfMatch != null) {
      final paperId = Uri.decodeComponent(pdfMatch.group(1)!);
      if (!_safeIdRe.hasMatch(paperId)) {
        await _sendJson(req, HttpStatus.badRequest, {'ok': false, 'error': '无效的文献 ID'});
        return;
      }
      final paper = readLibrary().papers[paperId];
      if (paper == null || paper.demo) {
        await _sendJson(req, HttpStatus.notFound, {'ok': false, 'error': '未找到该文献'});
        return;
      }
      final inline = req.uri.queryParameters['inline'] == '1';
      await _streamLocalPdf(
        req,
        paper,
        force: false,
        downloadDisposition: inline ? 'inline' : 'attachment',
      );
      return;
    }

    await _sendJson(req, HttpStatus.notFound, {'ok': false, 'error': '未知页面: $path'});
  }

  // ---------------------------------------------------------------------------
  // /api/v1/* Handlers
  // ---------------------------------------------------------------------------

  Library _nonDemoLibrary() {
    final cur = readLibrary();
    return Library(
      papers: {
        for (final e in cur.papers.entries)
          if (!e.value.demo) e.key: _hydratedPaper(e.value),
      },
      collections: [
        for (final c in cur.collections)
          if (!c.demo) c,
      ],
      highlights: [
        for (final h in cur.highlights)
          if (!h.demo) h,
      ],
      reviews: [
        for (final r in cur.reviews)
          if (!r.demo) r,
      ],
    );
  }

  File? _localPdfFileOf(Paper paper) {
    if (!paper.hasFile || paper.file.startsWith('asset:')) return null;
    final path = pdfPathOf(paper, store);
    if (path == null) return null;
    final f = File(path);
    return f.existsSync() ? f : null;
  }

  ({int bytes, String sha256})? _inspectPdfDigestSync(Paper paper) {
    final f = _localPdfFileOf(paper);
    if (f == null) return null;
    final stat = f.statSync();
    final size = stat.size;
    final mtime = stat.modified.millisecondsSinceEpoch;
    if (paper.digest.isNotEmpty && paper.bytes == size) {
      _digestCache[f.path] = (size: size, mtimeMs: mtime, sha256: paper.digest);
      return (bytes: size, sha256: paper.digest);
    }
    final cached = _digestCache[f.path];
    if (cached != null && cached.size == size && cached.mtimeMs == mtime) {
      return (bytes: size, sha256: cached.sha256);
    }
    final bytes = f.readAsBytesSync();
    final digest = sha256.convert(bytes).toString();
    _digestCache[f.path] = (size: size, mtimeMs: mtime, sha256: digest);
    return (bytes: size, sha256: digest);
  }

  Paper _hydratedPaper(Paper paper) {
    final info = _inspectPdfDigestSync(paper);
    if (info == null) return paper;
    if (paper.bytes == info.bytes && paper.digest == info.sha256) {
      return paper;
    }
    return paper.copyWith(bytes: info.bytes, digest: info.sha256);
  }

  Json _computeStats() {
    final lib = readLibrary();
    final know = readBackend().ownKnowledge;
    var papersCount = 0;
    var pdfsCount = 0;
    var pagesCount = 0;
    for (final pItem in lib.papers.values) {
      if (pItem.demo) continue;
      papersCount++;
      if (_localPdfFileOf(pItem) != null) pdfsCount++;
      if (textCacheFile(store, pItem.id).existsSync()) {
        pagesCount += math.max(1, pItem.pages);
      }
    }
    var nbSeq = 0;
    for (final m in _memoTable.values) {
      if (m.seq > nbSeq) nbSeq = m.seq;
    }
    return {
      'papers': papersCount,
      'pdfs': pdfsCount,
      'pages_indexed': pagesCount,
      'knowledge_items': know.items.length,
      'collections': lib.collections.where((c) => !c.demo).length,
      'highlights': lib.highlights.where((h) => !h.demo).length,
      'qa_records': readQaRecords().length,
      'latest_seq': _seq,
      'notebook_seq': nbSeq,
    };
  }

  Future<void> _handleApiGetOrHead(HttpRequest req, String path) async {
    final qs = req.uri.queryParameters;

    if (path == '/api/v1/overview') {
      await _sendJson(req, HttpStatus.ok, {
        'ok': true,
        'version': kCurrentAppVersion,
        'mode': 'lan-host',
        'stats': _computeStats(),
      });
      return;
    }

    if (path == '/api/v1/stream/bootstrap') {
      await _handleStreamBootstrap(req);
      return;
    }

    if (path == '/api/v1/changes') {
      final since = int.tryParse(qs['since'] ?? '0');
      final limit = int.tryParse(qs['limit'] ?? '300') ?? 300;
      if (since == null || since < 0) {
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': '无效的游标参数',
        });
        return;
      }
      await _sendJson(req, HttpStatus.ok, _changesSince(since, limit: limit));
      return;
    }

    if (path == '/api/v1/events') {
      await _handleSseEvents(req);
      return;
    }

    if (path == '/api/v1/history') {
      final limit = (int.tryParse(qs['limit'] ?? '100') ?? 100).clamp(1, 500);
      final hist = _mergedHistory('', limit: limit);
      await _sendJson(req, HttpStatus.ok, {
        'history': [for (final h in hist) h.toJson()],
      });
      return;
    }

    if (path == '/api/v1/search') {
      final q = (qs['q'] ?? '').trim();
      final paperId = (qs['paper_id'] ?? '').trim();
      final limit = (int.tryParse(qs['limit'] ?? '20') ?? 20).clamp(1, 50);
      await _sendJson(
        req,
        HttpStatus.ok,
        await _searchLocal(q, paperId: paperId, limit: limit),
      );
      return;
    }

    if (path == '/api/v1/agent/config') {
      await _sendJson(req, HttpStatus.ok, {
        'ok': true,
        'config': {
          'defaultModel': 'gpt-6.3-astra',
          'defaultEffort': 'high',
          'activePresetId': 'deep_full',
          'promptTemplate': '',
          'presets': const <Object>[],
          'workers': const <Object>[],
        },
      });
      return;
    }

    if (path == '/api/v1/agent/jobs') {
      await _sendJson(req, HttpStatus.ok, {
        'ok': true,
        'jobs': const <Object>[],
        'workers': const <Object>[],
      });
      return;
    }

    final pm = RegExp(r'^/api/v1/papers/([^/]+)(?:/(.*))?$').firstMatch(path);
    if (pm != null) {
      final paperId = Uri.decodeComponent(pm.group(1)!);
      final sub = pm.group(2) ?? '';
      if (!_safeIdRe.hasMatch(paperId)) {
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': '无效的文献 ID',
        });
        return;
      }
      final rawPaper = readLibrary().papers[paperId];
      final paper = (rawPaper == null || rawPaper.demo)
          ? null
          : _hydratedPaper(rawPaper);

      if (sub.isEmpty || sub == 'dossier') {
        if (paper == null) {
          await _sendJson(req, HttpStatus.notFound, {
            'ok': false,
            'error': '未找到该文献',
          });
          return;
        }
        final know = readBackend().ownKnowledge;
        await _sendJson(req, HttpStatus.ok, {
          'paper': paper.toJson(),
          'knowledge_items': [
            for (final it in know.items)
              if (it.passage.paperId == paperId) it.toJson(),
          ],
          'highlights': [
            for (final h in readLibrary().highlights)
              if (!h.demo && h.paperId == paperId) h.toJson(),
          ],
          'qa_records': [
            for (final q in readQaRecords())
              if (q.paperId == paperId) q.toJson(),
          ],
          'history': [
            for (final h in _mergedHistory(paperId, limit: 100)) h.toJson(),
          ],
        });
        return;
      }

      if (sub == 'pdf') {
        if (paper == null) {
          await _sendJson(req, HttpStatus.notFound, {
            'ok': false,
            'error': '未找到该文献记录',
          });
          return;
        }
        final force = const {'1', 'true', 'yes'}.contains(
          (qs['force'] ?? '0').toLowerCase(),
        );
        await _streamLocalPdf(req, paper, force: force);
        return;
      }

      if (sub == 'history') {
        final limit = (int.tryParse(qs['limit'] ?? '100') ?? 100).clamp(1, 500);
        await _sendJson(req, HttpStatus.ok, {
          'paperId': paperId,
          'history': [
            for (final h in _mergedHistory(paperId, limit: limit)) h.toJson(),
          ],
        });
        return;
      }

      if (sub == 'qa') {
        await _sendJson(req, HttpStatus.ok, {
          'paperId': paperId,
          'records': [
            for (final q in readQaRecords())
              if (q.paperId == paperId) q.toJson(),
          ],
        });
        return;
      }

      if (sub == 'text') {
        if (paper == null) {
          await _sendJson(req, HttpStatus.notFound, {
            'ok': false,
            'error': '未找到该文献',
          });
          return;
        }
        final txtFile = textCacheFile(store, paperId);
        if (!await txtFile.exists()) {
          await readBackend().loadPages(paper);
        }
        if (!await txtFile.exists()) {
          await _sendJson(req, HttpStatus.notFound, {
            'ok': false,
            'error': '未找到该文献全文文本索引',
          });
          return;
        }
        final rawText = await txtFile.readAsString();
        final pages = parsePagesText(rawText);
        await _sendJson(req, HttpStatus.ok, {
          'paper_id': paperId,
          'paperId': paperId,
          'pages': pages.length,
          'text': rawText,
        });
        return;
      }

      final pageMatch = RegExp(r'^pages/(\d+)$').firstMatch(sub);
      if (pageMatch != null) {
        if (paper == null) {
          await _sendJson(req, HttpStatus.notFound, {
            'ok': false,
            'error': '未找到该文献',
          });
          return;
        }
        final pageNum = int.parse(pageMatch.group(1)!);
        final pages = await readBackend().loadPages(paper);
        if (pages == null || pageNum < 1 || pageNum > pages.length) {
          await _sendJson(req, HttpStatus.notFound, {
            'ok': false,
            'error': '未找到该页文本索引',
          });
          return;
        }
        await _sendJson(req, HttpStatus.ok, {
          'paperId': paperId,
          'page': pageNum,
          'text': pages[pageNum - 1],
        });
        return;
      }
    }

    await _sendJson(req, HttpStatus.notFound, {
      'ok': false,
      'error': '未知接口: $path',
    });
  }

  Future<void> _handleStreamBootstrap(HttpRequest req) async {
    final resp = req.response..statusCode = HttpStatus.ok;
    _addCommonHeaders(resp);
    resp.headers
      ..contentType = ContentType('application', 'x-ndjson', charset: 'utf-8')
      ..set(HttpHeaders.cacheControlHeader, 'no-store, no-transform')
      ..set('X-Accel-Buffering', 'no');
    if (req.method == 'HEAD') {
      await resp.close();
      return;
    }

    final snapSeq = _seq;
    final lib = _nonDemoLibrary();
    final qa = readQaRecords();
    final know = readBackend().ownKnowledge;

    void writeLine(Json obj) {
      resp.add(utf8.encode('${jsonEncode(obj)}\n'));
    }

    writeLine({
      'type': 'header',
      'seq': snapSeq,
      'collections': [for (final c in lib.collections) c.toJson()],
    });
    final sortedPapers = lib.papers.values.toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    for (final pItem in sortedPapers) {
      writeLine({'type': 'paper', 'data': pItem.toJson()});
    }
    for (final h in lib.highlights) {
      writeLine({'type': 'highlight', 'data': h.toJson()});
    }
    for (final q in qa) {
      writeLine({'type': 'qa', 'data': q.toJson()});
    }
    for (final r in lib.reviews) {
      writeLine({'type': 'review', 'data': r.toJson()});
    }
    for (final c in know.concepts) {
      writeLine({'type': 'concept', 'data': c.toJson()});
    }
    for (final l in know.links) {
      writeLine({'type': 'link', 'data': l.toJson()});
    }
    for (final cl in know.claims) {
      writeLine({'type': 'claim', 'data': cl.toJson()});
    }
    for (final t in know.ties) {
      writeLine({'type': 'tie', 'data': t.toJson()});
    }
    for (final it in know.items) {
      writeLine({'type': 'item', 'data': it.toJson()});
    }
    writeLine({'type': 'done', 'seq': snapSeq});
    await resp.flush();
    await resp.close();
  }

  Json _changesSince(int sinceSeq, {int limit = 300}) {
    if (sinceSeq >= _seq) {
      return {
        'since': sinceSeq,
        'cursor': _seq,
        'has_more': false,
        'papers': const <Object>[],
        'deleted_papers': const <Object>[],
        'collections': const <Object>[],
        'deleted_collections': const <Object>[],
        'highlights': const <Object>[],
        'deleted_highlights': const <Object>[],
        'qa_records': const <Object>[],
        'deleted_qa_records': const <Object>[],
        'reviews': const <Object>[],
        'deleted_reviews': const <Object>[],
        'knowledge_changed_papers': const <Object>[],
        'knowledge_bundle': null,
        'history': const <Object>[],
      };
    }

    final lib = _nonDemoLibrary();
    final qaMap = {for (final q in readQaRecords()) q.id: q};

    // Client fell behind our ring buffer window: send full coalesced snapshot!
    if (sinceSeq < _minRetainedSeq && _events.isNotEmpty) {
      return {
        'since': sinceSeq,
        'cursor': _seq,
        'has_more': false,
        'papers': [for (final pItem in lib.papers.values) pItem.toJson()],
        'deleted_papers': _deletedPapers
            .where((id) => !lib.papers.containsKey(id))
            .toList(),
        'collections': [for (final c in lib.collections) c.toJson()],
        'deleted_collections': _deletedCollections
            .where((id) => !lib.collections.any((c) => c.id == id))
            .toList(),
        'highlights': [for (final h in lib.highlights) h.toJson()],
        'deleted_highlights': _deletedHighlights
            .where((id) => !lib.highlights.any((h) => h.id == id))
            .toList(),
        'qa_records': [for (final q in qaMap.values) q.toJson()],
        'deleted_qa_records': _deletedQa
            .where((id) => !qaMap.containsKey(id))
            .toList(),
        'reviews': [for (final r in lib.reviews) r.toJson()],
        'deleted_reviews': _deletedReviews
            .where((id) => !lib.reviews.any((r) => r.id == id))
            .toList(),
        'knowledge_changed_papers': const <String>[],
        'knowledge_bundle': readBackend().ownKnowledge.toJson(),
        'history': [for (final e in _events.take(150)) e.toJson()],
      };
    }

    final safeLimit = limit.clamp(1, 1000);
    final matching = [
      for (final e in _events)
        if (e.seq > sinceSeq) e,
    ];
    if (matching.isEmpty) {
      return {
        'since': sinceSeq,
        'cursor': _seq,
        'has_more': false,
        'papers': const <Object>[],
        'deleted_papers': const <Object>[],
        'collections': const <Object>[],
        'deleted_collections': const <Object>[],
        'highlights': const <Object>[],
        'deleted_highlights': const <Object>[],
        'qa_records': const <Object>[],
        'deleted_qa_records': const <Object>[],
        'reviews': const <Object>[],
        'deleted_reviews': const <Object>[],
        'knowledge_changed_papers': const <Object>[],
        'knowledge_bundle': null,
        'history': const <Object>[],
      };
    }

    final slice = matching.take(safeLimit).toList();
    final cursor = slice.last.seq;
    final hasMore = matching.length > slice.length;

    final paperIds = <String>{};
    final colIds = <String>{};
    final hlIds = <String>{};
    final qaIds = <String>{};
    final revIds = <String>{};
    var knowTouched = false;

    for (final ev in slice) {
      switch (ev.entityType) {
        case 'paper' || 'pdf':
          paperIds.add(ev.entityId);
        case 'collection':
          colIds.add(ev.entityId);
        case 'highlight':
          hlIds.add(ev.entityId);
        case 'qa':
          qaIds.add(ev.entityId);
        case 'review':
          revIds.add(ev.entityId);
        case 'knowledge':
          knowTouched = true;
          if (ev.paperId.isNotEmpty) paperIds.add(ev.paperId);
      }
    }

    final colById = {for (final c in lib.collections) c.id: c};
    final hlById = {for (final h in lib.highlights) h.id: h};
    final revById = {for (final r in lib.reviews) r.id: r};

    final papersUp = <Json>[];
    final papersDel = <String>[];
    for (final id in paperIds) {
      if (lib.papers[id] case final pItem?) {
        papersUp.add(pItem.toJson());
      } else {
        papersDel.add(id);
      }
    }

    final colsUp = <Json>[];
    final colsDel = <String>[];
    for (final id in colIds) {
      if (colById[id] case final c?) {
        colsUp.add(c.toJson());
      } else {
        colsDel.add(id);
      }
    }

    final hlUp = <Json>[];
    final hlDel = <String>[];
    for (final id in hlIds) {
      if (hlById[id] case final h?) {
        hlUp.add(h.toJson());
      } else {
        hlDel.add(id);
      }
    }

    final qaUp = <Json>[];
    final qaDel = <String>[];
    for (final id in qaIds) {
      if (qaMap[id] case final q?) {
        qaUp.add(q.toJson());
      } else {
        qaDel.add(id);
      }
    }

    final revUp = <Json>[];
    final revDel = <String>[];
    for (final id in revIds) {
      if (revById[id] case final r?) {
        revUp.add(r.toJson());
      } else {
        revDel.add(id);
      }
    }

    return {
      'since': sinceSeq,
      'cursor': cursor,
      'has_more': hasMore,
      'papers': papersUp,
      'deleted_papers': papersDel,
      'collections': colsUp,
      'deleted_collections': colsDel,
      'highlights': hlUp,
      'deleted_highlights': hlDel,
      'qa_records': qaUp,
      'deleted_qa_records': qaDel,
      'reviews': revUp,
      'deleted_reviews': revDel,
      'knowledge_changed_papers': const <String>[],
      'knowledge_bundle': knowTouched
          ? readBackend().ownKnowledge.toJson()
          : null,
      'history': [
        for (final ev in slice)
          if (ev.entityType != 'memo') ev.toJson(),
      ],
    };
  }

  Future<void> _handleApiPost(HttpRequest req, String path) async {
    final actor = _deviceActor(req);

    if (path == '/api/v1/sync/push') {
      final payload = await _readJsonBody(req, maxBytes: 32 * 1024 * 1024);
      if (payload == null) return;
      final res = await _applyPeerPush(payload, actor: actor);
      await _sendJson(req, HttpStatus.ok, res);
      return;
    }

    if (path == '/api/v1/notebook/sync') {
      final payload = await _readJsonBody(req, maxBytes: 32 * 1024 * 1024);
      if (payload == null) return;
      try {
        final res = _syncPeerNotebook(payload, actor: actor);
        await _sendJson(req, HttpStatus.ok, res);
      } on FormatException catch (e) {
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': e.message,
        });
      }
      return;
    }

    final qaMatch = RegExp(r'^/api/v1/papers/([^/]+)/qa$').firstMatch(path);
    if (qaMatch != null) {
      final paperId = Uri.decodeComponent(qaMatch.group(1)!);
      if (!_safeIdRe.hasMatch(paperId)) {
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': '无效的文献 ID',
        });
        return;
      }
      final payload = await _readJsonBody(req, maxBytes: 2 * 1024 * 1024);
      if (payload == null) return;
      final question = payload.str('question').trim();
      if (question.isEmpty) {
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': '问题不能为空',
        });
        return;
      }
      var answer = payload.str('answer').trim();
      var passages = payload.list('passages', Passage.fromJson);
      if (answer.isEmpty) {
        final targetPaper = readLibrary().papers[paperId];
        if (targetPaper != null) {
          await for (final part in readBackend().ask(targetPaper, question)) {
            answer = part.text;
            passages = part.passages;
          }
        }
      }
      final qaId = payload.str('id').trim().isNotEmpty
          ? payload.str('id').trim()
          : newId('qa');
      final record = PaperQaRecord(
        id: qaId,
        paperId: paperId,
        question: question,
        answer: answer,
        passages: passages,
        actor: payload.str('actor', actor),
        createdAt: DateTime.now(),
      );
      _applyingPeerMutation = true;
      try {
        applyQaUpsertsAndDeletes([record], const []);
        _deletedQa.remove(record.id);
        _recordEvent(
          paperId: paperId,
          entityType: 'qa',
          entityId: record.id,
          action: 'ask',
          summary: '提问：${_clip(question, 36)}',
          actor: record.actor,
        );
      } finally {
        _applyingPeerMutation = false;
      }
      await _sendJson(req, HttpStatus.ok, {
        'ok': true,
        'record': record.toJson(),
      });
      return;
    }

    await _sendJson(req, HttpStatus.notFound, {
      'ok': false,
      'error': '未知接口: $path',
    });
  }

  Future<Json> _applyPeerPush(Json payload, {required String actor}) async {
    final colsUp = payload
        .list('collections', Collection.fromJson)
        .where((c) => !c.demo && c.id.isNotEmpty)
        .toList();
    final colsDel = payload.strings('deleted_collections').toSet();
    final papersUp = payload
        .list('papers', Paper.fromJson)
        .where((pItem) => !pItem.demo && pItem.id.isNotEmpty)
        .toList();
    final papersDel = payload.strings('deleted_papers').toSet();
    final hlUp = payload
        .list('highlights', Highlight.fromJson)
        .where((h) => !h.demo && h.id.isNotEmpty)
        .toList();
    final hlDel = payload.strings('deleted_highlights').toSet();
    final revUp = payload
        .list('reviews', ReviewTask.fromJson)
        .where((r) => !r.demo && r.id.isNotEmpty)
        .toList();
    final revDel = payload.strings('deleted_reviews').toSet();
    final qaUp = payload
        .list('qa_records', PaperQaRecord.fromJson)
        .where((q) => q.id.isNotEmpty)
        .toList();
    final qaDel = payload.strings('deleted_qa_records');
    final paperTexts = payload.list('paper_texts', (m) => m);

    var changed = false;
    _applyingPeerMutation = true;
    try {
      if (colsUp.isNotEmpty ||
          colsDel.isNotEmpty ||
          papersUp.isNotEmpty ||
          papersDel.isNotEmpty ||
          hlUp.isNotEmpty ||
          hlDel.isNotEmpty ||
          revUp.isNotEmpty ||
          revDel.isNotEmpty) {
        applyLibraryUpdate((current) {
          final nextPapers = <String, Paper>{
            for (final e in current.papers.entries)
              if (e.value.demo || !papersDel.contains(e.key)) e.key: e.value,
          };
          for (final incoming in papersUp) {
            final old = nextPapers[incoming.id];
            // Preserve desktop local file path if mobile sends metadata-only edit
            final merged = (old != null && old.hasFile && !incoming.hasFile)
                ? incoming.copyWith(
                    file: old.file,
                    bytes: old.bytes,
                    digest: old.digest,
                  )
                : incoming;
            nextPapers[incoming.id] = merged;
          }

          final nextCols = <String, Collection>{
            for (final c in current.collections)
              if (c.demo || !colsDel.contains(c.id)) c.id: c,
            for (final c in colsUp) c.id: c,
          };
          final nextHl = <String, Highlight>{
            for (final h in current.highlights)
              if (h.demo ||
                  (!hlDel.contains(h.id) && !papersDel.contains(h.paperId)))
                h.id: h,
            for (final h in hlUp) h.id: h,
          };
          final nextRev = <String, ReviewTask>{
            for (final r in current.reviews)
              if (r.demo ||
                  (!revDel.contains(r.id) &&
                      !papersDel.contains(r.manuscriptId)))
                r.id: r,
            for (final r in revUp) r.id: r,
          };

          return current.copyWith(
            papers: nextPapers,
            collections: nextCols.values.toList(),
            highlights: nextHl.values.toList(),
            reviews: nextRev.values.toList(),
          );
        });

        for (final c in colsUp) {
          _deletedCollections.remove(c.id);
          _recordEvent(
            paperId: '',
            entityType: 'collection',
            entityId: c.id,
            action: 'update',
            summary: '更新合集「${c.name}」',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final cid in colsDel) {
          _deletedCollections.add(cid);
          _recordEvent(
            paperId: '',
            entityType: 'collection',
            entityId: cid,
            action: 'delete',
            summary: '删除合集 $cid',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final pItem in papersUp) {
          _deletedPapers.remove(pItem.id);
          _recordEvent(
            paperId: pItem.id,
            entityType: 'paper',
            entityId: pItem.id,
            action: 'update',
            summary: '同步文献《${_clip(pItem.title, 36)}》',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final pid in papersDel) {
          _deletedPapers.add(pid);
          _recordEvent(
            paperId: pid,
            entityType: 'paper',
            entityId: pid,
            action: 'delete',
            summary: '删除文献 $pid',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final h in hlUp) {
          _deletedHighlights.remove(h.id);
          _recordEvent(
            paperId: h.paperId,
            entityType: 'highlight',
            entityId: h.id,
            action: 'annotate',
            summary: '第 ${h.page} 页批注',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final hid in hlDel) {
          _deletedHighlights.add(hid);
          _recordEvent(
            paperId: '',
            entityType: 'highlight',
            entityId: hid,
            action: 'delete',
            summary: '删除批注',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final r in revUp) {
          _deletedReviews.remove(r.id);
          _recordEvent(
            paperId: r.manuscriptId,
            entityType: 'review',
            entityId: r.id,
            action: 'update',
            summary: '同步审阅报告',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final rid in revDel) {
          _deletedReviews.add(rid);
          _recordEvent(
            paperId: '',
            entityType: 'review',
            entityId: rid,
            action: 'delete',
            summary: '删除审阅报告',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
      }

      if (qaUp.isNotEmpty || qaDel.isNotEmpty) {
        applyQaUpsertsAndDeletes(qaUp, qaDel);
        for (final q in qaUp) {
          _deletedQa.remove(q.id);
          _recordEvent(
            paperId: q.paperId,
            entityType: 'qa',
            entityId: q.id,
            action: 'ask',
            summary: '同步问答：${_clip(q.question, 36)}',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
        for (final qid in qaDel) {
          _deletedQa.add(qid);
          _recordEvent(
            paperId: '',
            entityType: 'qa',
            entityId: qid,
            action: 'delete',
            summary: '删除问答',
            actor: actor,
            broadcast: false,
          );
          changed = true;
        }
      }

      for (final pt in paperTexts) {
        final pid = pt.str('paperId', pt.str('paper_id')).trim();
        final txt = pt.str('text');
        if (pid.isEmpty || !_safeIdRe.hasMatch(pid) || txt.isEmpty) continue;
        final pages = parsePagesText(txt);
        final out = textCacheFile(store, pid);
        await out.parent.create(recursive: true);
        await out.writeAsString(txt, flush: true);
        readBackend().markTextPrepared(pid);
        if (pages.isNotEmpty && readLibrary().papers.containsKey(pid)) {
          applyLibraryUpdate((cur) {
            final own = cur.papers[pid];
            if (own == null) return cur;
            return cur.copyWith(
              papers: {...cur.papers, pid: own.copyWith(pages: pages.length)},
            );
          });
        }
        _recordEvent(
          paperId: pid,
          entityType: 'paper',
          entityId: pid,
          action: 'index',
          summary: '更新全文文本索引（${pages.length} 页）',
          actor: actor,
          broadcast: false,
        );
        changed = true;
      }
    } finally {
      _applyingPeerMutation = false;
    }

    if (changed) {
      _broadcastSseEvent('change', {'seq': _seq});
    }
    return {'ok': true, 'seq': _seq};
  }

  Json _syncPeerNotebook(Json payload, {required String actor}) {
    final sinceRaw = payload['since'] ?? 0;
    final changesRaw = payload['changes'] ?? const <Object>[];
    if (sinceRaw is! int || sinceRaw < 0 || changesRaw is! List) {
      throw const FormatException('笔记同步参数无效');
    }

    final validated = <({String id, String revision, String base, Json? data, Memo? memo})>[];
    final requested = <String>{};
    for (final item in changesRaw) {
      if (item is! Map || !item.containsKey('data')) {
        throw const FormatException('笔记变更缺少内容');
      }
      final map = item.cast<String, dynamic>();
      final id = map['id'];
      final revision = map['revision'];
      final base = map['base'] ?? '';
      final rawData = map['data'];
      if (id is! String ||
          revision is! String ||
          base is! String ||
          !_safeMemoTokenRe.hasMatch(id) ||
          !_safeMemoTokenRe.hasMatch(revision) ||
          !requested.add(id)) {
        throw const FormatException('笔记编号或版本无效');
      }
      Json? dataObj;
      Memo? memo;
      if (rawData != null) {
        if (rawData is! Map) {
          throw const FormatException('笔记正文格式无效');
        }
        dataObj = rawData.cast<String, dynamic>();
        if (dataObj['id'] != id ||
            dataObj['title'] is! String ||
            dataObj['body'] is! String ||
            dataObj['sources'] is! List) {
          throw const FormatException('笔记正文或引用格式无效');
        }
        for (final s in dataObj['sources'] as List) {
          if (s is! Map ||
              s['paperId'] is! String ||
              s['number'] is! int ||
              (s['number'] as int) < 1) {
            throw const FormatException('笔记引用格式无效');
          }
        }
        memo = Memo.fromJson(dataObj);
      }
      validated.add((
        id: id,
        revision: revision,
        base: base,
        data: dataObj,
        memo: memo,
      ));
    }

    var updated = false;
    _applyingPeerMutation = true;
    try {
      for (final ch in validated) {
        final cur = _memoTable[ch.id];
        final currentRev = cur?.revision ?? '';
        if (ch.revision == currentRev || currentRev != ch.base) {
          continue;
        }
        final s = _recordEvent(
          paperId: '',
          entityType: 'memo',
          entityId: ch.id,
          action: ch.data == null ? 'delete' : 'update',
          summary: ch.data == null ? '删除随记' : '更新随记',
          actor: actor,
          broadcast: false,
        );
        _memoTable[ch.id] = _MemoRevEntry(
          id: ch.id,
          revision: ch.revision,
          seq: s,
          data: ch.data,
        );
        applyNotebookPeerEntry(ch.id, ch.revision, ch.memo);
        updated = true;
      }
    } finally {
      _applyingPeerMutation = false;
    }

    var cursor = 0;
    for (final m in _memoTable.values) {
      if (m.seq > cursor) cursor = m.seq;
    }
    final effectiveSince = sinceRaw > cursor ? 0 : sinceRaw;
    final selected = <String, _MemoRevEntry>{};
    final ordered = _memoTable.values.toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    for (final m in ordered) {
      if (m.seq > effectiveSince) {
        selected[m.id] = m;
      }
    }
    for (final nid in requested) {
      if (!selected.containsKey(nid)) {
        final row = _memoTable[nid];
        if (row == null) {
          throw const FormatException('主机缺少该随记的基础版本');
        }
        selected[nid] = row;
      }
    }

    if (updated) {
      _persistHostState();
      _broadcastSseEvent('change', {'seq': _seq});
    }
    return {
      'ok': true,
      'cursor': cursor,
      'entries': [
        for (final r in selected.values)
          {'id': r.id, 'revision': r.revision, 'data': r.data},
      ],
    };
  }

  Future<void> _handleApiPut(HttpRequest req, String path) async {
    final actor = _deviceActor(req);

    final pdfMatch = RegExp(r'^/api/v1/papers/([^/]+)/pdf$').firstMatch(path);
    if (pdfMatch != null) {
      final paperId = Uri.decodeComponent(pdfMatch.group(1)!);
      if (!_safeIdRe.hasMatch(paperId)) {
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': '无效的文献 ID',
        });
        return;
      }
      await _handleUploadPdf(req, paperId, actor: actor);
      return;
    }

    final txtMatch = RegExp(r'^/api/v1/papers/([^/]+)/text$').firstMatch(path);
    if (txtMatch != null) {
      final paperId = Uri.decodeComponent(txtMatch.group(1)!);
      if (!_safeIdRe.hasMatch(paperId)) {
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': '无效的文献 ID',
        });
        return;
      }
      final raw = await _readBodyBytes(req, 32 * 1024 * 1024);
      if (raw == null) return;
      final textVal = utf8.decode(raw, allowMalformed: true);
      final res = await _applyPeerPush({
        'paper_texts': [
          {'paperId': paperId, 'text': textVal},
        ],
      }, actor: actor);
      await _sendJson(req, HttpStatus.ok, res);
      return;
    }

    await _sendJson(req, HttpStatus.notFound, {
      'ok': false,
      'error': '未知接口: $path',
    });
  }

  // ---------------------------------------------------------------------------
  // PDF Streaming (RFC 9110 Range 206 + ETag 304) & Atomic Upload
  // ---------------------------------------------------------------------------

  Future<void> _streamLocalPdf(
    HttpRequest req,
    Paper paper, {
    required bool force,
    String? downloadDisposition,
  }) async {
    final pdfFile = _localPdfFileOf(paper);
    if (pdfFile == null) {
      await _sendJson(req, HttpStatus.notFound, {
        'ok': false,
        'error': '本机上不存在该 PDF 原文文件',
      });
      return;
    }

    final info = _inspectPdfDigestSync(paper);
    if (info == null) {
      await _sendJson(req, HttpStatus.notFound, {
        'ok': false,
        'error': '无法读取该 PDF 原文文件',
      });
      return;
    }

    final totalSize = info.bytes;
    final sha256Hex = info.sha256;
    final etag = '"$sha256Hex"';

    if (!force) {
      final inm = req.headers.value(HttpHeaders.ifNoneMatchHeader) ?? '';
      if (inm.isNotEmpty) {
        final candidates = [
          for (final t in inm.split(','))
            t.trim().replaceFirst(RegExp(r'^W/'), ''),
        ];
        if (candidates.contains('*') ||
            candidates.contains(etag) ||
            candidates.contains(sha256Hex)) {
          final resp = req.response..statusCode = HttpStatus.notModified;
          _addCommonHeaders(resp);
          resp.headers
            ..set(HttpHeaders.etagHeader, etag)
            ..set('X-PaperBase-Sha256', sha256Hex)
            ..set(HttpHeaders.acceptRangesHeader, 'bytes')
            ..contentLength = 0;
          await resp.close();
          return;
        }
      }
    }

    var rangeHdr = (req.headers.value(HttpHeaders.rangeHeader) ?? '').trim();
    final ifRange = (req.headers.value(HttpHeaders.ifRangeHeader) ?? '')
        .trim()
        .replaceFirst(RegExp(r'^W/'), '')
        .replaceAll('"', '');
    if (ifRange.isNotEmpty && ifRange != sha256Hex) {
      rangeHdr = '';
    }

    var start = 0;
    var end = math.max(0, totalSize - 1);
    var status = HttpStatus.ok;

    if (rangeHdr.isNotEmpty && totalSize > 0) {
      final rm = _rangeRe.firstMatch(rangeHdr);
      final g1 = rm?.group(1) ?? '';
      final g2 = rm?.group(2) ?? '';
      if (rm == null || (g1.isEmpty && g2.isEmpty)) {
        await _sendRangeNotSatisfiable(req, totalSize);
        return;
      }
      if (g1.isNotEmpty && g2.isNotEmpty) {
        start = int.parse(g1);
        end = math.min(int.parse(g2), totalSize - 1);
      } else if (g1.isNotEmpty) {
        start = int.parse(g1);
        end = totalSize - 1;
      } else {
        final suffix = int.parse(g2);
        if (suffix <= 0) {
          await _sendRangeNotSatisfiable(req, totalSize);
          return;
        }
        start = math.max(0, totalSize - suffix);
        end = totalSize - 1;
      }
      if (start >= totalSize || start > end) {
        await _sendRangeNotSatisfiable(req, totalSize);
        return;
      }
      status = HttpStatus.partialContent;
    }

    final contentLen = totalSize == 0 ? 0 : (end - start + 1);
    final resp = req.response..statusCode = status;
    _addCommonHeaders(resp);
    resp.headers
      ..contentType = ContentType('application', 'pdf')
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(HttpHeaders.etagHeader, etag)
      ..set('X-PaperBase-Sha256', sha256Hex)
      ..set(HttpHeaders.cacheControlHeader, 'private, max-age=0, must-revalidate')
      ..set('X-Accel-Buffering', 'no');
    if (downloadDisposition != null) {
      final cleanName = _safePdfFilename(paper);
      final asciiFallback = '${paper.id}.pdf';
      resp.headers.set(
        'Content-Disposition',
        "$downloadDisposition; filename=\"$asciiFallback\"; filename*=UTF-8''${Uri.encodeComponent(cleanName)}",
      );
    }
    if (status == HttpStatus.partialContent) {
      resp.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$totalSize',
      );
    }
    resp.contentLength = contentLen;

    if (req.method == 'HEAD' || contentLen == 0) {
      await resp.close();
      return;
    }

    await resp.addStream(pdfFile.openRead(start, end + 1));
    await resp.close();
  }

  Future<void> _sendRangeNotSatisfiable(HttpRequest req, int totalSize) async {
    final resp = req.response
      ..statusCode = HttpStatus.requestedRangeNotSatisfiable;
    _addCommonHeaders(resp);
    resp.headers
      ..set(HttpHeaders.contentRangeHeader, 'bytes */$totalSize')
      ..contentLength = 0;
    await resp.close();
  }

  Future<void> _handleUploadPdf(
    HttpRequest req,
    String paperId, {
    required String actor,
  }) async {
    await store.papers.create(recursive: true);
    final tmpFile = File(
      p.join(
        store.papers.path,
        '.upload-$paperId-${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    final destFile = File(p.join(store.papers.path, '$paperId.pdf'));
    final expectedSha =
        (req.headers.value('X-Expected-Sha256') ?? '').trim().toLowerCase();

    final sink = tmpFile.openWrite();
    final digestOut = _SingleDigestSink();
    final hasher = sha256.startChunkedConversion(digestOut);
    var totalBytes = 0;

    try {
      await for (final chunk in req) {
        totalBytes += chunk.length;
        if (totalBytes > _maxUploadBytes) {
          throw const FileSystemException('PDF 文件超过 512 MiB 上限');
        }
        sink.add(chunk);
        hasher.add(chunk);
      }
      hasher.close();
      await sink.flush();
      await sink.close();

      if (totalBytes <= 0) {
        if (await tmpFile.exists()) await tmpFile.delete();
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': '空文件无法上传',
        });
        return;
      }

      final digest = digestOut.digest.toString();
      if (expectedSha.isNotEmpty && expectedSha != digest) {
        if (await tmpFile.exists()) await tmpFile.delete();
        await _sendJson(req, HttpStatus.badRequest, {
          'ok': false,
          'error': 'SHA-256 校验不一致 (expected $expectedSha, got $digest)',
        });
        return;
      }

      if (await destFile.exists()) {
        await destFile.delete();
      }
      await tmpFile.rename(destFile.path);
      final stat = await destFile.stat();
      _digestCache[destFile.path] = (
        size: totalBytes,
        mtimeMs: stat.modified.millisecondsSinceEpoch,
        sha256: digest,
      );

      final relPath = 'papers/$paperId.pdf';
      _applyingPeerMutation = true;
      try {
        applyLibraryUpdate((cur) {
          final existing = cur.papers[paperId];
          final updated = existing != null
              ? existing.copyWith(
                  file: relPath,
                  bytes: totalBytes,
                  digest: digest,
                )
              : Paper(
                  id: paperId,
                  title: paperId,
                  file: relPath,
                  bytes: totalBytes,
                  digest: digest,
                  addedAt: DateTime.now(),
                );
          return cur.copyWith(papers: {...cur.papers, paperId: updated});
        });
        _deletedPapers.remove(paperId);
        _recordEvent(
          paperId: paperId,
          entityType: 'pdf',
          entityId: paperId,
          action: 'upload',
          summary: '上传更新 PDF 原文',
          actor: actor,
        );
      } finally {
        _applyingPeerMutation = false;
      }

      // Trigger background local PDFium text extraction so full-text stays ready
      final updatedPaper = readLibrary().papers[paperId];
      if (updatedPaper != null) {
        unawaited(
          loadOrExtractPages(
            updatedPaper,
            store,
            reader: readBackend().pdfReader,
            forceExtract: true,
          ).then((pages) {
            if (pages != null && pages.isNotEmpty) {
              readBackend().markTextPrepared(paperId);
            }
          }),
        );
      }

      await _sendJson(req, HttpStatus.ok, {
        'ok': true,
        'paperId': paperId,
        'file': relPath,
        'bytes': totalBytes,
        'digest': digest,
        'seq': _seq,
      });
    } on Object catch (e) {
      try {
        await sink.close();
      } on Object {
        // Sink already closed.
      }
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } on Object {
          // Best-effort temp cleanup.
        }
      }
      await _sendJson(req, HttpStatus.badRequest, {
        'ok': false,
        'error': '上传失败: $e',
      });
    }
  }

  // ---------------------------------------------------------------------------
  // SSE Push, History & Local Search
  // ---------------------------------------------------------------------------

  Future<void> _handleSseEvents(HttpRequest req) async {
    final resp = req.response..statusCode = HttpStatus.ok;
    _addCommonHeaders(resp);
    resp.bufferOutput = false;
    resp.headers
      ..contentType = ContentType('text', 'event-stream', charset: 'utf-8')
      ..set(HttpHeaders.cacheControlHeader, 'no-cache, no-transform')
      ..set('X-Accel-Buffering', 'no')
      ..set(HttpHeaders.connectionHeader, 'keep-alive');

    if (req.method == 'HEAD') {
      await resp.close();
      return;
    }

    final ctrl = StreamController<String>();
    _sseClients.add(ctrl);
    _emitStatus();
    ctrl.add('event: connected\ndata: {"seq": $_seq}\n\n');

    try {
      await for (final chunk in ctrl.stream) {
        resp.add(utf8.encode(chunk));
        await resp.flush();
      }
    } on Object {
      // Client disconnected.
    } finally {
      _sseClients.remove(ctrl);
      if (!ctrl.isClosed) {
        unawaited(ctrl.close());
      }
      _emitStatus();
      try {
        await resp.close();
      } on Object {
        // Socket already closed.
      }
    }
  }

  void _broadcastSseEvent(String event, Json payload) {
    _broadcastRawSse('event: $event\ndata: ${jsonEncode(payload)}\n\n');
  }

  void _broadcastRawSse(String raw) {
    for (final c in _sseClients.toList()) {
      if (!c.isClosed) {
        c.add(raw);
      }
    }
  }

  List<PaperHistoryEntry> _mergedHistory(String paperId, {int limit = 100}) {
    final combined = <PaperHistoryEntry>[
      for (final e in _events.reversed)
        if (e.entityType != 'memo' && (paperId.isEmpty || e.paperId == paperId))
          e,
      for (final h in readHistory())
        if (paperId.isEmpty || h.paperId == paperId) h,
    ];
    final seen = <String>{};
    final deduped = <PaperHistoryEntry>[];
    for (final e in combined) {
      final key =
          '${e.paperId}|${e.entityType}|${e.action}|${e.summary}|${e.createdAt.millisecondsSinceEpoch ~/ 5000}';
      if (seen.add(key)) {
        deduped.add(e);
        if (deduped.length >= limit) break;
      }
    }
    return deduped;
  }

  Future<Json> _searchLocal(
    String query, {
    required String paperId,
    required int limit,
  }) async {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) {
      return {
        'query': query,
        'knowledge_hits': const <Object>[],
        'page_hits': const <Object>[],
      };
    }
    final terms = clean
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    bool matches(String text) {
      final low = text.toLowerCase();
      return terms.every(low.contains);
    }

    final knowHits = <Json>[];
    for (final item in readBackend().ownKnowledge.items) {
      if (paperId.isNotEmpty && item.passage.paperId != paperId) continue;
      if (matches('${item.text} ${item.passage.quote} ${item.passage.section}')) {
        knowHits.add(item.toJson());
        if (knowHits.length >= limit) break;
      }
    }

    final pageHits = <Json>[];
    final candidates = paperId.isNotEmpty
        ? [?readLibrary().papers[paperId]]
        : [
            for (final pItem in readLibrary().papers.values)
              if (!pItem.demo) pItem,
          ];
    for (final pItem in candidates) {
      if (pageHits.length >= limit) break;
      final txtFile = textCacheFile(store, pItem.id);
      if (!await txtFile.exists()) continue;
      final pages = parsePagesText(await txtFile.readAsString());
      for (var i = 0; i < pages.length; i++) {
        if (matches(pages[i])) {
          final firstIdx = pages[i].toLowerCase().indexOf(terms.first);
          final start = math.max(0, firstIdx - 48);
          final end = math.min(pages[i].length, start + 180);
          pageHits.add({
            'paperId': pItem.id,
            'page': i + 1,
            'snippet': pages[i].substring(start, end).replaceAll('\n', ' ').trim(),
          });
          if (pageHits.length >= limit) break;
        }
      }
    }
    return {
      'query': query,
      'knowledge_hits': knowHits,
      'page_hits': pageHits,
    };
  }

  // ---------------------------------------------------------------------------
  // Mobile Browser Download Portal HTML Rendering
  // ---------------------------------------------------------------------------

  static String _esc(String s) => const HtmlEscape().convert(s);

  static String _safePdfFilename(Paper paper) {
    final year = paper.year != null ? ' (${paper.year})' : '';
    final raw = '${paper.title.trim()}$year'
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final stem = raw.isEmpty
        ? paper.id
        : (raw.length > 96 ? raw.substring(0, 96).trim() : raw);
    return '$stem.pdf';
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _renderLoginHtml({String error = ''}) {
    final hostName = _esc(defaultDeviceActorName(readSettings()));
    return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>PaperBase 局域网访问验证</title>
<style>
  :root { color-scheme: light dark; --bg:#f5f6f8; --card:#ffffff; --fg:#14161a; --sub:#616874; --pri:#007aff; --err:#d93025; --bd:rgba(0,0,0,.1); }
  @media (prefers-color-scheme: dark) {
    :root { --bg:#0f1115; --card:#1a1d24; --fg:#f2f4f8; --sub:#9aa2b1; --pri:#4da3ff; --err:#ff6b6b; --bd:rgba(255,255,255,.12); }
  }
  * { box-sizing:border-box; }
  body { margin:0; min-height:100vh; display:flex; align-items:center; justify-content:center; padding:20px; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif; background:var(--bg); color:var(--fg); }
  .card { width:100%; max-width:400px; background:var(--card); border:1px solid var(--bd); border-radius:20px; padding:24px; box-shadow:0 12px 32px rgba(0,0,0,.08); }
  h1 { margin:0 0 6px; font-size:20px; }
  p { margin:0 0 16px; font-size:14px; color:var(--sub); line-height:1.5; }
  .err { margin-bottom:14px; padding:10px 12px; border-radius:12px; background:rgba(217,48,37,.12); color:var(--err); font-size:13px; }
  input { width:100%; padding:12px 14px; border-radius:12px; border:1px solid var(--bd); background:transparent; color:var(--fg); font-size:15px; margin-bottom:14px; }
  button { width:100%; padding:12px; border:0; border-radius:12px; background:var(--pri); color:#fff; font-size:15px; font-weight:600; cursor:pointer; }
</style>
</head>
<body>
  <form class="card" method="POST" action="/login">
    <h1>PaperBase · $hostName</h1>
    <p>请输入电脑端「工具 → NAS 与局域网同步」中显示的局域网访问令牌，或直接打开带令牌的分享链接。</p>
    ${error.isNotEmpty ? '<div class="err">${_esc(error)}</div>' : ''}
    <input type="password" name="token" placeholder="pbs_..." autocomplete="off" required autofocus>
    <button type="submit">进入局域网文献库</button>
  </form>
</body>
</html>''';
  }

  String _renderPortalHtml() {
    final hostName = _esc(defaultDeviceActorName(readSettings()));
    final lib = _nonDemoLibrary();
    final colsById = {for (final c in lib.collections) c.id: c.name};
    final papers = lib.papers.values.toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    var pdfCount = 0;
    final cardsBuf = StringBuffer();

    for (final pItem in papers) {
      final hasLocalPdf = _localPdfFileOf(pItem) != null;
      if (hasLocalPdf) pdfCount++;
      final colNames = [
        for (final cid in pItem.collections) ?colsById[cid],
      ];
      final metaParts = <String>[
        if (pItem.authorLine.isNotEmpty) pItem.authorLine,
        if (pItem.year != null) '${pItem.year}',
        if (pItem.venue.isNotEmpty) pItem.venue,
        if (pItem.pages > 0) '${pItem.pages} 页',
        if (hasLocalPdf && pItem.bytes > 0) _formatBytes(pItem.bytes),
      ];
      final snippet = (pItem.summary.trim().isNotEmpty
              ? pItem.summary.trim()
              : pItem.abstract.trim())
          .replaceAll(RegExp(r'\s+'), ' ');
      final shortSnippet = snippet.length > 180
          ? '${snippet.substring(0, 180)}…'
          : snippet;
      final searchBlob = _esc(
        '${pItem.id} ${pItem.title} ${pItem.authorLine} ${pItem.year ?? ''} '
                '${pItem.venue} ${colNames.join(' ')} ${pItem.tags.join(' ')} $shortSnippet'
            .toLowerCase(),
      );
      final encodedId = Uri.encodeComponent(pItem.id);

      cardsBuf.writeln('''
      <article class="item" data-q="$searchBlob" data-cols="${_esc(colNames.join('|'))}">
        <div class="top">
          <span class="pid">${_esc(pItem.id)}</span>
          ${[for (final cn in colNames) '<span class="tag">${_esc(cn)}</span>'].join(' ')}
        </div>
        <h2>${_esc(pItem.title)}</h2>
        ${metaParts.isNotEmpty ? '<div class="meta">${_esc(metaParts.join(' · '))}</div>' : ''}
        ${shortSnippet.isNotEmpty ? '<p class="sum">${_esc(shortSnippet)}</p>' : ''}
        <div class="acts">
          ${hasLocalPdf ? '<a class="btn pri" href="/download/pdf/$encodedId.pdf">下载 PDF${pItem.bytes > 0 ? ' (${_esc(_formatBytes(pItem.bytes))})' : ''}</a><a class="btn" href="/download/pdf/$encodedId.pdf?inline=1" target="_blank" rel="noopener">在线阅读</a>' : '<span class="nopdf">本机暂无 PDF 原文</span>'}
        </div>
      </article>''');
    }

    final colChips = [
      for (final c in lib.collections)
        '<button type="button" class="chip" onclick="filterCol(this, \'${_esc(c.name).replaceAll("'", "\\'")}\')">${_esc(c.name)}</button>',
    ].join('\n');

    return '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>PaperBase 局域网文献下载 · $hostName</title>
<style>
  :root { color-scheme: light dark; --bg:#f4f6f9; --card:#ffffff; --fg:#13161b; --sub:#5e6673; --pri:#007aff; --chip:#e9eef6; --bd:rgba(0,0,0,.08); }
  @media (prefers-color-scheme: dark) {
    :root { --bg:#0d1015; --card:#171b22; --fg:#f1f4f9; --sub:#98a1b0; --pri:#4da3ff; --chip:#232936; --bd:rgba(255,255,255,.1); }
  }
  * { box-sizing:border-box; }
  body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif; background:var(--bg); color:var(--fg); }
  header { position:sticky; top:0; z-index:10; backdrop-filter:blur(16px); -webkit-backdrop-filter:blur(16px); background:color-mix(in srgb, var(--bg) 84%, transparent); border-bottom:1px solid var(--bd); padding:16px; }
  .wrap { max-width:860px; margin:0 auto; }
  .title-row { display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:10px; margin-bottom:12px; }
  h1 { margin:0; font-size:19px; }
  .stats { font-size:13px; color:var(--sub); }
  .top-links { display:flex; gap:8px; flex-wrap:wrap; }
  .search { width:100%; padding:11px 14px; border-radius:12px; border:1px solid var(--bd); background:var(--card); color:var(--fg); font-size:15px; }
  .chips { display:flex; gap:8px; overflow-x:auto; padding-top:10px; scrollbar-width:none; }
  .chip { border:1px solid var(--bd); background:var(--card); color:var(--sub); padding:6px 12px; border-radius:999px; font-size:13px; white-space:nowrap; cursor:pointer; }
  .chip.active { background:var(--pri); color:#fff; border-color:var(--pri); }
  main { padding:16px; }
  .list { display:grid; gap:12px; }
  .item { background:var(--card); border:1px solid var(--bd); border-radius:16px; padding:16px; }
  .top { display:flex; flex-wrap:wrap; gap:6px; align-items:center; margin-bottom:6px; }
  .pid { font-size:12px; font-weight:600; color:var(--pri); background:color-mix(in srgb, var(--pri) 14%, transparent); padding:2px 8px; border-radius:6px; }
  .tag { font-size:12px; color:var(--sub); background:var(--chip); padding:2px 8px; border-radius:6px; }
  h2 { margin:0 0 6px; font-size:16px; line-height:1.4; }
  .meta { font-size:13px; color:var(--sub); margin-bottom:8px; }
  .sum { margin:0 0 12px; font-size:13.5px; line-height:1.55; color:var(--fg); opacity:.88; }
  .acts { display:flex; flex-wrap:wrap; gap:8px; align-items:center; }
  .btn { display:inline-block; text-decoration:none; font-size:13.5px; font-weight:600; padding:8px 14px; border-radius:10px; border:1px solid var(--bd); color:var(--fg); background:var(--chip); }
  .btn.pri { background:var(--pri); color:#fff; border-color:var(--pri); }
  .nopdf { font-size:13px; color:var(--sub); }
  .empty { text-align:center; padding:48px 16px; color:var(--sub); font-size:14px; }
</style>
</head>
<body>
<header>
  <div class="wrap">
    <div class="title-row">
      <div>
        <h1>PaperBase · $hostName</h1>
        <div class="stats">共 ${papers.length} 篇文献 · $pdfCount 份可下载 PDF · 装有 PaperBase App 的手机也可用连接码一键全量同步</div>
      </div>
      <div class="top-links">
        <a class="btn" href="/download/backup.json">下载题录与笔记备份 (.json)</a>
        <a class="btn" href="/download/library.bib">导出 BibTeX (.bib)</a>
      </div>
    </div>
    <input id="q" class="search" type="search" placeholder="搜索标题、作者、年份、期刊、编号或摘要…" oninput="applyFilter()">
    ${lib.collections.isNotEmpty ? '<div class="chips"><button type="button" class="chip active" onclick="filterCol(this, \'\')">全部</button>$colChips</div>' : ''}
  </div>
</header>
<main>
  <div class="wrap">
    <div id="list" class="list">
      ${papers.isEmpty ? '<div class="empty">当前文库中还没有文献</div>' : cardsBuf.toString()}
    </div>
    <div id="emptyMatch" class="empty" style="display:none">没有匹配的文献</div>
  </div>
</main>
<script>
let activeCol = '';
function filterCol(btn, col) {
  activeCol = col;
  document.querySelectorAll('.chip').forEach(el => el.classList.remove('active'));
  btn.classList.add('active');
  applyFilter();
}
function applyFilter() {
  const q = (document.getElementById('q').value || '').trim().toLowerCase();
  const terms = q ? q.split(/\\s+/) : [];
  let shown = 0;
  document.querySelectorAll('.item').forEach(el => {
    const text = el.getAttribute('data-q') || '';
    const cols = (el.getAttribute('data-cols') || '').split('|');
    const okCol = !activeCol || cols.includes(activeCol);
    const okQ = terms.every(t => text.includes(t));
    const vis = okCol && okQ;
    el.style.display = vis ? '' : 'none';
    if (vis) shown++;
  });
  const em = document.getElementById('emptyMatch');
  if (em) em.style.display = shown === 0 ? '' : 'none';
}
</script>
</body>
</html>''';
  }

  static String _clip(String text, int max) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length <= max ? clean : '${clean.substring(0, max)}…';
  }
}

class _SingleDigestSink implements Sink<Digest> {
  late Digest digest;

  @override
  void add(Digest data) => digest = data;

  @override
  void close() {}
}
