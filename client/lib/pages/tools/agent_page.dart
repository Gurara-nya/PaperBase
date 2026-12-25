import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/theme.dart';
import '../../data/agent_config.dart';
import '../../data/agent_workspace.dart';
import '../../data/backend.dart';
import '../../data/importer.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import 'tools_page.dart';

/// Who may ask the library, for what, and how to reach it.
class AgentPage extends ConsumerWidget {
  const AgentPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final store = ref.watch(storeProvider);
    final keys = ref.watch(libraryProvider.select((state) => state.keys));
    final papers = ref.watch(libraryProvider.select((state) => state.papers));
    final pending = ref.watch(pendingNotesProvider);
    final service = ref.watch(agentServiceProvider);
    final waitsService = ref
        .watch(backendProvider)
        .missing
        .contains(BackendPart.service);
    final notifier = ref.read(settingsProvider.notifier);
    final url = agentUrlOf(settings.agentPort);
    final scheme = context.colorScheme;
    final (statusLabel, statusDetail, statusFill, statusInk) = switch (null) {
      _ when !settings.agentAccess => ('已关闭', '服务已停止回答外部请求', null, null),
      _ when service.error.isNotEmpty => (
        '未启动',
        service.error,
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      _ when service.running => (
        '运行中',
        '正在监听 127.0.0.1:${service.port}',
        scheme.successContainer,
        scheme.onSuccessContainer,
      ),
      _ => ('准备中', '本地 MCP 服务按上方端口监听', null, null),
    };
    return Scaffold(
      title: 'Agent 接入',
      body: Builder(
        builder: (context) => SectionsView(
          bottom: 24,
          banner: waitsService
              ? const Padding(
                  padding: EdgeInsets.only(bottom: 18),
                  child: MissingNote(
                    BackendPart.service,
                    '服务随后端提供，现在还连不上。地址、密钥和权限会先存下来，后端照着执行。',
                  ),
                )
              : null,
          children: [
            SpringReveal(
              visible: pending.isNotEmpty,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: Stretch.section(
                  title: '待确认的笔记',
                  child: MotionColumn(
                    gap: 10,
                    children: [
                      for (final note in pending)
                        PendingNoteCard(
                          key: ValueKey(note.id),
                          note: note,
                          paperTitle: papers[note.paperId]?.title,
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (!waitsService && readsFolders)
              generateSection(
                title: '文库文件与外部 Agent',
                footer:
                    'PaperBase 不内置 AI 推理，而是在文库根目录自动生成 AGENTS.md 与 index/manifest.json。外部 Agent（Claude Code、Codex、Antigravity 等）直接读这些路径就能知道每篇 PDF 和逐页文本在哪里；把抽取结果或审阅报告放进 index/inbox/ 即会自动热加载。',
                items: [
                  ListItem(
                    leading: const GlyphIcon(PaperGlyphs.folder),
                    title: const Text('复制给 Agent 的文库路径与说明'),
                    subtitle: ChangingText(
                      AgentWorkspace.agentsGuideFile(store).path,
                      maxLines: 2,
                    ),
                    trailing: const GlyphIcon(AppGlyphs.copy, size: 20),
                    onTap: () => unawaited(
                      copyText(
                        AgentWorkspace.libraryBrief(store, settings),
                        message: '已复制文库路径与 Agent 操作说明',
                      ),
                    ),
                  ),
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.openExternal),
                    title: const Text('打开回写投递箱（index/inbox）'),
                    subtitle: ChangingText(
                      AgentWorkspace.inboxDir(store).path,
                      maxLines: 1,
                    ),
                    onTap: () => unawaited(
                      AgentWorkspace.inboxDir(store)
                          .create(recursive: true)
                          .then((dir) => openFolder(dir.path)),
                    ),
                  ),
                ],
              ),
            generateSection(
              title: '服务',
              footer: '只接受这台电脑上的程序。Agent 拿到的每条结果都带原句、论文和页码。',
              items: [
                ListItem.toggle(
                  leading: const GlyphIcon(PaperGlyphs.robot),
                  title: const Text('允许 Agent 查文库'),
                  value: settings.agentAccess,
                  onChanged: (value) => notifier.change(
                    (state) => state.copyWith(agentAccess: value),
                  ),
                ),
                if (!waitsService && readsFolders)
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.info),
                    title: const Text('状态'),
                    subtitle: ChangingText(statusDetail, maxLines: 2),
                    trailing: SpringSwap(
                      axis: Axis.horizontal,
                      alignment: AlignmentDirectional.centerEnd,
                      child: Pill(
                        key: ValueKey(statusLabel),
                        label: statusLabel,
                        dot: service.running && settings.agentAccess,
                        fill: statusFill,
                        foreground: statusInk,
                      ),
                    ),
                  ),
                ListItem.input(
                  leading: const GlyphIcon(AppGlyphs.connections),
                  title: const Text('端口'),
                  trailing: SwapText(
                    '${settings.agentPort}',
                    alignment: AlignmentDirectional.centerEnd,
                    style: context.listValueStyle.toTabular,
                  ),
                  dialogTitle: '端口',
                  value: '${settings.agentPort}',
                  resetValue: '7423',
                  keyboardType: TextInputType.number,
                  validator: (text) {
                    final port = int.tryParse(text ?? '');
                    return port == null || port < 1024 || port > 65535
                        ? '填 1024 到 65535 之间的数'
                        : null;
                  },
                  onChanged: (text) {
                    if (int.tryParse(text ?? '') case final port?) {
                      notifier.change(
                        (state) => state.copyWith(agentPort: port),
                      );
                    }
                  },
                ),
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.link),
                  title: const Text('地址'),
                  subtitle: ChangingText(url),
                  trailing: IconButton(
                    tooltip: '复制地址',
                    onPressed: () => unawaited(copyText(url)),
                    icon: const GlyphIcon(AppGlyphs.copy, size: 20),
                  ),
                ),
              ],
            ),
            generateAnimatedSection(
              title: '密钥',
              footer: '一个 Agent 一把，权限各管各的。关掉或删掉后它就查不了。',
              items: [
                for (final key in keys)
                  _KeyRow(key: ValueKey(key.id), entry: key),
                ListItem(
                  key: const ValueKey('add'),
                  leading: const GlyphIcon(AppGlyphs.add),
                  title: const Text('新建密钥'),
                  onTap: () => unawaited(
                    showSheet<void>(
                      context: context,
                      props: const SheetProps(sideMaxWidth: 440),
                      builder: (_) => const _KeySheet(),
                    ),
                  ),
                ),
              ],
            ),
            generateSection(
              title: '能调用的工具',
              items: [
                for (final tool in AgentTool.values)
                  ListItem(
                    title: Text(tool.label),
                    subtitle: Text('${tool.id}\n${tool.detail}'),
                    trailing: Pill(label: tool.scope.label),
                  ),
              ],
            ),
            generateSection(
              title: '客户端配置',
              actions: [
                IconButtonData(
                  glyph: AppGlyphs.copy,
                  tooltip: '复制配置',
                  onPressed: () =>
                      unawaited(copyText(agentConfigOf(settings.agentPort))),
                ),
              ],
              items: [
                SectionRow(
                  child: SelectableText(
                    agentConfigOf(settings.agentPort),
                    style: monospaceOf(context),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _KeyRow extends ConsumerWidget {
  const _KeyRow({super.key, required this.entry});

  final AgentKey entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(libraryProvider.notifier);
    return ListItem(
      leading: const GlyphIcon(AppGlyphs.key),
      title: ChangingText(entry.name),
      subtitle: ChangingText(
        '${entry.prefix}…\n${entry.scopes.isEmpty ? '没有权限' : [for (final scope in AgentScope.values)
                if (entry.scopes.contains(scope)) scope.label].join('、')}',
        maxLines: null,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          Switch(
            value: entry.enabled,
            onChanged: (value) =>
                notifier.putKey(entry.copyWith(enabled: value)),
          ),
          PopupAnchor(
            popupBuilder: (_) => PopupMenu(
              items: [
                PopupMenuItem(
                  label: '名称与权限',
                  glyph: AppGlyphs.sliders,
                  onPressed: () => unawaited(
                    showSheet<void>(
                      context: context,
                      props: const SheetProps(sideMaxWidth: 440),
                      builder: (_) => _KeySheet(entry: entry),
                    ),
                  ),
                ),
                PopupMenuItem(
                  label: '删除',
                  glyph: AppGlyphs.delete,
                  danger: true,
                  onPressed: () async {
                    final agreed = await confirm(
                      context,
                      title: '删除密钥',
                      message: '用“${entry.name}”这把密钥的 Agent 会立刻失去访问，且不能恢复。',
                      action: '删除',
                      destructive: true,
                    );
                    if (agreed) {
                      notifier.removeKey(entry.id);
                    }
                  },
                ),
              ],
            ),
            targetBuilder: (open) => IconButton(
              tooltip: '更多',
              onPressed: open,
              icon: const GlyphIcon(AppGlyphs.more, size: 20),
            ),
          ),
        ],
      ),
    );
  }
}

/// Makes a key or changes one; the secret of a new one is shown here once.
class _KeySheet extends ConsumerStatefulWidget {
  const _KeySheet({this.entry});

  final AgentKey? entry;

  @override
  ConsumerState<_KeySheet> createState() => _KeySheetState();
}

class _KeySheetState extends ConsumerState<_KeySheet> {
  late final _name = TextEditingController(text: widget.entry?.name ?? '');
  final _nameFocus = FocusNode(debugLabel: 'key name');
  late var _scopes = {
    ...widget.entry?.scopes ??
        {AgentScope.search, AgentScope.read, AgentScope.claims},
  };
  String? _secret;

  static const _details = {
    AgentScope.search: '按问题找原文、列出和比较论文',
    AgentScope.read: '读摘要、知识条目和任意一页原文',
    AgentScope.claims: '看各篇论文对同一说法的支持与反驳',
    AgentScope.write: '往论文笔记里写东西，写入前要你确认',
  };

  @override
  void dispose() {
    _nameFocus.dispose();
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final library = ref.read(libraryProvider.notifier);
    if (widget.entry case final entry?) {
      library.putKey(entry.copyWith(name: name, scopes: _scopes));
      Navigator.of(context).pop();
      return;
    }
    final (:key, :secret) = mintKey(name, _scopes);
    library.putKey(key);
    setState(() => _secret = secret);
  }

  @override
  Widget build(BuildContext context) {
    final secret = _secret;
    final port = ref.watch(settingsProvider.select((state) => state.agentPort));
    return Scaffold(
      title: widget.entry == null ? '新建密钥' : '名称与权限',
      body: Builder(
        builder: (context) => SingleChildScrollView(
          controller: sheetScrollController(context),
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding + 4,
            20,
            context.bottomInset + 24,
          ),
          child: SpringSwap(
            lift: 14,
            child: secret == null
                ? Column(
                    key: const ValueKey('form'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 20,
                    children: [
                      Stretch(
                        title: '给谁用',
                        child: FieldPlate(
                          focusNode: _nameFocus,
                          child: Block(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 13,
                            ),
                            child: TextField(
                              controller: _name,
                              focusNode: _nameFocus,
                              autofocus: widget.entry == null,
                              style: AppTextStyle.subheadline.of(context),
                              decoration: const InputDecoration.collapsed(
                                hintText: '例如：审稿助手',
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                          ),
                        ),
                      ),
                      Stretch(
                        title: '能做什么',
                        child: Block(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            children: [
                              for (final scope in AgentScope.values)
                                ListItem.checkbox(
                                  title: Text(scope.label),
                                  subtitle: Text(_details[scope]!),
                                  value: _scopes.contains(scope),
                                  onChanged: (value) => setState(
                                    () => _scopes = (value ?? false)
                                        ? {..._scopes, scope}
                                        : ({..._scopes}..remove(scope)),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      FilledButton(
                        onPressed: _name.text.trim().isEmpty || _scopes.isEmpty
                            ? null
                            : _save,
                        child: Text(widget.entry == null ? '生成密钥' : '保存'),
                      ),
                    ],
                  )
                : Column(
                    key: const ValueKey('secret'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 16,
                    children: [
                      Text(
                        '密钥只显示这一次，关掉就看不到了。',
                        style: AppTextStyle.subheadline.of(context),
                      ),
                      Block(
                        child: SelectableText(
                          secret,
                          style: monospaceOf(context),
                        ),
                      ),
                      Row(
                        spacing: 10,
                        children: [
                          Expanded(
                            child: FilledButton(
                              onPressed: () =>
                                  unawaited(copyText(secret, message: '密钥已复制')),
                              child: const Text('复制密钥'),
                            ),
                          ),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => unawaited(
                                copyText(
                                  agentConfigOf(port, secret: secret),
                                  message: '配置已复制',
                                ),
                              ),
                              child: const Text('复制整段配置'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// Shows an agent's proposed note and lets the user append, replace or dismiss.
class PendingNoteCard extends ConsumerWidget {
  const PendingNoteCard({
    super.key,
    required this.note,
    this.paperTitle,
    this.showsPaper = true,
  });

  final PendingNote note;
  final String? paperTitle;
  final bool showsPaper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final notifier = ref.read(pendingNotesProvider.notifier);
    return Block(
      radius: 18,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            spacing: 8,
            children: [
              Pill(label: note.agent, glyph: PaperGlyphs.robot),
              Expanded(
                child: Text(
                  relativeTime(note.createdAt),
                  style: AppTextStyle.caption1
                      .of(context)
                      .toTabular
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ),
              if (showsPaper && paperTitle != null)
                TextAction(
                  '查看论文',
                  onPressed: () => showPaper(context, ref, note.paperId),
                ),
            ],
          ),
          if (showsPaper && paperTitle != null)
            Text(
              paperTitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.footnote.of(context, emphasized: true),
            ),
          SelectableText(
            note.text,
            style: AppTextStyle.subheadline.of(context),
          ),
          if (note.passages.isNotEmpty)
            Text(
              '依据：${[for (final p in note.passages) '第 ${p.page} 页'].join('、')}',
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          Row(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () {
                  notifier.accept(note.id);
                  showMessage('已追加到论文笔记', level: BannerLevel.success);
                },
                child: const Text('追加到笔记'),
              ),
              OutlinedButton(
                onPressed: () {
                  notifier.accept(note.id, replace: true);
                  showMessage('已写入论文笔记', level: BannerLevel.success);
                },
                child: const Text('替换原笔记'),
              ),
              const Spacer(),
              TextAction(
                '忽略',
                onPressed: () => notifier.dismiss(note.id),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
