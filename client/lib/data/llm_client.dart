import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../model/json.dart';
import 'backend.dart';
import 'settings.dart';

typedef LlmPost =
    Future<({int status, Stream<String> lines})> Function(
      Uri uri,
      Map<String, String> headers,
      Json body,
      Duration timeout,
    );

/// Minimal OpenAI-compatible Chat Completions client supporting both cloud APIs
/// (OpenAI, DeepSeek, OpenRouter, etc.) and local servers (Ollama, LM Studio,
/// vLLM).
class LlmClient {
  const LlmClient({LlmPost? post}) : _post = post ?? _defaultPost;

  final LlmPost _post;

  static Uri endpointOf(String baseUrl) {
    var clean = baseUrl.trim();
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.endsWith('/chat/completions')) {
      return Uri.parse(clean);
    }
    if (!clean.endsWith('/v1') &&
        !RegExp(r'/v\d+$').hasMatch(clean) &&
        (clean.contains(':11434') || clean.contains(':1234'))) {
      clean = '$clean/v1';
    }
    return Uri.parse('$clean/chat/completions');
  }

  static Map<String, String> _headersOf(AppSettings settings) => {
    'Content-Type': 'application/json; charset=utf-8',
    'Accept': 'application/json, text/event-stream',
    if (settings.modelApiKey.trim().isNotEmpty)
      'Authorization': 'Bearer ${settings.modelApiKey.trim()}',
  };

  /// Verifies that the configured endpoint and model answer a minimal request.
  Future<String> testConnection(AppSettings settings) async {
    if (!settings.hasModel) {
      throw const BackendMissing('请先填写接口地址和模型名称');
    }
    final text = await completeText(
      settings: settings,
      system: 'Reply with OK.',
      user: 'ping',
      maxTokens: 16,
      timeout: const Duration(seconds: 20),
    );
    return text.trim().isEmpty ? '连接成功' : '连接成功（${settings.modelName}）';
  }

  Future<String> completeText({
    required AppSettings settings,
    required String system,
    required String user,
    double temperature = 0.1,
    int? maxTokens,
    Duration timeout = const Duration(seconds: 120),
  }) async {
    if (!settings.hasModel) {
      throw const BackendMissing('请先在“工具 → 模型与解析”里配置大模型');
    }
    final uri = endpointOf(settings.modelBaseUrl);
    final body = <String, dynamic>{
      'model': settings.modelName.trim(),
      'temperature': temperature,
      'stream': false,
      'max_tokens': ?maxTokens,
      'messages': [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': user},
      ],
    };
    final response = await _post(uri, _headersOf(settings), body, timeout);
    final raw = await response.lines.join('\n');
    if (response.status < 200 || response.status >= 300) {
      throw BackendMissing(_errorMessage(response.status, raw));
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const BackendMissing('模型返回格式异常');
    }
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty || choices.first is! Map) {
      throw const BackendMissing('模型没有返回内容');
    }
    final first = (choices.first as Map).cast<String, dynamic>();
    final message = first.object('message');
    return stripReasoning(message?.str('content') ?? '');
  }

  Future<Json> completeJson({
    required AppSettings settings,
    required String system,
    required String user,
    Duration timeout = const Duration(seconds: 150),
  }) async {
    final text = await completeText(
      settings: settings,
      system: system,
      user: user,
      temperature: 0.1,
      timeout: timeout,
    );
    final extracted = extractJsonObject(text);
    if (extracted == null) {
      throw const BackendMissing('模型没有按约定的 JSON 格式返回');
    }
    return extracted;
  }

  /// Streams the growing full response text (not deltas).
  Stream<String> streamText({
    required AppSettings settings,
    required String system,
    required String user,
    Duration timeout = const Duration(seconds: 120),
  }) async* {
    if (!settings.hasModel) {
      throw const BackendMissing('请先在“工具 → 模型与解析”里配置大模型');
    }
    final uri = endpointOf(settings.modelBaseUrl);
    final body = <String, dynamic>{
      'model': settings.modelName.trim(),
      'temperature': 0.2,
      'stream': true,
      'messages': [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': user},
      ],
    };
    final response = await _post(uri, _headersOf(settings), body, timeout);
    if (response.status < 200 || response.status >= 300) {
      final raw = await response.lines.join('\n');
      throw BackendMissing(_errorMessage(response.status, raw));
    }

    final buffer = StringBuffer();
    final rawFallback = StringBuffer();
    var sawSse = false;
    await for (final line in response.lines) {
      rawFallback.writeln(line);
      final trimmed = line.trim();
      if (!trimmed.startsWith('data:')) {
        continue;
      }
      sawSse = true;
      final payload = trimmed.substring('data:'.length).trim();
      if (payload == '[DONE]' || payload.isEmpty) {
        continue;
      }
      try {
        final chunk = jsonDecode(payload);
        if (chunk is Map) {
          final choices = chunk['choices'];
          if (choices is List && choices.isNotEmpty && choices.first is Map) {
            final choice = (choices.first as Map).cast<String, dynamic>();
            final delta =
                choice.object('delta')?.str('content') ??
                choice.object('message')?.str('content') ??
                '';
            if (delta.isNotEmpty) {
              buffer.write(delta);
              final visible = stripReasoning(buffer.toString());
              if (visible.isNotEmpty) {
                yield visible;
              }
            }
          }
        }
      } on FormatException {
        // Ignore partial non-JSON keepalive lines.
      }
    }

    if (!sawSse) {
      final decoded = jsonDecode(rawFallback.toString());
      if (decoded is Map) {
        final choices = decoded['choices'];
        if (choices is List && choices.isNotEmpty && choices.first is Map) {
          final msg = (choices.first as Map)
              .cast<String, dynamic>()
              .object('message')
              ?.str('content');
          if (msg != null) {
            yield stripReasoning(msg);
          }
        }
      }
    }
  }

  /// Removes `<think>...</think>` blocks emitted by reasoning models.
  static String stripReasoning(String text) {
    final withoutClosed = text.replaceAll(
      RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
      '',
    );
    final openIdx = withoutClosed.toLowerCase().indexOf('<think>');
    final cleaned = openIdx >= 0
        ? withoutClosed.substring(0, openIdx)
        : withoutClosed;
    return cleaned.trim();
  }

  /// Pulls a JSON object out of plain text or ```json fences.
  static Json? extractJsonObject(String raw) {
    final cleaned = stripReasoning(raw);
    final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(cleaned);
    final candidate = fence?.group(1)?.trim() ?? cleaned;
    for (final attempt in [candidate, _outerBraces(candidate)]) {
      if (attempt.isEmpty) {
        continue;
      }
      try {
        final decoded = jsonDecode(attempt);
        if (decoded is Map) {
          return decoded.cast<String, dynamic>();
        }
      } on FormatException {
        // Try outer braces next.
      }
    }
    return null;
  }

  static String _outerBraces(String text) {
    final first = text.indexOf('{');
    final last = text.lastIndexOf('}');
    return first >= 0 && last > first ? text.substring(first, last + 1) : '';
  }

  static String _errorMessage(int status, String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map && err['message'] is String) {
          return '模型接口返回错误（HTTP $status）：${err['message']}';
        }
        if (err is String && err.isNotEmpty) {
          return '模型接口返回错误（HTTP $status）：$err';
        }
      }
    } on FormatException {
      // Fall back to HTTP status message below.
    }
    return switch (status) {
      401 || 403 => '模型密钥无效或没有权限（HTTP $status）',
      404 => '找不到模型接口或模型名称不存在（HTTP 404）',
      429 => '模型请求过于频繁或额度不足（HTTP 429）',
      _ => '模型服务暂时不可用（HTTP $status）',
    };
  }

  static Future<({int status, Stream<String> lines})> _defaultPost(
    Uri uri,
    Map<String, String> headers,
    Json body,
    Duration timeout,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.postUrl(uri).timeout(timeout);
      headers.forEach(request.headers.set);
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(timeout);
      final controller = StreamController<String>();
      response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(timeout)
          .listen(
            controller.add,
            onError: (Object error) {
              if (error is TimeoutException) {
                controller.addError(const BackendMissing('等待模型回应超时'));
              } else {
                controller.addError(BackendMissing('模型连接中断：$error'));
              }
            },
            onDone: () {
              client.close();
              unawaited(controller.close());
            },
          );
      return (status: response.statusCode, lines: controller.stream);
    } on TimeoutException {
      client.close(force: true);
      throw const BackendMissing('连接模型服务超时');
    } on SocketException {
      client.close(force: true);
      throw BackendMissing('连不上模型服务（${uri.host}:${uri.port}）');
    } on HttpException catch (error) {
      client.close(force: true);
      throw BackendMissing('模型请求异常：${error.message}');
    }
  }
}
