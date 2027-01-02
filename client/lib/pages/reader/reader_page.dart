import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/empty.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/split_pane.dart';
import '../notes/memo_actions.dart';
import 'reader_controller.dart';
import 'reader_panel.dart';
import 'reader_view.dart';

/// The width from which the panel stands beside the pages.
const _panelWidth = 900.0;

/// What the panel is called where it comes up over the pages.
const _panelName = '知识与批注';

/// A paper open to read, with what is known about it at hand.
class ReaderPage extends ConsumerStatefulWidget {
  const ReaderPage({super.key, required this.paperId, this.passage, this.page});

  final String paperId;
  final Passage? passage;
  final int? page;

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage>
    with TickerProviderStateMixin {
  late final _reader = ReaderController(this);
  late final int _initialPage;
  late final double _initialSpot;
  var _tab = ReaderTab.knowledge;
  final _question = TextEditingController();
  bool _panelDismissed = false;
  var _translateDraft = '';
  int? _translatePage;
  var _wide = true;
  int? _probedRemoteBytes;
  bool _probingHead = false;

  @override
  void initState() {
    super.initState();
    final paper = ref.read(paperProvider(widget.paperId));
    final asked = widget.passage?.page ?? widget.page;
    _initialPage = asked ?? paper?.lastPage ?? 1;
    _initialSpot = asked == null ? paper?.lastSpot ?? 0 : 0;
    if (paper != null &&
        ref
            .read(knowledgeProvider)
            .items
            .every((item) => item.passage.paperId != paper.id)) {
      _tab = ReaderTab.outline;
    }
    if (widget.passage != null) {
      _jump(passage: widget.passage);
    }
  }

  @override
  void dispose() {
    _question.dispose();
    _reader.dispose();
    super.dispose();
  }

  void _jump({Passage? passage, int? page}) => unawaited(
    _reader.jump(
      passage: passage,
      page: page,
      onMissing: () => showMessage('原文里没有找到这句话，已翻到第 ${passage!.page} 页'),
    ),
  );

  void _open(
    ReaderTab tab, {
    String? draft,
    String? translateDraft,
    int? translatePage,
  }) {
    setState(() {
      _tab = tab;
      _panelDismissed = false;
      if (draft != null && draft.isNotEmpty) {
        _question.text = '“$draft”这句话是什么意思？';
      }
      if (translateDraft != null) {
        _translateDraft = translateDraft;
        _translatePage = translatePage;
      }
    });
    if (!_wide) {
      _showSheet();
    } else if (!ref.read(settingsProvider).readerPanel) {
      _togglePanel();
    }
  }

  void _togglePanel() {
    if (_wide && _panelDismissed) {
      setState(() => _panelDismissed = false);
    } else if (_wide) {
      ref
          .read(settingsProvider.notifier)
          .change((state) => state.copyWith(readerPanel: !state.readerPanel));
    } else {
      _showSheet();
    }
  }

  void _showSheet() => unawaited(
    showSheet<void>(
      context: context,
      builder: (sheet) => StatefulBuilder(
        builder: (context, rebuild) => ReaderScope(
          paperId: widget.paperId,
          jump: ({passage, page}) {
            Navigator.of(sheet).pop();
            _jump(passage: passage, page: page);
          },
          child: Scaffold(
            title: _panelName,
            body: Builder(
              builder: (context) => Padding(
                padding: EdgeInsets.only(top: context.contentTopPadding),
                child: Consumer(
                  builder: (context, ref, _) {
                    final paper = ref.watch(paperProvider(widget.paperId));
                    return paper == null
                        ? const SizedBox.shrink()
                        : ReaderPanel(
                            paper: paper,
                            reader: _reader,
                            tab: _tab,
                            onTab: (tab) {
                              setState(() => _tab = tab);
                              rebuild(() {});
                            },
                            question: _question,
                            translateDraft: _translateDraft,
                            translatePage: _translatePage,
                          );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  void _lookUp(String text) {
    ref.read(askedProvider.notifier).ask(text);
    ref.read(knowledgeTabProvider.notifier).to(KnowledgeTab.search);
    ref.read(navProvider.notifier).to(AppTab.knowledge);
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _scale(double factor) {
    if (_reader.viewer.isReady) {
      _reader.zoomBy(factor);
    }
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
    controlSingleActivator(LogicalKeyboardKey.keyB): _togglePanel,
    controlSingleActivator(LogicalKeyboardKey.equal): () => _scale(1.2),
    controlSingleActivator(LogicalKeyboardKey.minus): () => _scale(1 / 1.2),
    controlSingleActivator(LogicalKeyboardKey.digit0): () {
      if (_reader.viewer.isReady) {
        unawaited(_reader.fitWidth());
      }
    },
    const SingleActivator(LogicalKeyboardKey.f3): () =>
        unawaited(_reader.searcher.goToNextMatch()),
    const SingleActivator(LogicalKeyboardKey.f3, shift: true): () =>
        unawaited(_reader.searcher.goToPrevMatch()),
  };

  @override
  Widget build(BuildContext context) {
    final paper = ref.watch(paperProvider(widget.paperId));
    final (panel, tint, nasReady) = ref.watch(
      settingsProvider.select(
        (state) => (
          state.readerPanel,
          state.readerTint,
          state.nasEnabled && state.hasNasEndpoint,
        ),
      ),
    );
    ref.watch(pdfCacheRevisionProvider);
    final refreshGen = ref.watch(
      nasSyncProvider.select((s) => s.generationOf(widget.paperId)),
    );
    final cacheMgr = ref.watch(pdfCacheManagerProvider);
    final source = paper == null
        ? null
        : cacheMgr.readerRefOf(
            paper,
            generation: refreshGen,
            resolvedRemoteBytes: _probedRemoteBytes,
          );
    if (paper != null &&
        source == null &&
        nasReady &&
        paper.hasFile &&
        paper.bytes <= 0 &&
        !_probingHead &&
        _probedRemoteBytes == null) {
      _probingHead = true;
      unawaited(
        ref
            .read(nasHttpClientProvider)
            .headPdf(paper.id)
            .then((head) {
              if (mounted) {
                setState(() {
                  _probingHead = false;
                  _probedRemoteBytes = head?.bytes ?? -1;
                });
              }
            })
            .catchError((_) {
              if (mounted) {
                setState(() {
                  _probingHead = false;
                  _probedRemoteBytes = -1;
                });
              }
            }),
      );
    }
    final waitingHead =
        paper != null && source == null && _probingHead && nasReady;
    final missing = !waitingHead && source == null;
    return CallbackShortcuts(
      bindings: _shortcuts,
      child: ReaderScope(
        paperId: widget.paperId,
        jump: _jump,
        child: ColoredBox(
          color: SurfaceLevel.page.colorOf(context.colorScheme),
          child: LayoutBuilder(
            builder: (context, constraints) {
              _wide = constraints.maxWidth >= _panelWidth;
              final visible =
                  _wide && panel && paper != null && !_panelDismissed;
              return SplitPane(
                open: visible,
                onSystemBack: () => setState(() => _panelDismissed = true),
                width: 400,
                maxShare: 0.5,
                page: _pages(
                  paper,
                  source,
                  waitingHead,
                  missing,
                  tint,
                  visible,
                ),
                pane: paper == null
                    ? null
                    : ReaderPanel(
                        paper: paper,
                        reader: _reader,
                        tab: _tab,
                        onTab: (tab) => setState(() => _tab = tab),
                        question: _question,
                        translateDraft: _translateDraft,
                        translatePage: _translatePage,
                      ),
              );
            },
          ),
        ),
      ),
    );
  }

  List<IconButtonData> _actions(
    bool missing,
    ReaderTint tint,
    bool panel,
    Paper? paper,
  ) {
    final color = IconButtonData(
      glyph: AppGlyphs.sun,
      tooltip: '页面颜色',
      onPressed: null,
      menuItems: () => [
        for (final item in ReaderTint.values)
          PopupMenuItem(
            label: item.label,
            checked: item == tint,
            onPressed: () => ref
                .read(settingsProvider.notifier)
                .change((state) => state.copyWith(readerTint: item)),
          ),
      ],
    );
    final side = IconButtonData(
      glyph: PaperGlyphs.panelRight,
      tooltip: _wide ? (panel ? '收起侧栏' : '打开侧栏') : _panelName,
      isSelected: panel,
      onPressed: _togglePanel,
    );
    // A phone's bar has room for the first alone.
    return [
      if (ViewScope.isMobileOf(context)) side,
      if (paper != null && !ViewScope.isMobileOf(context))
        IconButtonData(
          glyph: AppGlyphs.star,
          tooltip: paper.starred ? '取消星标' : '加星标',
          isSelected: paper.starred,
          onPressed: () => ref
              .read(libraryProvider.notifier)
              .editPaper(paper.id, (p) => p.copyWith(starred: !p.starred)),
        ),
      if (!missing) color,
      if (!ViewScope.isMobileOf(context)) side,
    ];
  }

  Widget _pages(
    Paper? paper,
    dynamic source,
    bool waitingHead,
    bool missing,
    ReaderTint tint,
    bool panel,
  ) => Scaffold(
    title: paper?.title ?? '论文',
    searchState: missing
        ? null
        : AppBarSearchState(
            onSearch: _reader.search,
            onSubmit: ({required back}) => unawaited(
              back
                  ? _reader.searcher.goToPrevMatch()
                  : _reader.searcher.goToNextMatch(),
            ),
          ),
    iconActions: _actions(missing, tint, panel, paper),
    menuItems: paper == null
        ? const []
        : [
            if (!missing)
              PopupMenuItem(
                glyph: PaperGlyphs.bookmark,
                label: '引用当前页到笔记',
                onPressed: () => addToMemo(context, ref, [
                  MemoSource.paper(
                    paper,
                    page: _reader.viewer.isReady
                        ? _reader.viewer.pageNumber ?? _initialPage
                        : _initialPage,
                  ),
                ]),
              ),
            ...paperMenuItems(
              context,
              ref,
              [paper],
              showsRead: false,
              showsDetail: false,
            ),
          ],
    body: Builder(
      builder: (context) => Padding(
        padding: EdgeInsets.only(top: context.appBarInset),
        child: StateSwap(
          state: (paper == null, waitingHead, missing),
          child: waitingHead
              ? const Center(child: ActivityIndicator())
              : paper == null || missing
              ? EmptyState(
                  glyph: AppGlyphs.importFile,
                  title: paper == null ? '这篇论文已移出论文库' : '找不到原文',
                  detail: paper == null ? null : '文件可能被移走或改了名，重新指给它就行',
                  action: paper == null
                      ? null
                      : FilledButton(
                          onPressed: () => unawaited(
                            attachPdf(ref, paper, context: context),
                          ),
                          child: const Text('选择 PDF'),
                        ),
                )
              : ReaderView(
                  paper: paper,
                  source: source,
                  reader: _reader,
                  initialPage: _initialPage,
                  initialSpot: _initialSpot,
                  onAsk: (text) => _open(ReaderTab.chat, draft: text),
                  onTranslate: (text, page) => _open(
                    ReaderTab.translate,
                    translateDraft: text,
                    translatePage: page,
                  ),
                  onLookUp: _lookUp,
                ),
        ),
      ),
    ),
  );
}
