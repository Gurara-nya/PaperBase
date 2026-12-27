// Ported from FlClash (https://github.com/chen08209/FlClash), lib/ui/scaffold/scaffold.dart
// Copyright (C) chen08209 and contributors. Licensed under GPL-3.0; see /NOTICE.

import 'dart:math' as math;
import 'dart:ui' as ui show Gradient;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:paper_base/ui/icons/app_glyphs.dart';
import 'package:paper_base/ui/motion/motion.dart';
import 'package:paper_base/ui/scaffold/foot_shade.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

part 'scaffold_actions.dart';
part 'scaffold_search_motion.dart';
part 'scaffold_search.dart';

class AppBarSearchState {
  const AppBarSearchState({
    required this.onSearch,
    this.onSubmit,
    this.query,
    this.hintText,
  });

  final ValueChanged<String> onSearch;

  /// Enter in the field, which stays in use, going back with Shift held.
  /// Without this Enter only leaves the field.
  final void Function({required bool back})? onSubmit;
  final String? query;
  final String? hintText;

  AppBarSearchState withQuery(String? query) => AppBarSearchState(
    onSearch: onSearch,
    onSubmit: onSubmit,
    query: query,
    hintText: hintText,
  );
}

class ScaffoldKeyword {
  const ScaffoldKeyword({
    required this.key,
    required this.label,
    required this.onDeleted,
  });

  final Object key;
  final String label;
  final VoidCallback onDeleted;
}

typedef AppBarSearchStateBuilder = AppBarSearchState? Function(
  AppBarSearchState? state,
);

class Scaffold extends StatefulWidget {
  final Widget body;
  final Color? backgroundColor;
  final String? title;

  /// Override the root title's spacing when it shares a content edge.
  final double? titleInset;
  final Widget? titleWidget;
  final List<PopupMenuItem> titleMenuItems;
  final bool isLoading;
  final List<Widget>? actions;

  /// Reports of the page's state that stand before its buttons and never fold.
  final List<Widget> statusActions;

  final IconButtonData? primaryAction;

  /// Folded into the overflow menu once the bar would hold more than three
  /// buttons, five on a desktop, as [primaryAction] and [menuItems] are; [actions] never fold.
  final List<IconButtonData> iconActions;
  final List<PopupMenuItem> menuItems;

  /// Answers a form: last in the bar, and in a form sheet the filled default
  /// at its foot beside cancel, where SwiftUI sets one on macOS.
  final IconButtonData? confirmationAction;
  final AppBarSearchState? searchState;
  final List<IconButtonData> searchActions;

  /// Keeps search a button in the bar at every width. FlClash docks it at the
  /// foot of a phone page, which a window dragged to that width and back would
  /// have it jump to and from.
  final bool searchInBar;

  /// Shown searching or not and never folded; the first two share a button
  /// group and any after them stand alone.
  final List<IconButtonData> selectionActions;

  /// Removable chips under the bar, kept by the page that filters by them.
  final ValueListenable<List<ScaffoldKeyword>>? keywords;

  /// A line under the [keywords] strip, as a summary of what they select.
  final Widget? keywordsCaption;

  /// A bar of the page's own under the app bar, in place of [keywords].
  final Widget? header;
  final bool? resizeToAvoidBottomInset;
  final VoidCallback? backAction;

  /// Puts the toggle of the sort mode in the bar.
  final bool canSort;

  const Scaffold({
    super.key,
    required this.body,
    this.backgroundColor,
    this.title,
    this.titleInset,
    this.titleWidget,
    this.titleMenuItems = const [],
    this.actions,
    this.statusActions = const [],
    this.backAction,
    this.isLoading = false,
    this.searchState,
    this.searchActions = const [],
    this.searchInBar = true,
    this.selectionActions = const [],
    this.primaryAction,
    this.iconActions = const [],
    this.menuItems = const [],
    this.confirmationAction,
    this.keywords,
    this.keywordsCaption,
    this.header,
    this.resizeToAvoidBottomInset,
    this.canSort = false,
  });

  @override
  State<Scaffold> createState() => ScaffoldState();
}

class ScaffoldState extends State<Scaffold> with TickerProviderStateMixin {
  late final ValueNotifier<AppBarSearchState?> _appBarState;
  final ValueNotifier<bool> _loadingNotifier = ValueNotifier(false);
  final _textController = TextEditingController();
  late final _searchFocusNode = FocusNode(onKeyEvent: _handleSearchKey);
  late final _searchMotion = _SearchMotion(this);
  late final Animation<double> _titleUnderSearch = _searchMotion.drive(
    (frame) => frame.titleOpacity,
  );
  late final Animation<double> _actionsUnderSearch = _searchMotion.drive(
    (frame) => frame.actionsOpacity,
  );
  late final Animation<double> _searchOverBar = _searchMotion.drive(
    (frame) => frame.fieldOpacity,
  );
  late final Animation<double> _leadingUnderSearch = _searchMotion.drive(
    (frame) => frame.leadingOpacity,
  );
  late final Animation<double> _leadUnderSearch = _searchMotion.drive(
    (frame) => frame.leadOpacity,
  );

  /// How far an open search has the whole bar, 1 in a phone's, rather than its
  /// end: a window dragged across that border takes the field along.
  late final _searchFill = SpringValue(
    vsync: this,
    value: 1,
    spring: Springs.layout,
  );
  final _searchOrigin = ValueNotifier<_SearchOrigin?>(null);
  final _searchCovered = ValueNotifier(false);
  final _searchButtonKey = GlobalKey();
  final _searchLeadKey = GlobalKey();
  final _searchLeadingKey = GlobalKey();
  final _searchFieldKey = GlobalKey();
  final _barKey = GlobalKey();
  var _searchFillsBar = true;
  var _searchDocked = false;
  var _sorting = false;
  SheetCover? _cover;

  bool get _isSearch {
    return _appBarState.value?.query != null;
  }

  @override
  void initState() {
    super.initState();
    _appBarState = ValueNotifier(widget.searchState);
    _searchFocusNode.addListener(_handleSearchFocusChange);
    _searchMotion.addStatusListener((status) {
      if (!status.isAnimating) {
        _handleSearchSettled();
      }
    });
    HardwareKeyboard.instance.addHandler(_handleSearchShortcut);
  }

  Future<void> _updateSearchState(AppBarSearchStateBuilder builder) async {
    _appBarState.value = builder(_appBarState.value);
  }

  /// What was written goes along with the field, and is cleared once that has
  /// gone.
  void _handleSearchSettled() {
    _searchCovered.value = _isSearch;
    if (!_isSearch) {
      _textController.clear();
    }
  }

  void _handleToSearch() {
    _textController.clear();
    _searchOrigin.value = _measureSearchOrigin();
    _updateSearchState((state) => state?.withQuery(''));
    _moveSearch(open: true);
    // The field's autofocus yields to any focus already in the page's scope.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isSearch) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  Rect? _measureInBar(GlobalKey key) {
    final bar = _barKey.currentContext?.findRenderObject();
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || bar is! RenderBox || !box.hasSize) {
      return null;
    }
    return box.localToGlobal(Offset.zero, ancestor: bar) & box.size;
  }

  _SearchOrigin? _measureSearchOrigin() {
    final group = _measureInBar(_searchButtonKey);
    return group == null
        ? null
        : _SearchOrigin.of(
            group,
            lead: _measureInBar(_searchLeadKey),
            leading: _searchFillsBar ? _measureInBar(_searchLeadingKey) : null,
          );
  }

  void _fillBar(bool fills) {
    _searchFillsBar = fills;
    final share = fills ? 1.0 : 0.0;
    if ((_isSearch || _searchMotion.isAnimating) &&
        !context.disableAnimations) {
      _searchFill.target = share;
    } else {
      _searchFill.jumpTo(share);
    }
  }

  void _moveSearch({required bool open}) {
    _searchCovered.value = false;
    if (context.disableAnimations) {
      _searchMotion.jumpTo(open: open);
      _handleSearchSettled();
      return;
    }
    final origin = _searchOrigin.value;
    _searchMotion.moveTo(
      open: open,
      returns: origin == null || !origin.lone
          ? _SearchReturn.group
          : !_searchFillsBar
          ? _SearchReturn.morph
          : origin.leading == null
          ? _SearchReturn.droplet
          : _SearchReturn.pinch,
    );
  }

  // A bar's field at its end folds back once left empty, as a toolbar search
  // field does on macOS; one across the bar waits for its cancel button.
  void _handleSearchFocusChange() {
    if (_searchFocusNode.hasFocus ||
        _searchFillsBar ||
        _textController.text.isNotEmpty) {
      return;
    }
    handleExitSearching();
  }

  KeyEventResult _handleSearchKey(FocusNode node, KeyEvent event) {
    final submit = _appBarState.value?.onSubmit;
    final enters =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    final composing = _textController.value.composing;
    if (submit != null &&
        enters &&
        event is! KeyUpEvent &&
        (!composing.isValid || composing.isCollapsed)) {
      submit(back: HardwareKeyboard.instance.isShiftPressed);
      return KeyEventResult.handled;
    }
    return _handlePageKey(node, event);
  }

  // Escape puts a search away: at once from the field, and from the page where
  // that has no use of its own for the key.
  KeyEventResult _handlePageKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (_searchDocked &&
        (_searchFocusNode.hasFocus || _textController.text.isNotEmpty)) {
      _handleCancelDockedSearch();
    } else if (_isSearch) {
      handleExitSearching();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _toggleSorting() {
    setState(() {
      _sorting = !_sorting;
    });
  }

  bool _handleSearchShortcut(KeyEvent event) {
    if (event is! KeyDownEvent ||
        _appBarState.value == null ||
        _sorting ||
        !controlSingleActivator(LogicalKeyboardKey.keyF)
            .accepts(event, HardwareKeyboard.instance) ||
        !_isFrontmost) {
      return false;
    }
    if (_isSearch || _searchDocked) {
      _searchFocusNode.requestFocus();
      _textController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _textController.text.length,
      );
    } else {
      _handleToSearch();
    }
    return true;
  }

  // Kept-alive pages and pages under another route stay mounted too.
  bool get _isFrontmost {
    if (!mounted ||
        context.getInheritedWidgetOfExactType<PageActivityScope>()?.isActive ==
            false) {
      return false;
    }
    BuildContext? current = context;
    while (current != null && current.mounted) {
      final route = ModalRoute.of(current);
      if (route == null) {
        return true;
      }
      if (!route.isCurrent) {
        return false;
      }
      current = route.navigator?.context;
    }
    return true;
  }

  bool get _inSheet => ScaffoldSurface.of(context).isModal;

  void _syncLoading([AnimationStatus? _]) {
    _loadingNotifier.value =
        widget.isLoading && !_inSheet && (_cover?.isDismissed ?? true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cover = sheetCoverOf(context);
    if (!identical(cover, _cover)) {
      _cover?.removeStatusListener(_syncLoading);
      _cover = cover..addStatusListener(_syncLoading);
    }
    _syncLoading();
  }

  @override
  void didUpdateWidget(Scaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchState != widget.searchState) {
      // A kept-alive library can be opened from a different tab with its
      // filter reset. Don't leave a search on screen that no longer applies.
      if (oldWidget.searchState?.query != null &&
          widget.searchState?.query == null &&
          _isSearch &&
          _textController.text.isNotEmpty) {
        _textController.clear();
      }
      final query = _appBarState.value?.query;
      _appBarState.value = widget.searchState?.withQuery(query);
      if (widget.searchState == null) {
        _searchMotion.jumpTo(open: false);
        _searchCovered.value = false;
      }
    }
    _syncLoading();
    if (oldWidget.canSort && !widget.canSort) {
      _sorting = false;
    }
  }

  void _handleClearInput() {
    _textController.text = '';
    _appBarState.value?.onSearch('');
  }

  void handleExitSearching() {
    if (!_isSearch) {
      return;
    }
    final field = _measureInBar(_searchFieldKey);
    _searchOrigin.value = _searchOrigin.value?.withField(field);
    _appBarState.value?.onSearch('');
    // Back to the page, whose keys work again at once.
    _searchFocusNode.unfocus(
      disposition: UnfocusDisposition.previouslyFocusedChild,
    );
    _updateSearchState((state) => state?.withQuery(null));
    _moveSearch(open: false);
    // The covered bar, search button included, returns with the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchOrigin.value =
            _measureSearchOrigin()?.withField(field) ?? _searchOrigin.value;
      }
    });
  }

  void _handleCancelDockedSearch() {
    _handleClearInput();
    _searchFocusNode.unfocus();
  }

  void _handleExitAppBarLayer() {
    handleExitSearching();
    if (_sorting) {
      _toggleSorting();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleSearchShortcut);
    _appBarState.dispose();
    _textController.dispose();
    _searchFocusNode.dispose();
    _searchMotion.dispose();
    _searchFill.dispose();
    _searchOrigin.dispose();
    _searchCovered.dispose();
    _cover?.removeStatusListener(_syncLoading);
    _loadingNotifier.dispose();
    super.dispose();
  }

  VoidCallback get _closeSheet =>
      SheetProvider.of(context)?.onClose ?? () => context.safeNestedPop();

  Widget? _buildLeading(VoidCallback? backAction, {required _SheetPop? pop}) {
    final button = _buildLeadingButton(
      context,
      backAction: backAction == null
          ? null
          : () {
              if (!mounted) {
                return;
              }
              backAction();
            },
      closeSheet: _closeSheet,
      pop: pop,
    );
    if (button == null) {
      return null;
    }
    final hidden = _sorting;
    return Center(
      child: ExcludeFocus(
        excluding: hidden,
        child: ExcludeSemantics(
          excluding: hidden,
          child: IgnorePointer(
            ignoring: hidden,
            child: AnimatedOpacity(
              opacity: hidden ? 0 : 1,
              duration: context.motionDuration(kThemeAnimationDuration),
              child: BarItemPresence(child: ElasticPress(child: button)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTitle({required bool compact}) {
    return BarItemPresence.title(
      child:
          widget.titleWidget ??
          (widget.titleMenuItems.isEmpty
              // A window made narrow turns a page's title into a phone's.
              ? SpringBuilder(
                  value: compact ? 1 : 0,
                  spring: Springs.size,
                  builder: (context, value, _) => SpringSwap(
                    alignment: AlignmentDirectional.centerStart,
                    resizes: false,
                    child: Text(
                      key: ValueKey(widget.title),
                      widget.title!,
                      style: TextStyle.lerp(
                        AppTextStyle.pageTitle.of(context),
                        AppTextStyle.headline.of(context),
                        value.clamp(0, 1),
                      ),
                    ),
                  ),
                )
              : PopupAnchor(
                  placement: PopupPlacement.overAnchorStart,
                  bare: true,
                  targetBuilder: (open) => _TitleMenuButton(
                    title: widget.title!,
                    compact: compact,
                    onPressed: open,
                  ),
                  popupBuilder: (_) => PopupMenu(items: widget.titleMenuItems),
                )),
    );
  }

  /// Every action under the key it keeps as others fold into the menu.
  List<(Object, Widget)> _buildActions(
    bool hasSearch,
    IconButtonData? primaryAction,
    _SheetForm form,
  ) {
    if (_sorting) {
      return [
        if (widget.canSort)
          (
            'sorted',
            ElasticPress(
              child: AppBarActionButton(
                data: sortModeAction(
                  context,
                  sorting: true,
                  onPressed: _toggleSorting,
                ),
              ),
            ),
          ),
      ];
    }
    final lead = hasSearch && !form.hasDockedSearch
        ? IconButtonData(
            glyph: Glyphs.search,
            tooltip: UiLocalizations.of(context).search,
            onPressed: _handleToSearch,
          )
        : null;
    final widgets = widget.actions ?? const <Widget>[];
    final selection = _SelectionButtons(widget.selectionActions);
    final atFoot = form.pop?.atFoot == true;
    final icons = [
      if (widget.canSort)
        sortModeAction(context, sorting: false, onPressed: _toggleSorting),
      ...widget.iconActions,
    ];
    final fold = _foldBarActions(
      context,
      hasLead: lead != null,
      primary: primaryAction,
      icons: icons,
      confirmation: atFoot ? null : widget.confirmationAction,
      widgetCount:
          widget.statusActions.length + widgets.length + selection.slots,
      menuItems: widget.menuItems,
    );
    final shown = [?lead, ...fold.shown];
    final keys = [
      for (final data in shown)
        identical(data, lead)
            ? 'lead'
            : identical(data, primaryAction)
            ? 'primary'
            : identical(data, widget.confirmationAction)
            ? 'confirmation'
            : ('icon', icons.indexWhere((icon) => identical(icon, data))),
    ];
    final busySlot = _markBusy(
      shown,
      loading: widget.isLoading && _inSheet && !atFoot,
      lastIsButton:
          widgets.isEmpty && selection.slots + fold.overflow.length == 0,
    );
    // The first two share a pane, on a phone as on a desktop, so that none
    // changes its neighbor when others fold into the menu.
    final grouped = shown.length > 1 ? shown.take(_maxGroupedActions) : null;
    final apart = grouped?.length ?? (lead == null ? 0 : 1);
    final actions = <(Object, Widget)>[
      if (grouped != null)
        (
          'group',
          TonalButtonGroup(
            children: [
              for (final data in grouped)
                identical(data, lead)
                    ? _SearchLead(
                        key: _searchLeadKey,
                        motion: _searchMotion,
                        child: AppBarActionButton(data: data),
                      )
                    : _BarAction(data),
            ],
          ),
        )
      else if (lead != null)
        (
          'group',
          _barButton(
            lead,
            icon: _SearchGlyph(
              motion: _searchMotion,
              child: GlyphIcon(lead.glyph),
            ),
          ),
        ),
      for (final (index, data) in shown.indexed.skip(apart))
        (keys[index], _barButton(data)),
      for (final (index, action) in selection.build().indexed)
        (('selection', index), action),
      for (final (index, action) in widgets.indexed)
        (action.key ?? ('widget', index), ElasticPress(child: action)),
      if (fold.overflow.isNotEmpty)
        (
          'overflow',
          ElasticPress(child: _OverflowMenuButton(items: fold.overflow)),
        ),
      if (busySlot) ('busy', const _BusySlot()),
    ];
    if (lead != null) {
      actions.first = (
        'group',
        KeyedSubtree(
          key: _searchButtonKey,
          child: _SearchSwell(
            motion: _searchMotion,
            width: (grouped?.length ?? 1) * TonalButtonSize.bar.button,
            slotWidth: grouped != null ? TonalButtonSize.bar.button : 0,
            droplet: grouped != null ? null : _searchOrigin,
            liftOf: (frame) => frame.glassLift + frame.groupSwell,
            child: actions.first.$2,
          ),
        ),
      );
    }
    return [
      for (final (index, action) in widget.statusActions.indexed)
        (('status', index), ElasticPress(child: action)),
      ...actions,
    ];
  }

  Widget _buildBarSearch() {
    final selection = _SelectionButtons(widget.selectionActions);
    final fold = _foldBarActions(
      context,
      hasLead: _searchFillsBar,
      icons: widget.searchActions,
      widgetCount: selection.slots,
    );
    final colorScheme = context.colorScheme;
    final actions = [
      ...selection.build(),
      for (final data in fold.shown) _barButton(data),
      if (fold.overflow.isNotEmpty)
        ElasticPress(child: _OverflowMenuButton(items: fold.overflow)),
    ];
    final buttonCount =
        selection.buttons + fold.shown.length + (fold.overflow.isEmpty ? 0 : 1);
    return _BarSearch(
      motion: _searchMotion,
      fill: _searchFill,
      opacity: _searchOverBar,
      origin: _searchOrigin,
      fieldKey: _searchFieldKey,
      searching: _isSearch,
      actions: actions,
      actionsWidth:
          buttonCount * TonalButtonSize.bar.button +
          math.max(0, actions.length - 1) * barButtonGap,
      cancel: _barButton(
        IconButtonData(
          glyph: Glyphs.close,
          tooltip: UiLocalizations.of(context).cancel,
          // Not a navigator pop: before BackLayerScope's entry lands,
          // that would pop the page itself.
          onPressed: _handleExitAppBarLayer,
        ),
      ),
      glass: LiquidGlassScope.of(context)
          ? LiquidGlassStyle.regular(colorScheme)
          : null,
      color: context.raisedSurfaceLevel.colorOf(colorScheme),
      // The field's own buttons stay off the bar's button fills and glass.
      field: ButtonTheme(
        data: ButtonTheme.of(context),
        child: SearchField(
          autofocus: true,
          hintText: widget.searchState?.hintText,
          controller: _textController,
          focusNode: _searchFocusNode,
          onChanged: (value) => _appBarState.value?.onSearch(value),
          onSubmitted: () => _appBarState.value?.onSubmit?.call(back: false),
        ),
      ),
    );
  }

  Widget _buildAppBarWrap(Widget appBar, {required bool barSearch}) {
    return TonalButtonTheme(
      glass: LiquidGlassScope.of(context),
      child: Stack(
        key: _barKey,
        fit: StackFit.passthrough,
        children: [
          appBar,
          if (barSearch) Positioned.fill(child: _buildBarSearch()),
          if (_isSearch || _sorting)
            BackLayerScope(
              onBack: _handleExitAppBarLayer,
              child: const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(VoidCallback? backAction, _SheetForm form) {
    final isCompact = form.isCompact;
    final isMobileView = ViewScope.isMobileOf(context);
    final pushed =
        form.pop == null &&
        isMobileView &&
        ModalRoute.of(context)?.impliesAppBarDismissal == true;
    final compactTitle = isCompact || pushed;
    final titleEndInset = appBarActionInset(
      context,
      isCompactBar(context, isMobileView),
    );
    // Under a sheet the bar drops its actions, so none reads as the sheet's.
    final uncovered = ReverseAnimation(sheetCoverOf(context));
    return ScaffoldBar(
      isCompact: isCompact,
      backgroundColor: widget.backgroundColor,
      loading: _loadingNotifier,
      listenable: Listenable.merge([_appBarState, _searchCovered]),
      builder: (_) {
        final searchState = _appBarState.value;
        final leading = _buildLeading(backAction, pop: form.pop);
        final barSearch = searchState != null && !form.hasDockedSearch;
        final covered = barSearch && _searchCovered.value;
        Widget underSearch(Widget child, Animation<double> opacity) => barSearch
            ? _UnderBarSearch(
                opacity: opacity,
                searching: _isSearch,
                child: child,
              )
            : child;
        Widget underField(Widget child, Animation<double> opacity) =>
            _UnderField(
              opacity: opacity,
              fill: _searchFill,
              covered: barSearch && _isSearch && _searchFillsBar,
              child: child,
            );
        Widget besideField(Widget title) => _TitleAheadOfField(
          motion: _searchMotion,
          fill: _searchFill,
          fieldKey: _searchFieldKey,
          child: title,
        );
        final appBar = AppBar(
          clipBehavior: Clip.none,
          toolbarHeight: isCompact ? sheetToolbarHeight : null,
          centerTitle: isCompact,
          titleTextStyle: compactTitle
              ? AppTextStyle.headline.of(context)
              : AppTextStyle.pageTitle.of(context),
          leading: leading == null
              ? null
              : underField(
                  KeyedSubtree(
                    key: _searchLeadingKey,
                    child: _SearchSwell(
                      motion: _searchMotion,
                      width: TonalButtonSize.bar.button,
                      liftOf: (frame) => frame.glassLift * _searchFill.value,
                      child: leading,
                    ),
                  ),
                  _leadingUnderSearch,
                ),
          // The leading slot already trails its button by a margin.
          titleSpacing: leading == null ? widget.titleInset : 0,
          title: underField(
            leading == null || isCompact
                ? besideField(_buildTitle(compact: compactTitle))
                : Padding(
                    padding: EdgeInsetsDirectional.only(end: titleEndInset),
                    child: besideField(_buildTitle(compact: compactTitle)),
                  ),
            _titleUnderSearch,
          ),
          actions: [
            if (!covered)
              MotionRow(
                gap: AppBarActionEdge.container.gap,
                children: [
                  for (final (key, action) in _buildActions(
                    searchState != null,
                    widget.primaryAction,
                    form,
                  ))
                    BarItemPresence(
                      key: ValueKey(key),
                      child: FadeTransition(
                        opacity: uncovered,
                        child: underSearch(
                          action,
                          action.key == _searchButtonKey
                              ? _leadUnderSearch
                              : _actionsUnderSearch,
                        ),
                      ),
                    ),
                ],
              ),
            const ActionEdgeGap(AppBarActionEdge.container),
          ],
        );
        return _buildAppBarWrap(appBar, barSearch: barSearch);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    assert(widget.title != null || widget.titleWidget != null);
    final backAction = widget.backAction;
    final form = _SheetForm.of(
      context,
      searchState: widget.searchState,
      searchInBar: widget.searchInBar,
      hasConfirmationAction: widget.confirmationAction != null,
    );
    _fillBar(isCompactBar(context, ViewScope.isMobileOf(context)));
    _searchDocked = form.hasDockedSearch;
    final keywords = widget.keywords;
    final header = widget.header;
    final docked = form.dockedSearch;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: _handlePageKey,
      child: FootShade(
        child: PrismScaffold(
          bar: _buildAppBar(backAction, form),
          body: SortModeScope(sorting: _sorting, child: widget.body),
          headerListenable: keywords,
          headerBuilder: header != null
              ? (_) => header
              : keywords == null
              ? null
              : (_) => keywords.value.isEmpty
                    ? null
                    : Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 16),
                        child: _buildKeywordsBar(
                          context,
                          keywords.value,
                          caption: widget.keywordsCaption,
                        ),
                      ),
          foot: docked == null
              ? null
              : _buildDockedSearch(
                  context,
                  searchState: docked,
                  controller: _textController,
                  focusNode: _searchFocusNode,
                  onCancel: _handleCancelDockedSearch,
                ),
          footHidden: _sorting,
          footInset: BottomInsetScope.dockedSearchInset,
          footActions: form.pop?.atFoot == true
              ? _buildFootActions(
                  context,
                  confirmation: widget.confirmationAction!,
                  loading: widget.isLoading,
                  onCancel: _closeSheet,
                )
              : null,
          backgroundColor: widget.backgroundColor,
          resizeToAvoidBottomInset: widget.resizeToAvoidBottomInset,
        ),
      ),
    );
  }
}
