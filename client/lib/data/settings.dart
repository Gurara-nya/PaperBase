import 'package:flutter/foundation.dart';
import 'package:prism_ui/prism_ui.dart' show ColorStyle, ThemeMode;

import '../model/ai_models.dart';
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
    this.lightGlassShader = false,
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
    this.linkFiles = false,
    this.watchedFolders = const [],
    this.readerTint = ReaderTint.auto,
    this.highlightColor = 0,
    this.readerPanel = true,
    this.luminaPath = '',
    this.preferLumina = false,
    this.citationStyle = CitationStyle.bibtex,
    this.nasEnabled = false,
    this.nasPublicUrl = '',
    this.nasLanUrl = '',
    this.nasToken = '',
    this.lanHostEnabled = false,
    this.lanHostPort = 7424,
    this.lanHostToken = '',
    this.deviceName = '',
    this.cacheMaxBytes = 0,
    this.aiBaseUrl = defaultAiBaseUrl,
    this.aiModel = defaultAiModel,
    this.aiQaModel = '',
    this.qaPageImages = true,
    this.qaThinkingLevel = AiThinkingLevel.medium,
    this.translateThinkingLevel = AiThinkingLevel.off,
    this.aiVoiceModel = defaultAiVoiceModel,
    this.aiCachedModels = const [],
    this.aiProxyMode = AiProxyMode.system,
    this.aiProxy = '',
    this.translateTarget = TranslationLanguage.zhHans,
    this.translateSecondary = TranslationLanguage.en,
    this.autoTranslateSelection = false,
    this.translateInstructions = '',
    this.translateGlossary = const [],
    this.window,
    this.demoOffered = false,
  });

  static const defaultAiBaseUrl = 'https://api.openai.com/v1';
  static const defaultAiModel = 'gpt-5.4-mini';
  static const defaultAiVoiceModel = 'gpt-4o-mini-transcribe';
  static const maxGlossaryTermsPerRequest = 40;

  factory AppSettings.fromJson(Json json) => AppSettings(
    themeMode: json.choice('themeMode', ThemeMode.values, ThemeMode.system),
    seed: json.integer('seed', 0xFF007AFF),
    colorStyle: json.choice('colorStyle', ColorStyle.values, ColorStyle.vivid),
    glass: json.choice('glass', GlassLook.values, GlassLook.clear),
    lightGlassShader: json.flag('lightGlassShader'),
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
    linkFiles: json.flag('linkFiles'),
    watchedFolders: json.strings('watchedFolders'),
    readerTint: json.choice('readerTint', ReaderTint.values, ReaderTint.auto),
    highlightColor: json.integer('highlightColor'),
    readerPanel: json.flag('readerPanel', true),
    luminaPath: json.str('luminaPath'),
    preferLumina: json.flag('preferLumina'),
    citationStyle: json.choice(
      'citationStyle',
      CitationStyle.values,
      CitationStyle.bibtex,
    ),
    nasEnabled: json.flag('nasEnabled'),
    nasPublicUrl: json.str('nasPublicUrl'),
    nasLanUrl: json.str('nasLanUrl'),
    nasToken: json.str('nasToken'),
    lanHostEnabled: json.flag('lanHostEnabled'),
    lanHostPort: json.integer('lanHostPort', 7424),
    lanHostToken: json.str('lanHostToken'),
    deviceName: json.str('deviceName'),
    cacheMaxBytes: json.integer('cacheMaxBytes', 0),
    aiBaseUrl: json.str('aiBaseUrl', defaultAiBaseUrl),
    aiModel: json.str('aiModel', defaultAiModel),
    aiQaModel: json.str('aiQaModel'),
    qaPageImages: json.flag('qaPageImages', true),
    qaThinkingLevel: json.choice(
      'qaThinkingLevel',
      AiThinkingLevel.values,
      AiThinkingLevel.medium,
    ),
    translateThinkingLevel: json.choice(
      'translateThinkingLevel',
      AiThinkingLevel.values,
      AiThinkingLevel.off,
    ),
    aiVoiceModel: json.str('aiVoiceModel', defaultAiVoiceModel),
    aiCachedModels: json.strings('aiCachedModels'),
    aiProxyMode: json.choice(
      'aiProxyMode',
      AiProxyMode.values,
      AiProxyMode.system,
    ),
    aiProxy: json.str('aiProxy'),
    translateTarget: json.choice(
      'translateTarget',
      TranslationLanguage.values,
      TranslationLanguage.zhHans,
    ),
    translateSecondary: json.choice(
      'translateSecondary',
      TranslationLanguage.values,
      TranslationLanguage.en,
    ),
    autoTranslateSelection: json.flag('autoTranslateSelection'),
    translateInstructions: json.str('translateInstructions'),
    translateGlossary: json.list('translateGlossary', GlossaryEntry.fromJson),
    window: WindowGeometry.fromJson(json.object('window')),
    demoOffered: json.flag('demoOffered'),
  );

  final ThemeMode themeMode;
  final int seed;
  final ColorStyle colorStyle;
  final GlassLook glass;

  /// Uses `LiquidGlassQuality.standard` (single-pass downscaled blur without
  /// 3-channel chromatic dispersion) while preserving 100% of glass refraction,
  /// rim lighting, and spring animations on lower-power GPUs.
  final bool lightGlassShader;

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

  /// Leaves imported PDFs where they are instead of copying them.
  final bool linkFiles;
  final List<String> watchedFolders;
  final ReaderTint readerTint;
  final int highlightColor;
  final bool readerPanel;

  /// Custom executable or `.app` bundle path for Lumina PDF; auto-detected when
  /// empty.
  final String luminaPath;

  /// Opens PDFs in Lumina PDF instead of the built-in reader when available.
  final bool preferLumina;
  final CitationStyle citationStyle;

  /// Bidirectional streaming sync with a self-hosted PaperBase NAS server
  /// (directly on LAN or forwarded via a public HTTPS VPS relay).
  final bool nasEnabled;
  final String nasPublicUrl;
  final String nasLanUrl;
  final String nasToken;

  /// Built-in desktop LAN HTTP sync & mobile browser download server for users
  /// without a dedicated 24/7 NAS.
  final bool lanHostEnabled;
  final int lanHostPort;
  final String lanHostToken;

  final String deviceName;

  /// Local PDF cache limit in bytes. `0` (default) means unlimited (`无上限`),
  /// keeping downloaded PDFs cached permanently until modified on NAS or
  /// manually refreshed/cleared.
  final int cacheMaxBytes;

  /// Global OpenAI / ChatGPT-compatible service settings (shared by AI Q&A and
  /// AI Translation; the API Key itself is sealed in `SecretStore`).
  final String aiBaseUrl;
  final String aiModel;

  /// Optional dedicated model for Q&A (empty = reuse [aiModel]).
  final String aiQaModel;
  final bool qaPageImages;
  final AiThinkingLevel qaThinkingLevel;
  final AiThinkingLevel translateThinkingLevel;
  final String aiVoiceModel;
  final List<String> aiCachedModels;
  final AiProxyMode aiProxyMode;
  final String aiProxy;
  final TranslationLanguage translateTarget;
  final TranslationLanguage translateSecondary;
  final bool autoTranslateSelection;
  final String translateInstructions;
  final List<GlossaryEntry> translateGlossary;

  final WindowGeometry? window;

  /// The sample library was put in once; removing it is final.
  final bool demoOffered;

  AppSettings copyWith({
    ThemeMode? themeMode,
    int? seed,
    ColorStyle? colorStyle,
    GlassLook? glass,
    bool? lightGlassShader,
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
    bool? linkFiles,
    List<String>? watchedFolders,
    ReaderTint? readerTint,
    int? highlightColor,
    bool? readerPanel,
    String? luminaPath,
    bool? preferLumina,
    CitationStyle? citationStyle,
    bool? nasEnabled,
    String? nasPublicUrl,
    String? nasLanUrl,
    String? nasToken,
    bool? lanHostEnabled,
    int? lanHostPort,
    String? lanHostToken,
    String? deviceName,
    int? cacheMaxBytes,
    String? aiBaseUrl,
    String? aiModel,
    String? aiQaModel,
    bool? qaPageImages,
    AiThinkingLevel? qaThinkingLevel,
    AiThinkingLevel? translateThinkingLevel,
    String? aiVoiceModel,
    List<String>? aiCachedModels,
    AiProxyMode? aiProxyMode,
    String? aiProxy,
    TranslationLanguage? translateTarget,
    TranslationLanguage? translateSecondary,
    bool? autoTranslateSelection,
    String? translateInstructions,
    List<GlossaryEntry>? translateGlossary,
    WindowGeometry? window,
    bool? demoOffered,
  }) => AppSettings(
    themeMode: themeMode ?? this.themeMode,
    seed: seed ?? this.seed,
    colorStyle: colorStyle ?? this.colorStyle,
    glass: glass ?? this.glass,
    lightGlassShader: lightGlassShader ?? this.lightGlassShader,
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
    linkFiles: linkFiles ?? this.linkFiles,
    watchedFolders: watchedFolders ?? this.watchedFolders,
    readerTint: readerTint ?? this.readerTint,
    highlightColor: highlightColor ?? this.highlightColor,
    readerPanel: readerPanel ?? this.readerPanel,
    luminaPath: luminaPath ?? this.luminaPath,
    preferLumina: preferLumina ?? this.preferLumina,
    citationStyle: citationStyle ?? this.citationStyle,
    nasEnabled: nasEnabled ?? this.nasEnabled,
    nasPublicUrl: nasPublicUrl ?? this.nasPublicUrl,
    nasLanUrl: nasLanUrl ?? this.nasLanUrl,
    nasToken: nasToken ?? this.nasToken,
    lanHostEnabled: lanHostEnabled ?? this.lanHostEnabled,
    lanHostPort: lanHostPort ?? this.lanHostPort,
    lanHostToken: lanHostToken ?? this.lanHostToken,
    deviceName: deviceName ?? this.deviceName,
    cacheMaxBytes: cacheMaxBytes ?? this.cacheMaxBytes,
    aiBaseUrl: aiBaseUrl ?? this.aiBaseUrl,
    aiModel: aiModel ?? this.aiModel,
    aiQaModel: aiQaModel ?? this.aiQaModel,
    qaPageImages: qaPageImages ?? this.qaPageImages,
    qaThinkingLevel: qaThinkingLevel ?? this.qaThinkingLevel,
    translateThinkingLevel:
        translateThinkingLevel ?? this.translateThinkingLevel,
    aiVoiceModel: aiVoiceModel ?? this.aiVoiceModel,
    aiCachedModels: aiCachedModels ?? this.aiCachedModels,
    aiProxyMode: aiProxyMode ?? this.aiProxyMode,
    aiProxy: aiProxy ?? this.aiProxy,
    translateTarget: translateTarget ?? this.translateTarget,
    translateSecondary: translateSecondary ?? this.translateSecondary,
    autoTranslateSelection:
        autoTranslateSelection ?? this.autoTranslateSelection,
    translateInstructions: translateInstructions ?? this.translateInstructions,
    translateGlossary: translateGlossary ?? this.translateGlossary,
    window: window ?? this.window,
    demoOffered: demoOffered ?? this.demoOffered,
  );

  Json toJson() => {
    'themeMode': themeMode.name,
    'seed': seed,
    'colorStyle': colorStyle.name,
    'glass': glass.name,
    'lightGlassShader': lightGlassShader,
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
    'linkFiles': linkFiles,
    'watchedFolders': watchedFolders,
    'readerTint': readerTint.name,
    'highlightColor': highlightColor,
    'readerPanel': readerPanel,
    'luminaPath': luminaPath,
    'preferLumina': preferLumina,
    'citationStyle': citationStyle.name,
    'nasEnabled': nasEnabled,
    'nasPublicUrl': nasPublicUrl,
    'nasLanUrl': nasLanUrl,
    'nasToken': nasToken,
    'lanHostEnabled': lanHostEnabled,
    'lanHostPort': lanHostPort,
    'lanHostToken': lanHostToken,
    'deviceName': deviceName,
    'cacheMaxBytes': cacheMaxBytes,
    'aiBaseUrl': aiBaseUrl,
    'aiModel': aiModel,
    'aiQaModel': aiQaModel,
    'qaPageImages': qaPageImages,
    'qaThinkingLevel': qaThinkingLevel.name,
    'translateThinkingLevel': translateThinkingLevel.name,
    'aiVoiceModel': aiVoiceModel,
    'aiCachedModels': aiCachedModels,
    'aiProxyMode': aiProxyMode.name,
    'aiProxy': aiProxy,
    'translateTarget': translateTarget.name,
    'translateSecondary': translateSecondary.name,
    'autoTranslateSelection': autoTranslateSelection,
    'translateInstructions': translateInstructions,
    'translateGlossary': [for (final g in translateGlossary) g.toJson()],
    'window': window?.toJson(),
    'demoOffered': demoOffered,
  };

  bool get hasNasEndpoint =>
      nasToken.trim().isNotEmpty &&
      (nasPublicUrl.trim().isNotEmpty || nasLanUrl.trim().isNotEmpty);

  String get effectiveAiBaseUrl =>
      aiBaseUrl.trim().isEmpty ? defaultAiBaseUrl : aiBaseUrl.trim();

  String get effectiveAiModel =>
      aiModel.trim().isEmpty ? defaultAiModel : aiModel.trim();

  String get effectiveAiQaModel =>
      aiQaModel.trim().isEmpty ? effectiveAiModel : aiQaModel.trim();

  String get effectiveAiVoiceModel =>
      aiVoiceModel.trim().isEmpty ? defaultAiVoiceModel : aiVoiceModel.trim();

  TranslationLanguage targetLanguageFor(String text) =>
      translateTarget.writes(text) && translateSecondary != translateTarget
      ? translateSecondary
      : translateTarget;

  List<GlossaryEntry> matchedGlossaryIn(String text) => translateGlossary
      .where((e) => e.isValid && e.appearsIn(text))
      .take(maxGlossaryTermsPerRequest)
      .toList();
}
