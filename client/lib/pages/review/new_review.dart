import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/import_flow.dart';
import '../../app/messages.dart';
import '../../data/agent_workspace.dart';
import '../../data/backend.dart';
import '../../data/importer.dart';
import '../../data/local_backend.dart';
import '../../data/pdf_extractor.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import '../../widgets/paper_cover.dart';

/// Gives the id of the review that was started, or null.
Future<String?> showNewReview(BuildContext context) => showSheet<String>(
  context: context,
  props: const SheetProps(sideMaxWidth: 460),
  builder: (_) => const _NewReview(),
);

class _NewReview extends ConsumerStatefulWidget {
  const _NewReview();

  @override
  ConsumerState<_NewReview> createState() => _NewReviewState();
}

class _NewReviewState extends ConsumerState<_NewReview> {
  String? _manuscript;
  var _checks = {...ReviewCheck.values};
  var _scope = <String>{};
  String? _agent;

  List<Paper> get _manuscripts => [
    for (final paper in ref.read(libraryProvider).papers.values)
      if (paper.kind == PaperKind.manuscript) paper,
  ]..sort((a, b) => b.addedAt.compareTo(a.addedAt));

  @override
  void initState() {
    super.initState();
    _manuscript = _manuscripts.firstOrNull?.id;
  }

  Future<void> _pick() async {
    final id = await pickManuscript(ref);
    if (id != null && mounted) {
      setState(() => _manuscript = id);
    }
  }

  void _start(Paper manuscript, String agent) {
    final task = ReviewTask(
      id: newId('r'),
      title: '${_shortTitle(manuscript.title)} 审阅',
      manuscriptId: manuscript.id,
      createdAt: DateTime.now(),
      agent: agent,
      scope: _scope.toList(),
      checks: _checks,
      demo: manuscript.demo,
    );
    ref.read(reviewRunnerProvider.notifier).start(task);
    Navigator.of(context).pop(task.id);
  }

  static String _shortTitle(String title) {
    final head = title.split(RegExp('[:：]')).first.trim();
    return head.length <= 28 ? head : '${head.substring(0, 28)}…';
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(libraryProvider);
    final backend = ref.watch(backendProvider);
    final waitsService = backend.missing.contains(BackendPart.service);
    final manuscripts = _manuscripts;
    final manuscript = library.papers[_manuscript];
    final keys = [
      for (final key in library.keys)
        if (key.enabled && key.scopes.contains(AgentScope.search)) key,
    ];
    final agent = _agent ?? keys.firstOrNull?.name ?? '审稿助手';
    final canHandToAgent =
        !waitsService &&
        readsFolders &&
        manuscript != null &&
        manuscript.hasFile &&
        _checks.isNotEmpty &&
        !backend.canReview(manuscript);
    final blocked = manuscript == null
        ? '先选一篇稿件'
        : !manuscript.hasFile
        ? '这篇稿件没有 PDF'
        : _checks.isEmpty
        ? '至少选一项检查'
        : !backend.canReview(manuscript)
        ? waitsService
              ? '自动审阅要等后端接入，现在只能用演示稿件试跑'
              : '复制下方指令与文件路径交给外部 Agent，审完写回即会显示在审阅页'
        : null;
    final colorScheme = context.colorScheme;
    return Scaffold(
      title: '新建审阅',
      body: Builder(
        builder: (context) => Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                controller: sheetScrollController(context),
                padding: EdgeInsets.fromLTRB(
                  20,
                  context.contentTopPadding + 4,
                  20,
                  20,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [
                    Stretch(
                      title: '稿件',
                      trailing: TextAction(
                        '导入 PDF',
                        onPressed: () => unawaited(_pick()),
                      ),
                      child: MotionColumn(
                        gap: 8,
                        children: [
                          if (manuscripts.isEmpty)
                            Block(
                              key: const ValueKey('none'),
                              onPressed: () => unawaited(_pick()),
                              child: Text(
                                '还没有稿件。导入的稿件只用来审阅，不会混进文库当证据。',
                                style: AppTextStyle.subheadline
                                    .of(context)
                                    .copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                          for (final paper in manuscripts)
                            _ManuscriptTile(
                              key: ValueKey(paper.id),
                              paper: paper,
                              selected: paper.id == _manuscript,
                              onPressed: () =>
                                  setState(() => _manuscript = paper.id),
                            ),
                        ],
                      ),
                    ),
                    Stretch(
                      title: '检查什么',
                      child: Block(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          children: [
                            for (final check in ReviewCheck.values)
                              _CheckRow(
                                check: check,
                                value: _checks.contains(check),
                                onPressed: () => setState(
                                  () => _checks = _toggled(_checks, check),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    Stretch(
                      title: '到哪里取证',
                      child: MotionWrap(
                        children: [
                          Chip(
                            key: const ValueKey('all'),
                            label: '全部文库',
                            selected: _scope.isEmpty,
                            onPressed: () => setState(() => _scope = {}),
                          ),
                          for (final collection in library.collections)
                            Chip(
                              key: ValueKey(collection.id),
                              label: collection.name,
                              selected: _scope.contains(collection.id),
                              onPressed: () => setState(
                                () => _scope = _toggled(_scope, collection.id),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (keys.length > 1)
                      Stretch(
                        title: '由谁来审',
                        child: MotionWrap(
                          children: [
                            for (final key in keys)
                              Chip(
                                key: ValueKey(key.id),
                                label: key.name,
                                selected: key.name == agent,
                                onPressed: () =>
                                    setState(() => _agent = key.name),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(20, 8, 20, context.bottomInset + 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SpringReveal(
                    visible: blocked != null,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: SpringSwap(
                        child: Text(
                          blocked ?? '',
                          key: ValueKey(blocked),
                          textAlign: TextAlign.center,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                  ),
                  if (canHandToAgent)
                    FilledButton(
                      onPressed: () async {
                        final store = ref.read(storeProvider);
                        final scopeCols = [
                          for (final col in library.collections)
                            if (_scope.contains(col.id)) col,
                        ];
                        final pages = await loadOrExtractPages(
                          manuscript,
                          store,
                          reader: backend is LocalBackend
                              ? backend.pdfReader
                              : null,
                        );
                        if (pages != null &&
                            pages.isNotEmpty &&
                            manuscript.pages <= 0) {
                          ref
                              .read(libraryProvider.notifier)
                              .editPaper(
                                manuscript.id,
                                (own) => own.copyWith(pages: pages.length),
                              );
                        }
                        if (backend is LocalBackend) {
                          backend.scheduleManifestRefresh();
                        }
                        unawaited(
                          copyText(
                            AgentWorkspace.reviewBrief(
                              store: store,
                              manuscript: manuscript,
                              checks: _checks,
                              scopeCollections: scopeCols,
                            ),
                            message: '已生成稿件逐页文本并复制审稿指令，交给外部 Agent 即可',
                          ),
                        );
                        if (context.mounted) {
                          Navigator.of(context).pop();
                        }
                      },
                      child: const Text('复制审稿指令与路径给 Agent'),
                    )
                  else
                    FilledButton(
                      onPressed: blocked != null
                          ? null
                          : () => _start(manuscript!, agent),
                      child: const Text('开始审阅'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Set<T> _toggled<T>(Set<T> set, T value) =>
      set.contains(value) ? ({...set}..remove(value)) : {...set, value};
}

class _ManuscriptTile extends StatelessWidget {
  const _ManuscriptTile({
    super.key,
    required this.paper,
    required this.selected,
    required this.onPressed,
  });

  final Paper paper;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Block(
      radius: 18,
      padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
      onPressed: onPressed,
      child: Row(
        spacing: 12,
        children: [
          SizedBox(
            width: 38,
            height: 50,
            child: PaperCover(paper: paper, radius: 7),
          ),
          Expanded(
            child: TextColumn(
              spacing: 3,
              children: [
                Text(
                  paper.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.footnote.of(context, emphasized: true),
                ),
                Row(
                  spacing: 8,
                  children: [
                    Text(
                      '${paper.pages} 页 · ${relativeTime(paper.addedAt)}导入',
                      style: AppTextStyle.caption1
                          .of(context)
                          .toTabular
                          .copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                    if (paper.demo) const DemoMark(),
                  ],
                ),
              ],
            ),
          ),
          Checkbox(
            isCircle: true,
            value: selected,
            onChanged: (_) => onPressed(),
          ),
        ],
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.check,
    required this.value,
    required this.onPressed,
  });

  final ReviewCheck check;
  final bool value;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => PressSurface(
    fill: Colors.transparent,
    shape: AppShape.all(12),
    childFills: true,
    onPressed: onPressed,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      child: Row(
        spacing: 12,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 1,
              children: [
                Text(check.label, style: AppTextStyle.subheadline.of(context)),
                Text(
                  check.detail,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Checkbox(value: value, onChanged: (_) => onPressed()),
        ],
      ),
    ),
  );
}
