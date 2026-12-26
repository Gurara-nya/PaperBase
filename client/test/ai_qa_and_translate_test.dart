import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/demo_backend.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/secret_store.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test(
    'OpenAiEndpoint normalizes URLs, PdfSelectionNormalizer joins PDF wraps, and GlossaryEntry matches inflected terms',
    () {
      const ep1 = OpenAiEndpoint(
        baseUrl: 'api.openai.com',
        apiKey: 'sk-test',
        model: 'gpt-5.4-mini',
      );
      expect(
        ep1.resolve('chat/completions').toString(),
        'https://api.openai.com/v1/chat/completions',
      );

      const ep2 = OpenAiEndpoint(
        baseUrl: 'https://my-relay.example.com/v1/chat/completions/',
        apiKey: 'sk-test',
        model: 'gpt-5.4',
      );
      expect(
        ep2.resolve('models').toString(),
        'https://my-relay.example.com/v1/models',
      );

      final rawPdf = 'micro-\nchannel heat   sinks\nimprove heat transfer.\n\n第二段\n中文不断格';
      expect(
        PdfSelectionNormalizer.normalize(rawPdf),
        'microchannel heat sinks improve heat transfer.\n\n第二段中文不断格',
      );
      expect(PdfSelectionNormalizer.isShortTerm('Nusselt number'), isTrue);
      expect(
        PdfSelectionNormalizer.isShortTerm(
          'This is a complete academic sentence with many words.',
        ),
        isFalse,
      );

      final parsed = GlossaryEntry.parseLines(
        'Nusselt number = 努塞尔数\nboundary layer -> 边界层',
      );
      expect(parsed, hasLength(2));
      expect(parsed[0].appearsIn('Local Nusselt numbers increased.'), isTrue);
      expect(parsed[1].appearsIn('unrelated text'), isFalse);
    },
  );

  test(
    'SecretStore encrypts API key outside settings.json & backups, and streams grounded AI Q&A + AI Translation',
    () async {
      final tmpDir = await Directory.systemTemp.createTemp('pb_ai_test_');
      addTearDown(() async {
        try {
          await tmpDir.delete(recursive: true);
        } on Object {
          // Ignore Windows temp handle lag on teardown.
        }
      });

      final secretDir = Directory('${tmpDir.path}/secrets');
      final secrets = SecretStore(directory: () async => secretDir);
      await secrets.write(
        SecretStore.globalAiKeyName,
        'sk-proj-super-secret-9999',
      );
      expect(
        await secrets.read(SecretStore.globalAiKeyName),
        'sk-proj-super-secret-9999',
      );

      // Verify raw secret file on Windows uses DPAPI (not plaintext) and never enters backupOf()
      final rawSecretFiles = await secretDir.list().toList();
      expect(rawSecretFiles, hasLength(1));
      final rawContent = await (rawSecretFiles.first as File).readAsString();
      expect(rawContent, isNot(contains('sk-proj-super-secret-9999')));
      if (Platform.isWindows) {
        expect(rawContent.startsWith('dpapi:'), isTrue);
      }

      // Spin up a local mock OpenAI Chat Completions SSE server
      final receivedBodies = <Map<String, dynamic>>[];
      var rejectReasoningOnce = true;

      final mockAi = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => mockAi.close(force: true));

      mockAi.listen((HttpRequest req) async {
        if (req.headers.value(HttpHeaders.authorizationHeader) !=
            'Bearer sk-proj-super-secret-9999') {
          req.response.statusCode = HttpStatus.unauthorized;
          req.response.write(
            jsonEncode({
              'error': {'message': 'Invalid key'},
            }),
          );
          await req.response.close();
          return;
        }

        if (req.uri.path == '/v1/models') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'data': [
                {'id': 'gpt-5.4'},
                {'id': 'gpt-5.4-mini'},
                {'id': 'text-embedding-3-large'},
              ],
            }),
          );
          await req.response.close();
          return;
        }

        if (req.uri.path == '/v1/chat/completions') {
          final bodyStr = await utf8.decodeStream(req);
          final body = (jsonDecode(bodyStr) as Map).cast<String, dynamic>();
          receivedBodies.add(body);

          // Test automatic fallback when a compatible relay rejects `reasoning_effort`
          if (rejectReasoningOnce && body.containsKey('reasoning_effort')) {
            rejectReasoningOnce = false;
            req.response.statusCode = HttpStatus.badRequest;
            req.response.write(
              jsonEncode({
                'error': {'message': 'Unsupported parameter: reasoning_effort'},
              }),
            );
            await req.response.close();
            return;
          }

          req.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          final sysText =
              ((body['messages'] as List).first as Map)['content'].toString();
          final chunks = sysText.contains('translator')
              ? ['微通道散热器', '显著降低了压降。']
              : ['根据文献实验数据，', '微通道压降降低了 38.4% [1]。'];

          for (final piece in chunks) {
            req.response.write(
              'data: ${jsonEncode({
                'choices': [
                  {
                    'delta': {'content': piece},
                  },
                ],
              })}\n\n',
            );
            await req.response.flush();
          }
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final store = await LibraryStore.open(path: '${tmpDir.path}/lib');
      final sample = await DemoBackend.load();
      final settings = AppSettings(
        demoOffered: true,
        aiBaseUrl: 'http://127.0.0.1:${mockAi.port}/v1',
        aiModel: 'gpt-5.4-mini',
        aiQaModel: 'gpt-5.4',
        aiProxyMode: AiProxyMode.direct,
        translateGlossary: const [
          GlossaryEntry('microchannel', '微通道'),
        ],
      );

      final testPaper = Paper(
        id: 'p-ai-1',
        title: 'Microchannel Pressure Drop Study',
        authors: const ['Chen, H.'],
        year: 2026,
        state: IndexState.ready,
        addedAt: DateTime.utc(2026, 3, 1),
      );

      late final ProviderContainer container;
      final backend = await LocalBackend.open(
        store,
        sample,
        readSettings: () => container.read(settingsProvider),
        readLibrary: () => container.read(libraryProvider),
      );
      await backend.replaceSyncedKnowledge(
        const KnowledgeBase(
          items: [
            KnowledgeItem(
              id: 'p-ai-1#1',
              kind: KnowledgeKind.result,
              text: '微通道压降降低 38.4%。',
              passage: Passage(
                paperId: 'p-ai-1',
                page: 4,
                section: 'Results',
                quote: 'The microchannel pressure drop decreased by 38.4%.',
              ),
            ),
          ],
        ),
      );

      container = ProviderContainer(
        overrides: [
          storeProvider.overrideWithValue(store),
          backendProvider.overrideWithValue(backend),
          secretStoreProvider.overrideWithValue(secrets),
          savedAiApiKeyProvider.overrideWithValue('sk-proj-super-secret-9999'),
          savedSettingsProvider.overrideWithValue(settings),
          savedLibraryProvider.overrideWithValue(
            Library(papers: {'p-ai-1': testPaper}),
          ),
        ],
      );
      addTearDown(container.dispose);

      // 1. Model list filters out embeddings
      final models = await container
          .read(openAiServiceProvider)
          .listModels(
            OpenAiEndpoint.forTranslation(
              settings,
              container.read(aiApiKeyProvider),
            ),
          );
      expect(models, containsAll(['gpt-5.4', 'gpt-5.4-mini']));
      expect(models, isNot(contains('text-embedding-3-large')));

      // 2. Streaming AI Translation (with reasoning_effort fallback + glossary match)
      container.read(translationProvider.notifier).translate(
        'Micro-\nchannel heat sinks significantly reduced pressure drop.',
        paperId: 'p-ai-1',
        paperTitle: testPaper.title,
        page: 4,
      );
      for (
        var i = 0;
        i < 40 &&
            container.read(translationProvider).phase != TranslationPhase.done;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final trJob = container.read(translationProvider);
      expect(trJob.phase, TranslationPhase.done);
      expect(trJob.result, '微通道散热器显著降低了压降。');
      expect(trJob.terms, hasLength(1));

      // 3. Streaming Grounded AI Q&A uses `aiQaModel` (`gpt-5.4`), attaches `[1]` Passage, and persists to `qa_records`!
      await container
          .read(chatProvider('p-ai-1').notifier)
          .ask('压降具体降低了多少？');
      final turns = container.read(chatProvider('p-ai-1'));
      expect(turns, hasLength(1));
      expect(turns.single.done, isTrue);
      expect(turns.single.answer, contains('38.4% [1]'));
      expect(turns.single.passages, hasLength(1));
      expect(turns.single.passages.single.page, 4);
      expect(turns.single.actor, contains('gpt-5.4'));

      final savedQa = container.read(paperQaProvider('p-ai-1'));
      expect(savedQa, hasLength(1));
      expect(savedQa.single.answer, contains('38.4% [1]'));

      // Backup never leaks the global OpenAI API key
      final backup = backupOf(container.read(libraryProvider), settings);
      expect(backup, isNot(contains('sk-proj-super-secret-9999')));
    },
  );
}
