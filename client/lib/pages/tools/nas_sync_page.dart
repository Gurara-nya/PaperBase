import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/nas_http.dart';
import '../../data/pdf_cache_manager.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import '../../widgets/update_banner.dart' show AnimatedUpdateProgressBar;
import 'tools_page.dart' show Choices;

class NasSyncPage extends ConsumerWidget {
  const NasSyncPage({super.key});

  static const title = 'NAS 云同步与缓存';

  static String _maskToken(String token) {
    final t = token.trim();
    if (t.isEmpty) {
      return '未设置';
    }
    if (t.length <= 12) {
      return '••••••••';
    }
    return '${t.substring(0, 8)}••••${t.substring(t.length - 4)}';
  }

  Future<void> _pasteConnectionCode(BuildContext context, WidgetRef ref) async {
    String initial = '';
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      if (clip?.text != null &&
          decodeNasConnectionCode(clip!.text!) != null) {
        initial = clip.text!.trim();
      }
    } on Object {
      // Clipboard inaccessible; fall back to manual input dialog.
    }

    if (initial.isNotEmpty) {
      final parsed = decodeNasConnectionCode(initial)!;
      ref.read(settingsProvider.notifier).change(
        (s) => s.copyWith(
          nasEnabled: true,
          nasPublicUrl: parsed.publicUrl,
          nasLanUrl: parsed.lanUrl,
          nasToken: parsed.token,
        ),
      );
      ref.read(nasSyncProvider.notifier).onSettingsUpdated();
      showMessage('已从剪贴板导入 NAS 连接配置并开始同步', level: BannerLevel.success);
      return;
    }

    if (!context.mounted) {
      return;
    }
    final raw = await askText(
      context,
      title: '粘贴跨设备连接码',
      label: '连接配置 JSON',
      validator: (v) =>
          v == null || decodeNasConnectionCode(v) == null ? '不是有效的 NAS 连接码' : null,
    );
    if (raw == null) {
      return;
    }
    final parsed = decodeNasConnectionCode(raw)!;
    ref.read(settingsProvider.notifier).change(
      (s) => s.copyWith(
        nasEnabled: true,
        nasPublicUrl: parsed.publicUrl,
        nasLanUrl: parsed.lanUrl,
        nasToken: parsed.token,
      ),
    );
    ref.read(nasSyncProvider.notifier).onSettingsUpdated();
    showMessage('已导入 NAS 连接配置并启动同步', level: BannerLevel.success);
  }

  Future<void> _editField(
    BuildContext context,
    WidgetRef ref, {
    required String title,
    required String label,
    required String current,
    required void Function(String value) apply,
    bool allowEmpty = true,
  }) async {
    final res = await askText(
      context,
      title: title,
      label: label,
      value: current,
      validator: allowEmpty
          ? (_) => null
          : (v) => v == null || v.trim().isEmpty ? '不能为空' : null,
    );
    if (res != null) {
      apply(res.trim());
      ref.read(nasSyncProvider.notifier).onSettingsUpdated();
    }
  }

  Future<void> _clearCache(
    BuildContext context,
    WidgetRef ref,
    int cachedCount,
    int cachedBytes,
  ) async {
    final agreed = await confirm(
      context,
      title: '清空本机 PDF 缓存副本',
      message:
          '将释放本机已缓存的 $cachedCount 篇 PDF（共 ${fileSize(cachedBytes)}）。2TB NAS 上的原文、题录、知识点、批注和问答记录均完好保留，后续阅读时仍可按需流式加载。',
      action: '清空本机缓存',
      destructive: true,
    );
    if (!agreed) {
      return;
    }
    final allPapers = ref.read(libraryProvider).papers.values;
    final cleared = await ref
        .read(pdfCacheManagerProvider)
        .clearLocalPdfCache(allPapers);
    showMessage(
      '已释放 ${cleared.files} 篇本地缓存（${fileSize(cleared.bytes)}）',
      level: BannerLevel.success,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final sync = ref.watch(nasSyncProvider);
    final library = ref.watch(libraryProvider);
    ref.watch(pdfCacheRevisionProvider);
    final cacheStats = ref
        .watch(pdfCacheManagerProvider)
        .summarize(library.papers.values);
    final colorScheme = context.colorScheme;

    final isFullyOfflineReady =
        cacheStats.totalWithFile > 0 &&
        cacheStats.cachedCount >= cacheStats.totalWithFile &&
        cacheStats.textIndexedCount >= cacheStats.totalWithFile;

    final statusLabel = !settings.nasEnabled
        ? '仅本地模式'
        : sync.offlinePulling
        ? '全量离线拉取中…'
        : sync.syncing
        ? (sync.bootstrapping ? '流式引导中…' : '正在同步…')
        : sync.lastError.isNotEmpty
        ? '连接异常'
        : sync.route.label;

    return Scaffold(
      title: title,
      body: SectionsView(
        bottom: 24,
        banner: Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Block(
            radius: 24,
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                Row(
                  spacing: 10,
                  children: [
                    Pill(
                      label: statusLabel,
                      glyph: sync.syncing ? AppGlyphs.sync : AppGlyphs.proxies,
                    ),
                    if (sync.lastSyncSeq > 0)
                      Text(
                        '同步游标 #${sync.lastSyncSeq}',
                        style: AppTextStyle.caption1
                            .of(context)
                            .toTabular
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                  ],
                ),
                Text(
                  '本机已缓存 ${cacheStats.cachedCount} / ${cacheStats.totalWithFile} 篇 PDF（${fileSize(cacheStats.cachedBytes)}） · 全文索引 ${cacheStats.textIndexedCount} / ${cacheStats.totalWithFile} 份 · 上限：${formatCacheLimitLabel(settings.cacheMaxBytes)}',
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
                if (sync.progressNote.isNotEmpty)
                  Text(
                    sync.progressNote,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: colorScheme.primary),
                  )
                else if (sync.lastError.isNotEmpty)
                  Text(
                    sync.lastError,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: colorScheme.error),
                  )
                else if (sync.lastSyncedAt != null)
                  Text(
                    '上次同步：${relativeTime(sync.lastSyncedAt!)}',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      onPressed:
                          settings.nasEnabled &&
                              settings.hasNasEndpoint &&
                              !sync.syncing
                          ? () => unawaited(
                              ref
                                  .read(nasSyncProvider.notifier)
                                  .syncNow()
                                  .then((ok) {
                                    if (ok) {
                                      showMessage(
                                        '已完成增量同步',
                                        level: BannerLevel.success,
                                      );
                                    }
                                  }),
                            )
                          : null,
                      icon: const GlyphIcon(AppGlyphs.sync, size: 18),
                      label: const Text('立即增量同步'),
                    ),
                    TonalButton(
                      glyph: AppGlyphs.proxies,
                      label: '强制全量刷新文库',
                      onPressed:
                          settings.nasEnabled &&
                              settings.hasNasEndpoint &&
                              !sync.syncing
                          ? () => unawaited(
                              ref
                                  .read(nasSyncProvider.notifier)
                                  .syncNow(forceFullBootstrap: true)
                                  .then((ok) {
                                    if (ok) {
                                      showMessage(
                                        '已从 NAS 重新流式拉取全部题录、知识点与问答记录',
                                        level: BannerLevel.success,
                                      );
                                    }
                                  }),
                            )
                          : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Block(
              radius: 22,
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  Row(
                    spacing: 10,
                    children: [
                      DecoratedBox(
                        decoration: ShapeDecoration(
                          color: isFullyOfflineReady
                              ? colorScheme.primary.withValues(alpha: 0.14)
                              : SurfaceLevel.inset.colorOf(colorScheme),
                          shape: AppShape.all(12),
                        ),
                        child: SizedBox.square(
                          dimension: 36,
                          child: Center(
                            child: sync.offlinePulling
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: ActivityIndicator(),
                                  )
                                : GlyphIcon(
                                    PaperGlyphs.download,
                                    size: 18,
                                    color: isFullyOfflineReady
                                        ? colorScheme.primary
                                        : colorScheme.onSurfaceVariant,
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
                              '一键全量拉取到本地（断网完整可用）',
                              style: AppTextStyle.subheadline.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                            Text(
                              isFullyOfflineReady
                                  ? '✓ 已具备 100% 断网可用能力：全部 ${cacheStats.totalWithFile} 篇 PDF 原文、全文文本索引与知识图谱均已落地本机'
                                  : '不借助旧缓存，直接把 NAS 上最新题录、深度笔记、2,993 条知识点、全部 PDF 原文与全文检索索引完整拉取到本地磁盘',
                              style: AppTextStyle.caption1.of(context).copyWith(
                                color: isFullyOfflineReady
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  SpringReveal(
                    visible: sync.offlinePulling,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 6,
                      children: [
                        AnimatedUpdateProgressBar(
                          progress: sync.offlinePullProgress,
                          indeterminate: sync.offlinePullTotal <= 0,
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                sync.offlinePullCurrent.isNotEmpty
                                    ? sync.offlinePullCurrent
                                    : '正在拉取离线数据…',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.caption1
                                    .of(context)
                                    .copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (sync.offlinePullBytes > 0)
                              Text(
                                '${fileSize(sync.offlinePullBytes)}'
                                '${sync.offlinePullBytesPerSec > 0 ? " · ${fileSize(sync.offlinePullBytesPerSec.round())}/s" : ""} · ',
                                style: AppTextStyle.caption1
                                    .of(context)
                                    .toTabular
                                    .copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            Text(
                              sync.offlinePullTotal > 0
                                  ? '${sync.offlinePullDone}/${sync.offlinePullTotal} (${(sync.offlinePullProgress * 100).clamp(0, 100).toStringAsFixed(0)}%)'
                                  : '${(sync.offlinePullProgress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                              style: AppTextStyle.caption1
                                  .of(context, emphasized: true)
                                  .toTabular
                                  .copyWith(color: colorScheme.primary),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      if (sync.offlinePulling)
                        TonalButton(
                          glyph: AppGlyphs.close,
                          label: '停止拉取',
                          onPressed: () => ref
                              .read(nasSyncProvider.notifier)
                              .cancelOfflinePull(),
                        )
                      else ...[
                        FilledButton.icon(
                          onPressed:
                              settings.nasEnabled &&
                                  settings.hasNasEndpoint &&
                                  !sync.syncing
                              ? () => unawaited(
                                  ref
                                      .read(nasSyncProvider.notifier)
                                      .pullAllForOffline(
                                        ignoreExistingCache: true,
                                      )
                                      .then((ok) {
                                        if (ok) {
                                          showMessage(
                                            '已将 NAS 最新全部文献原文、全文索引与知识库完整拉取到本地，断网亦可无损使用',
                                            level: BannerLevel.success,
                                          );
                                        }
                                      }),
                                )
                              : null,
                          icon: const GlyphIcon(PaperGlyphs.download, size: 18),
                          label: const Text('一键全量拉取最新（不借助旧缓存）'),
                        ),
                        if (!isFullyOfflineReady)
                          TonalButton(
                            glyph: AppGlyphs.sync,
                            label: '仅补齐未缓存文献',
                            onPressed:
                                settings.nasEnabled &&
                                    settings.hasNasEndpoint &&
                                    !sync.syncing
                                ? () => unawaited(
                                    ref
                                        .read(nasSyncProvider.notifier)
                                        .pullAllForOffline(
                                          ignoreExistingCache: false,
                                        )
                                        .then((ok) {
                                          if (ok) {
                                            showMessage(
                                              '已补齐全部缺失的本地离线文献与全文索引',
                                              level: BannerLevel.success,
                                            );
                                          }
                                        }),
                                  )
                                : null,
                          ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          generateSection(
            title: 'NAS 与日本 VPS 转发连接',
            footer: '同一局域网下自动优先走千兆内网直连；外出使用移动网络或异地 Wi-Fi 时自动无缝切换到日本 VPS 加密流式转发。',
            items: [
              ListItem.toggle(
                leading: const GlyphIcon(AppGlyphs.proxies),
                title: const Text('启用 NAS 云端同步'),
                subtitle: const Text('多设备实时同步题录、知识点、笔记、批注、问答与历史'),
                value: settings.nasEnabled,
                onChanged: (on) {
                  ref
                      .read(settingsProvider.notifier)
                      .change((s) => s.copyWith(nasEnabled: on));
                  ref.read(nasSyncProvider.notifier).onSettingsUpdated();
                },
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.link),
                title: const Text('一键粘贴跨设备连接码'),
                subtitle: const Text('自动填入公网转发地址、内网地址与同步令牌'),
                onTap: () => unawaited(_pasteConnectionCode(context, ref)),
              ),
              if (settings.hasNasEndpoint)
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.copy),
                  title: const Text('复制跨设备连接码'),
                  subtitle: const Text('供手机或另一台电脑一键粘贴接入'),
                  onTap: () => unawaited(
                    copyText(
                      encodeNasConnectionCode(settings),
                      message: '已复制跨设备连接码（含令牌，请勿公开分享）',
                    ),
                  ),
                ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.proxies),
                title: const Text('公网转发地址（日本 VPS）'),
                subtitle: Text(
                  settings.nasPublicUrl.isEmpty
                      ? '例如 https://64.83.35.203:7424'
                      : settings.nasPublicUrl,
                ),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(
                  _editField(
                    context,
                    ref,
                    title: '公网转发地址',
                    label: 'HTTPS 地址',
                    current: settings.nasPublicUrl,
                    apply: (val) => ref
                        .read(settingsProvider.notifier)
                        .change((s) => s.copyWith(nasPublicUrl: val)),
                  ),
                ),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.dataUsage),
                title: const Text('局域网直连地址（可选）'),
                subtitle: Text(
                  settings.nasLanUrl.isEmpty
                      ? '例如 http://192.168.31.31:7424'
                      : settings.nasLanUrl,
                ),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(
                  _editField(
                    context,
                    ref,
                    title: '局域网直连地址',
                    label: 'LAN 地址（留空则始终走公网转发）',
                    current: settings.nasLanUrl,
                    apply: (val) => ref
                        .read(settingsProvider.notifier)
                        .change((s) => s.copyWith(nasLanUrl: val)),
                  ),
                ),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.logs),
                title: const Text('同步令牌'),
                subtitle: Text(_maskToken(settings.nasToken)),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(
                  _editField(
                    context,
                    ref,
                    title: 'NAS 同步令牌',
                    label: 'Bearer Token (pbs_...)',
                    current: settings.nasToken,
                    apply: (val) => ref
                        .read(settingsProvider.notifier)
                        .change((s) => s.copyWith(nasToken: val)),
                  ),
                ),
              ),
              ListItem(
                leading: const GlyphIcon(PaperGlyphs.openBook),
                title: const Text('本机设备名称'),
                subtitle: Text(defaultDeviceActorName(settings)),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(
                  _editField(
                    context,
                    ref,
                    title: '本机设备名称',
                    label: '用于标记问答与变更历史来源',
                    current: settings.deviceName,
                    apply: (val) => ref
                        .read(settingsProvider.notifier)
                        .change((s) => s.copyWith(deviceName: val)),
                  ),
                ),
              ),
            ],
          ),
          generateSection(
            title: '本地按需缓存',
            footer:
                '阅读文献时采用 256 KB 分片流式按需加载，不卡顿、不一次性全量阻塞；加载完成后自动持久缓存在本地。默认“无上限”一直保留，仅当 NAS 上的文件发生修改或你在文献菜单里点“强制从 NAS 重新拉取原文”时才更新。',
            items: [
              Choices(
                child: SegmentedControl<int>(
                  segments: [
                    for (final preset in cacheLimitPresets)
                      (
                        preset.bytes,
                        preset.bytes == 0 ? '无上限' : preset.label,
                      ),
                  ],
                  value: cacheLimitPresets.any(
                        (p) => p.bytes == settings.cacheMaxBytes,
                      )
                      ? settings.cacheMaxBytes
                      : 0,
                  onChanged: (bytes) {
                    ref
                        .read(settingsProvider.notifier)
                        .change((s) => s.copyWith(cacheMaxBytes: bytes));
                    ref.read(nasSyncProvider.notifier).onSettingsUpdated();
                  },
                ),
              ),
              if (settings.nasEnabled &&
                  settings.hasNasEndpoint &&
                  cacheStats.cachedCount > 0)
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.broom),
                  title: const Text('清空本机 PDF 缓存副本'),
                  subtitle: Text(
                    '释放 ${cacheStats.cachedCount} 篇本地缓存（${fileSize(cacheStats.cachedBytes)}），保留 NAS 云端数据',
                  ),
                  onTap: () => unawaited(
                    _clearCache(
                      context,
                      ref,
                      cacheStats.cachedCount,
                      cacheStats.cachedBytes,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
