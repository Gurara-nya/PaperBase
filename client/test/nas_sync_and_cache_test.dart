import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/demo_backend.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/nas_http.dart';
import 'package:paper_base/data/pdf_cache_manager.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/state/state.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('default cache limit is unlimited (0) and backup strips nasToken', () {
    const defaults = AppSettings();
    expect(defaults.cacheMaxBytes, 0);
    expect(formatCacheLimitLabel(defaults.cacheMaxBytes), '无上限');

    final configured = defaults.copyWith(
      nasEnabled: true,
      nasPublicUrl: 'https://64.83.35.203:7424',
      nasLanUrl: 'http://192.168.31.31:7424',
      nasToken: 'pbs_super_secret_token_do_not_leak',
    );
    final code = encodeNasConnectionCode(configured);
    final decoded = decodeNasConnectionCode(code);
    expect(decoded, isNotNull);
    expect(decoded!.publicUrl, 'https://64.83.35.203:7424');
    expect(decoded.lanUrl, 'http://192.168.31.31:7424');
    expect(decoded.token, 'pbs_super_secret_token_do_not_leak');

    final backupText = backupOf(const Library(), configured);
    expect(backupText, isNot(contains('pbs_super_secret_token_do_not_leak')));
  });

  test(
    'NDJSON bootstrap, 206 Range block streaming, unlimited cache, digest update & force refresh, Q&A + history sync',
    () async {
      final tmpDir = await Directory.systemTemp.createTemp('pb_nas_client_');
      addTearDown(() async {
        try {
          await tmpDir.delete(recursive: true);
        } on Object {
          // Ignore Windows temp handle lag on test teardown.
        }
      });

      // Mock NAS server with 900 KB PDF (4 blocks of 256 KB)
      var serverPdf = Uint8List.fromList([
        ...utf8.encode('%PDF-1.7\n'),
        for (var i = 0; i < 900 * 1024; i++) (i * 17) & 0xFF,
        ...utf8.encode('\n%%EOF\n'),
      ]);
      var serverSha = sha256.convert(serverPdf).toString();
      var serverSeq = 10;
      var rangeHits = 0;
      var fullHits = 0;
      var forceHits = 0;
      final pushedPayloads = <Map<String, dynamic>>[];

      final mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => mockServer.close(force: true));

      mockServer.listen((HttpRequest req) async {
        req.response.headers.set('X-PaperBase-Protocol', '1');
        final path = req.uri.path;
        if (path == '/api/v1/ping') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'ok': true, 'protocol': 1}));
          await req.response.close();
          return;
        }
        if (req.headers.value(HttpHeaders.authorizationHeader) !=
            'Bearer pbs_unit_tok') {
          req.response.statusCode = HttpStatus.unauthorized;
          req.response.write(jsonEncode({'ok': false, 'error': 'unauth'}));
          await req.response.close();
          return;
        }

        if (path == '/api/v1/overview') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'ok': true,
              'stats': {'latest_seq': serverSeq, 'papers': 1, 'pdfs': 1},
            }),
          );
          await req.response.close();
          return;
        }

        if (path == '/api/v1/stream/bootstrap') {
          req.response.headers.contentType = ContentType(
            'application',
            'x-ndjson',
            charset: 'utf-8',
          );
          final rows = [
            {'type': 'header', 'seq': serverSeq, 'collections': []},
            {
              'type': 'paper',
              'data': {
                'id': 'p-stream-1',
                'title': 'Streaming CFD Heat Transfer',
                'authors': ['Li, M.'],
                'year': 2026,
                'file': 'papers/p-stream-1.pdf',
                'bytes': serverPdf.length,
                'digest': serverSha,
                'pages': 12,
                'state': 'ready',
                'addedAt': '2026-02-01T00:00:00Z',
              },
            },
            {
              'type': 'item',
              'data': {
                'id': 'p-stream-1#1',
                'paperId': 'p-stream-1',
                'kind': 'result',
                'text': '对流换热系数提升了 42%。',
                'quote': 'The convective heat transfer coefficient increased by 42%.',
                'page': 5,
                'section': 'Results',
                'concepts': [],
              },
            },
            {
              'type': 'qa',
              'data': {
                'id': 'qa-init-1',
                'paperId': 'p-stream-1',
                'question': '换热提升了多少？',
                'answer': '对流换热系数提升了 42% [1]',
                'passages': [
                  {
                    'paperId': 'p-stream-1',
                    'page': 5,
                    'quote':
                        'The convective heat transfer coefficient increased by 42%.',
                  },
                ],
                'actor': 'MacBook',
                'createdAt': '2026-02-02T00:00:00Z',
              },
            },
            {'type': 'done', 'seq': serverSeq},
          ];
          for (final r in rows) {
            req.response.writeln(jsonEncode(r));
            await req.response.flush();
          }
          await req.response.close();
          return;
        }

        if (path == '/api/v1/history' ||
            path == '/api/v1/papers/p-stream-1/history') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'history': [
                {
                  'seq': serverSeq,
                  'paperId': 'p-stream-1',
                  'entityType': 'paper',
                  'entityId': 'p-stream-1',
                  'action': 'import',
                  'summary': '迁入文献《Streaming CFD Heat Transfer》',
                  'actor': 'migration',
                  'createdAt': '2026-02-01T00:00:00Z',
                },
              ],
            }),
          );
          await req.response.close();
          return;
        }

        if (path == '/api/v1/changes') {
          final since = int.parse(req.uri.queryParameters['since'] ?? '0');
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'since': since,
              'cursor': serverSeq,
              'has_more': false,
              'papers': since < serverSeq
                  ? [
                      {
                        'id': 'p-stream-1',
                        'title': 'Streaming CFD Heat Transfer',
                        'authors': ['Li, M.'],
                        'year': 2026,
                        'file': 'papers/p-stream-1.pdf',
                        'bytes': serverPdf.length,
                        'digest': serverSha,
                        'pages': 12,
                        'state': 'ready',
                        'addedAt': '2026-02-01T00:00:00Z',
                      },
                    ]
                  : [],
              'deleted_papers': [],
              'collections': [],
              'deleted_collections': [],
              'highlights': [],
              'deleted_highlights': [],
              'qa_records': [],
              'deleted_qa_records': [],
              'reviews': [],
              'deleted_reviews': [],
              'history': [],
            }),
          );
          await req.response.close();
          return;
        }

        if (path == '/api/v1/sync/push' && req.method == 'POST') {
          final raw = await utf8.decodeStream(req);
          pushedPayloads.add((jsonDecode(raw) as Map).cast<String, dynamic>());
          serverSeq++;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'ok': true, 'seq': serverSeq}));
          await req.response.close();
          return;
        }

        if (path == '/api/v1/papers/p-stream-1/pdf') {
          final force = req.uri.queryParameters['force'] == '1';
          if (force) {
            forceHits++;
          }
          final inm = req.headers.value(HttpHeaders.ifNoneMatchHeader);
          if (!force && inm == '"$serverSha"') {
            req.response.statusCode = HttpStatus.notModified;
            await req.response.close();
            return;
          }
          final range = req.headers.value(HttpHeaders.rangeHeader);
          req.response.headers.set(HttpHeaders.etagHeader, '"$serverSha"');
          req.response.headers.set('X-PaperBase-Sha256', serverSha);
          if (range != null && range.startsWith('bytes=')) {
            rangeHits++;
            final parts = range.substring(6).split('-');
            final start = int.parse(parts[0]);
            final end = int.parse(parts[1]).clamp(0, serverPdf.length - 1);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${serverPdf.length}',
            );
            final slice = Uint8List.sublistView(serverPdf, start, end + 1);
            req.response.contentLength = slice.length;
            req.response.add(slice);
            await req.response.close();
            return;
          }
          fullHits++;
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = serverPdf.length;
          req.response.add(serverPdf);
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final store = await LibraryStore.open(path: tmpDir.path);
      final sample = await DemoBackend.load();
      final baseUrl = 'http://127.0.0.1:${mockServer.port}';
      final settings = AppSettings(
        demoOffered: true,
        nasEnabled: true,
        nasLanUrl: baseUrl,
        nasToken: 'pbs_unit_tok',
        deviceName: 'Test-PC',
      );

      late final ProviderContainer container;
      final nasClient = NasHttpClient(
        readSettings: () => container.read(settingsProvider),
      );
      final cacheMgr = await PdfCacheManager.open(
        store: store,
        client: nasClient,
        readSettings: () => container.read(settingsProvider),
      );
      final backend = await LocalBackend.open(
        store,
        sample,
        readSettings: () => container.read(settingsProvider),
        readLibrary: () => container.read(libraryProvider),
      );

      container = ProviderContainer(
        overrides: [
          storeProvider.overrideWithValue(store),
          backendProvider.overrideWithValue(backend),
          nasHttpClientProvider.overrideWithValue(nasClient),
          pdfCacheManagerProvider.overrideWithValue(cacheMgr),
          savedSettingsProvider.overrideWithValue(settings),
        ],
      );
      addTearDown(container.dispose);

      // 1. Progressive NDJSON bootstrap populates papers, knowledge, Q&A & history without downloading PDF!
      final synced = await container.read(nasSyncProvider.notifier).syncNow();
      expect(synced, isTrue);
      final syncedPaper = container.read(libraryProvider).papers['p-stream-1'];
      expect(syncedPaper, isNotNull);
      expect(syncedPaper!.digest, serverSha);
      expect(container.read(paperQaProvider('p-stream-1')), hasLength(1));
      expect(container.read(historyForPaperProvider('p-stream-1')), isNotEmpty);
      expect(cacheMgr.isLocallyCurrent(syncedPaper), isFalse);
      expect(fullHits, 0);
      expect(rangeHits, 0);

      // 2. Opening paper returns on-demand HTTP Range streamer (PdfDocumentRefCustom)
      final ref = cacheMgr.readerRefOf(syncedPaper);
      expect(ref, isA<PdfDocumentRefCustom>());
      final customRef = ref! as PdfDocumentRefCustom;
      final outBuf = Uint8List(1024);
      // Random-access read in block #1 (offset 300,000) fetches ONLY one 256 KiB Range slice!
      final nRead = await customRef.read(outBuf, 300000, 1024);
      expect(nRead, 1024);
      expect(outBuf, Uint8List.sublistView(serverPdf, 300000, 301024));
      expect(rangeHits, greaterThanOrEqualTo(1));
      expect(fullHits, 0);

      // Wait briefly for gentle background block completion to promote to permanent local cache
      for (var i = 0; i < 40 && !cacheMgr.isLocallyCurrent(syncedPaper); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(cacheMgr.isLocallyCurrent(syncedPaper), isTrue);

      // 3. Subsequent local access uses cached file with ZERO full network downloads
      final hitsBefore = fullHits + rangeHits;
      final localPath = await cacheMgr.ensureLocalFile(syncedPaper);
      expect(localPath, isNotNull);
      expect(await File(localPath!).length(), serverPdf.length);
      expect(fullHits + rangeHits, hitsBefore);

      // 4. Asking a new Q&A question persists locally AND pushes to NAS
      await container
          .read(chatProvider('p-stream-1').notifier)
          .ask('换热系数提升了多少');
      expect(container.read(paperQaProvider('p-stream-1')), hasLength(2));
      await container.read(nasSyncProvider.notifier).syncNow();
      expect(
        pushedPayloads.any((p) => (p['qa_records'] as List?)?.isNotEmpty ?? false),
        isTrue,
      );

      // 5. Modifying PDF on NAS invalidates local cache via delta sync digest check!
      serverPdf = Uint8List.fromList([
        ...serverPdf,
        ...utf8.encode('%UpdatedOnNAS\n'),
      ]);
      serverSha = sha256.convert(serverPdf).toString();
      serverSeq += 5;
      await container.read(nasSyncProvider.notifier).syncNow();
      final updatedPaper = container.read(libraryProvider).papers['p-stream-1']!;
      expect(updatedPaper.digest, serverSha);
      expect(cacheMgr.isLocallyCurrent(updatedPaper), isFalse);

      // Re-ensuring local file pulls updated PDF
      await cacheMgr.ensureLocalFile(updatedPaper);
      expect(cacheMgr.isLocallyCurrent(updatedPaper), isTrue);
      expect(await File(localPath).length(), serverPdf.length);

      // 6. Manual force refresh (?force=1) re-pulls even when digest already matches!
      final beforeForce = forceHits;
      final forcedOk = await container
          .read(nasSyncProvider.notifier)
          .forcePullPaperPdf(updatedPaper);
      expect(forcedOk, isTrue);
      expect(forceHits, beforeForce + 1);
    },
  );
}
