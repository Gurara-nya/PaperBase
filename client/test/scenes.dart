import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/messages.dart';
import 'package:paper_base/app/routes.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/paper/paper_page.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';

import 'app.dart';
import 'support.dart';

/// Walks through the app, looking at every frame of it: nothing on the screen
/// may change place, shape or size, come or go within a single one.
final scenes = <String, Future<void> Function(TestApp app)>{
  'changing pages': (app) async {
    for (final tab in [...AppTab.values.skip(1), AppTab.overview]) {
      await app.go(tab);
      app.expectSmooth('to ${tab.name}');
    }
    // Turned around on the way.
    app.state.read(navProvider.notifier).to(AppTab.library);
    await app.run(120);
    app.state.read(navProvider.notifier).to(AppTab.review);
    await app.run(80);
    await app.go(AppTab.overview);
    app.expectSmooth('back before it was there');
  },
  'sorting and filtering': (app) async {
    await app.go(AppTab.library);
    app.forget();
    final isWide = app.tester.view.physicalSize.width > 600;
    await app.tap(isWide ? '排序' : '更多');
    app.expectSmooth('the menu');
    if (!isWide) {
      await app.tap('排序');
      app.expectSmooth('the menu in the menu');
    }
    await app.tap('标题');
    app.expectSmooth('sorted');
    await app.tap('星标');
    app.expectSmooth('starred ones');
    await app.tap('全部');
    app.expectSmooth('all again');
    if (!isWide) {
      await app.tap('更多');
      app.forget();
    }
    await app.tap('筛选');
    app.expectSmooth('the sheet');
    await app.tap('只看有批注的');
    app.expectSmooth('fewer papers under the sheet');
    await app.tap('清除');
    app.expectSmooth('all of them under the sheet');
    await app.press(LogicalKeyboardKey.escape);
    app.expectSmooth('the sheet gone');
  },
  'covers and list': (app) async {
    await app.go(AppTab.library);
    app.forget();
    for (final layout in [LibraryLayout.list, LibraryLayout.grid]) {
      await app.change((own) => own.copyWith(libraryLayout: layout));
      app.expectSmooth('to ${layout.name}');
    }
  },
  'searching the library': (app) async {
    await app.go(AppTab.library);
    app.forget();
    await app.tap('搜索');
    app.expectSmooth('the field');
    await app.type('recall');
    app.expectSmooth('fewer papers');
    await app.type('recall no such thing');
    app.expectSmooth('none at all');
    await app.press(LogicalKeyboardKey.escape);
    await app.press(LogicalKeyboardKey.escape);
    app.expectSmooth('all papers again');
  },
  'papers coming and going': (app) async {
    await app.go(AppTab.library);
    app.forget();
    final before = app.state.edits.removePapers(['p-overlap', 'p-hybrid']);
    await app.run(1200);
    app.expectSmooth('two removed');
    app.state.edits.restore(before, ['p-overlap', 'p-hybrid']);
    await app.run(1200);
    app.expectSmooth('put back');
    app.state.read(selectionProvider.notifier).replace({
      'p-hybrid',
      'p-layout',
    });
    await app.run(900);
    app.expectSmooth('two ticked');
    app.state.read(selectionProvider.notifier).clear();
    await app.run(900);
    app.expectSmooth('none ticked');
    app.state.edits.editPaper(
      'p-hybrid',
      (own) => own.copyWith(
        title: 'A title much longer than the one this paper had until now',
        starred: !own.starred,
        tags: [...own.tags, 'new'],
      ),
    );
    await app.run(900);
    app.expectSmooth('one renamed');
  },
  'the paper beside the list, or on a page': (app) async {
    await app.go(AppTab.library);
    app.forget();
    final isWide = app.tester.view.physicalSize.width > 940;
    void open(String id) => isWide
        ? app.state.read(focusedPaperProvider.notifier).show(id)
        : pushPage<void>(
            app.tester.element(find.byType(Scaffold).first),
            PaperPage(paperId: id),
          );
    open('p-hybrid');
    await app.run(900);
    app.expectSmooth('opened');
    for (final tab in ['笔记', '知识']) {
      final there = find.textContaining(tab).hitTestable();
      if (there.evaluate().isNotEmpty) {
        await app.tester.tap(there.last);
        await app.run(900);
        app.expectSmooth('its tab $tab');
      }
    }
    if (isWide) {
      open('p-layout');
      await app.run(900);
      app.expectSmooth('another one');
      app.state.read(focusedPaperProvider.notifier).show(null);
      await app.run(900);
    } else {
      await app.tester.binding.handlePopRoute();
      await app.run(900);
    }
    app.expectSmooth('closed');
    open('p-overlap');
    await app.run(900);
    app.forget();
    final before = app.state.edits.removePapers(['p-overlap']);
    await app.run(1200);
    app.expectSmooth('removed while it was open');
    app.state.edits.restore(before, ['p-overlap']);
    await app.run(1200);
    app.expectSmooth('put back');
  },
  'knowledge': (app) async {
    await app.go(AppTab.knowledge);
    app.forget();
    for (final tab in [
      KnowledgeTab.claims,
      KnowledgeTab.concepts,
      KnowledgeTab.graph,
      KnowledgeTab.search,
    ]) {
      app.state.read(knowledgeTabProvider.notifier).to(tab);
      await app.run(1200);
      app.expectSmooth('to ${tab.name}');
    }
    app.state.read(askedProvider.notifier).ask('段落粒度如何影响证据召回');
    await app.run(1600);
    app.expectSmooth('an answer');
    app.state.read(askedProvider.notifier).ask('引文先验会漏掉什么');
    await app.run(1600);
    app.expectSmooth('another answer');
  },
  'claims on one subject': (app) async {
    await app.go(AppTab.knowledge);
    app.state.read(knowledgeTabProvider.notifier).to(KnowledgeTab.claims);
    await app.run(1200);
    app.forget();
    for (final chip in ['证据检索', '有争议', '证据检索', '有争议', '全部']) {
      await app.tap(chip);
      app.expectSmooth(chip);
    }
  },
  'reviews': (app) async {
    await app.go(AppTab.review);
    app.forget();
    final task = app.state.library.reviews.first;
    app.state.read(openReviewProvider.notifier).show(task.id);
    await app.run(900);
    app.expectSmooth('opened');
    for (final decision in [Decision.accepted, Decision.dismissed]) {
      app.state.edits.editFinding(
        task.id,
        task.findings.first.id,
        (finding) => finding.copyWith(decision: decision),
      );
      await app.run(900);
      app.expectSmooth(decision.name);
    }
    app.state.edits.removeReview(task.id);
    await app.run(1200);
    app.expectSmooth('deleted');
  },
  'a review as it runs': (app) async {
    await app.go(AppTab.review);
    app.forget();
    final task = app.state.library.reviews.first;
    app.state.read(reviewRunnerProvider.notifier).start(task);
    await app.run(12000);
    expect(app.state.library.reviews.first.status, ReviewStatus.done);
    app.expectSmooth('from the first step to the last');
  },
  'how it looks': (app) async {
    final looks = <String, AppSettings Function(AppSettings own)>{
      'dark': (own) => own.copyWith(themeMode: ThemeMode.dark),
      'black': (own) => own.copyWith(pureBlack: true),
      'another color': (own) => own.copyWith(seed: seedColors.last),
      'light': (own) => own.copyWith(themeMode: ThemeMode.light),
      'frosted': (own) => own.copyWith(glass: GlassLook.frosted),
      'opaque': (own) => own.copyWith(glass: GlassLook.opaque),
      'clear': (own) => own.copyWith(glass: GlassLook.clear),
      'larger text': (own) => own.copyWith(textScale: 1.3),
      'smaller text': (own) => own.copyWith(textScale: 0.9),
      'less of a sidebar': (own) => own.copyWith(sidebarExpanded: false),
      'more of it': (own) => own.copyWith(sidebarExpanded: true),
    };
    for (final MapEntry(key: name, value: edit) in looks.entries) {
      await app.change(edit);
      app.expectSmooth(name);
    }
  },
  'the tool pages': (app) async {
    await app.go(AppTab.tools);
    app.forget();
    for (final name in [
      '导入与监视',
      '解析与索引',
      '模型与题录',
      '整理与查重',
      'Agent 接入',
      '调用记录',
      '主题',
      '阅读与引用',
      '快捷键',
      '备份与恢复',
    ]) {
      await app.tester.ensureVisible(find.text(name).last);
      await app.run(500);
      app.forget();
      await app.tester.tap(find.text(name).hitTestable().last);
      await app.run(900);
      app.expectSmooth('to $name');
      await app.tester.binding.handlePopRoute();
      await app.run(900);
      app.expectSmooth('back from $name');
    }
  },
  'the sample data': (app) async {
    Future<void> outAndIn(String where) async {
      app.forget();
      app.state.edits.removeDemo();
      await app.run(1500);
      app.expectSmooth('taken out on $where');
      app.state.edits.addDemo(demoBackend().library());
      await app.run(1500);
      app.expectSmooth('put in on $where');
    }

    for (final tab in AppTab.values) {
      await app.go(tab);
      await outAndIn(tab.name);
    }
    await app.go(AppTab.knowledge);
    for (final tab in KnowledgeTab.values.skip(1)) {
      app.state.read(knowledgeTabProvider.notifier).to(tab);
      await app.run(900);
      await outAndIn(tab.name);
    }
  },
  'messages': (app) async {
    showMessage('One', level: BannerLevel.success);
    await app.run(700);
    showMessage('Another, and longer than the first', level: BannerLevel.error);
    await app.run(9000);
    app.expectSmooth('one after the other');
  },
  'papers as they are worked on': (app) async {
    Future<void> through(String where) async {
      app.state.edits.editPaper(
        'p-scan',
        (own) => own.copyWith(state: IndexState.waiting),
      );
      await app.run(600);
      app.expectSmooth('one more to do, $where');
      app.state.read(queueProvider.notifier).start();
      await app.run(1200);
      app.state.read(queueProvider.notifier).pause();
      await app.run(600);
      app.expectSmooth('paused, $where');
      app.state.read(queueProvider.notifier).start();
      await app.run(4600);
      app.expectSmooth('done, $where');
      app.state.edits.editPapers([
        'p-scan',
        'm-localrev',
      ], (own) => own.copyWith(state: IndexState.waiting));
      await app.run(600);
      app.expectSmooth('to be done again, $where');
    }

    await app.go(AppTab.overview);
    app.forget();
    await through('on the overview');
    await app.go(AppTab.library);
    app.forget();
    await through('in the list');
    await app.change((own) => own.copyWith(libraryLayout: LibraryLayout.grid));
    app.forget();
    await through('among the covers');
    await app.openTool('解析与索引');
    app.forget();
    await through('on the page of the queue');
  },
  'papers that want a hand': (app) async {
    await app.openTool('整理与查重');
    app.forget();
    final before = app.state.library;
    app.state.edits.mergePapers('p-hybrid', 'p-duplicate');
    await app.run(1200);
    app.expectSmooth('merged');
    app.state.edits.restore(before, ['p-hybrid', 'p-duplicate']);
    await app.run(1200);
    app.expectSmooth('apart again');
    app.state.edits.editPaper(
      'p-overlap',
      (own) => own.copyWith(authors: const [], venue: ''),
    );
    await app.run(900);
    app.expectSmooth('one without its authors');
    app.state.edits.removePapers(app.state.library.papers.keys.toList());
    await app.run(1200);
    app.expectSmooth('nothing left to do');
  },
  'collections and tags': (app) async {
    await app.go(AppTab.library);
    app.forget();
    final added = app.state.edits.addCollection('A new one', seedColors.first);
    await app.run(900);
    app.expectSmooth('added');
    app.state.edits.putInCollection(['p-hybrid', 'p-layout'], added.id, true);
    await app.run(900);
    app.expectSmooth('two put into it');
    app.state.edits.editCollection(
      added.id,
      (own) => own.copyWith(name: 'A longer name than that'),
    );
    await app.run(900);
    app.expectSmooth('renamed');
    final before = app.state.library;
    app.state.edits.removeCollection(added.id);
    await app.run(900);
    app.expectSmooth('deleted');
    app.state.edits.restoreCollection(before, added.id);
    await app.run(900);
    app.expectSmooth('back again');
    app.state.edits.setTag(['p-hybrid'], 'something', true);
    await app.run(900);
    app.expectSmooth('tagged');
  },
  'agents, their keys and calls': (app) async {
    await app.openTool('Agent 接入');
    app.forget();
    final key = app.state.library.keys.first;
    app.state.edits.removeKey(key.id);
    await app.run(900);
    app.expectSmooth('a key deleted');
    app.state.edits.putKey(key);
    await app.run(900);
    app.expectSmooth('and there again');
    for (final serves in [false, true]) {
      await app.change((own) => own.copyWith(agentAccess: serves));
      app.expectSmooth('serving: $serves');
    }
    await app.tester.binding.handlePopRoute();
    await app.run(900);
    await app.openTool('调用记录');
    app.forget();
    app.state
        .read(callsProvider.notifier)
        .add(
          AgentCall(
            time: DateTime.now(),
            agent: '审稿助手',
            tool: 'search_evidence',
            query: 'What nobody asked before',
          ),
        );
    await app.run(900);
    app.expectSmooth('one more call');
  },
  'the graph and what is picked in it': (app) async {
    await app.go(AppTab.knowledge);
    app.state.read(knowledgeTabProvider.notifier).to(KnowledgeTab.graph);
    await app.run(3000);
    app.forget();
    void pick(KnowledgeFocus? focus) =>
        app.state.read(knowledgeFocusProvider.notifier).show(focus);
    pick((isPaper: true, id: 'p-hybrid'));
    await app.run(1200);
    app.expectSmooth('a paper');
    pick((
      isPaper: false,
      id: app.state.read(knowledgeProvider).concepts.first.id,
    ));
    await app.run(1200);
    app.expectSmooth('a concept');
    app.state.edits.removeDemo();
    await app.run(1500);
    app.expectSmooth('all of it gone');
    app.state.edits.addDemo(demoBackend().library());
    await app.run(3000);
    app.expectSmooth('all of it back');
    pick(null);
    await app.run(1200);
    app.expectSmooth('none');
    await app.tap('论文', 1500);
    app.expectSmooth('concepts only');
    await app.tap('论文', 1500);
    app.expectSmooth('papers too');
  },
};

/// Has every one of them be a test, in a window of [size].
void walkThrough(Size size) {
  setUpAll(loadFonts);
  scenes.forEach((what, scene) {
    testWidgets(what, (tester) async {
      final app = await TestApp.open(tester, size: size);
      await scene(app);
      await app.close();
    });
  });
}
