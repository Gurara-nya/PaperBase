import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_updater.dart';
import '../../data/backend.dart';
import '../../data/importer.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/marks.dart';
import 'about_page.dart';
import 'agent_page.dart';
import 'ai_settings_page.dart';
import 'backup_page.dart';
import 'calls_page.dart';
import 'intake_page.dart';
import 'nas_sync_page.dart';
import 'queue_page.dart';
import 'reading_page.dart';
import 'remote_agent_page.dart';
import 'shortcuts_page.dart';
import 'storage_page.dart';
import 'theme_page.dart';
import 'upkeep_page.dart';

/// Everything that is set or looked after now and then, in FlClash's order:
/// the thing itself, who may reach it, how it looks, and the rest.
class ToolsPage extends ConsumerWidget {
  const ToolsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final library = ref.watch(libraryProvider);
    final waiting = ref.watch(
      waitingPapersProvider.select((papers) => papers.length),
    );
    final troubles = ref.watch(troublesProvider).total;
    final calls = ref.watch(callsProvider.select((calls) => calls.length));
    final pendingNotes = ref.watch(
      pendingNotesProvider.select((notes) => notes.length),
    );
    final service = ref.watch(agentServiceProvider);
    final nasSync = ref.watch(nasSyncProvider);
    final lanHost = ref.watch(lanHostProvider);
    final remoteAgent = ref.watch(remoteAgentProvider);
    final hasAiKey = ref.watch(
      aiApiKeyProvider.select((k) => k.trim().isNotEmpty),
    );
    final updateState = ref.watch(appUpdaterProvider);
    final keys = library.keys.where((key) => key.enabled).length;
    Widget value(String text) => _Value(text);
    return Scaffold(
      title: '工具',
      titleInset: ReadingLayout.pageStart(context),
      body: SectionsView(
        startInset: ReadingLayout.pageStart(context),
        bottom: 20,
        children: [
          generateSection(
            title: '文库',
            items: [
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.importFile),
                title: Text(IntakePage.title),
                trailing: !readsFolders
                    ? null
                    : value(
                        settings.watchedFolders.isEmpty
                            ? '未设置'
                            : '监视 ${settings.watchedFolders.length} 个文件夹',
                      ),
                widget: const IntakePage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.sparkle),
                title: const Text('解析与索引'),
                trailing: value(waiting == 0 ? '没有排队' : '$waiting 篇在排队'),
                widget: const QueuePage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.broom),
                title: const Text('整理与查重'),
                trailing: value(troubles == 0 ? '一切正常' : '$troubles 处待处理'),
                widget: const UpkeepPage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.proxies),
                title: const Text(NasSyncPage.title),
                trailing: value(
                  settings.nasEnabled
                      ? (nasSync.syncing
                            ? '同步中'
                            : nasSync.lastError.isNotEmpty
                            ? '连接异常'
                            : nasSync.route.label)
                      : (readsFolders && settings.lanHostEnabled
                            ? (lanHost.error.isNotEmpty
                                  ? '端口异常'
                                  : '本机共享 :${lanHost.port}')
                            : '未启用'),
                ),
                widget: const NasSyncPage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.dataUsage),
                title: const Text('存储'),
                widget: const StoragePage(),
              ),
            ],
          ),
          generateSection(
            title: 'Agent',
            items: [
              ListItem.open(
                leading: const GlyphIcon(PaperGlyphs.robot),
                title: const Text(RemoteAgentPage.title),
                trailing: value(
                  !settings.nasEnabled || !settings.hasNasEndpoint
                      ? '未连 NAS'
                      : remoteAgent.hasActiveJobs
                      ? '${remoteAgent.activeJobs.length} 个解析中'
                      : remoteAgent.hasOnlineWorker
                      ? 'Codex 在线'
                      : '节点离线',
                ),
                widget: const RemoteAgentPage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.sparkle),
                title: const Text(AiSettingsPage.title),
                trailing: value(hasAiKey ? settings.effectiveAiModel : '未配置'),
                widget: const AiSettingsPage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(PaperGlyphs.robot),
                title: const Text('Agent 接入'),
                trailing: value(
                  pendingNotes > 0
                      ? '$pendingNotes 条待确认'
                      : settings.agentAccess && service.error.isNotEmpty
                      ? '端口异常'
                      : settings.agentAccess
                      ? '$keys 个密钥'
                      : '已关闭',
                ),
                widget: const AgentPage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.logs),
                title: const Text('调用记录'),
                trailing: value(calls == 0 ? '还没有' : '$calls 次'),
                widget: const CallsPage(),
              ),
            ],
          ),
          generateSection(
            title: '偏好',
            items: [
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.paintbrush),
                title: const Text('主题'),
                widget: const ThemePage(),
              ),
              ListItem.open(
                leading: const GlyphIcon(PaperGlyphs.openBook),
                title: const Text('阅读与引用'),
                widget: const ReadingPage(),
              ),
              if (readsFolders)
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.keyboard),
                  title: const Text('快捷键'),
                  widget: const ShortcutsPage(),
                ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.backupRestore),
                title: const Text('备份与恢复'),
                widget: const BackupPage(),
              ),
            ],
          ),
          generateSection(
            title: '其他',
            items: [
              ListItem.toggle(
                leading: const GlyphIcon(PaperGlyphs.flask),
                title: const Text('演示数据'),
                subtitle: const Text('14 篇示例论文、1 篇稿件和它们的知识；关掉只移除示例，不动你自己的内容'),
                value: library.hasDemo,
                onChanged: (on) => setDemo(ref, on: on),
              ),
              ListItem.open(
                leading: const GlyphIcon(AppGlyphs.info),
                title: const Text('关于与软件更新'),
                trailing: value(
                  updateState.hasUpdate
                      ? '可更新至 v${updateState.latestVersion}'
                      : 'v$kCurrentAppVersion',
                ),
                widget: const AboutPage(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// What a row leads to, in a word, before its chevron.
class _Value extends StatelessWidget {
  const _Value(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 4,
    children: [
      Flexible(
        child: Tooltip(
          message: text,
          child: SwapText(
            text,
            alignment: AlignmentDirectional.centerEnd,
            style: AppTextStyle.subheadline
                .of(context)
                .toTabular
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ),
      ),
      const GlyphIcon(AppGlyphs.chevronForward),
    ],
  );
}

/// Anything but a [ListItem] as a row of a section's card.
class SectionRow extends StatelessWidget {
  const SectionRow({
    super.key,
    this.padding = const EdgeInsets.fromLTRB(20, 14, 20, 14),
    required this.child,
  });

  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecorationListItem(
    contentPadding: padding,
    minVerticalPadding: 0,
    title: Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      child: child,
    ),
  );
}

/// A row that offers a few choices side by side.
class Choices extends StatelessWidget {
  const Choices({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SectionRow(
    padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      child: child,
    ),
  );
}

/// Says what a page cannot do before [part] of the backend is there.
class MissingNote extends ConsumerWidget {
  const MissingNote(this.part, this.text, {super.key});

  final BackendPart part;
  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(backendProvider).missing.contains(part)
      ? PageNote(
          text,
          mark: const Pill(label: '待接入', glyph: PaperGlyphs.flask),
        )
      : const SizedBox.shrink();
}

/// A word on the page as a whole, under a [mark].
class PageNote extends StatelessWidget {
  const PageNote(this.text, {super.key, required this.mark});

  final String text;
  final Widget mark;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(context.colorScheme),
        shape: AppShape.all(ReadingLayout.cardRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 16, 11),
        child: Row(
          spacing: 12,
          children: [
            mark,
            Expanded(
              child: Text(
                text,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
