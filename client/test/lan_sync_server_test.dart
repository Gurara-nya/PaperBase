import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/demo_backend.dart';
import 'package:paper_base/data/lan_sync_server.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/nas_http.dart';
import 'package:paper_base/data/pdf_cache_manager.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/library.dart';
import 'package:paper_base/state/notebook.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test(
    'PaperLanSyncServer supports full mobile NasHttpClient sync, Range 206 streaming, uploads & browser portal',
    () async {
      final hostDir = await Directory.systemTemp.createTemp('pb_lan_host_');
      final mobileDir = await Directory.systemTemp.createTemp('pb_lan_mobile_');
      addTearDown(() async {
        await hostDir.delete(recursive: true);
        await mobileDir.delete(recursive: true);
      });

      final hostStore = await LibraryStore.open(path: hostDir.path);
      final mobileStore = await LibraryStore.open(path: mobileDir.path);
      final sample = await DemoBackend.load();

      // Seed a local 200 KB PDF + extracted text on the desktop host
      final pdfBytes = Uint8List.fromList([
        ...utf8.encode('%PDF-1.7\n'),
        for (var i = 0; i < 200 * 1024; i++) (i * 29) % 251,
        ...utf8.encode('\n%%EOF\n'),
      ]);
      final pdfDigest = sha256.convert(pdfBytes).toString();
      final hostPdfFile = File(p.join(hostStore.papers.path, 'L01.pdf'));
      await hostPdfFile.parent.create(recursive: true);
      await hostPdfFile.writeAsBytes(pdfBytes, flush: true);

      final hostTxtFile = File(
        p.join(hostStore.root.path, 'index', 'text', 'L01.txt'),
      );
      await hostTxtFile.parent.create(recursive: true);
      await hostTxtFile.writeAsString(
        '=== 第 1 页 ===\nLocal LAN deployment without NAS.\n\n'
        '=== 第 2 页 ===\nDirect Wi-Fi streaming at 206 Partial Content.\n',
        flush: true,
      );

      final token = generateLanHostToken();
      var hostSettings = AppSettings(
        deviceName: 'Desktop-PC',
        lanHostEnabled: true,
        lanHostPort: 0,
        lanHostToken: token,
      );
      var hostLibrary = Library(
        collections: const [
          Collection(id: 'c-lan', name: '局域网测试', color: 1),
        ],
        papers: {
          'L01': Paper(
            id: 'L01',
            title: 'Zero-NAS Local Wi-Fi Paper Sync',
            authors: const ['Chen, Y.', 'Liu, H.'],
            year: 2026,
            venue: 'J. Systems',
            summary: '研究目标：无独立 NAS 时通过本机局域网同步与网页下载文献。',
            collections: const ['c-lan'],
            file: 'papers/L01.pdf',
            bytes: pdfBytes.length,
            digest: pdfDigest,
            pages: 2,
            state: IndexState.ready,
            addedAt: DateTime.utc(2026, 6, 1),
          ),
        },
        highlights: [
          Highlight(
            id: 'hl-lan-1',
            paperId: 'L01',
            page: 2,
            quote: 'Direct Wi-Fi streaming',
            note: '分片流式加载',
            createdAt: DateTime.utc(2026, 6, 1, 1),
          ),
        ],
      );
      var hostQa = <PaperQaRecord>[];
      var hostHistory = <PaperHistoryEntry>[];
      var hostNotebook = Notebook(
        notes: {
          'memo-pc': Memo(
            id: 'memo-pc',
            title: '电脑端随记',
            body: '本机直连笔记 [1]',
            sources: const [
              MemoSource(
                paperId: 'L01',
                title: 'Zero-NAS Local Wi-Fi Paper Sync',
                page: 1,
                number: 1,
                quote: 'Local LAN',
              ),
            ],
            createdAt: DateTime.utc(2026, 6, 1),
            updatedAt: DateTime.utc(2026, 6, 1),
          ),
        },
      );

      final hostBackend = await LocalBackend.open(
        hostStore,
        sample,
        readSettings: () => hostSettings,
        readLibrary: () => hostLibrary,
      );

      LanHostStatus latestStatus = const LanHostStatus();
      final server = PaperLanSyncServer(
        store: hostStore,
        bindAddress: InternetAddress.loopbackIPv4,
        readSettings: () => hostSettings,
        readLibrary: () => hostLibrary,
        readQaRecords: () => hostQa,
        readHistory: () => hostHistory,
        readNotebook: () => hostNotebook,
        readBackend: () => hostBackend,
        applyLibraryUpdate: (transform) {
          hostLibrary = transform(hostLibrary);
        },
        applyQaUpsertsAndDeletes: (upserts, deletedIds) {
          final del = deletedIds.toSet();
          final map = {
            for (final q in hostQa)
              if (!del.contains(q.id)) q.id: q,
            for (final q in upserts) q.id: q,
          };
          hostQa = map.values.toList();
        },
        recordHistoryEntry: (entry) {
          hostHistory = [entry, ...hostHistory];
        },
        applyNotebookPeerEntry: (id, rev, incoming) {
          final nextNotes = {...hostNotebook.notes};
          if (incoming == null) {
            nextNotes.remove(id);
          } else {
            nextNotes[id] = incoming;
          }
          hostNotebook = Notebook(
            notes: nextNotes,
            accepted: {...hostNotebook.accepted, id: rev},
          );
        },
        onStatus: (s) => latestStatus = s,
      );
      addTearDown(server.stop);

      await server.sync(enabled: true, port: 0, token: token);
      expect(latestStatus.running, isTrue);
      final baseUrl = 'http://127.0.0.1:${server.boundPort}';

      // 1. Mobile client connects via decoded connection code!
      final parsedCode = decodeNasConnectionCode(
        jsonEncode({
          'kind': 'paperbase-nas-connect',
          'publicUrl': '',
          'lanUrl': baseUrl,
          'token': token,
        }),
      );
      expect(parsedCode, isNotNull);

      final mobileSettings = AppSettings(
        deviceName: 'Android-Phone',
        nasEnabled: true,
        nasLanUrl: parsedCode!.lanUrl,
        nasToken: parsedCode.token,
      );
      final mobileClient = NasHttpClient(readSettings: () => mobileSettings);
      addTearDown(mobileClient.close);

      final overview = await mobileClient.fetchOverview(forceProbe: true);
      expect(mobileClient.activeRoute, NasRouteKind.lan);
      expect((overview['stats'] as Map)['papers'], 1);
      expect((overview['stats'] as Map)['pdfs'], 1);

      // 2. Progressive NDJSON bootstrap
      final bootTypes = <String>[];
      Paper? syncedPaper;
      await for (final row in mobileClient.streamBootstrapNdjson()) {
        bootTypes.add(row['type'] as String);
        if (row['type'] == 'paper') {
          syncedPaper = Paper.fromJson(
            (row['data'] as Map).cast<String, dynamic>(),
          );
        }
      }
      expect(bootTypes.first, 'header');
      expect(bootTypes.last, 'done');
      expect(syncedPaper, isNotNull);
      expect(syncedPaper!.digest, pdfDigest);

      // 3. RFC 9110 HTTP Range 206 Partial Content & ETag 304 caching
      final slice = await mobileClient.fetchPdfRange('L01', 40960, 90111);
      expect(slice.length, 49152);
      expect(slice, pdfBytes.sublist(40960, 90112));

      final pdfCache = await PdfCacheManager.open(
        store: mobileStore,
        client: mobileClient,
        readSettings: () => mobileSettings,
      );
      addTearDown(pdfCache.dispose);
      final cachedPath = await pdfCache.ensureLocalFile(syncedPaper);
      expect(cachedPath, isNotNull);
      expect(await File(cachedPath!).readAsBytes(), pdfBytes);

      // Conditional ETag check returns 304 Not Modified (0 bytes re-transferred)
      final secondCheck = await mobileClient.streamPdfToFile(
        'L01',
        File(p.join(mobileDir.path, 'unused.tmp')),
        cachedSha256: pdfDigest,
      );
      expect(secondCheck.notModified, isTrue);

      // Full-text & single-page fetch for offline mobile search
      final page2 = await mobileClient.fetchPaperPageText('L01', 2);
      expect(page2, contains('206 Partial Content'));
      final fullText = await mobileClient.fetchPaperFullText('L01');
      expect(fullText, contains('Local LAN deployment'));

      // 4. Mobile pushes annotation & notebook memo back to Desktop PC!
      final seqBefore = ((overview['stats'] as Map)['latest_seq'] as num).toInt();
      await mobileClient.pushMutations({
        'highlights': [
          Highlight(
            id: 'hl-phone-1',
            paperId: 'L01',
            page: 1,
            quote: 'Local LAN deployment',
            note: '手机上新增的批注',
            createdAt: DateTime.utc(2026, 6, 2),
          ).toJson(),
        ],
      });
      expect(
        hostLibrary.highlights.any((h) => h.id == 'hl-phone-1'),
        isTrue,
      );

      final delta = await mobileClient.fetchChanges(seqBefore);
      expect((delta['highlights'] as List).isNotEmpty, isTrue);

      final nbReply = await mobileClient.postJson('/api/v1/notebook/sync', {
        'since': 0,
        'changes': [
          {
            'id': 'memo-phone',
            'revision': 'rev-phone-1',
            'base': '',
            'data': Memo(
              id: 'memo-phone',
              title: '手机随记',
              body: '通过 Wi-Fi 回传到电脑',
              createdAt: DateTime.utc(2026, 6, 2),
              updatedAt: DateTime.utc(2026, 6, 2),
            ).toJson(),
          },
        ],
      });
      expect(nbReply['ok'], isTrue);
      expect(hostNotebook.notes.containsKey('memo-phone'), isTrue);

      // 5. Mobile Browser Download Portal (`/?token=...` -> HttpOnly Cookie -> HTML & PDF download)
      final browser = HttpClient()..autoUncompress = true;
      addTearDown(() => browser.close(force: true));

      // Unauthenticated request gets 401 login form
      final unauthReq = await browser.getUrl(Uri.parse('$baseUrl/'));
      final unauthResp = await unauthReq.close();
      expect(unauthResp.statusCode, HttpStatus.unauthorized);
      await unauthResp.drain<void>();

      // Tokenized link redirects (302) and sets HttpOnly session cookie
      final pairReq = await browser.getUrl(
        Uri.parse('$baseUrl/?token=${Uri.encodeQueryComponent(token)}'),
      );
      pairReq.followRedirects = false;
      final pairResp = await pairReq.close();
      expect(pairResp.statusCode, HttpStatus.found);
      final cookies = pairResp.cookies;
      expect(cookies.any((c) => c.name == 'pb_lan_token' && c.httpOnly), isTrue);
      await pairResp.drain<void>();

      // Subsequent `/` load with cookie renders paper list & download link
      final portalReq = await browser.getUrl(Uri.parse('$baseUrl/'));
      portalReq.cookies.addAll(cookies);
      final portalResp = await portalReq.close();
      expect(portalResp.statusCode, HttpStatus.ok);
      final html = await utf8.decodeStream(portalResp);
      expect(html, contains('Zero-NAS Local Wi-Fi Paper Sync'));
      expect(html, contains('/download/pdf/L01.pdf'));

      // Direct PDF download in mobile browser returns exact bytes + UTF-8 filename
      final dlReq = await browser.getUrl(
        Uri.parse('$baseUrl/download/pdf/L01.pdf'),
      );
      dlReq.cookies.addAll(cookies);
      final dlResp = await dlReq.close();
      expect(dlResp.statusCode, HttpStatus.ok);
      expect(
        dlResp.headers.value('content-disposition'),
        contains('attachment;'),
      );
      final downloadedBytes = await dlResp.fold<BytesBuilder>(
        BytesBuilder(copy: false),
        (b, chunk) => b..add(chunk),
      );
      expect(downloadedBytes.takeBytes(), pdfBytes);
    },
  );
}
