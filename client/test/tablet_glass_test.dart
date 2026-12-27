import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';
import 'package:paper_base/widgets/tablet_navigation.dart';
import 'package:prism_ui/lens_content.dart';

import 'app.dart';

Finder _rail(Type type) => find.descendant(
  of: find.byType(TabletNavigation),
  matching: find.byType(type),
);

Finder _label(String name) => find
    .descendant(of: find.byType(TabletNavigation), matching: find.text(name))
    .hitTestable();

Future<TestApp> _open(
  WidgetTester tester, {
  Size size = const Size(1200, 850),
  GlassLook glass = GlassLook.clear,
}) async {
  final app = await TestApp.open(
    tester,
    size: size,
    platform: TargetPlatform.android,
    settings: AppSettings(autoIndex: false, glass: glass),
  );
  addTearDown(app.close);
  return app;
}

void main() {
  setUpAll(loadFonts);
  testWidgets(
    'each tablet label and icon stay centered and apart throughout a fold',
    (tester) async {
      final app = await _open(tester);
      final dock = _rail(FloatingNavigationBar);
      final icon = find
          .descendant(
            of: dock,
            matching: find.byWidgetPredicate(
              (w) => w is GlyphIcon && w.glyph == AppTab.library.glyph,
            ),
          )
          .first;
      final label = _label('文库');
      void check({bool settled = false}) {
        final a = tester.getRect(icon);
        final b = tester.getRect(label);
        expect(a.overlaps(b), isFalse, reason: 'overlap during fold: $a / $b');
        final bounds = tester.getRect(dock);
        final both = a.expandToInclude(b);
        expect(
          bounds.contains(both.topLeft) && bounds.contains(both.bottomRight),
          isTrue,
        );
        if (settled) expect(both.center.dx, closeTo(bounds.center.dx, 1));
      }

      check(settled: true);
      for (final name in ['收起导航栏', '展开导航栏']) {
        await tester.tap(app.named(name));
        for (var i = 0; i < 70; i++) {
          await tester.pump(const Duration(milliseconds: 12));
          check();
        }
        check(settled: true);
      }
    },
  );

  testWidgets(
    'only a committed side press changes pages and reduced motion skips refraction',
    (tester) async {
      final app = await _open(tester, glass: GlassLook.frosted);
      final target = tester.getCenter(_label('文库'));
      final finger = await tester.startGesture(target);
      await app.run(95);
      expect(_rail(LensContent), findsOneWidget);
      await finger.moveTo(target + const Offset(280, 0));
      await finger.up();
      await app.run(800);
      expect(app.state.read(navProvider), AppTab.overview);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pump();
      final reduced = await tester.startGesture(target);
      await app.run(150);
      expect(_rail(LensContent), findsNothing);
      await reduced.up();
      await app.run(500);
      expect(app.state.read(navProvider), AppTab.library);
    },
  );
  testWidgets(
    'the smaller tablet rail uses the phone dock glass while keeping generous targets',
    (tester) async {
      final app = await _open(tester);
      final rail = find.byType(TabletNavigation);
      expect(tester.getSize(rail).width, inInclusiveRange(165, 184));
      expect(_rail(FloatingNavigationBar), findsOneWidget);
      expect(_rail(LiquidGlass), findsWidgets);
      final library = tester.getCenter(_label('文库'));
      final notes = tester.getCenter(_label('笔记'));
      expect((notes.dy - library.dy) / 2, inInclusiveRange(48, 56));
      final finger = await tester.startGesture(notes);
      await app.run(120);
      expect(_rail(LensGlass), findsOneWidget);
      expect(_rail(LensContent), findsOneWidget);
      final lift = tester.widget<LensGlass>(_rail(LensGlass)).lift;
      expect(lift, greaterThan(0));
      expect(app.state.read(navProvider), AppTab.overview);
      await finger.up();
      await app.run(920);
      expect(app.state.read(navProvider), AppTab.notes);
      expect(_rail(LensContent), findsNothing);
      await app.tap('收起导航栏');
      expect(tester.getSize(rail).width, inInclusiveRange(76, 86));
      expect(
        tester.getCenter(_label('知识')).dy - tester.getCenter(_label('文库')).dy,
        inInclusiveRange(62, 72),
      );
      for (final tab in AppTab.primary) {
        expect(_label(tab.label), findsOneWidget);
      }
    },
  );

  testWidgets(
    'dragging previews destinations, releases only once and cancels without a change',
    (tester) async {
      final app = await _open(tester, size: const Size(800, 1120));
      final top = tester.getCenter(_label('概览'));
      final bottom = tester.getCenter(_label('工具'));
      final mid = tester.getCenter(_label('知识'));
      final changed = <AppTab>[];
      final sub = app.state.listen(navProvider, (_, next) => changed.add(next));
      addTearDown(sub.close);
      final drag = await tester.startGesture(top);
      await app.run(110);
      await drag.moveTo(bottom);
      await app.run(160);
      expect(_rail(LensGlass), findsOneWidget);
      expect(tester.getCenter(_rail(LensGlass)).dy, greaterThan(mid.dy));
      await drag.moveTo(mid);
      await app.run(260);
      expect(changed, isEmpty);
      await drag.up();
      await app.run(770);
      expect(changed, [AppTab.knowledge]);
      final cancel = await tester.startGesture(top);
      await app.run(90);
      await cancel.moveTo(bottom);
      await app.run(110);
      await cancel.cancel();
      await app.run(800);
      expect(changed, [AppTab.knowledge]);
      expect(_rail(LensContent), findsNothing);
      expect(find.semantics.byLabel('文库'), findsOne);
    },
  );

  testWidgets(
    'quick opposite touches retarget the same floating lens in place',
    (tester) async {
      final app = await _open(tester);
      final first = tester.getCenter(_label('概览'));
      final last = tester.getCenter(_label('工具'));
      final tap = await tester.startGesture(last);
      await app.run(65);
      await tap.up();
      await app.run(45);
      final lens = _rail(LensGlass);
      expect(lens, findsOneWidget);
      final before = tester.getCenter(lens);
      final back = await tester.startGesture(first);
      await tester.pump();
      final after = tester.getCenter(lens);
      expect((after - before).distance, lessThan(1.5));
      await app.run(40);
      await back.up();
      await app.run(960);
      expect(app.state.read(navProvider), AppTab.overview);
      expect(_rail(LensContent), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('opaque contacts and a short scrollable rail are safe', (
    tester,
  ) async {
    final app = await _open(
      tester,
      size: const Size(730, 320),
      glass: GlassLook.opaque,
    );
    expect(_rail(LiquidGlass), findsNothing);
    final p = tester.getCenter(_label('文库'));
    await tester.timedDragFrom(
      p,
      const Offset(0, -116),
      const Duration(milliseconds: 480),
    );
    await app.run(550);
    expect(
      app.state.read(navProvider),
      AppTab.overview,
      reason: 'scrolling the rail must not switch the page',
    );
    await tester.ensureVisible(
      find
          .descendant(
            of: find.byType(TabletNavigation),
            matching: find.text('工具'),
          )
          .first,
    );
    await app.run(380);
    final bottom = tester.getCenter(_label('工具'));
    final touch = await tester.startGesture(
      bottom,
      kind: PointerDeviceKind.touch,
    );
    await app.run(130);
    expect(_rail(LiquidGlass), findsNothing);
    await touch.up();
    await app.run(730);
    expect(app.state.read(navProvider), AppTab.tools);
  });
}
