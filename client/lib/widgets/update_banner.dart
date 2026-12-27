import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_updater.dart';
import '../ui/ui.dart';
import 'blocks.dart';

/// Full interactive software update card with animated shimmer download
/// progress bar, live MB/s transfer speed, SHA-256 verification status, and
/// 1-click in-app installation.
class AppUpdateCard extends ConsumerWidget {
  const AppUpdateCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdaterProvider);
    final notifier = ref.read(appUpdaterProvider.notifier);
    final scheme = context.colorScheme;

    return Block(
      radius: ReadingLayout.cardRadius,
      padding: ReadingLayout.card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            spacing: 12,
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: update.hasUpdate
                      ? scheme.primary.withValues(alpha: 0.14)
                      : SurfaceLevel.inset.colorOf(scheme),
                  shape: AppShape.all(12),
                ),
                child: SizedBox.square(
                  dimension: 38,
                  child: Center(
                    child: update.phase == UpdatePhase.checking
                        ? const SizedBox.square(
                            dimension: 18,
                            child: ActivityIndicator(),
                          )
                        : GlyphIcon(
                            PaperGlyphs.download,
                            size: 19,
                            color: update.hasUpdate
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      switch (update.phase) {
                        UpdatePhase.available =>
                          '发现新版本 v${update.latestVersion}',
                        UpdatePhase.downloading =>
                          '正在下载 v${update.latestVersion}',
                        UpdatePhase.verifying => '正在校验安装包完整性',
                        UpdatePhase.readyToInstall =>
                          'v${update.latestVersion} 已就绪，可立即安装',
                        UpdatePhase.installing => '正在替换并更新软件…',
                        UpdatePhase.upToDate =>
                          '已是最新版本（v${update.currentVersion}）',
                        _ => '当前版本 v${update.currentVersion}',
                      },
                      style: AppTextStyle.subheadline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                    Text(
                      update.error.isNotEmpty
                          ? update.error
                          : update.statusText.isNotEmpty
                          ? update.statusText
                          : '支持在应用内直接检查 GitHub Releases、流式下载并一键更新',
                      style: AppTextStyle.caption1.of(context).copyWith(
                        color: update.error.isNotEmpty
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              _buildActionButton(context, update, notifier),
            ],
          ),

          // Animated progress bar during download / verification / ready
          SpringReveal(
            visible: update.phase == UpdatePhase.downloading ||
                update.phase == UpdatePhase.verifying ||
                update.phase == UpdatePhase.installing,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                AnimatedUpdateProgressBar(
                  progress: update.progress,
                  indeterminate: update.phase == UpdatePhase.verifying ||
                      update.phase == UpdatePhase.installing ||
                      (update.phase == UpdatePhase.downloading &&
                          update.totalBytes <= 0),
                ),
                Row(
                  children: [
                    Text(
                      update.totalBytes > 0
                          ? '${formatByteSize(update.downloadedBytes)} / ${formatByteSize(update.totalBytes)}'
                          : formatByteSize(update.downloadedBytes),
                      style: AppTextStyle.caption1
                          .of(context)
                          .toTabular
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const Spacer(),
                    if (update.bytesPerSec > 0)
                      Text(
                        '${formatByteSize(update.bytesPerSec.round())}/s · ',
                        style: AppTextStyle.caption1
                            .of(context)
                            .toTabular
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    Text(
                      '${(update.progress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                      style: AppTextStyle.caption1
                          .of(context, emphasized: true)
                          .toTabular
                          .copyWith(color: scheme.primary),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Release notes preview when a newer release is available
          if (update.hasUpdate && update.releaseNotes.isNotEmpty)
            DecoratedBox(
              decoration: ShapeDecoration(
                color: SurfaceLevel.inset.colorOf(scheme),
                shape: AppShape.all(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Text(
                      '更新说明（${update.releaseTitle.isEmpty ? "v${update.latestVersion}" : update.releaseTitle}）',
                      style: AppTextStyle.caption1.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                    Text(
                      update.releaseNotes.length > 360
                          ? '${update.releaseNotes.substring(0, 360)}…'
                          : update.releaseNotes,
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant, height: 1.45),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildActionButton(
    BuildContext context,
    AppUpdateState update,
    AppUpdaterNotifier notifier,
  ) {
    switch (update.phase) {
      case UpdatePhase.checking:
      case UpdatePhase.verifying:
      case UpdatePhase.installing:
        return const SizedBox.shrink();
      case UpdatePhase.downloading:
        return TextAction('取消', onPressed: notifier.cancelDownload);
      case UpdatePhase.readyToInstall:
        return FilledButton(
          onPressed: () => unawaited(notifier.installDownloadedUpdate()),
          child: const Text('立即安装并重启'),
        );
      case UpdatePhase.available:
        if (update.asset != null && update.asset!.downloadUrl.isNotEmpty) {
          return FilledButton(
            onPressed: () => unawaited(notifier.downloadUpdate()),
            child: const Text('立即更新'),
          );
        }
        return FilledButton(
          onPressed: () => unawaited(
            launchUrl(
              Uri.parse(update.htmlUrl),
              mode: LaunchMode.externalApplication,
            ),
          ),
          child: const Text('前往下载'),
        );
      case UpdatePhase.idle:
      case UpdatePhase.upToDate:
      case UpdatePhase.failed:
        return Chip(
          label: '检查更新',
          onPressed: () => unawaited(notifier.checkForUpdates()),
        );
    }
  }
}

/// Animated spring progress bar with a continuous traveling light shimmer.
class AnimatedUpdateProgressBar extends StatefulWidget {
  const AnimatedUpdateProgressBar({
    super.key,
    required this.progress,
    this.indeterminate = false,
    this.height = 8,
  });

  final double progress;
  final bool indeterminate;
  final double height;

  @override
  State<AnimatedUpdateProgressBar> createState() =>
      _AnimatedUpdateProgressBarState();
}

class _AnimatedUpdateProgressBarState extends State<AnimatedUpdateProgressBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmer = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1350),
  )..repeat();

  @override
  void dispose() {
    _shimmer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final target = widget.indeterminate
        ? 1.0
        : widget.progress.clamp(0.02, 1.0);

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.height),
      child: SizedBox(
        height: widget.height,
        child: DecoratedBox(
          decoration: BoxDecoration(color: SurfaceLevel.inset.colorOf(scheme)),
          child: SpringBuilder(
            value: target,
            spring: Springs.size,
            builder: (context, widthFrac, _) => FractionallySizedBox(
              widthFactor: widthFrac.clamp(0.0, 1.0),
              alignment: AlignmentDirectional.centerStart,
              child: AnimatedBuilder(
                animation: _shimmer,
                builder: (context, _) {
                  final pos = _shimmer.value * 2.2 - 0.6;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(widget.height),
                      gradient: LinearGradient(
                        begin: Alignment(pos - 0.55, 0),
                        end: Alignment(pos + 0.55, 0),
                        colors: [
                          scheme.primary,
                          Color.lerp(
                            scheme.primary,
                            const Color(0xFFFFFFFF),
                            0.42,
                          )!,
                          scheme.primary,
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
