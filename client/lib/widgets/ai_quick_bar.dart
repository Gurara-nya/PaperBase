import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/messages.dart';
import '../model/model.dart';
import '../pages/tools/ai_settings_page.dart' show showAiSetupDialog;
import '../state/state.dart';
import '../ui/ui.dart';

/// Whether this quick bar controls Q&A / synthesis settings or Translation settings.
enum AiQuickTarget { qa, translation }

/// Inline compact selector for switching the active AI model and toggling
/// thinking / reasoning effort (`关 / 默认 / 低 / 中 / 高 / 极高`) right inside
/// Q&A, Cross-Paper Synthesis, and Reader Translation panels.
class AiQuickBar extends ConsumerWidget {
  const AiQuickBar({
    super.key,
    required this.target,
    this.onChanged,
  });

  final AiQuickTarget target;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final hasKey = ref.watch(
      aiApiKeyProvider.select((k) => k.trim().isNotEmpty),
    );
    final catalog = ref.watch(aiModelCatalogProvider);

    final activeModel = target == AiQuickTarget.qa
        ? settings.effectiveAiQaModel
        : settings.effectiveAiModel;
    final activeThinking = target == AiQuickTarget.qa
        ? settings.qaThinkingLevel
        : settings.translateThinkingLevel;

    void selectModel(String model) {
      final clean = model.trim();
      if (clean.isEmpty) {
        return;
      }
      ref.read(settingsProvider.notifier).change((s) {
        if (target == AiQuickTarget.qa) {
          return s.copyWith(aiQaModel: clean);
        }
        return s.copyWith(aiModel: clean);
      });
      onChanged?.call();
    }

    void selectThinking(AiThinkingLevel level) {
      ref.read(settingsProvider.notifier).change((s) {
        if (target == AiQuickTarget.qa) {
          return s.copyWith(qaThinkingLevel: level);
        }
        return s.copyWith(translateThinkingLevel: level);
      });
      onChanged?.call();
    }

    if (!hasKey) {
      return Chip(
        label: '填写 API Key 开启 AI',
        onPressed: () => unawaited(showAiSetupDialog(context, ref)),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // 1. Quick Model Selector
        PopupAnchor(
          popupBuilder: (_) => PopupMenu(
            items: [
              for (final m in catalog.models.take(18))
                PopupMenuItem(
                  label: m,
                  checked: m == activeModel,
                  onPressed: () => selectModel(m),
                ),
              PopupMenuItem(
                label: catalog.loading ? '正在刷新模型列表…' : '从接口刷新模型列表',
                glyph: AppGlyphs.refresh,
                onPressed: catalog.loading
                    ? null
                    : () async {
                        final ok = await ref
                            .read(aiModelCatalogProvider.notifier)
                            .refreshFromEndpoint();
                        showMessage(
                          ok
                              ? '已同步接口可用模型列表'
                              : ref.read(aiModelCatalogProvider).error,
                          level: ok ? BannerLevel.success : BannerLevel.warning,
                        );
                      },
              ),
              PopupMenuItem(
                label: '自定义输入模型名…',
                glyph: AppGlyphs.edit,
                onPressed: () => unawaited(
                  _promptCustomModel(context, activeModel, selectModel),
                ),
              ),
              PopupMenuItem(
                label: 'AI 接口与密钥设置…',
                glyph: AppGlyphs.sparkle,
                onPressed: () => unawaited(showAiSetupDialog(context, ref)),
              ),
            ],
          ),
          targetBuilder: (open) => Chip(
            label: '模型：$activeModel ▾',
            onPressed: open,
          ),
        ),

        // 2. Quick Thinking Toggle & Effort Picker
        PopupAnchor(
          popupBuilder: (_) => PopupMenu(
            items: [
              for (final lvl in AiThinkingLevel.values)
                PopupMenuItem(
                  label: lvl == AiThinkingLevel.off
                      ? '关闭思考'
                      : '思考：${lvl.label}',
                  subtitle: lvl.detail,
                  glyph: lvl == AiThinkingLevel.off
                      ? null
                      : PaperGlyphs.thinking,
                  checked: lvl == activeThinking,
                  onPressed: () => selectThinking(lvl),
                ),
            ],
          ),
          targetBuilder: (open) => Chip(
            label: activeThinking == AiThinkingLevel.off
                ? '思考：关 ▾'
                : '思考：${activeThinking.label} ▾',
            selected: activeThinking.isEnabled,
            onPressed: open,
          ),
        ),
      ],
    );
  }

  static Future<void> _promptCustomModel(
    BuildContext context,
    String current,
    ValueChanged<String> onPick,
  ) async {
    final ctrl = TextEditingController(text: current);
    try {
      final chosen = await showFloatingDialog<String>(
        context: rootNavigatorKey.currentContext ?? context,
        child: Builder(
          builder: (ctx) => AlertDialog(
            title: '输入模型名称',
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
                child: const Text('确定'),
              ),
            ],
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  Text(
                    '可填写当前 API 接口支持的任意模型 ID（例如 gpt-5.4、gpt-4.1、o4-mini、deepseek-reasoner 等）。',
                    style: AppTextStyle.footnote
                        .of(ctx)
                        .copyWith(color: ctx.colorScheme.onSurfaceVariant),
                  ),
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: SurfaceLevel.page.colorOf(ctx.colorScheme),
                      shape: AppShape.all(14),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      child: TextField(
                        controller: ctrl,
                        autofocus: true,
                        autocorrect: false,
                        style: AppTextStyle.subheadline.of(ctx),
                        decoration: const InputDecoration.collapsed(
                          hintText: '例如 gpt-5.4-mini',
                        ),
                        onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      if (chosen != null && chosen.isNotEmpty) {
        onPick(chosen);
      }
    } finally {
      ctrl.dispose();
    }
  }
}
