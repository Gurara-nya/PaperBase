import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/pages/library/library_page.dart';
import 'package:paper_base/pages/knowledge/knowledge_page.dart';
import 'package:paper_base/pages/notes/notes_page.dart';
import 'package:paper_base/pages/library/paper_tile.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/dash/card.dart';
import 'package:paper_base/ui/ui.dart';
import 'package:paper_base/widgets/chip_strip.dart';
import 'package:paper_base/widgets/count_chip.dart';
import 'package:paper_base/widgets/plate.dart';
import 'package:paper_base/widgets/tablet_navigation.dart';
import 'package:paper_base/widgets/marks.dart';
import 'package:prism_ui/lens_content.dart';

import 'app.dart';

Finder _inside(Type parent, Type child) => find
    .descendant(of: find.byType(parent), matching: find.byType(child))
    .first;
Finder _title(String title) =>
    find.descendant(of: find.byType(AppBar), matching: find.text(title)).first;

Future<TestApp> _open(
  WidgetTester tester, {
  bool expanded = true,
  Size size = const Size(1296, 917),
  double scale = 1,
  TargetPlatform platform = TargetPlatform.android,
  GlassLook glass = GlassLook.clear,
}) async {
  tester.view.padding = const FakeViewPadding(top: 40, bottom: 22);
  tester.view.viewPadding = const FakeViewPadding(top: 40, bottom: 22);
  addTearDown(tester.view.resetPadding);
  addTearDown(tester.view.resetViewPadding);
  final app = await TestApp.open(
    tester,
    size: size,
    platform: platform,
    settings: AppSettings(
      autoIndex: false,
      sidebarExpanded: expanded,
      libraryLayout: LibraryLayout.list,
      glass: glass,
      textScale: scale,
    ),
  );
  addTearDown(app.close);
  return app;
}

void _home(WidgetTester tester, TestApp app) {
  final rail = tester.getRect(_inside(TabletNavigation, FloatingNavigationBar));
  final cards = find.byType(DashboardCard);
  final first = tester.getRect(cards.first);
  final title = tester.getRect(_title('概览'));
  final plus = tester.getRect(app.named('添加论文'));
  expect(
    title.left,
    closeTo(first.left, .5),
    reason: 'overview title and content',
  );
  expect(
    plus.right,
    closeTo(first.right, .5),
    reason: 'add button and content',
  );
  expect(rail.top, closeTo(first.top, .5), reason: 'sidebar and overview top');
  expect(first.left - rail.right, closeTo(12, .5));
  expect(rail.left, closeTo(tester.view.physicalSize.width - first.right, .5));
  expect(tester.getRect(cards.at(1)).top - first.bottom, closeTo(12, .5));
}

void _library(WidgetTester tester, {bool grid = false}) {
  final rail = tester.getRect(_inside(TabletNavigation, FloatingNavigationBar));
  final plate = _inside(ChipStrip, Plate);
  final top = tester.getRect(plate);
  final chip = tester.getRect(find.byType(CountChip).first);
  final tiles = find.byType(PaperTile);
  final first = tester.getRect(tiles.first);
  final second = tester.getRect(tiles.at(1));
  expect(
    top.top,
    closeTo(rail.top, .5),
    reason: 'both glass panels start on the same line',
  );
  expect(
    top.left - rail.right,
    closeTo(12, .5),
    reason: 'one gutter between surfaces',
  );
  expect(tester.getRect(_title('文库')).left, closeTo(top.left, .5));
  expect(first.left, closeTo(top.left, .5));
  expect(tester.view.physicalSize.width - top.right, closeTo(rail.left, .5));
  expect(first.top - top.bottom, closeTo(12, .5));
  if (grid) {
    expect(second.left - first.right, closeTo(12, .5));
  } else {
    expect(first.right, closeTo(top.right, .5));
    expect(second.top - first.bottom, closeTo(12, .5));
  }
  expect(tester.widget<Plate>(plate).radius, isNull);
  expect(top.height, closeTo(56, .5));
  expect(chip.top - top.top, closeTo(6, .5));
  expect(chip.left - top.left, closeTo(6, .5));
  expect(top.bottom - chip.bottom, closeTo(6, .5));
  expect(chip.height, greaterThanOrEqualTo(44));
  final fill = tester.widget<PressSurface>(_inside(CountChip, PressSurface));
  expect(fill.shape, const StadiumBorder());
}

void main() {
  setUpAll(loadFonts);
  testWidgets(
    'crossing a column threshold starts from the last visible tile edge',
    (tester) async {
      final app = await _open(
        tester,
        size: const Size(560, 828),
        platform: TargetPlatform.windows,
      );
      app.state
          .read(settingsProvider.notifier)
          .change((s) => s.copyWith(libraryLayout: LibraryLayout.grid));
      await app.go(AppTab.library);
      final second = find.byType(PaperTile).at(1);
      final edge = tester.getRect(second).right;
      expect(edge, closeTo(540, .5));
      tester.view.physicalSize = const Size(568, 828);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(second).right, closeTo(edge, 1));
      await app.run(950);
      expect(tester.getRect(second).right, lessThan(edge - 100));
    },
  );

  testWidgets('a wide desktop caps title, content and action together', (
    tester,
  ) async {
    final app = await _open(
      tester,
      size: const Size(1728, 972),
      platform: TargetPlatform.windows,
    );
    final card = tester.getRect(find.byType(DashboardCard).first);
    expect(card.width, closeTo(1080, .5));
    expect(tester.getRect(_title('概览')).left, closeTo(card.left, .5));
    expect(tester.getRect(app.named('添加论文')).right, closeTo(card.right, .5));
  });
  testWidgets(
    'rail and capsule filters share the same top and selection height',
    (tester) async {
      final app = await _open(tester);
      final rail = _inside(TabletNavigation, FloatingNavigationBar);
      final dock = tester.widget<FloatingNavigationBar>(rail);
      expect(dock.panelRadius, 20);
      expect(dock.selectionInset, 6);
      final pane = tester.widget<LiquidGlass>(
        _inside(FloatingNavigationBar, LiquidGlass),
      );
      expect(pane.borderRadius, BorderRadius.circular(20));
      final band = tester.getRect(rail);
      final finger = await tester.startGesture(
        band.topCenter + const Offset(0, 26),
      );
      await app.run(160);
      final lens = tester.widget<LensGlass>(
        _inside(FloatingNavigationBar, LensGlass),
      );
      expect(lens.radius, 14);
      expect(
        tester
            .widget<LensContent>(_inside(FloatingNavigationBar, LensContent))
            .radius,
        14,
      );
      await finger.up();
      await app.run(850);
      final selection = find.descendant(
        of: rail,
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is ShapeDecoration &&
              (w.decoration as ShapeDecoration).shape == AppShape.all(14) &&
              ((w.decoration as ShapeDecoration).color?.a ?? 0) > 0,
        ),
      );
      final picked = tester.getRect(selection.first);
      expect(picked.left - band.left, closeTo(6, .5));
      expect(picked.top - band.top, closeTo(6, .5));
      expect(band.right - picked.right, closeTo(6, .5));
      await app.go(AppTab.library);
      final all = tester.getRect(find.byType(CountChip).first);
      expect(all.top, closeTo(picked.top, .5));
      expect(all.height, closeTo(picked.height, .5));
    },
  );

  testWidgets(
    'top-level titles and first controls share one left edge during tab changes',
    (tester) async {
      final app = await _open(tester);
      final content = tester.getRect(find.byType(DashboardCard).first);
      for (final tab in [
        AppTab.library,
        AppTab.knowledge,
        AppTab.notes,
        AppTab.tools,
      ]) {
        await app.go(tab);
        final title = tester.getRect(_title(tab.label));
        expect(title.left, closeTo(content.left, .5), reason: tab.label);
        if (tab == AppTab.tools) continue;
        // A segmented control takes the taps in front of its glass track.
        final page = switch (tab) {
          AppTab.library => LibraryPage,
          AppTab.knowledge => KnowledgePage,
          AppTab.notes => NotesPage,
          _ => throw StateError('unexpected tab'),
        };
        final strip = tester.getRect(_inside(page, Plate));
        expect(strip.left, closeTo(content.left, .5), reason: tab.label);
        expect(strip.top, closeTo(content.top, .5), reason: tab.label);
      }
    },
  );

  testWidgets(
    'large type does not truncate indexing status or collide with progress',
    (tester) async {
      final app = await _open(tester, size: const Size(1024, 768), scale: 1.35);
      await app.go(AppTab.library);
      final rows = find.descendant(
        of: find.byType(PaperTile),
        matching: find.byType(StatePill),
      );
      final labels = find.descendant(of: rows, matching: find.byType(RichText));
      expect(labels, findsWidgets);
      for (final p in tester.renderObjectList<RenderParagraph>(labels)) {
        expect(p.didExceedMaxLines, isFalse, reason: p.text.toPlainText());
      }
    },
  );

  testWidgets(
    'rail changes do not detach home cards from their title across frames',
    (tester) async {
      final app = await _open(tester, expanded: false);
      for (final name in ['展开导航栏', '收起导航栏']) {
        await tester.tap(app.named(name));
        for (var i = 0; i < 52; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          final card = tester.getRect(find.byType(DashboardCard).first);
          final title = tester.getRect(_title('概览'));
          final plus = tester.getRect(app.named('添加论文'));
          expect(title.left, closeTo(card.left, 1), reason: 'frame $i');
          expect(plus.right, closeTo(card.right, 1), reason: 'frame $i');
        }
      }
    },
  );
  testWidgets(
    'collapsed and expanded tablet home share the title and action edges',
    (tester) async {
      final app = await _open(tester, expanded: false);
      _home(tester, app);
      await app.tap('展开导航栏');
      _home(tester, app);
    },
  );
  for (final glass in [GlassLook.clear, GlassLook.frosted, GlassLook.opaque]) {
    testWidgets(
      'filter ends stay round during selection and scrolling ($glass)',
      (tester) async {
        // Force overflow so the end mask is exercised with scrolled content.
        final app = await _open(
          tester,
          glass: glass,
          size: const Size(910, 740),
        );
        await app.go(AppTab.library);
        final strip = find.byType(ChipStrip);
        final plate = _inside(ChipStrip, Plate);
        final bounds = tester.getRect(plate);
        expect(tester.widget<Plate>(plate).radius, isNull);
        if (glass == GlassLook.opaque) {
          final paint = tester.widget<DecoratedBox>(
            _inside(Plate, DecoratedBox),
          );
          final border = (paint.decoration as ShapeDecoration).shape;
          expect(border, const StadiumBorder());
        } else {
          final pane = tester.widget<LiquidGlass>(
            _inside(ChipStrip, LiquidGlass),
          );
          expect(pane.borderRadius, isNull);
        }
        final clip = find.descendant(
          of: strip,
          matching: find.byWidgetPredicate(
            (w) =>
                w is ClipRRect &&
                w.borderRadius == AppRadius.full &&
                w.child is ShaderMask,
          ),
        );
        expect(clip, findsOneWidget);
        final row = tester.getRect(clip);
        expect(row.top, closeTo(bounds.top + 6, .5));
        expect(row.height, closeTo(44, .5));
        final chips = find.descendant(
          of: strip,
          matching: find.byType(CountChip),
        );
        expect(chips.evaluate().length, greaterThan(5));
        void checkEnds() {
          for (final element
              in find
                  .descendant(of: chips, matching: find.byType(PressSurface))
                  .evaluate()) {
            final surface = element.widget as PressSurface;
            final rect = Offset.zero & element.size!;
            expect(surface.shape, const StadiumBorder());
            final outline = surface.shape.getOuterPath(rect);
            for (final x in [1.0, rect.width - 1]) {
              expect(outline.contains(Offset(x, rect.height / 2)), isTrue);
              expect(outline.contains(Offset(x, rect.height / 4)), isFalse);
              expect(outline.contains(Offset(x, rect.height * 3 / 4)), isFalse);
            }
          }
          expect(tester.getRect(plate), bounds);
        }

        checkEnds();
        await tester.tap(chips.at(1));
        await app.run(80);
        checkEnds();
        await app.run(680);
        expect(tester.widget<CountChip>(chips.at(1)).selected, isTrue);
        await tester.tap(chips.first);
        await app.run(680);
        expect(tester.widget<CountChip>(chips.first).selected, isTrue);
        final scroll = _inside(ChipStrip, SingleChildScrollView);
        expect(
          tester
              .widget<SingleChildScrollView>(scroll)
              .controller!
              .position
              .maxScrollExtent,
          greaterThan(0),
        );
        await tester.drag(clip, const Offset(-480, 0));
        await app.run(950);
        expect(tester.getRect(chips.first).left, lessThan(row.left));
        checkEnds();
      },
    );
  }

  testWidgets('library rail, filters, list and grid have a single rhythm', (
    tester,
  ) async {
    final app = await _open(tester);
    await app.go(AppTab.library);
    _library(tester);
    await app.tap('收起导航栏');
    _library(tester);
    await app.tap('封面网格');
    _library(tester, grid: true);
  });
  testWidgets('opaque portrait with large text keeps the same page grid', (
    tester,
  ) async {
    final app = await _open(
      tester,
      size: const Size(800, 1160),
      glass: GlassLook.opaque,
      scale: 1.35,
      platform: TargetPlatform.iOS,
    );
    _home(tester, app);
    await app.go(AppTab.library);
    _library(tester);
  });
}
