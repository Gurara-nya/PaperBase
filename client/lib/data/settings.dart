import 'package:flutter/foundation.dart';
import 'package:prism_ui/prism_ui.dart' show ColorStyle, ThemeMode;

import '../model/json.dart';

/// FlClash's seed colors; collections take theirs from the same row.
const seedColors = [
  0xFFF44847,
  0xFF007AFF,
  0xFFCB30E0,
  0xFFFF2D55,
  0xFFFF8D28,
  0xFF34C759,
  0xFFFFCC00,
  0xFF8E8E93,
];

/// What floating buttons, menus and messages are made of.
enum GlassLook {
  clear('通透', '看得见后面的内容，边缘会折光'),
  frosted('磨砂', '只透出光和颜色，上面的字更清楚'),
  opaque('不透明', '不用玻璃，最省显卡');

  const GlassLook(this.label, this.detail);

  final String label;
  final String detail;
}

enum LibraryLayout { grid, list }

enum LibrarySort {
  added('最近入库'),
  opened('最近阅读'),
  year('发表年份'),
  title('标题'),
  author('作者');

  const LibrarySort(this.label);

  final String label;
}

enum SearchMode {
  hybrid('混合'),

  /// By the concepts a question names, until passages can be compared by what
  /// they mean.
  semantic('概念'),
  keyword('关键词');

  const SearchMode(this.label);

  final String label;
}

enum ReaderTint {
  auto('跟随主题'),
  paper('纸白'),
  sepia('米黄'),
  dark('夜间');

  const ReaderTint(this.label);

  final String label;
}

enum CitationStyle {
  bibtex('BibTeX'),
  gbt('GB/T 7714'),
  apa('APA');

  const CitationStyle(this.label);

  final String label;
}

@immutable
class WindowGeometry {
  const WindowGeometry({
    required this.width,
    required this.height,
    this.left,
    this.top,
    this.maximized = false,
  });

  static WindowGeometry? fromJson(Json? json) {
    if (json == null || json.number('width') < 200) {
      return null;
    }
    return WindowGeometry(
      width: json.number('width'),
      height: json.number('height'),
      left: json.numeric('left')?.toDouble(),
      top: json.numeric('top')?.toDouble(),
      maximized: json.flag('maximized'),
    );
  }

  final double width;
  final double height;
  final double? left;
  final double? top;
  final bool maximized;

  WindowGeometry copyWith({bool? maximized}) => WindowGeometry(
    width: width,
    height: height,
    left: left,
    top: top,
    maximized: maximized ?? this.maximized,
  );

  Json toJson() => {
    'width': width,
    'height': height,
    'left': left,
    'top': top,
    'maximized': maximized,
  };
}

@immutable
class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.seed = 0xFF007AFF,
    this.colorStyle = ColorStyle.vivid,
    this.glass = GlassLook.clear,
    this.pureBlack = false,
    this.textScale,
    this.sidebarExpanded = true,
    this.libraryLayout = LibraryLayout.grid,
    this.sort = LibrarySort.added,
    this.sortAscending = false,
    this.searchMode = SearchMode.hybrid,
    this.agentAccess = true,
    this.agentPort = 7423,
    this.autoIndex = true,
    this.onlineLookup = true,
    this.modelBaseUrl = '',
    this.modelName = '',
    this.modelApiKey = '',
    this.allowExternalManuscript = false,
    this.linkFiles = false,
    this.watchedFolders = const [],
    this.readerTint = ReaderTint.auto,
    this.highlightColor = 0,
    this.readerPanel = true,
    this.citationStyle = CitationStyle.bibtex,
    this.window,
    this.demoOffered = false,
  });

  factory AppSettings.fromJson(Json json) => AppSettings(
    themeMode: json.choice('themeMode', ThemeMode.values, ThemeMode.system),
    seed: json.integer('seed', 0xFF007AFF),
    colorStyle: json.choice('colorStyle', ColorStyle.values, ColorStyle.vivid),
    glass: json.choice('glass', GlassLook.values, GlassLook.clear),
    pureBlack: json.flag('pureBlack'),
    textScale: json.numeric('textScale')?.toDouble(),
    sidebarExpanded: json.flag('sidebarExpanded', true),
    libraryLayout: json.choice(
      'libraryLayout',
      LibraryLayout.values,
      LibraryLayout.grid,
    ),
    sort: json.choice('sort', LibrarySort.values, LibrarySort.added),
    sortAscending: json.flag('sortAscending'),
    searchMode: json.choice('searchMode', SearchMode.values, SearchMode.hybrid),
    agentAccess: json.flag('agentAccess', true),
    agentPort: json.integer('agentPort', 7423),
    autoIndex: json.flag('autoIndex', true),
    onlineLookup: json.flag('onlineLookup', true),
    modelBaseUrl: json.str('modelBaseUrl'),
    modelName: json.str('modelName'),
    modelApiKey: json.str('modelApiKey'),
    allowExternalManuscript: json.flag('allowExternalManuscript'),
    linkFiles: json.flag('linkFiles'),
    watchedFolders: json.strings('watchedFolders'),
    readerTint: json.choice('readerTint', ReaderTint.values, ReaderTint.auto),
    highlightColor: json.integer('highlightColor'),
    readerPanel: json.flag('readerPanel', true),
    citationStyle: json.choice(
      'citationStyle',
      CitationStyle.values,
      CitationStyle.bibtex,
    ),
    window: WindowGeometry.fromJson(json.object('window')),
    demoOffered: json.flag('demoOffered'),
  );

  final ThemeMode themeMode;
  final int seed;
  final ColorStyle colorStyle;
  final GlassLook glass;
  final bool pureBlack;

  /// The system's when null.
  final double? textScale;
  final bool sidebarExpanded;
  final LibraryLayout libraryLayout;
  final LibrarySort sort;
  final bool sortAscending;
  final SearchMode searchMode;
  final bool agentAccess;
  final int agentPort;

  /// New papers join the queue by themselves.
  final bool autoIndex;

  /// Fetches registered bibliographic details by DOI or arXiv identifier.
  final bool onlineLookup;

  /// OpenAI-compatible `/v1` base URL (e.g. Ollama `http://127.0.0.1:11434/v1`
  /// or a cloud endpoint).
  final String modelBaseUrl;
  final String modelName;
  final String modelApiKey;

  /// Unpublished manuscripts stay on this machine unless explicitly allowed.
  final bool allowExternalManuscript;

  /// Leaves imported PDFs where they are instead of copying them.
  final bool linkFiles;
  final List<String> watchedFolders;
  final ReaderTint readerTint;
  final int highlightColor;
  final bool readerPanel;
  final CitationStyle citationStyle;
  final WindowGeometry? window;

  /// The sample library was put in once; removing it is final.
  final bool demoOffered;

  bool get hasModel =>
      modelBaseUrl.trim().isNotEmpty && modelName.trim().isNotEmpty;

  bool get isLocalModel {
    final uri = Uri.tryParse(modelBaseUrl.trim());
    final host = (uri?.host ?? '').toLowerCase();
    return host == '127.0.0.1' ||
        host == 'localhost' ||
        host == '::1' ||
        host == '[::1]';
  }

  bool get canSendManuscriptToModel =>
      hasModel && (isLocalModel || allowExternalManuscript);

  AppSettings copyWith({
    ThemeMode? themeMode,
    int? seed,
    ColorStyle? colorStyle,
    GlassLook? glass,
    bool? pureBlack,
    double? textScale,
    bool clearTextScale = false,
    bool? sidebarExpanded,
    LibraryLayout? libraryLayout,
    LibrarySort? sort,
    bool? sortAscending,
    SearchMode? searchMode,
    bool? agentAccess,
    int? agentPort,
    bool? autoIndex,
    bool? onlineLookup,
    String? modelBaseUrl,
    String? modelName,
    String? modelApiKey,
    bool? allowExternalManuscript,
    bool? linkFiles,
    List<String>? watchedFolders,
    ReaderTint? readerTint,
    int? highlightColor,
    bool? readerPanel,
    CitationStyle? citationStyle,
    WindowGeometry? window,
    bool? demoOffered,
  }) => AppSettings(
    themeMode: themeMode ?? this.themeMode,
    seed: seed ?? this.seed,
    colorStyle: colorStyle ?? this.colorStyle,
    glass: glass ?? this.glass,
    pureBlack: pureBlack ?? this.pureBlack,
    textScale: clearTextScale ? null : textScale ?? this.textScale,
    sidebarExpanded: sidebarExpanded ?? this.sidebarExpanded,
    libraryLayout: libraryLayout ?? this.libraryLayout,
    sort: sort ?? this.sort,
    sortAscending: sortAscending ?? this.sortAscending,
    searchMode: searchMode ?? this.searchMode,
    agentAccess: agentAccess ?? this.agentAccess,
    agentPort: agentPort ?? this.agentPort,
    autoIndex: autoIndex ?? this.autoIndex,
    onlineLookup: onlineLookup ?? this.onlineLookup,
    modelBaseUrl: modelBaseUrl ?? this.modelBaseUrl,
    modelName: modelName ?? this.modelName,
    modelApiKey: modelApiKey ?? this.modelApiKey,
    allowExternalManuscript:
        allowExternalManuscript ?? this.allowExternalManuscript,
    linkFiles: linkFiles ?? this.linkFiles,
    watchedFolders: watchedFolders ?? this.watchedFolders,
    readerTint: readerTint ?? this.readerTint,
    highlightColor: highlightColor ?? this.highlightColor,
    readerPanel: readerPanel ?? this.readerPanel,
    citationStyle: citationStyle ?? this.citationStyle,
    window: window ?? this.window,
    demoOffered: demoOffered ?? this.demoOffered,
  );

  Json toJson() => {
    'themeMode': themeMode.name,
    'seed': seed,
    'colorStyle': colorStyle.name,
    'glass': glass.name,
    'pureBlack': pureBlack,
    'textScale': textScale,
    'sidebarExpanded': sidebarExpanded,
    'libraryLayout': libraryLayout.name,
    'sort': sort.name,
    'sortAscending': sortAscending,
    'searchMode': searchMode.name,
    'agentAccess': agentAccess,
    'agentPort': agentPort,
    'autoIndex': autoIndex,
    'onlineLookup': onlineLookup,
    'modelBaseUrl': modelBaseUrl,
    'modelName': modelName,
    'modelApiKey': modelApiKey,
    'allowExternalManuscript': allowExternalManuscript,
    'linkFiles': linkFiles,
    'watchedFolders': watchedFolders,
    'readerTint': readerTint.name,
    'highlightColor': highlightColor,
    'readerPanel': readerPanel,
    'citationStyle': citationStyle.name,
    'window': window?.toJson(),
    'demoOffered': demoOffered,
  };
}
