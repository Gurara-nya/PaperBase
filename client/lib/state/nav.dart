import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/icons/icons.dart';

enum AppTab {
  overview('概览', AppGlyphs.dashboard),
  library('文库', PaperGlyphs.library),
  knowledge('知识', PaperGlyphs.graph),
  notes('笔记', PaperGlyphs.note),
  tools('工具', AppGlyphs.tools),
  review('审阅', PaperGlyphs.review);

  const AppTab(this.label, this.glyph);

  /// Keep review routes and stored reports available while the entry is hidden.
  static const primary = [overview, library, knowledge, notes, tools];
  int get primaryIndex => this == review ? notes.index : index;

  final String label;
  final Glyph glyph;
}

class NavNotifier extends Notifier<AppTab> {
  @override
  AppTab build() => AppTab.overview;

  void to(AppTab tab) => state = tab;
}

final navProvider = NotifierProvider<NavNotifier, AppTab>(NavNotifier.new);

enum KnowledgeTab {
  search('检索'),
  claims('论断'),
  concepts('概念'),
  graph('图谱');

  const KnowledgeTab(this.label);

  final String label;
}

class KnowledgeTabNotifier extends Notifier<KnowledgeTab> {
  @override
  KnowledgeTab build() => KnowledgeTab.search;

  void to(KnowledgeTab tab) => state = tab;
}

final knowledgeTabProvider =
    NotifierProvider<KnowledgeTabNotifier, KnowledgeTab>(
      KnowledgeTabNotifier.new,
    );

/// A question handed to the search page from elsewhere.
class AskedNotifier extends Notifier<String> {
  @override
  String build() => '';

  // Submitting the same question again is an action, even if the user has
  // cleared or edited the field on the knowledge page since the last visit.
  @override
  bool updateShouldNotify(String previous, String next) => true;

  void ask(String question) => state = question;
}

final askedProvider = NotifierProvider<AskedNotifier, String>(
  AskedNotifier.new,
);

/// What the knowledge page shows beside its list: a concept, or a paper picked
/// in the graph.
typedef KnowledgeFocus = ({bool isPaper, String id});

class KnowledgeFocusNotifier extends Notifier<KnowledgeFocus?> {
  @override
  KnowledgeFocus? build() => null;

  void show(KnowledgeFocus? focus) => state = focus;
}

final knowledgeFocusProvider =
    NotifierProvider<KnowledgeFocusNotifier, KnowledgeFocus?>(
      KnowledgeFocusNotifier.new,
    );
