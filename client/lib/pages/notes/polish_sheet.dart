import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/memo_tools.dart';
import '../../data/openai_service.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../tools/ai_settings_page.dart' show showAiSetupDialog;

Future<String?> polishNote(
  BuildContext context,
  WidgetRef ref,
  String body,
) async {
  if (body.replaceAll(RegExp(r'\[\d+\]'), '').trim().isEmpty) {
    showMessage('先写几句自己的想法，再试试润色');
    return null;
  }
  if (ref.read(aiApiKeyProvider).trim().isEmpty) {
    await showAiSetupDialog(context, ref);
    if (!context.mounted ||
        !ref.context.mounted ||
        ref.read(aiApiKeyProvider).trim().isEmpty) {
      return null;
    }
  }
  if (!context.mounted) return null;
  return showSheet<String>(
    context: context,
    props: const SheetProps(sideMaxWidth: 580, detents: [0.94]),
    builder: (_) => _PolishSheet(original: body),
  );
}

class _PolishSheet extends ConsumerStatefulWidget {
  const _PolishSheet({required this.original});
  final String original;

  @override
  ConsumerState<_PolishSheet> createState() => _PolishSheetState();
}

class _PolishSheetState extends ConsumerState<_PolishSheet> {
  late final _scroll = sheetScrollController(context);
  var _mode = PolishMode.polish;
  StreamSubscription<String>? _stream;
  int _request = 0;
  String _draft = '', _error = '';
  bool _busy = false;
  bool get _mayApply => !_busy && _error.isEmpty && _draft.trim().isNotEmpty;

  void _stop() {
    _request++;
    unawaited(_stream?.cancel());
    _stream = null;
    _busy = false;
  }

  @override
  void dispose() {
    _stop();
    _scroll.dispose();
    super.dispose();
  }

  void _generate() {
    _stop();
    final settings = ref.read(settingsProvider);
    final endpoint = OpenAiEndpoint.forQa(settings, ref.read(aiApiKeyProvider));
    final request = _request;
    setState(() {
      _draft = '';
      _error = '';
      _busy = true;
    });
    if (_scroll.hasClients && _scroll.offset > 0) {
      if (context.disableAnimations) {
        _scroll.jumpTo(0);
      } else {
        unawaited(
          _scroll.animateTo(
            0,
            duration: commonDuration,
            curve: Easing.standard,
          ),
        );
      }
    }
    void fail(Object error) {
      if (request != _request || !mounted) return;
      setState(() {
        _busy = false;
        _error = error is AiServiceException
            ? error.message
            : '润色未完成，请检查模型接口后重试';
      });
    }

    try {
      _stream = ref
          .read(openAiServiceProvider)
          .streamChat(
            endpoint: endpoint,
            messages: polishMessages(widget.original, _mode),
            thinkingLevel: settings.qaThinkingLevel,
          )
          .listen(
            (delta) {
              if (request == _request && mounted) {
                setState(() => _draft += delta);
              }
            },
            onError: fail,
            cancelOnError: true,
            onDone: () {
              if (request != _request || !mounted) return;
              setState(() {
                _busy = false;
                _draft = _draft.trim();
                if (_draft.isEmpty) {
                  _error = '没有收到润色结果，请重试';
                } else if (!preservesReferences(widget.original, _draft)) {
                  _error = '建议改动了引用标记，已禁止替换。可以重新生成。';
                } else if (_draft == widget.original.trim()) {
                  _error = '建议和原文相同，无需替换。';
                }
              });
            },
          );
    } on Object catch (error) {
      fail(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final model = ref.watch(
      settingsProvider.select((s) => s.effectiveAiQaModel),
    );
    final hasResult = _busy || _draft.isNotEmpty || _error.isNotEmpty;
    final meta = AppTextStyle.footnote
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    return Scaffold(
      title: 'AI 润色',
      body: Builder(
        builder: (context) {
          final side = context.listInsets.margin;
          return Padding(
            padding: EdgeInsets.fromLTRB(
              side,
              context.contentTopPadding,
              side,
              context.bottomInset + 14,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedControl<PolishMode>(
                  segments: [
                    for (final mode in PolishMode.values) (mode, mode.label),
                  ],
                  value: _mode,
                  onChanged: (mode) {
                    if (_mode == mode) return;
                    setState(() {
                      _stop();
                      _mode = mode;
                      _error = '';
                      _draft = '';
                    });
                  },
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(
                    controller: _scroll,
                    child: MotionColumn(
                      gap: 14,
                      children: [
                        Text(
                          '仅将正文发送给 $model。引用卡片和 PDF 不会随附。请核对术语、数字和结论。',
                          key: const ValueKey('policy'),
                          style: meta,
                        ),
                        if (hasResult)
                          Block(
                            key: const ValueKey('preview'),
                            color: Color.alphaBlend(
                              scheme.primary.withValues(alpha: 0.05),
                              SurfaceLevel.card.colorOf(scheme),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 10,
                              children: [
                                Row(
                                  spacing: 8,
                                  children: [
                                    GlyphIcon(
                                      AppGlyphs.sparkle,
                                      size: 17,
                                      color: scheme.primary,
                                    ),
                                    Expanded(
                                      child: SwapText(
                                        _busy ? '正在润色…' : '润色建议',
                                        style: meta.copyWith(
                                          color: scheme.primary,
                                        ),
                                      ),
                                    ),
                                    if (_busy)
                                      const SizedBox.square(
                                        dimension: 14,
                                        child: ActivityIndicator(),
                                      ),
                                  ],
                                ),
                                if (_draft.isNotEmpty)
                                  SelectableText(
                                    _draft,
                                    style: AppTextStyle.body
                                        .of(context)
                                        .copyWith(height: 1.6),
                                  ),
                                if (_error.isNotEmpty)
                                  Text(
                                    _error,
                                    style: meta.copyWith(color: scheme.error),
                                  ),
                              ],
                            ),
                          ),
                        Block(
                          key: const ValueKey('original'),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 8,
                            children: [
                              Text('原文', style: meta),
                              SelectableText(
                                widget.original,
                                style: AppTextStyle.subheadline
                                    .of(context)
                                    .copyWith(height: 1.6),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: const ButtonStyle(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size(0, 44),
                        ),
                        onPressed: _busy
                            ? () => setState(() {
                                _stop();
                                _error = '已停止，笔记未改动';
                              })
                            : hasResult
                            ? _generate
                            : () => Navigator.of(context).pop(),
                        child: SwapText(
                          _busy
                              ? '停止'
                              : hasResult
                              ? '重新生成'
                              : '取消',
                          alignment: Alignment.center,
                        ),
                      ),
                    ),
                    Expanded(
                      child: FilledButton(
                        style: const ButtonStyle(
                          padding: EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size(0, 44),
                        ),
                        onPressed: !hasResult
                            ? _generate
                            : _mayApply
                            ? () => Navigator.of(context).pop(_draft)
                            : null,
                        child: SwapText(
                          hasResult ? '采用建议' : '开始润色',
                          alignment: Alignment.center,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
