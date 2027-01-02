import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/messages.dart';
import '../../data/importer.dart' show readsFolders;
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
      showMessage('已从剪贴板导入跨设备连接配置并开始同步', level: BannerLevel.success);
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
          v == null || decodeNasConnectionCode(v) == null ? '不是有效的同步连接码' : null,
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
    showMessage('已导入同步连接配置并启动同步', level: BannerLevel.success);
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

  Future<void> _editLanPort(
    BuildContext context,
    WidgetRef ref,
    int currentPort,
  ) async {
    final res = await askText(
      context,
      title: '本机局域网共享端口',
      label: 'TCP 端口（1024 - 65535，默认 7424）',
      value: '$currentPort',
      validator: (v) {
        final port = int.tryParse((v ?? '').trim());
        if (port == null || port < 1024 || port > 65535) {
          return '请输入 1024 到 65535 之间的整数端口';
        }
        return null;
      },
    );
    if (res != null) {
      final port = int.parse(res.trim());
      ref
          .read(settingsProvider.notifier)
          .change((s) => s.copyWith(lanHostPort: port));
    }
  }

  Future<void> _resetLanToken(BuildContext context, WidgetRef ref) async {
    final agreed = await confirm(
      context,
      title: '重置本机局域网访问令牌',
      message: '重置后，此前已配对连接本机的手机或网页下载链接需要重新粘贴新连接码。',
      action: '重置令牌',
      destructive: true,
    );
    if (!agreed) return;
    ref
        .read(settingsProvider.notifier)
        .change((s) => s.copyWith(lanHostToken: generateLanHostToken()));
    showMessage('已生成新的局域网访问令牌', level: BannerLevel.success);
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
          '将释放本机已缓存的 $cachedCount 篇 PDF（共 ${fileSize(cachedBytes)}）。同步主机或 NAS 上的原文、题录、知识点、批注和问答记录均完好保留，后续阅读时仍可按需流式加载。',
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
    final lanHost = ref.watch(lanHostProvider);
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

    final remoteKnowCount = sync.remoteStats['knowledge_items'] ?? 0;
    final knowPhrase = remoteKnowCount > 0
        ? '$remoteKnowCount 条知识点'
        : '全部知识点';

    final statusLabel = settings.nasEnabled
        ? (sync.offlinePulling
              ? '全量离线拉取中…'
              : sync.syncing
              ? (sync.bootstrapping ? '流式引导中…' : '正在同步…')
              : sync.lastError.isNotEmpty
              ? '连接异常'
              : sync.route.label)
        : (readsFolders && settings.lanHostEnabled
              ? (lanHost.running
                    ? '本机局域网主机运行中'
                    : lanHost.error.isNotEmpty
                    ? '局域网主机端口冲突'
                    : '正在启动局域网主机…')
              : '仅本地模式');

    return Scaffold(
      title: title,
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
                                        '已重新流式拉取全部题录、知识点与问答记录',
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
              radius: ReadingLayout.cardRadius,
              padding: ReadingLayout.card,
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
                                  : '不借助旧缓存，直接把 NAS 或局域网电脑主机上的最新题录、深度笔记、$knowPhrase、全部 PDF 原文与全文检索索引完整拉取到本设备',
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
                                            '已将最新全部文献原文、全文索引与知识库完整拉取到本地，断网亦可无损使用',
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
          if (readsFolders)
            generateSection(
              title: '本机局域网共享主机（无 NAS 直连手机 / 其他设备）',
              footer:
                  '没有独立 NAS 时，开启此开关即可将这台电脑作为局域网同步与下载主机：同一 Wi-Fi 下的手机或平板既可在 PaperBase App 内粘贴连接码双向同步与一键离线拉取，也可直接用浏览器打开网页下载 PDF。',
              items: [
                ListItem.toggle(
                  leading: const GlyphIcon(AppGlyphs.dataUsage),
                  title: const Text('开启本机局域网共享服务'),
                  subtitle: Text(
                    lanHost.error.isNotEmpty
                        ? lanHost.error
                        : lanHost.running
                        ? '已监听 ${lanHost.allBaseUrls.join(' · ')}'
                              '${lanHost.connectedClients > 0 ? '（${lanHost.connectedClients} 台设备在线）' : ''}'
                        : '供同一局域网下的手机、平板或另一台电脑直连同步与下载',
                  ),
                  value: settings.lanHostEnabled,
                  onChanged: (on) {
                    ref.read(settingsProvider.notifier).change(
                      (s) => s.copyWith(
                        lanHostEnabled: on,
                        lanHostToken: s.lanHostToken.trim().isEmpty
                            ? generateLanHostToken()
                            : s.lanHostToken,
                      ),
                    );
                  },
                ),
                if (settings.lanHostEnabled &&
                    lanHost.running &&
                    settings.lanHostToken.trim().isNotEmpty) ...[
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.copy),
                    title: const Text('复制手机 / 平板 App 连接码'),
                    subtitle: Text(
                      '在手机 PaperBase 点“一键粘贴跨设备连接码”即可局域网同步（${lanHost.primaryBaseUrl}）',
                    ),
                    onTap: () => unawaited(
                      copyText(
                        lanHost.connectionCodeFor(settings.lanHostToken),
                        message:
                            '已复制本机局域网连接码，在手机 PaperBase 粘贴即可同步或全量拉取',
                      ),
                    ),
                  ),
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.link),
                    title: const Text('复制局域网网页下载链接（免装 App）'),
                    subtitle: const Text(
                      '发给手机、iPad 或电纸书浏览器打开，直接搜索并下载 PDF 原文',
                    ),
                    trailing: IconButton(
                      icon: const GlyphIcon(AppGlyphs.proxies, size: 18),
                      tooltip: '在本机浏览器预览',
                      onPressed: () => unawaited(
                        launchUrl(
                          Uri.parse(
                            lanHost.portalUrlWithToken(settings.lanHostToken),
                          ),
                        ),
                      ),
                    ),
                    onTap: () => unawaited(
                      copyText(
                        lanHost.portalUrlWithToken(settings.lanHostToken),
                        message: '已复制带令牌的局域网网页下载链接',
                      ),
                    ),
                  ),
                ],
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.proxies),
                  title: const Text('局域网监听端口'),
                  subtitle: Text('${settings.lanHostPort}'),
                  trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                  onTap: () => unawaited(
                    _editLanPort(context, ref, settings.lanHostPort),
                  ),
                ),
                if (settings.lanHostToken.trim().isNotEmpty)
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.logs),
                    title: const Text('本机局域网访问令牌'),
                    subtitle: Text(_maskToken(settings.lanHostToken)),
                    trailing: const GlyphIcon(AppGlyphs.reset, size: 18),
                    onTap: () => unawaited(_resetLanToken(context, ref)),
                  ),
              ],
            ),
          generateSection(
            title: '连接远程 NAS / 局域网主机',
            footer:
                '可连接 24 小时在线的独立 NAS（支持局域网千兆直连与公网 VPS 加密转发自动切换），也可粘贴另一台电脑开启的“本机局域网共享主机”连接码。',
            items: [
              ListItem.toggle(
                leading: const GlyphIcon(AppGlyphs.proxies),
                title: const Text('启用跨设备同步客户端'),
                subtitle: const Text('实时同步题录、知识点、笔记、批注、问答与历史'),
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
                subtitle: const Text('自动填入 NAS 或另一台局域网电脑的地址与同步令牌'),
                onTap: () => unawaited(_pasteConnectionCode(context, ref)),
              ),
              if (settings.hasNasEndpoint)
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.copy),
                  title: const Text('复制当前连接的跨设备连接码'),
                  subtitle: const Text('供手机或另一台设备一键粘贴接入同一台服务器'),
                  onTap: () => unawaited(
                    copyText(
                      encodeNasConnectionCode(settings),
                      message: '已复制跨设备连接码（含令牌，请勿公开分享）',
                    ),
                  ),
                ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.proxies),
                title: const Text('公网转发地址（可选，如 VPS HTTPS）'),
                subtitle: Text(
                  settings.nasPublicUrl.isEmpty
                      ? '例如 https://nas.example.com:7424（仅局域网同步可留空）'
                      : settings.nasPublicUrl,
                ),
                trailing: const GlyphIcon(AppGlyphs.edit, size: 18),
                onTap: () => unawaited(
                  _editField(
                    context,
                    ref,
                    title: '公网转发地址',
                    label: 'HTTPS 地址（仅局域网直连可留空）',
                    current: settings.nasPublicUrl,
                    apply: (val) => ref
                        .read(settingsProvider.notifier)
                        .change((s) => s.copyWith(nasPublicUrl: val)),
                  ),
                ),
              ),
              ListItem(
                leading: const GlyphIcon(AppGlyphs.dataUsage),
                title: const Text('局域网直连地址（NAS 或本机主机 IP）'),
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
                    label: 'LAN 地址（例如 http://192.168.x.x:7424）',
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
                    title: '同步令牌',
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
                '阅读文献时采用 256 KB 分片流式按需加载，不卡顿、不一次性全量阻塞；加载完成后自动持久缓存在本地。默认“无上限”一直保留，仅当远端文件发生修改或你在文献菜单里点“强制从 NAS 重新拉取原文”时才更新。',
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
                    '释放 ${cacheStats.cachedCount} 篇本地缓存（${fileSize(cacheStats.cachedBytes)}），保留服务端数据',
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
