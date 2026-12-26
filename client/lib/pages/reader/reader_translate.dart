import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/ai_quick_bar.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import '../../widgets/voice_mic_button.dart';
import '../tools/ai_settings_page.dart' show showAiSetupDialog;

/// Built-in AI translation tab inside the Reader sidebar (sharing Lumina PDF's
/// translation prompt engine, dictionary mode, glossary matching, and streaming).
class ReaderTranslate extends ConsumerStatefulWidget {
  const ReaderTranslate({
    super.key,
    required this.paper,
    this.draft = '',
    this.draftPage,
  });

  final Paper paper;
  final String draft;
  final int? draftPage;

  @override
  ConsumerState<ReaderTranslate> createState() => _ReaderTranslateState();
}

class _ReaderTranslateState extends ConsumerState<ReaderTranslate> {
  late final TextEditingController _sourceCtrl;
  final FocusNode _focus = FocusNode(debugLabel: 'translate-input');
  int? _activePage;

  @override
  void initState() {
    super.initState();
    final existing = ref.read(translationProvider);
    final initText = widget.draft.trim().isNotEmpty
        ? widget.draft.trim()
        : existing.source;
    _activePage = widget.draftPage ?? existing.page;
    _sourceCtrl = TextEditingController(text: initText);
    if (widget.draft.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _runTranslate(raw: widget.draft, page: widget.draftPage);
        }
      });
    }
  }

  @override
  void didUpdateWidget(ReaderTranslate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.draft.trim().isNotEmpty && widget.draft != oldWidget.draft) {
      _sourceCtrl.text = widget.draft.trim();
      _activePage = widget.draftPage;
      _runTranslate(raw: widget.draft, page: widget.draftPage);
    }
  }

  @override
  void dispose() {
    _sourceCtrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _runTranslate({String? raw, int? page, bool force = false}) {
    final text = (raw ?? _sourceCtrl.text).trim();
    if (text.isEmpty) {
      return;
    }
    ref.read(translationProvider.notifier).translate(
      text,
      paperId: widget.paper.id,
      paperTitle: widget.paper.title,
      page: page ?? _activePage,
      force: force,
    );
  }

  void _saveAsHighlight(TranslationJob job) {
    final page = job.page ?? widget.paper.lastPage;
    final color = ref.read(settingsProvider).highlightColor;
    ref.read(libraryProvider.notifier).addHighlight(
      paperId: widget.paper.id,
      page: page <= 0 ? 1 : page,
      quote: job.source,
      color: color,
      note: '【译】${job.result}',
    );
    showMessage('已将原文与译文保存至第 ${page <= 0 ? 1 : page} 页批注', level: BannerLevel.success);
  }

  void _appendToPaperNote(TranslationJob job) {
    final pageLabel = job.page != null ? '（第 ${job.page} 页）' : '';
    final snippet = '> ${job.source}$pageLabel\n\n${job.result}';
    ref.read(libraryProvider.notifier).editPaper(
      widget.paper.id,
      (own) => own.copyWith(
        note: own.note.trim().isEmpty
            ? snippet
            : '${own.note.trimRight()}\n\n$snippet',
      ),
    );
    showMessage('已追加到该文献的读书笔记', level: BannerLevel.success);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final job = ref.watch(translationProvider);
    final hasKey = ref.watch(
      aiApiKeyProvider.select((k) => k.trim().isNotEmpty),
    );
    final colorScheme = context.colorScheme;

    // Keep text box synced when auto-translate updates `translationProvider`
    // directly from PDF selection while this tab is open!
    ref.listen<TranslationJob>(translationProvider, (prev, next) {
      if (next.source.isNotEmpty &&
          next.source != prev?.source &&
          next.source != _sourceCtrl.text.trim() &&
          !_focus.hasFocus) {
        _sourceCtrl.text = next.source;
        _activePage = next.page;
      }
    });

    return PageScroll(
      padding: EdgeInsets.fromLTRB(16, 4, 16, context.bottomInset + 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          // Top toolbar: target language, auto-translate toggle, API key setup
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PopupAnchor(
                popupBuilder: (_) => PopupMenu(
                  items: [
                    for (final lang in TranslationLanguage.values)
                      PopupMenuItem(
                        label: lang.label,
                        checked: lang == settings.translateTarget,
                        onPressed: () {
                          ref
                              .read(settingsProvider.notifier)
                              .change((s) => s.copyWith(translateTarget: lang));
                          if (_sourceCtrl.text.trim().isNotEmpty) {
                            _runTranslate(force: true);
                          }
                        },
                      ),
                  ],
                ),
                targetBuilder: (open) => Chip(
                  label: '译为：${settings.translateTarget.label} ▾',
                  onPressed: open,
                ),
              ),
              Chip(
                label: settings.autoTranslateSelection ? '✓ 划词即译' : '划词即译',
                onPressed: () => ref
                    .read(settingsProvider.notifier)
                    .change(
                      (s) => s.copyWith(
                        autoTranslateSelection: !s.autoTranslateSelection,
                      ),
                    ),
              ),
              AiQuickBar(
                target: AiQuickTarget.translation,
                onChanged: () {
                  if (_sourceCtrl.text.trim().isNotEmpty) {
                    _runTranslate(force: true);
                  }
                },
              ),
            ],
          ),

          // Source input card
          FieldPlate(
            focusNode: _focus,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: SurfaceLevel.card.colorOf(colorScheme),
                shape: AppShape.all(18),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 6,
                  children: [
                    CallbackShortcuts(
                      bindings: {
                        controlSingleActivator(LogicalKeyboardKey.enter): () =>
                            _runTranslate(force: true),
                      },
                      child: TextField(
                        controller: _sourceCtrl,
                        focusNode: _focus,
                        minLines: 2,
                        maxLines: 6,
                        style: AppTextStyle.footnote.of(context),
                        decoration: const InputDecoration.collapsed(
                          hintText: '在 PDF 中选中文字点“翻译”，或在此粘贴需要翻译的段落与专业术语…',
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        if (_activePage != null)
                          Text(
                            '第 $_activePage 页',
                            style: AppTextStyle.caption1
                                .of(context)
                                .toTabular
                                .copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        const Spacer(),
                        VoiceMicButton(controller: _sourceCtrl),
                        if (_sourceCtrl.text.isNotEmpty || job.source.isNotEmpty)
                          TextAction(
                            '清空',
                            onPressed: () {
                              _sourceCtrl.clear();
                              _activePage = null;
                              ref.read(translationProvider.notifier).clear();
                              setState(() {});
                            },
                          ),
                        const SizedBox(width: 6),
                        FilledButton(
                          onPressed: job.busy
                              ? () =>
                                    ref.read(translationProvider.notifier).cancel()
                              : () => _runTranslate(force: true),
                          child: Text(job.busy ? '停止' : '翻译'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Output / status card
          SpringSwap(
            child: switch (job.phase) {
              TranslationPhase.idle => _IdleGuide(
                key: const ValueKey('idle'),
                hasKey: hasKey,
                onSetup: () => unawaited(showAiSetupDialog(context, ref)),
              ),
              TranslationPhase.failed => Block(
                key: const ValueKey('failed'),
                radius: 18,
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    Text(
                      job.error,
                      style: AppTextStyle.subheadline
                          .of(context, emphasized: true)
                          .copyWith(color: colorScheme.error),
                    ),
                    if (job.errorDetail.isNotEmpty)
                      Text(
                        job.errorDetail,
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton(
                          onPressed: () =>
                              unawaited(showAiSetupDialog(context, ref)),
                          child: const Text('配置 API Key / 代理'),
                        ),
                        if (hasKey)
                          TonalButton(
                            glyph: AppGlyphs.sync,
                            label: '重试',
                            onPressed: () =>
                                ref.read(translationProvider.notifier).retry(),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              TranslationPhase.waiting ||
              TranslationPhase.streaming ||
              TranslationPhase.done =>
                Block(
                  key: const ValueKey('result'),
                  radius: 18,
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      Row(
                        spacing: 8,
                        children: [
                          Pill(
                            label: job.isTerm
                                ? '术语词典 · ${job.target.short}'
                                : '学术译文 · ${job.target.label}',
                            glyph: AppGlyphs.language,
                          ),
                          if (job.terms.isNotEmpty)
                            Text(
                              '术语×${job.terms.length}',
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(color: colorScheme.primary),
                            ),
                          if (job.fromCache)
                            Text(
                              '缓存',
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(color: colorScheme.onSurfaceVariant),
                            ),
                          const Spacer(),
                          if (job.busy)
                            const SizedBox.square(
                              dimension: 15,
                              child: ActivityIndicator(),
                            ),
                        ],
                      ),
                      if (job.result.isEmpty && job.busy)
                        Text(
                          '正在流式翻译…',
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        )
                      else
                        SelectableText(
                          job.result,
                          style: AppTextStyle.subheadline
                              .of(context)
                              .copyWith(height: 1.55),
                        ),
                      if (job.truncated)
                        Text(
                          '原文较长，已截取前 ${TranslationNotifier.maxChars} 字符翻译。',
                          style: AppTextStyle.caption1
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      if (job.result.isNotEmpty)
                        Wrap(
                          spacing: 10,
                          runSpacing: 6,
                          children: [
                            TextAction(
                              '复制译文',
                              onPressed: () => unawaited(
                                copyText(job.result, message: '译文已复制'),
                              ),
                            ),
                            TextAction(
                              '存为批注',
                              onPressed: () => _saveAsHighlight(job),
                            ),
                            TextAction(
                              '追加到笔记',
                              onPressed: () => _appendToPaperNote(job),
                            ),
                            if (!job.busy)
                              TextAction(
                                '重译',
                                onPressed: () => ref
                                    .read(translationProvider.notifier)
                                    .retry(),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
            },
          ),
        ],
      ),
    );
  }
}

class _IdleGuide extends StatelessWidget {
  const _IdleGuide({
    super.key,
    required this.hasKey,
    required this.onSetup,
  });

  final bool hasKey;
  final VoidCallback onSetup;

  @override
  Widget build(BuildContext context) {
    final color = context.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 8),
      child: Column(
        spacing: 12,
        children: [
          GlyphIcon(AppGlyphs.language, size: 28, color: color.opacity60),
          Text(
            '在左侧 PDF 中选中句子或单词，点悬浮栏「翻译」（或开启上方「划词即译」），即可流式输出学术译文。\n短词自动以词典格式展示音标与学科释义，译文可一键存为本页批注并同步至 NAS。',
            textAlign: TextAlign.center,
            style: AppTextStyle.footnote.of(context).copyWith(
              color: color,
              height: 1.5,
            ),
          ),
          if (!hasKey)
            FilledButton.icon(
              onPressed: onSetup,
              icon: const GlyphIcon(AppGlyphs.key, size: 18),
              label: const Text('填写全局 ChatGPT / OpenAI API Key'),
            ),
        ],
      ),
    );
  }
}
