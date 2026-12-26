import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/messages.dart';
import '../data/openai_service.dart';
import '../data/voice_recorder.dart';
import '../pages/tools/ai_settings_page.dart' show showAiSetupDialog;
import '../state/state.dart';
import '../ui/ui.dart';

/// Compact microphone button + inline animated live waveform bar that streams
/// recognized speech clauses into [controller] while the user talks.
class VoiceMicButton extends ConsumerStatefulWidget {
  const VoiceMicButton({
    super.key,
    required this.controller,
    this.onTextInserted,
  });

  final TextEditingController controller;
  final VoidCallback? onTextInserted;

  @override
  ConsumerState<VoiceMicButton> createState() => _VoiceMicButtonState();
}

class _VoiceMicButtonState extends ConsumerState<VoiceMicButton> {
  VoiceDictationController? _dictation;
  String _lastShownError = '';

  VoiceDictationController _ensureController() {
    return _dictation ??= VoiceDictationController(
      service: ref.read(openAiServiceProvider),
      buildEndpoint: () => OpenAiEndpoint.forQa(
        ref.read(settingsProvider),
        ref.read(aiApiKeyProvider),
      ),
      readVoiceModel: () => ref.read(settingsProvider).effectiveAiVoiceModel,
      onClauseRecognized: _insertClause,
    )..addListener(_onDictationUpdate);
  }

  void _onDictationUpdate() {
    if (!mounted) {
      return;
    }
    final err = _dictation?.status.error ?? '';
    if (err.isNotEmpty && err != _lastShownError) {
      _lastShownError = err;
      showMessage(err, level: BannerLevel.warning);
    }
    setState(() {});
  }

  void _insertClause(String clause) {
    if (!mounted || clause.isEmpty) {
      return;
    }
    final ctrl = widget.controller;
    final current = ctrl.text;
    final sel = ctrl.selection;
    final needsSpace =
        current.isNotEmpty &&
        !current.endsWith(' ') &&
        !current.endsWith('\n') &&
        RegExp(r'^[A-Za-z0-9]').hasMatch(clause) &&
        RegExp(r'[A-Za-z0-9]$').hasMatch(current);
    final piece = needsSpace ? ' $clause' : clause;

    if (sel.isValid && sel.start >= 0 && sel.end <= current.length) {
      final next = current.replaceRange(sel.start, sel.end, piece);
      final caret = sel.start + piece.length;
      ctrl.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: caret),
      );
    } else {
      final next = '$current$piece';
      ctrl.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    }
    widget.onTextInserted?.call();
  }

  @override
  void dispose() {
    _dictation?.removeListener(_onDictationUpdate);
    _dictation?.dispose();
    super.dispose();
  }

  Future<void> _handleTap() async {
    final hasKey = ref.read(aiApiKeyProvider).trim().isNotEmpty;
    if (!hasKey) {
      await showAiSetupDialog(context, ref);
      return;
    }
    _lastShownError = '';
    await _ensureController().toggle();
  }

  static String _fmtElapsed(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final status = _dictation?.status ?? const VoiceDictationStatus();
    final scheme = context.colorScheme;

    if (!status.recording && status.transcribingCount == 0) {
      return IconButton(
        tooltip: '流式语音输入（边说边转文字）',
        onPressed: () => unawaited(_handleTap()),
        icon: GlyphIcon(
          PaperGlyphs.mic,
          size: 18,
          color: scheme.onSurfaceVariant,
        ),
      );
    }

    if (!status.recording && status.transcribingCount > 0) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            const SizedBox.square(dimension: 14, child: ActivityIndicator()),
            Text(
              '转写收尾…',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: scheme.primary),
            ),
          ],
        ),
      );
    }

    return GestureDetector(
      onTap: () => unawaited(_handleTap()),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: scheme.primary.withValues(alpha: 0.12),
          shape: AppShape.full,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              // Animated 10-bar live microphone waveform
              SizedBox(
                width: 34,
                height: 16,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (final lvl in status.waveform.skip(2))
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 70),
                        width: 2.2,
                        height: (3.0 + lvl * 13.0).clamp(3.0, 16.0),
                        decoration: ShapeDecoration(
                          color: scheme.primary,
                          shape: AppShape.full,
                        ),
                      ),
                  ],
                ),
              ),
              Text(
                status.transcribingCount > 0
                    ? '${_fmtElapsed(status.elapsed)} · 转写中'
                    : _fmtElapsed(status.elapsed),
                style: AppTextStyle.caption1
                    .of(context, emphasized: true)
                    .toTabular
                    .copyWith(color: scheme.primary),
              ),
              GlyphIcon(
                PaperGlyphs.stopCircle,
                size: 16,
                color: scheme.primary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
