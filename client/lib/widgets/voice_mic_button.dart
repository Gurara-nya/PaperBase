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

  @override
  Widget build(BuildContext context) => VoiceMicControl(
    status: _dictation?.status ?? const VoiceDictationStatus(),
    onPressed: () => unawaited(_handleTap()),
  );
}

/// The button keeps its height while the waveform and timer slide in.
class VoiceMicControl extends StatelessWidget {
  const VoiceMicControl({
    super.key,
    required this.status,
    required this.onPressed,
  });

  final VoiceDictationStatus status;
  final VoidCallback onPressed;

  static String _fmtElapsed(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 600;
    return SizedBox(
      height: 40,
      child: SpringSwap(
        axis: Axis.horizontal,
        alignment: AlignmentDirectional.centerEnd,
        child: KeyedSubtree(
          key: ValueKey((status.recording, status.isBusy)),
          child: _content(context, compact: compact),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, {required bool compact}) {
    final scheme = context.colorScheme;

    if (!status.recording && status.transcribingCount == 0) {
      return IconButton(
        tooltip: '流式语音输入（边说边转文字）',
        onPressed: onPressed,
        icon: GlyphIcon(
          PaperGlyphs.mic,
          size: 18,
          color: scheme.onSurfaceVariant,
        ),
      );
    }

    if (!status.recording && status.transcribingCount > 0) {
      return Semantics(
        label: '正在完成转写',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox.square(dimension: 14, child: ActivityIndicator()),
              SpringReveal(
                axis: Axis.horizontal,
                visible: !compact,
                child: Text(
                  '  转写中',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: scheme.primary),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final elapsed = _fmtElapsed(status.elapsed);
    return Tooltip(
      message: '停止录音 · $elapsed',
      child: PressSurface(
        onPressed: onPressed,
        fill: scheme.primary.withValues(alpha: 0.12),
        shape: AppShape.full,
        childFills: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              // Animated 10-bar live microphone waveform
              SizedBox(
                width: 30,
                height: 16,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (final lvl in status.waveform.skip(2))
                      AnimatedContainer(
                        duration: context.motionDuration(
                          const Duration(milliseconds: 70),
                        ),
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
              SpringReveal(
                visible: !compact,
                axis: Axis.horizontal,
                child: RollingText(
                  status.transcribingCount > 0 ? '$elapsed · 转写中' : elapsed,
                  style: AppTextStyle.caption1
                      .of(context, emphasized: true)
                      .toTabular
                      .copyWith(color: scheme.primary),
                ),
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
