import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/demo_backend.dart';
import 'package:paper_base/data/local_backend.dart';
import 'package:paper_base/data/nas_http.dart';
import 'package:paper_base/data/pdf_cache_manager.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/tools/remote_agent_page.dart';
import 'package:paper_base/state/state.dart';

import 'app.dart';

void main() {
  setUpAll(loadFonts);

  test('RemoteAgentConfig parses models, presets, workers and efforts', () {
    final cfg = RemoteAgentConfig.fromJson({
      'default_model': 'gpt-6.3-astra',
      'default_effort': 'xhigh',
      'active_preset_id': 'deep_full',
      'summary_spec': kDefaultRemoteSummarySpec,
      'prompt_template': '模板 {{paper_list}}',
      'presets': [
        {
          'id': 'deep_full',
          'name': '完整深度解析',
          'description': '四要素',
          'template': '模板 {{paper_list}}',
          'builtin': true,
        },
        {
          'id': 'custom-1',
          'name': '自定义',
          'description': '我的模板',
          'template': '自定 {{paper_list}}',
          'builtin': false,
        },
      ],
      'models': [
        {
          'id': 'gpt-6.3-astra',
          'displayName': 'GPT-6.3-Astra',
          'supportedReasoningEfforts': ['low', 'medium', 'high', 'xhigh', 'max'],
        },
      ],
      'workers': [
        {
          'worker_id': 'win-pc-codex',
          'name': '家里台式机 · Codex',
          'online': true,
          'status': 'idle',
          'codex_version': 'codex-cli 0.180.0',
        },
      ],
    });

    expect(cfg.defaultModel, 'gpt-6.3-astra');
    expect(cfg.defaultEffort, 'xhigh');
    expect(cfg.presets.length, 2);
    expect(cfg.workers.single.online, isTrue);
    expect(cfg.workers.single.statusLabel, '在线空闲');
    expect(cfg.effortsForModel('gpt-6.3-astra'), contains('max'));
    expect(remoteEffortLabel('xhigh'), '极高 · XHigh');
  });

  test(
    'RemoteAgentNotifier syncs config edits, enqueues job with injected prompt, cancels and retries',
    () async {
      final prevHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevHttp);

      final tmpDir = await Directory.systemTemp.createTemp('pb_remote_agent_');
      addTearDown(() async {
        try {
          await tmpDir.delete(recursive: true);
        } on Object {
          // Ignore temp cleanup lag on Windows.
        }
      });

      var configJson = <String, dynamic>{
        'default_model': 'gpt-6.3-astra',
        'default_effort': 'high',
        'active_preset_id': 'deep_full',
        'summary_spec': kDefaultRemoteSummarySpec,
        'prompt_template': '分析 {{paper_list}}\n{{summary_spec}}\n{{extra_instructions}}',
        'custom_presets': <Map<String, dynamic>>[],
        'presets': [
          {
            'id': 'deep_full',
            'name': '完整深度解析（推荐）',
            'description': '通读全文四要素',
            'template': '分析 {{paper_list}}\n{{summary_spec}}\n{{extra_instructions}}',
            'builtin': true,
          },
        ],
        'models': [
          {
            'id': 'gpt-6.3-astra',
            'displayName': 'GPT-6.3-Astra',
            'supportedReasoningEfforts': ['low', 'medium', 'high', 'xhigh', 'max'],
          },
          {
            'id': 'gpt-6.2-sol',
            'displayName': 'GPT-6.2-Sol',
            'supportedReasoningEfforts': ['low', 'medium', 'high'],
          },
        ],
        'workers': [
          {
            'worker_id': 'win-pc-codex',
            'name': 'WIN-PC · Codex',
            'online': true,
            'status': 'idle',
          },
        ],
      };

      final jobs = <Map<String, dynamic>>[];
      var seq = 1;
      var nextJobSeq = 1;

      final mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => mockServer.close(force: true));

      mockServer.listen((HttpRequest req) async {
        req.response.headers.set('X-PaperBase-Protocol', '1');
        req.response.headers.contentType = ContentType.json;
        final path = req.uri.path;
        if (path == '/api/v1/ping') {
          req.response.write(jsonEncode({'ok': true, 'protocol': 1}));
          await req.response.close();
          return;
        }
        if (path == '/api/v1/overview') {
          req.response.write(
            jsonEncode({
              'ok': true,
              'stats': {'latest_seq': seq, 'papers': 1},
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
          req.response.writeln(
            jsonEncode({'type': 'header', 'seq': seq, 'collections': []}),
          );
          req.response.writeln(jsonEncode({'type': 'done', 'seq': seq}));
          await req.response.close();
          return;
        }
        if (path == '/api/v1/changes') {
          req.response.write(jsonEncode({'cursor': seq, 'papers': []}));
          await req.response.close();
          return;
        }
        if (path == '/api/v1/sync/push') {
          await utf8.decoder.bind(req).join();
          req.response.write(jsonEncode({'ok': true, 'seq': seq}));
          await req.response.close();
          return;
        }
        if (path == '/api/v1/agent/config' && req.method == 'GET') {
          req.response.write(jsonEncode({'ok': true, 'config': configJson}));
          await req.response.close();
          return;
        }
        if (path == '/api/v1/agent/config' && req.method == 'PUT') {
          final body =
              jsonDecode(await utf8.decoder.bind(req).join())
                  as Map<String, dynamic>;
          configJson = {
            ...configJson,
            if (body['default_model'] != null)
              'default_model': body['default_model'],
            if (body['default_effort'] != null)
              'default_effort': body['default_effort'],
            if (body['summary_spec'] != null)
              'summary_spec': body['summary_spec'],
          };
          req.response.write(jsonEncode({'ok': true, 'config': configJson}));
          await req.response.close();
          return;
        }
        if (path == '/api/v1/agent/jobs' && req.method == 'GET') {
          req.response.write(
            jsonEncode({
              'ok': true,
              'jobs': jobs,
              'workers': configJson['workers'],
            }),
          );
          await req.response.close();
          return;
        }
        if (path == '/api/v1/agent/jobs' && req.method == 'POST') {
          final body =
              jsonDecode(await utf8.decoder.bind(req).join())
                  as Map<String, dynamic>;
          final jid = 'job-test-${nextJobSeq++}';
          final job = <String, dynamic>{
            'id': jid,
            'paper_ids': body['paper_ids'],
            'paper_titles': ['测试石蜡燃烧论文'],
            'mode': body['preset_id'] ?? 'deep_full',
            'model': body['model'] ?? configJson['default_model'],
            'effort': body['effort'] ?? configJson['default_effort'],
            'extra_instructions': body['extra_instructions'] ?? '',
            'rendered_prompt':
                '渲染提示词：${body['paper_ids']} | ${body['extra_instructions'] ?? ''}',
            'status': 'queued',
            'progress_phase': '已入队，等待电脑执行节点接单',
            'created_at': DateTime.now().toIso8601String(),
          };
          jobs.insert(0, job);
          req.response.write(jsonEncode({'ok': true, 'job': job}));
          await req.response.close();
          return;
        }
        if (path == '/api/v1/agent/jobs' && req.method == 'DELETE') {
          final before = jobs.length;
          jobs.removeWhere(
            (j) =>
                j['status'] == 'done' ||
                j['status'] == 'failed' ||
                j['status'] == 'canceled',
          );
          req.response.write(
            jsonEncode({'ok': true, 'deleted': before - jobs.length}),
          );
          await req.response.close();
          return;
        }
        if (path.endsWith('/cancel') && req.method == 'POST') {
          final jid = path.split('/')[5];
          final idx = jobs.indexWhere((j) => j['id'] == jid);
          jobs[idx] = {...jobs[idx], 'status': 'canceled', 'progress_phase': '已取消'};
          req.response.write(jsonEncode({'ok': true, 'job': jobs[idx]}));
          await req.response.close();
          return;
        }
        if (path.endsWith('/retry') && req.method == 'POST') {
          final jid = path.split('/')[5];
          final body =
              jsonDecode(await utf8.decoder.bind(req).join())
                  as Map<String, dynamic>;
          final old = jobs.firstWhere((j) => j['id'] == jid);
          final cloned = {
            ...old,
            'id': 'job-test-${nextJobSeq++}',
            'effort': body['effort'] ?? old['effort'],
            'status': 'queued',
            'progress_phase': '已入队',
          };
          jobs.insert(0, cloned);
          req.response.write(jsonEncode({'ok': true, 'job': cloned}));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        req.response.write(jsonEncode({'ok': false, 'error': 'not found'}));
        await req.response.close();
      });

      final store = await LibraryStore.open(path: tmpDir.path);
      final settings = AppSettings(
        nasEnabled: true,
        nasLanUrl: 'http://127.0.0.1:${mockServer.port}',
        nasToken: 'pbs_test',
      );
      final sample = await DemoBackend.load();
      late final ProviderContainer container;
      final nasClient = NasHttpClient(
        readSettings: () => container.read(settingsProvider),
      );
      final pdfCache = await PdfCacheManager.open(
        store: store,
        client: nasClient,
        readSettings: () => container.read(settingsProvider),
        onCacheChanged: () {},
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
          savedSettingsProvider.overrideWithValue(settings),
          savedLibraryProvider.overrideWithValue(const Library()),
          backendProvider.overrideWithValue(backend),
          nasHttpClientProvider.overrideWithValue(nasClient),
          pdfCacheManagerProvider.overrideWithValue(pdfCache),
        ],
      );
      addTearDown(() async {
        await store.flush();
        container.dispose();
      });

      final notifier = container.read(remoteAgentProvider.notifier);
      await notifier.refresh();

      final s1 = container.read(remoteAgentProvider);
      expect(s1.loaded, isTrue);
      expect(s1.hasOnlineWorker, isTrue);
      expect(s1.config.defaultModel, 'gpt-6.3-astra');

      // Update default model, thinking effort & four-element summary spec
      await notifier.saveConfig(
        defaultModel: 'gpt-6.2-sol',
        defaultEffort: 'max',
        summarySpec: '自定义四要素：为什么、是什么、怎么做、效果如何。',
      );
      expect(container.read(remoteAgentProvider).config.defaultModel, 'gpt-6.2-sol');
      expect(container.read(remoteAgentProvider).config.defaultEffort, 'max');

      // Enqueue job from mobile with custom injected instructions
      final job = await notifier.enqueueJob(
        paperIds: const ['F02'],
        presetId: 'deep_full',
        model: 'gpt-6.3-astra',
        effort: 'xhigh',
        extraInstructions: '请重点分析尾缘回流区自燃机理。',
      );
      expect(job.status, RemoteJobStatus.queued);
      expect(job.model, 'gpt-6.3-astra');
      expect(job.effort, 'xhigh');
      expect(job.extraInstructions, contains('尾缘回流区'));
      expect(container.read(remoteAgentProvider).activeJobForPaper('F02'), isNotNull);

      // Cancel and retry with upgraded effort
      final canceled = await notifier.cancelJob(job.id);
      expect(canceled.status, RemoteJobStatus.canceled);

      final retried = await notifier.retryJob(job.id, effort: 'max');
      expect(retried.status, RemoteJobStatus.queued);
      expect(retried.effort, 'max');

      // Clear finished/canceled jobs while keeping active queued job intact
      final cleared = await notifier.clearFinishedJobs();
      expect(cleared, 1);
      expect(
        container.read(remoteAgentProvider).jobs.map((j) => j.id).toList(),
        [retried.id],
      );

      // Compact refresh preserves heavy fields loaded via refreshJob
      final merged = job.mergeCompactFrom(
        RemoteAnalysisJob(
          id: job.id,
          paperIds: job.paperIds,
          status: RemoteJobStatus.running,
          progressPhase: '正在精读第 1 页…',
          createdAt: job.createdAt,
        ),
      );
      expect(merged.progressPhase, '正在精读第 1 页…');
      expect(merged.renderedPrompt, job.renderedPrompt);

      // Paper.withFileOf clamps out-of-range lastPage when replaced by shorter PDF
      final longRead = Paper(
        id: 'F02',
        title: 'Old Long Draft',
        file: 'papers/F02.pdf',
        digest: 'sha-old',
        pages: 24,
        lastPage: 20,
        lastSpot: 0.5,
        addedAt: DateTime(2026, 2, 1),
      );
      final shortReplacement = Paper(
        id: 'p-new',
        title: 'Replacement',
        file: 'papers/F02.pdf',
        digest: 'sha-new',
        pages: 11,
        addedAt: DateTime(2026, 2, 2),
      );
      final replaced = longRead.withFileOf(shortReplacement);
      expect(replaced.pages, 11);
      expect(replaced.lastPage, 11);
      expect(replaced.lastSpot, 0);
    },
  );

  for (final (label, size) in [
    ('phone', TestApp.phone),
    ('desktop', TestApp.wide),
  ]) {
    testWidgets('RemoteAgentPage and analyze sheet render cleanly on $label', (
      tester,
    ) async {
      final paper = Paper(
        id: 'F02',
        title: 'Critical conditions for self-ignition of a paraffin slab',
        authors: const ['Usanov, V. A.'],
        year: 2026,
        venue: 'Acta Astronautica',
        file: 'papers/F02.pdf',
        pages: 11,
        addedAt: DateTime(2026, 2, 1),
      );
      final app = await TestApp.open(
        tester,
        size: size,
        settings: const AppSettings(
          autoIndex: false,
          nasEnabled: true,
          nasLanUrl: 'http://127.0.0.1:1',
          nasToken: 'pbs_ui_test',
        ),
        library: Library(papers: {paper.id: paper}),
      );
      // Open Tools -> RemoteAgentPage
      await app.go(AppTab.tools);
      await app.tap(RemoteAgentPage.title);
      expect(find.byType(RemoteAgentPage), findsOneWidget);
      expect(find.textContaining('核心概括四要素规范'), findsOneWidget);
      expect(find.textContaining('默认思考等级'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Go to Library -> open paper -> verify 核心概括 & open RemoteAnalyzeSheet
      await app.go(AppTab.library);
      await app.tap(paper.title);
      expect(find.text('核心概括'), findsOneWidget);
      await app.tap(label == 'phone' ? '解析' : 'Agent 解析');
      expect(find.text('远程 Agent 解析'), findsOneWidget);
      expect(find.text('思考等级 (Reasoning Effort)'), findsOneWidget);
      expect(find.textContaining('本次注入提示词'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await app.close();
    });
  }

  testWidgets(
    'RemoteAnalyzeSheet preserves customized global promptTemplate and warns when PDF is missing',
    (tester) async {
      final noPdfPaper = Paper(
        id: 'M01',
        title: 'Metadata-only combustion record',
        authors: const ['Lin, H.'],
        year: 2026,
        state: IndexState.noFile,
        addedAt: DateTime(2026, 3, 1),
      );
      final app = await TestApp.open(
        tester,
        size: TestApp.wide,
        settings: const AppSettings(
          autoIndex: false,
          nasEnabled: true,
          nasLanUrl: 'http://127.0.0.1:1',
          nasToken: 'pbs_ui_test',
        ),
        library: Library(papers: {noPdfPaper.id: noPdfPaper}),
      );

      // Seed a customized global promptTemplate on active preset `deep_full`
      app.state
          .read(remoteAgentProvider.notifier)
          .seedForTest(
            RemoteAgentState(
              loaded: true,
              config: const RemoteAgentConfig(
                activePresetId: 'deep_full',
                promptTemplate: '用户全局定制提示词：重点核查无量纲参数 {{paper_list}}',
                presets: [
                  RemotePromptPreset(
                    id: 'deep_full',
                    name: '完整深度解析（推荐）',
                    template: '内置默认模板 {{paper_list}}',
                    builtin: true,
                  ),
                ],
              ),
              jobs: [
                RemoteAnalysisJob(
                  id: 'job-done-1',
                  paperIds: const ['M01'],
                  paperTitles: const ['Metadata-only combustion record'],
                  status: RemoteJobStatus.done,
                  resultSummary: '已完成测试解析',
                  createdAt: DateTime(2026, 3, 1, 12),
                ),
              ],
            ),
          );

      await app.go(AppTab.tools);
      await app.tap(RemoteAgentPage.title);
      await tester.drag(
        find.descendant(
          of: find.byType(RemoteAgentPage),
          matching: find.byType(Scrollable),
        ).first,
        const Offset(0, -640),
      );
      await app.run(400);
      expect(find.textContaining('清理已结束'), findsOneWidget);
      expect(find.textContaining('已完成 (1)'), findsOneWidget);

      await app.go(AppTab.library);
      await app.tap(noPdfPaper.title);
      await app.tap('Agent 解析');
      expect(find.textContaining('尚未关联 PDF 原文'), findsOneWidget);
      expect(find.text('先补上 PDF…'), findsOneWidget);

      await tester.ensureVisible(find.text('展开修改四要素概括规范与完整提示词'));
      await app.run(300);
      await app.tap('展开修改四要素概括规范与完整提示词');
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -320));
      await app.run(300);
      expect(
        find.textContaining('用户全局定制提示词：重点核查无量纲参数'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await app.close();
    },
  );
}
