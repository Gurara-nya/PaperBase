import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/paper_reading.dart';
import 'package:paper_base/data/reading_answer.dart';
import 'package:paper_base/data/reading_tools.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final paper = Paper(
    id: 'P42',
    title: 'Optical measurements',
    pages: 12,
    file: 'restricted/sample.pdf',
    addedAt: DateTime.utc(2025),
  );
  final pages = [
    for (var i = 1; i <= 12; i++)
      i == 5
          ? 'An interferometer measures local thickness. Equation (7).'
          : 'Confidential test sentence $i.',
  ];
  final image = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
  late List<Map<String, dynamic>> requests;
  late ReadingTools tools;
  late int loads;
  late int renders;
  late bool allowed;
  late bool current;
  late HttpServer server;
  late Future<void> Function(HttpResponse response, Map<String, dynamic> body)
  respond;
  setUp(() async {
    requests = [];
    loads = 0;
    renders = 0;
    allowed = true;
    current = true;
    tools = ReadingTools(
      papers: [paper],
      imagesAllowed: () => allowed,
      isCurrent: (_) => current,
      load: (p) async {
        loads++;
        return PaperReading(p, pages);
      },
      render: (p, n, r) async {
        renders++;
        return image;
      },
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = jsonDecode(
        await utf8.decoder.bind(req).join(),
      ) as Map<String, dynamic>;
      requests.add(body);
      try {
        await respond(req.response, body);
      } finally {
        await req.response.close();
      }
    });
  });
  tearDown(() async {
    await server.close(force: true);
  });

  Future<ReadingAnswer> run() async {
    const service = OpenAiService();
    return streamReadingAnswer(
      access: tools,
      question: '请根据式（7）解释测量误差',
      priorTurns: const [],
      service: service,
      thinkingLevel: AiThinkingLevel.auto,
      endpoint: OpenAiEndpoint(
        baseUrl: 'http://127.0.0.1:${server.port}',
        apiKey: 'local-test',
        model: 'local-test',
        proxyMode: AiProxyMode.direct,
      ),
    ).last;
  }

  void jsonReply(HttpResponse r, Map<String, dynamic> msg) {
    r.headers.contentType = ContentType.json;
    r.write(
      jsonEncode({
        'choices': [
          {
            'message': {'role': 'assistant', ...msg},
          },
        ],
      }),
    );
  }

  Map<String, dynamic> call(
    String id,
    String name,
    Map<String, dynamic> args,
  ) => {
    'id': id,
    'type': 'function',
    'function': {
      'name': name,
      'arguments': jsonEncode({'paper_id': paper.id, ...args}),
    },
  };
  void sse(HttpResponse r, List<Map<String, dynamic>> parts) {
    r.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    for (final part in parts) {
      r.write(
        'data: ${jsonEncode({
          'choices': [
            {'delta': part},
          ],
        })}\n\n',
      );
    }
    r.write('data: [DONE]\n\n');
  }

  test(
    'no tool call sends neither body nor file path, and does not open a PDF',
    () async {
      respond = (r, b) async => jsonReply(r, {'content': '仅需题名即可回答。'});
      final answer = await run();
      expect(answer.coverage, contains('仅题录'));
      expect(loads, 0);
      expect(renders, 0);
      expect(requests.single['tools'], hasLength(3));
      final sent = jsonEncode(requests);
      expect(sent, isNot(contains(paper.file)));
      expect(sent, isNot(contains('image_url')));
      for (final page in pages) {
        expect(sent, isNot(contains(page)));
      }
    },
  );

  test('fragmented and parallel tool calls attach only requested pages, with page-level image provenance', () async {
    respond = (r, b) async {
      if (requests.length == 1) {
        jsonReply(r, {
          'tool_calls': [
            call('lookup', 'search_paper', {'query': 'interferometer'}),
          ],
        });
      } else if (requests.length == 2) {
        sse(r, [
          {
            'tool_calls': [
              {
                'index': 0,
                'id': 'read',
                'type': 'function',
                'function': {
                  'name': 'read_',
                  'arguments': '{"paper_id":"P42","pages":[',
                },
              },
              {
                'index': 1,
                'id': 'image',
                'type': 'function',
                'function': {
                  'name': 'view_page',
                  'arguments': '{"paper_id":"P42","page":',
                },
              },
            ],
          },
          {
            'tool_calls': [
              {
                'index': 1,
                'function': {'arguments': '6,"region":"top"}'},
              },
              {
                'index': 0,
                'function': {'name': 'pages', 'arguments': '4]}'},
              },
            ],
          },
        ]);
      } else {
        sse(r, [
          {'content': '公式 ['},
          {'content': '3] 与文字 [1][2]。'},
        ]);
      }
    };
    final outcome = await run();
    expect(requests, hasLength(3));
    expect(loads, 1);
    expect(renders, 1);
    final messages = requests.last['messages'] as List;
    expect(messages.map((m) => m['role']), [
      'system',
      'user',
      'assistant',
      'tool',
      'assistant',
      'tool',
      'tool',
      'user',
    ]);
    expect(messages[5]['tool_call_id'], 'read');
    expect(messages[6]['tool_call_id'], 'image');
    expect(messages[3]['content'], contains(pages[4]));
    expect(messages[5]['content'], contains(pages[3]));
    expect(jsonEncode(messages), isNot(contains(pages[9])));
    expect(
      messages.last['content'][1]['image_url']['url'],
      'data:image/png;base64,${base64Encode(image)}',
    );
    expect(outcome.text, '公式 [1] 与文字 [2][3]。');
    expect(outcome.passages.map((p) => p.page), [6, 5, 4]);
    expect(outcome.passages.first.quote, isEmpty);
    expect(outcome.passages.first.section, contains('上半页'));
    expect(outcome.coverage, contains('原图 第 6 页'));
    final memo = MemoSource.passage(outcome.passages.first, paper);
    expect(memo.page, 6);
    expect(memo.section, contains('PDF 原图'));
    expect(jsonEncode(memo.toJson()), isNot(contains('base64')));
  });

  test('read-only access rejects invalid scope, page and region, and enforces one image per region', () async {
    for (final data in [
      '{"paper_id":"../folder","page":1}',
      '{"paper_id":"P42","page":0}',
      '{"paper_id":"P42","page":13}',
      '{"paper_id":"P42","page":4,"region":"raw"}',
      '{wrong',
    ]) {
      await tools.invoke('view_page', data);
    }
    expect(renders, 0);
    const valid = '{"paper_id":"P42","page":3}';
    await tools.invoke('view_page', valid);
    await tools.invoke('view_page', valid);
    expect(renders, 1);
    current = false;
    await tools.invoke('view_page', '{"paper_id":"P42","page":4}');
    expect(renders, 1);
    expect(loads, 0);
  });

  test('image permission can be turned off and persists without changing other settings', () async {
    allowed = false;
    expect(tools.schema, hasLength(2));
    await tools.invoke('view_page', '{"paper_id":"P42","page":3}');
    expect(renders, 0);
    const original = AppSettings();
    expect(original.qaPageImages, isTrue);
    final saved = original.copyWith(qaPageImages: false);
    expect(AppSettings.fromJson(saved.toJson()).qaPageImages, isFalse);
  });

  test('image rejection retries only with bounded text, no image claim or base64 survives', () async {
    respond = (r, b) async {
      if (requests.length == 1) {
        jsonReply(r, {
          'tool_calls': [
            call('figure', 'view_page', {'page': 11, 'region': 'full'}),
          ],
        });
      } else if (requests.length == 2) {
        r.statusCode = 400;
        r.write('This model does not support image input');
      } else {
        jsonReply(r, {'content': '文字依据。'});
      }
    };
    final result = await run();
    expect(requests, hasLength(3));
    expect(result.coverage, contains('接口不支持原图'));
    expect(result.coverage, isNot(contains('原图 第')));
    expect(jsonEncode(requests.last), contains(pages[10]));
    expect(jsonEncode(requests.last), isNot(contains('base64')));
    expect(requests.last.containsKey('tools'), isFalse);
    expect(result.passages, isEmpty);
  });

  test('a relay without function calling falls back once; auth failures never retry', () async {
    respond = (r, b) async {
      if (requests.length == 1) {
        r.statusCode = 400;
        r.write('tools unsupported');
      } else {
        jsonReply(r, {'content': '回退到选段'});
      }
    };
    expect((await run()).coverage, contains('接口不支持工具'));
    expect(requests.length, 2);
    expect(jsonEncode(requests.last), isNot(contains(pages.last)));
    requests.clear();
    respond = (r, b) async {
      r.statusCode = 401;
      r.write('invalid credentials');
    };
    await expectLater(run(), throwsA(isA<AiServiceException>()));
    expect(requests, hasLength(1));
  });

  test('repeated requests stop at four tool rounds and cannot request more than three pictures', () async {
    respond = (r, b) async {
      if (b['tools'] == null) {
        jsonReply(r, {'content': '完成核对 [1]。'});
      } else {
        jsonReply(r, {
          'tool_calls': [
            call('c${requests.length}', 'view_page', {'page': requests.length}),
          ],
        });
      }
    };
    final result = await run();
    expect(requests.length, 5);
    expect(renders, 3);
    expect(result.passages.single.page, 1);
    expect(requests.last.containsKey('tools'), isFalse);
  });
}
