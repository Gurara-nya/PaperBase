import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/routes.dart';
import 'package:paper_base/pages/reader/reader_chat.dart';
import 'package:paper_base/pages/reader/reader_page.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';
import 'package:paper_base/widgets/blocks.dart';

import 'app.dart';

void main() {
  setUpAll(loadFonts);
  const tablet = Size(1296, 918);
  testWidgets(
    'the reader pane follows every IME frame, keeps the draft and consumes back before the PDF',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: tablet,
        platform: TargetPlatform.android,
      );
      addTearDown(app.close);
      await app.go(AppTab.library);
      unawaited(
        pushFullPage<void>(
          rootNavigatorKey.currentContext!,
          const ReaderPage(paperId: 'p-granularity'),
        ),
      );
      await app.run(1000);
      await app.tap('问答');
      final plate = find.descendant(
        of: find.byType(ReaderChat),
        matching: find.byType(FieldPlate),
      );
      final field = find.descendant(
        of: plate,
        matching: find.byType(EditableText),
      );
      await tester.tap(plate);
      await tester.enterText(field, '留着继续写的问题');
      await app.run(230);
      for (final inset in [40, 180, 310, 430, 466, 251, 422, 210, 0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset.toDouble());
        await tester.pump(TestApp.frame);
        expect(
          tablet.height - inset - tester.getRect(plate).bottom,
          closeTo(12, 1),
        );
      }
      await tester.binding.handlePopRoute();
      await app.run(1000);
      expect(find.byType(ReaderChat), findsNothing);
      expect(find.byType(ReaderPage), findsOneWidget);
      expect(app.state.read(settingsProvider).readerPanel, isTrue);
      await app.tap('打开侧栏');
      expect(tester.widget<EditableText>(field).controller.text, '留着继续写的问题');
      await tester.binding.handlePopRoute();
      await app.run(950);
      await tester.binding.handlePopRoute();
      await app.run(950);
      expect(find.byType(ReaderPage), findsNothing);
      expect(app.state.read(navProvider), AppTab.library);
    },
  );

  testWidgets(
    'system back closes library details before changing tab, and backgrounds only on a second press at home',
    (tester) async {
      final app = await TestApp.open(
        tester,
        size: tablet,
        platform: TargetPlatform.android,
      );
      addTearDown(app.close);
      var exits = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') exits++;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await app.run(680);
      }

      await app.go(AppTab.library);
      app.state.read(focusedPaperProvider.notifier).show('p-granularity');
      await app.run(950);
      await back();
      expect(app.state.read(focusedPaperProvider), isNull);
      expect(app.state.read(navProvider), AppTab.library);
      await back();
      expect(app.state.read(navProvider), AppTab.overview);
      await back();
      expect(exits, 0);
      await app.run(2100);
      await back();
      expect(exits, 0);
      await back();
      expect(exits, 1);
    },
  );
}
