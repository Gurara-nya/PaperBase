import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/count_chip.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import 'queue_page.dart';
import 'tools_page.dart';

/// What agents asked, and above all what the library could not tell them.
class CallsPage extends ConsumerStatefulWidget {
  const CallsPage({super.key});

  @override
  ConsumerState<CallsPage> createState() => _CallsPageState();
}

enum _Show { all, empty, failed }

class _CallsPageState extends ConsumerState<CallsPage> {
  var _show = _Show.all;
  String? _agent;
  var _query = '';

  static bool _isEmpty(AgentCall call) =>
      call.ok && call.hits == 0 && call.query.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final calls = ref.watch(callsProvider);
    final agents = {for (final call in calls) call.agent}.toList();
    final asked = _query.trim().toLowerCase();
    final able = [
      for (final call in calls)
        if ((_agent == null || call.agent == _agent) &&
            (asked.isEmpty || call.query.toLowerCase().contains(asked)))
          call,
    ];
    final shown = switch (_show) {
      _Show.all => able,
      _Show.empty => able.where(_isEmpty).toList(),
      _Show.failed => able.where((call) => !call.ok).toList(),
    };
    return Scaffold(
      title: '调用记录',
      searchState: AppBarSearchState(
        onSearch: (text) => setState(() => _query = text),
      ),
      body: Builder(
        builder: (context) => StateSwap(
          state: calls.isEmpty,
          child: calls.isEmpty
              ? const EmptyState(
                  glyph: AppGlyphs.logs,
                  title: '还没有调用',
                  detail: 'Agent 查过什么、拿到几条原文、哪些问题库里答不上来，都会记在这里',
                )
              : CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        context.listInsets.margin,
                        context.contentTopPadding + 4,
                        context.listInsets.margin,
                        14,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 12,
                          children: [
                            if (calls.any((call) => call.demo))
                              const PageNote(
                                '示例记录。真实记录要等 Agent 服务接入。',
                                mark: DemoMark(),
                              ),
                            MotionWrap(
                              children: [
                                CountChip(
                                  key: const ValueKey(_Show.all),
                                  label: '全部',
                                  count: able.length,
                                  selected: _show == _Show.all,
                                  onPressed: () =>
                                      setState(() => _show = _Show.all),
                                ),
                                CountChip(
                                  key: const ValueKey(_Show.empty),
                                  label: '库里没有答案',
                                  count: able.where(_isEmpty).length,
                                  selected: _show == _Show.empty,
                                  onPressed: () =>
                                      setState(() => _show = _Show.empty),
                                ),
                                CountChip(
                                  key: const ValueKey(_Show.failed),
                                  label: '没有完成',
                                  count: able.where((call) => !call.ok).length,
                                  selected: _show == _Show.failed,
                                  onPressed: () =>
                                      setState(() => _show = _Show.failed),
                                ),
                                if (agents.length > 1) ...[
                                  Container(
                                    key: const ValueKey('line'),
                                    width: 1,
                                    height: 16,
                                    margin: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    color: context.colorScheme.outlineVariant,
                                  ),
                                  for (final agent in agents)
                                    CountChip(
                                      key: ValueKey(agent),
                                      label: agent,
                                      selected: _agent == agent,
                                      onPressed: () => setState(
                                        () => _agent = _agent == agent
                                            ? null
                                            : agent,
                                      ),
                                    ),
                                ],
                              ],
                            ),
                            SpringReveal(
                              visible: _show == _Show.empty,
                              child: Text(
                                '这些问题反复出现，就说明该补哪方面的论文了。',
                                style: AppTextStyle.footnote
                                    .of(context)
                                    .copyWith(
                                      color:
                                          context.colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        context.listInsets.margin,
                        0,
                        context.listInsets.margin,
                        context.bottomInset + 28,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: MotionColumn(
                          gap: 8,
                          children: [
                            if (shown.isEmpty)
                              const Padding(
                                key: ValueKey('none'),
                                padding: EdgeInsets.only(top: 24),
                                child: EmptyNote(
                                  glyph: AppGlyphs.search,
                                  text: '没有这样的记录',
                                ),
                              ),
                            for (final call in shown.take(120))
                              _CallTile(
                                key: ValueKey((
                                  call.time,
                                  call.tool,
                                  call.query,
                                )),
                                call: call,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _CallTile extends StatelessWidget {
  const _CallTile({super.key, required this.call});

  final AgentCall call;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final caption = AppTextStyle.caption1
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    final tool = AgentTool.byId(call.tool);
    return Block(
      radius: 18,
      padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
      onPressed: () => unawaited(
        showSheet<void>(
          context: context,
          props: const SheetProps(sideMaxWidth: 440),
          builder: (_) => _CallSheet(call: call),
        ),
      ),
      child: Row(
        spacing: 14,
        children: [
          Expanded(
            child: TextColumn(
              spacing: 3,
              children: [
                Text(
                  call.query.isEmpty ? tool?.label ?? call.tool : call.query,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context),
                ),
                Text(
                  '${call.agent} · ${tool?.label ?? call.tool} · ${relativeTime(call.time)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: caption,
                ),
              ],
            ),
          ),
          CallOutcome(call: call),
        ],
      ),
    );
  }
}

class CallOutcome extends StatelessWidget {
  const CallOutcome({super.key, required this.call});

  final AgentCall call;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return !call.ok
        ? Pill(
            label: '没有完成',
            glyph: AppGlyphs.warning,
            fill: scheme.errorContainer,
            foreground: scheme.onErrorContainer,
          )
        : call.hits == 0 && call.query.isNotEmpty
        ? Pill(
            label: '没有找到',
            glyph: PaperGlyphs.question,
            fill: scheme.warningContainer,
            foreground: scheme.onWarningContainer,
          )
        : Pill(label: '${call.hits} 条');
  }
}

class _CallSheet extends ConsumerWidget {
  const _CallSheet({required this.call});

  final AgentCall call;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final papers = ref.watch(libraryProvider.select((state) => state.papers));
    final tool = AgentTool.byId(call.tool);
    return Scaffold(
      title: tool?.label ?? call.tool,
      body: Builder(
        builder: (context) => SingleChildScrollView(
          controller: sheetScrollController(context),
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding + 4,
            20,
            context.bottomInset + 24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 18,
            children: [
              if (call.query.isNotEmpty)
                Stretch(
                  title: '问的是',
                  trailing: TextAction(
                    '我也查一下',
                    onPressed: () {
                      Navigator.of(context).pop();
                      ref.read(askedProvider.notifier).ask(call.query);
                      ref
                          .read(knowledgeTabProvider.notifier)
                          .to(KnowledgeTab.search);
                      ref.read(navProvider.notifier).to(AppTab.knowledge);
                    },
                  ),
                  child: Block(
                    child: SelectableText(
                      call.query,
                      style: AppTextStyle.subheadline.of(context),
                    ),
                  ),
                ),
              Block(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  children: [
                    FactRow(label: 'Agent', value: call.agent),
                    FactRow(label: '工具', value: call.tool),
                    FactRow(label: '时间', value: dateTimeText(call.time)),
                    FactRow(label: '用时', value: durationText(call.duration)),
                    FactRow(
                      label: '结果',
                      value: !call.ok
                          ? '没有完成'
                          : call.hits == 0 && call.query.isNotEmpty
                          ? '库内没有证据，Agent 收到的也是这句话'
                          : '${call.hits} 条',
                      maxLines: 2,
                    ),
                  ],
                ),
              ),
              if (call.papers.isNotEmpty)
                Stretch(
                  title: '用到的论文',
                  child: Column(
                    spacing: 8,
                    children: [
                      for (final id in call.papers)
                        if (papers[id] case final paper?)
                          PaperLine(paper: paper, detail: paper.sourceLine),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
