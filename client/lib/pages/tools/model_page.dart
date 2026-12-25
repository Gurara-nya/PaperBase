import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/backend.dart';
import '../../data/llm_client.dart';
import '../../data/local_backend.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import 'tools_page.dart';

const _presets = <({String label, String url, String defaultModel})>[
  (
    label: '本机 Ollama',
    url: 'http://127.0.0.1:11434/v1',
    defaultModel: 'qwen2.5:14b',
  ),
  (
    label: 'DeepSeek',
    url: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
  ),
  (
    label: 'OpenAI',
    url: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4.1-mini',
  ),
];

/// Configures the OpenAI-compatible model endpoint, manuscript privacy rule
/// and DOI/arXiv bibliographic lookup.
class ModelPage extends ConsumerStatefulWidget {
  const ModelPage({super.key});

  @override
  ConsumerState<ModelPage> createState() => _ModelPageState();
}

class _ModelPageState extends ConsumerState<ModelPage> {
  var _testing = false;
  var _testResult = '';

  static String _maskedKey(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      return '未填写';
    }
    if (trimmed.length <= 8) {
      return '已设置';
    }
    return '${trimmed.substring(0, 4)}…${trimmed.substring(trimmed.length - 4)}';
  }

  Future<void> _test() async {
    if (_testing) {
      return;
    }
    final settings = ref.read(settingsProvider);
    final backend = ref.read(backendProvider);
    final client = backend is LocalBackend ? backend.llm : const LlmClient();
    setState(() {
      _testing = true;
      _testResult = '正在连接…';
    });
    try {
      final reply = await client.testConnection(settings);
      if (mounted) {
        setState(() => _testResult = reply);
      }
      showMessage(reply, level: BannerLevel.success);
    } on BackendMissing catch (error) {
      if (mounted) {
        setState(() => _testResult = error.message);
      }
      showMessage(error.message, level: BannerLevel.error);
    } on Object catch (error) {
      if (mounted) {
        setState(() => _testResult = '连接失败：$error');
      }
      showMessage('连接失败：$error', level: BannerLevel.error);
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    return Scaffold(
      title: '模型与题录',
      body: SectionsView(
        bottom: 24,
        children: [
          generateSection(
            title: '大模型',
            footer:
                '支持所有兼容 OpenAI Chat Completions 的服务（包括本机 Ollama、LM Studio、DeepSeek 与 OpenAI）。用来抽取新导入论文的知识条目、组织单篇问答和运行应用内审阅；每条抽取的原句都会在 PDF 当页做逐字校验，对不上的自动丢弃。',
            items: [
              Choices(
                child: MotionWrap(
                  children: [
                    for (final preset in _presets)
                      Chip(
                        key: ValueKey(preset.label),
                        label: preset.label,
                        selected: settings.modelBaseUrl.trim() == preset.url,
                        onPressed: () {
                          setState(() => _testResult = '');
                          notifier.change(
                            (state) => state.copyWith(
                              modelBaseUrl: preset.url,
                              modelName: state.modelName.trim().isEmpty
                                  ? preset.defaultModel
                                  : state.modelName,
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),
              ListItem.input(
                leading: const GlyphIcon(AppGlyphs.link),
                title: const Text('接口地址'),
                subtitle: ChangingText(
                  settings.modelBaseUrl.trim().isEmpty
                      ? '例如 http://127.0.0.1:11434/v1'
                      : settings.modelBaseUrl,
                  maxLines: 1,
                ),
                dialogTitle: '接口地址（Base URL）',
                value: settings.modelBaseUrl,
                resetValue: 'http://127.0.0.1:11434/v1',
                validator: (text) {
                  final clean = (text ?? '').trim();
                  if (clean.isEmpty) {
                    return null;
                  }
                  final uri = Uri.tryParse(clean);
                  return uri != null &&
                          (uri.scheme == 'http' || uri.scheme == 'https') &&
                          uri.host.isNotEmpty
                      ? null
                      : '填以 http:// 或 https:// 开头的完整地址';
                },
                onChanged: (text) {
                  setState(() => _testResult = '');
                  notifier.change(
                    (state) => state.copyWith(modelBaseUrl: (text ?? '').trim()),
                  );
                },
              ),
              ListItem.input(
                leading: const GlyphIcon(AppGlyphs.sparkle),
                title: const Text('模型名称'),
                trailing: SwapText(
                  settings.modelName.trim().isEmpty ? '未填写' : settings.modelName,
                  alignment: AlignmentDirectional.centerEnd,
                  style: context.listValueStyle,
                ),
                dialogTitle: '模型名称',
                value: settings.modelName,
                validator: (_) => null,
                onChanged: (text) {
                  setState(() => _testResult = '');
                  notifier.change(
                    (state) => state.copyWith(modelName: (text ?? '').trim()),
                  );
                },
              ),
              ListItem.input(
                leading: const GlyphIcon(AppGlyphs.key),
                title: const Text('接口密钥'),
                subtitle: Text(
                  settings.isLocalModel ? '本机服务通常不用填；备份时不会导出密钥' : '只保存在本机，备份时不会导出',
                ),
                trailing: SwapText(
                  _maskedKey(settings.modelApiKey),
                  alignment: AlignmentDirectional.centerEnd,
                  style: context.listValueStyle.toTabular,
                ),
                dialogTitle: '接口密钥（API Key）',
                value: settings.modelApiKey,
                validator: (_) => null,
                onChanged: (text) {
                  setState(() => _testResult = '');
                  notifier.change(
                    (state) => state.copyWith(modelApiKey: (text ?? '').trim()),
                  );
                },
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.refresh),
                title: const Text('测试连接'),
                subtitle: ChangingText(
                  _testResult.isNotEmpty
                      ? _testResult
                      : settings.hasModel
                      ? '发一条最小请求，确认地址、模型和密钥可用'
                      : '先填好接口地址和模型名称',
                ),
                onTap: settings.hasModel && !_testing
                    ? () => unawaited(_test())
                    : null,
              ),
            ],
          ),
          generateSection(
            title: '稿件隐私',
            footer:
                '不少期刊和会议禁止把未发表的待审稿件传给外部 AI 服务。连接本机模型（127.0.0.1 / localhost）时不受此限；你也可以让 Claude Code、Codex 等外部 Agent 通过本地 MCP 查库并把审阅结果交回。',
            items: [
              ListItem.toggle(
                leading: const GlyphIcon(PaperGlyphs.review),
                title: const Text('允许把待审稿件发往外部模型服务'),
                value: settings.allowExternalManuscript,
                onChanged: (value) => notifier.change(
                  (state) => state.copyWith(allowExternalManuscript: value),
                ),
              ),
            ],
          ),
          generateSection(
            title: '题录补全',
            footer: '只拿论文的 DOI 或 arXiv 编号向 Crossref 与 arXiv 查询公开题录，不做联网文献检索，也不上传论文正文。',
            items: [
              ListItem.toggle(
                leading: const GlyphIcon(PaperGlyphs.quote),
                title: const Text('按 DOI 或 arXiv 编号联网查题录'),
                value: settings.onlineLookup,
                onChanged: (value) => notifier.change(
                  (state) => state.copyWith(onlineLookup: value),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
