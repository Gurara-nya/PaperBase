import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/openai_service.dart';
import '../../data/settings.dart';
import '../../data/system_proxy.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import 'tools_page.dart' show Choices;

/// Opens the global OpenAI / ChatGPT API setup dialog from anywhere (Tools,
/// Reader Q&A, or Reader Translation).
Future<void> showAiSetupDialog(BuildContext context, WidgetRef ref) =>
    showFloatingDialog<void>(
      context: rootNavigatorKey.currentContext ?? context,
      child: const _AiSetupDialog(),
    );

class _AiSetupDialog extends ConsumerStatefulWidget {
  const _AiSetupDialog();

  @override
  ConsumerState<_AiSetupDialog> createState() => _AiSetupDialogState();
}

class _AiSetupDialogState extends ConsumerState<_AiSetupDialog> {
  late final TextEditingController _keyCtrl;
  late final TextEditingController _baseCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _qaModelCtrl;
  late final TextEditingController _proxyCtrl;
  late AiProxyMode _proxyMode;

  bool _obscure = true;
  bool _keyEdited = false;
  bool _testing = false;
  bool _listing = false;
  bool _statusOk = false;
  String _statusText = '';
  String? _detectedProxy;
  List<String> _fetchedModels = const [];

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _keyCtrl = TextEditingController()
      ..addListener(() {
        if (!_keyEdited) {
          setState(() => _keyEdited = true);
        }
      });
    _baseCtrl = TextEditingController(text: s.aiBaseUrl);
    _modelCtrl = TextEditingController(text: s.aiModel);
    _qaModelCtrl = TextEditingController(text: s.aiQaModel);
    _proxyCtrl = TextEditingController(text: s.aiProxy);
    _proxyMode = s.aiProxyMode;
    _detectedProxy = SystemProxy.describe();
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    _baseCtrl.dispose();
    _modelCtrl.dispose();
    _qaModelCtrl.dispose();
    _proxyCtrl.dispose();
    super.dispose();
  }

  String get _effectiveTypedKey {
    if (_keyEdited) {
      return _keyCtrl.text.trim();
    }
    return ref.read(aiApiKeyProvider).trim();
  }

  OpenAiEndpoint get _draftEndpoint => OpenAiEndpoint(
    baseUrl: _baseCtrl.text.trim().isEmpty
        ? AppSettings.defaultAiBaseUrl
        : _baseCtrl.text.trim(),
    apiKey: _effectiveTypedKey,
    model: _modelCtrl.text.trim().isEmpty
        ? AppSettings.defaultAiModel
        : _modelCtrl.text.trim(),
    proxyMode: _proxyMode,
    proxy: _proxyCtrl.text.trim(),
  );

  Future<void> _testConnection() async {
    setState(() {
      _testing = true;
      _statusText = '';
    });
    final err = await ref
        .read(openAiServiceProvider)
        .testConnection(_draftEndpoint);
    if (!mounted) {
      return;
    }
    setState(() {
      _testing = false;
      _statusOk = err == null;
      _statusText = err == null
          ? '连接成功！全局 AI 问答与流式翻译均已就绪'
          : err.toString();
    });
  }

  Future<void> _fetchModels() async {
    setState(() {
      _listing = true;
      _statusText = '';
    });
    try {
      final models = await ref
          .read(openAiServiceProvider)
          .listModels(_draftEndpoint);
      if (!mounted) {
        return;
      }
      setState(() {
        _listing = false;
        _fetchedModels = models;
        if (models.isEmpty) {
          _statusOk = false;
          _statusText = '该接口未返回模型列表，请直接手动填写模型名';
        } else {
          _statusOk = true;
          _statusText = '已获取 ${models.length} 个可用模型，点下方候选词即可填入';
        }
      });
    } on Object catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _listing = false;
        _statusOk = false;
        _statusText = '$e';
      });
    }
  }

  Future<void> _save() async {
    final nav = Navigator.of(context);
    ref.read(settingsProvider.notifier).change(
      (s) => s.copyWith(
        aiBaseUrl: _baseCtrl.text.trim().isEmpty
            ? AppSettings.defaultAiBaseUrl
            : _baseCtrl.text.trim(),
        aiModel: _modelCtrl.text.trim().isEmpty
            ? AppSettings.defaultAiModel
            : _modelCtrl.text.trim(),
        aiQaModel: _qaModelCtrl.text.trim(),
        aiProxyMode: _proxyMode,
        aiProxy: _proxyCtrl.text.trim(),
      ),
    );
    if (_keyEdited) {
      await ref.read(aiApiKeyProvider.notifier).setKey(_keyCtrl.text);
    }
    nav.pop();
    showMessage('已保存全局 AI 服务配置', level: BannerLevel.success);
  }

  Widget _fieldBox({
    required BuildContext context,
    required TextEditingController controller,
    required String hint,
    bool obscure = false,
    Widget? trailing,
  }) {
    final colorScheme = context.colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.page.colorOf(colorScheme),
        shape: AppShape.all(14),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                obscureText: obscure,
                autocorrect: false,
                enableSuggestions: false,
                style: AppTextStyle.subheadline.of(context),
                decoration: InputDecoration.collapsed(hintText: hint),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final savedKey = ref.watch(aiApiKeyProvider);
    final hasSavedKey = savedKey.trim().isNotEmpty;
    final labelStyle = AppTextStyle.footnote.of(context, emphasized: true);

    return AlertDialog(
      title: '配置全局 AI 服务（问答与翻译共用）',
      actions: [
        TextButton(
          onPressed: _testing || _effectiveTypedKey.isEmpty
              ? null
              : () => unawaited(_testConnection()),
          child: Text(_testing ? '测试中…' : '测试连接'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => unawaited(_save()),
          child: const Text('保存'),
        ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [
              Text(
                '支持官方 ChatGPT / OpenAI API 及所有兼容 OpenAI Chat Completions 协议的服务。API Key 在本机独立加密保存，绝不写入备份或外传。',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Expanded(child: Text('API Key', style: labelStyle)),
                  if (hasSavedKey && !_keyEdited)
                    TextAction(
                      '清除已存密钥',
                      onPressed: () => setState(() {
                        _keyEdited = true;
                        _keyCtrl.clear();
                      }),
                    ),
                ],
              ),
              _fieldBox(
                context: context,
                controller: _keyCtrl,
                obscure: _obscure,
                hint: hasSavedKey
                    ? '已保存 ${AiApiKeyNotifier.mask(savedKey)}（留空则保持不变）'
                    : 'sk-...',
                trailing: TextAction(
                  _obscure ? '显示' : '隐藏',
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              Text('接口地址 (Base URL)', style: labelStyle),
              _fieldBox(
                context: context,
                controller: _baseCtrl,
                hint: AppSettings.defaultAiBaseUrl,
              ),
              Row(
                children: [
                  Expanded(
                    child: Text('默认模型（翻译与通用）', style: labelStyle),
                  ),
                  TextAction(
                    _listing ? '读取中…' : '从接口读取模型列表',
                    onPressed: _listing || _effectiveTypedKey.isEmpty
                        ? () {}
                        : () => unawaited(_fetchModels()),
                  ),
                ],
              ),
              _fieldBox(
                context: context,
                controller: _modelCtrl,
                hint: AppSettings.defaultAiModel,
              ),
              if (_fetchedModels.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final id in _fetchedModels.take(12))
                      Chip(
                        label: id,
                        onPressed: () => setState(() => _modelCtrl.text = id),
                      ),
                  ],
                ),
              Text('问答专用模型（可选，留空则共用默认模型）', style: labelStyle),
              _fieldBox(
                context: context,
                controller: _qaModelCtrl,
                hint: '例如 gpt-5.4 或 o4-mini（留空即共用上方模型）',
              ),
              Text('网络代理', style: labelStyle),
              SegmentedControl<AiProxyMode>(
                segments: [
                  for (final m in AiProxyMode.values) (m, m.label),
                ],
                value: _proxyMode,
                onChanged: (m) => setState(() => _proxyMode = m),
              ),
              if (_proxyMode == AiProxyMode.custom)
                _fieldBox(
                  context: context,
                  controller: _proxyCtrl,
                  hint: '127.0.0.1:7890（HTTP 代理地址）',
                )
              else
                Text(
                  _proxyMode == AiProxyMode.direct
                      ? '直连模式：不经过任何本地代理。'
                      : _detectedProxy != null
                      ? '已自动识别系统代理：$_detectedProxy'
                      : '未检测到系统代理，将直接连接${(Platform.isWindows || Platform.isMacOS) ? '（开启 FlClash / Clash 系统代理后会自动接管）' : ''}。',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              if (_statusText.isNotEmpty)
                Text(
                  _statusText,
                  style: AppTextStyle.footnote.of(context).copyWith(
                    color: _statusOk ? colorScheme.primary : colorScheme.error,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dedicated Tools page for Global AI Q&A + Lumina-style AI Translation.
class AiSettingsPage extends ConsumerStatefulWidget {
  const AiSettingsPage({super.key});

  static const title = 'AI 问答与翻译';

  @override
  ConsumerState<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends ConsumerState<AiSettingsPage> {
  bool _testing = false;

  Future<void> _quickTest() async {
    final s = ref.read(settingsProvider);
    final key = ref.read(aiApiKeyProvider);
    setState(() => _testing = true);
    final err = await ref
        .read(openAiServiceProvider)
        .testConnection(OpenAiEndpoint.forTranslation(s, key));
    if (!mounted) {
      return;
    }
    setState(() => _testing = false);
    if (err == null) {
      showMessage('AI 接口连接正常（模型：${s.effectiveAiModel}）', level: BannerLevel.success);
    } else {
      showMessage(err.toString(), level: BannerLevel.error);
    }
  }

  Future<void> _editInstructions(AppSettings settings) async {
    final text = await askText(
      context,
      title: '自定义翻译要求',
      label: '例如领域惯例、语气或公式保留要求（留空即默认学术规范）',
      value: settings.translateInstructions,
      kept: true,
      validator: (_) => null,
    );
    if (text != null) {
      ref
          .read(settingsProvider.notifier)
          .change((s) => s.copyWith(translateInstructions: text.trim()));
    }
  }

  Future<void> _editGlossary(AppSettings settings) async {
    final currentLines = GlossaryEntry.toLines(settings.translateGlossary);
    final text = await askText(
      context,
      title: '专业术语表（每行一条：原词 = 译法）',
      label: '例如：Nusselt number = 努塞尔数',
      value: currentLines,
      kept: true,
      validator: (_) => null,
    );
    if (text != null) {
      final parsed = GlossaryEntry.parseLines(text);
      ref
          .read(settingsProvider.notifier)
          .change((s) => s.copyWith(translateGlossary: parsed));
      showMessage('已保存 ${parsed.length} 条专业术语', level: BannerLevel.success);
    }
  }

  void _togglePreset(AppSettings settings, TranslationPreset preset) {
    final current = settings.translateInstructions.trim();
    final String next;
    if (current.contains(preset.text)) {
      next = current
          .replaceAll(preset.text, '')
          .replaceAll(RegExp(r'\n{2,}'), '\n')
          .trim();
    } else {
      next = current.isEmpty ? preset.text : '$current\n${preset.text}';
    }
    ref
        .read(settingsProvider.notifier)
        .change((s) => s.copyWith(translateInstructions: next));
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final apiKey = ref.watch(aiApiKeyProvider);
    final hasKey = apiKey.trim().isNotEmpty;
    final colorScheme = context.colorScheme;
    final host = OpenAiEndpoint.forTranslation(settings, '').resolve('').host;

    return Scaffold(
      title: AiSettingsPage.title,
      body: SectionsView(
        bottom: 24,
        banner: Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Block(
            radius: ReadingLayout.cardRadius,
            padding: ReadingLayout.card,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Row(
                  spacing: 10,
                  children: [
                    Pill(
                      label: hasKey ? '全局密钥已就绪' : '待填写 API Key',
                      glyph: hasKey ? AppGlyphs.sparkle : AppGlyphs.key,
                    ),
                    if (hasKey)
                      Text(
                        AiApiKeyNotifier.mask(apiKey),
                        style: AppTextStyle.caption1
                            .of(context)
                            .toTabular
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                  ],
                ),
                Text(
                  hasKey
                      ? '翻译模型：${settings.effectiveAiModel} · 问答模型：${settings.effectiveAiQaModel} · $host'
                      : '填入你的 ChatGPT / OpenAI API Key 后，单篇文献问答、跨文献综合分析与阅读器侧栏划词翻译将共用该密钥。',
                  style: AppTextStyle.subheadline.of(
                    context,
                    emphasized: hasKey,
                  ),
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      onPressed: () => unawaited(showAiSetupDialog(context, ref)),
                      icon: const GlyphIcon(AppGlyphs.key, size: 18),
                      label: Text(hasKey ? '修改 API Key 与模型' : '填写 API Key'),
                    ),
                    if (hasKey)
                      TonalButton(
                        glyph: AppGlyphs.sync,
                        label: _testing ? '正在测试…' : '测试连接',
                        onPressed: _testing ? null : () => unawaited(_quickTest()),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        children: [
          generateSection(
            title: '全局 AI 接口',
            footer:
                '密钥通过本机专属加密存储（Windows DPAPI / 私有权限文件）隔离保管，不会写入 settings.json、备份文件或同步到云端。',
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.key),
                title: const Text('API Key 与接口模型'),
                subtitle: Text(
                  hasKey
                      ? '${settings.effectiveAiBaseUrl}\n默认：${settings.effectiveAiModel} · 问答：${settings.effectiveAiQaModel}'
                      : '点击填写 OpenAI API Key、接口地址、模型与代理',
                ),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(showAiSetupDialog(context, ref)),
              ),
            ],
          ),
          generateSection(
            title: '问答查阅权限',
            footer: '问答模型按需检索段落和分页文字。开启后，它还可以请求原页查看公式、图表或扫描内容。只把所选页面图片发送给当前模型服务，可能额外消耗额度。图片不写入问答记录。',
            items: [
              ListItem.toggle(
                leading: const GlyphIcon(PaperGlyphs.openBook),
                title: const Text('允许查看 PDF 原页'),
                subtitle: Text(settings.qaPageImages ? '每次提问最多 3 张，仅限本轮相关论文' : '仅提供文字依据'),
                value: settings.qaPageImages,
                onChanged: (on) => ref.read(settingsProvider.notifier).change((s)=>s.copyWith(qaPageImages:on)),
              ),
            ],
          ),
          generateSection(
            title: 'AI 学术翻译（Lumina PDF 同源方案）',
            footer:
                '阅读 PDF 时选中任意英文句子或单个术语，点悬浮栏“翻译”即可在侧栏流式输出；开启“划词即译”后，选中文字会自动在侧栏实时翻译。单个短词自动切换为学术词典模式（含音标与多义项）。',
            items: [
              ListItem.toggle(
                leading: const GlyphIcon(AppGlyphs.language),
                title: const Text('划词即译'),
                subtitle: const Text('在内置阅读器中选中文字时自动触发翻译'),
                value: settings.autoTranslateSelection,
                onChanged: (on) => ref
                    .read(settingsProvider.notifier)
                    .change((s) => s.copyWith(autoTranslateSelection: on)),
              ),
              PopupAnchor(
                popupBuilder: (_) => PopupMenu(
                  items: [
                    for (final lang in TranslationLanguage.values)
                      PopupMenuItem(
                        label: lang.label,
                        checked: lang == settings.translateTarget,
                        onPressed: () => ref
                            .read(settingsProvider.notifier)
                            .change((s) => s.copyWith(translateTarget: lang)),
                      ),
                  ],
                ),
                targetBuilder: (open) => ListItem(
                  leading: const GlyphIcon(AppGlyphs.language),
                  title: const Text('目标语言'),
                  subtitle: Text(settings.translateTarget.label),
                  trailing: const GlyphIcon(AppGlyphs.chevronDown, size: 18),
                  onTap: open,
                ),
              ),
              PopupAnchor(
                popupBuilder: (_) => PopupMenu(
                  items: [
                    for (final lang in TranslationLanguage.values)
                      PopupMenuItem(
                        label: lang.label,
                        checked: lang == settings.translateSecondary,
                        onPressed: () => ref
                            .read(settingsProvider.notifier)
                            .change(
                              (s) => s.copyWith(translateSecondary: lang),
                            ),
                      ),
                  ],
                ),
                targetBuilder: (open) => ListItem(
                  leading: const GlyphIcon(AppGlyphs.swap),
                  title: Text('原文已是${settings.translateTarget.label}时译为'),
                  subtitle: Text(settings.translateSecondary.label),
                  trailing: const GlyphIcon(AppGlyphs.chevronDown, size: 18),
                  onTap: open,
                ),
              ),
              Choices(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final preset in TranslationPreset.values)
                      Chip(
                        label:
                            settings.translateInstructions.contains(preset.text)
                            ? '✓ ${preset.label}'
                            : preset.label,
                        onPressed: () => _togglePreset(settings, preset),
                      ),
                  ],
                ),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.edit),
                title: const Text('翻译附加要求'),
                subtitle: Text(
                  settings.translateInstructions.trim().isEmpty
                      ? '可点击上方学科预设，或自定义翻译风格要求'
                      : settings.translateInstructions,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(_editInstructions(settings)),
              ),
              ListItem(
                leading: const GlyphIcon(PaperGlyphs.openBook),
                title: const Text('专业术语表'),
                subtitle: Text(
                  settings.translateGlossary.isEmpty
                      ? '未设置：可指定专业词汇的固定译法（原词 = 译名）'
                      : '已配置 ${settings.translateGlossary.length} 条 · ${settings.translateGlossary.take(3).map((e) => "${e.term}→${e.translation}").join("，")}',
                ),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(_editGlossary(settings)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
