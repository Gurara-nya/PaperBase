/// What the page of shortcuts promises, and where Escape leads.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/routes.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/pages/library/paper_tile.dart';
import 'package:paper_base/pages/paper/paper_page.dart';
import 'package:paper_base/pages/review/review_detail.dart';
import 'package:paper_base/state/state.dart';
import 'package:paper_base/ui/ui.dart';

import 'app.dart';
import 'support.dart';

const _control = LogicalKeyboardKey.controlLeft;
const _escape = LogicalKeyboardKey.escape;

void main() {
  setUpAll(loadFonts);

  Future<void> check(
    WidgetTester tester,
    Future<void> Function(TestApp app) body, {
    Size size = TestApp.wide,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    final app = await TestApp.open(tester, size: size, platform: platform);
    await body(app);
    await app.close();
  }

  testWidgets('Ctrl and a digit goes to a page', (tester) async {
    await check(tester, (app) async {
      const digits = [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
      ];
      for (final (index, digit) in digits.indexed) {
        await app.press(digit, held: _control, milliseconds: 500);
        expect(app.state.read(navProvider), AppTab.values[index]);
      }
    });
  });

  group('in the library', () {
    testWidgets('arrows go through the papers and Escape lets go', (
      tester,
    ) async {
      await check(tester, (app) async {
        await app.go(AppTab.library);
        final papers = app.state.read(visiblePapersProvider);
        String? shown() => app.state.read(focusedPaperProvider);
        await app.press(LogicalKeyboardKey.arrowDown);
        expect(shown(), papers[0].id);
        await app.press(LogicalKeyboardKey.arrowRight);
        expect(shown(), papers[1].id);
        await app.press(LogicalKeyboardKey.arrowLeft);
        expect(shown(), papers[0].id);
        double left() => tester
            .getTopLeft(
              find.byWidgetPredicate(
                (widget) => widget is PaperTile && widget.paperId == shown(),
              ),
            )
            .dx;
        final column = left();
        await app.press(LogicalKeyboardKey.arrowDown);
        expect(shown(), isNot(papers[0].id));
        expect(left(), column, reason: 'the one below');
        await app.press(LogicalKeyboardKey.arrowUp);
        expect(shown(), papers[0].id);
        await app.press(LogicalKeyboardKey.keyA, held: _control);
        expect(app.state.read(selectionProvider), hasLength(papers.length));
        await app.press(_escape);
        expect(app.state.read(selectionProvider), isEmpty);
        expect(shown(), papers[0].id, reason: 'one thing at a time');
        await app.press(_escape);
        expect(shown(), isNull);
      });
    });

    testWidgets('Delete removes and the message puts back', (tester) async {
      await check(tester, (app) async {
        await app.go(AppTab.library);
        await app.press(LogicalKeyboardKey.arrowDown);
        final id = app.state.read(focusedPaperProvider)!;
        final before = app.state.library.papers.keys.toList();
        await app.press(LogicalKeyboardKey.delete);
        expect(app.state.library.papers.keys, isNot(contains(id)));
        await tester.tap(find.textContaining('撤销').hitTestable());
        await app.run(900);
        expect(app.state.library.papers.keys, before);
      });
    });

    testWidgets('Ctrl F searches, Enter goes on to what it found', (
      tester,
    ) async {
      await check(tester, (app) async {
        await app.go(AppTab.library);
        final all = app.state.read(visiblePapersProvider).length;
        await app.press(LogicalKeyboardKey.keyF, held: _control);
        await app.type('retrieval');
        final found = app.state.read(visiblePapersProvider);
        expect(found.length, inExclusiveRange(0, all));
        await app.press(LogicalKeyboardKey.enter);
        await app.press(LogicalKeyboardKey.arrowDown);
        expect(app.state.read(focusedPaperProvider), found.first.id);
        await app.press(_escape);
        expect(app.state.read(focusedPaperProvider), isNull);
        expect(app.state.read(visiblePapersProvider), hasLength(found.length));
        await app.press(_escape);
        expect(app.state.read(visiblePapersProvider), hasLength(all));
      });
    });

    testWidgets('its keys do nothing from another page', (tester) async {
      await check(tester, (app) async {
        await app.go(AppTab.library);
        await app.go(AppTab.knowledge);
        await app.press(LogicalKeyboardKey.keyA, held: _control);
        await app.press(LogicalKeyboardKey.delete);
        expect(app.state.read(selectionProvider), isEmpty);
        await app.go(AppTab.library);
        await app.press(LogicalKeyboardKey.keyA, held: _control);
        expect(app.state.read(selectionProvider), isNotEmpty);
      });
    });

    testWidgets('a search is over where the window gets too narrow for it', (
      tester,
    ) async {
      await check(tester, (app) async {
        await app.go(AppTab.library);
        final all = app.state.read(visiblePapersProvider).length;
        await app.press(LogicalKeyboardKey.keyF, held: _control);
        await app.type('retrieval');
        await app.dragTo(520);
        final shown = app.state.read(visiblePapersProvider).length;
        final field = find.byType(EditableText).hitTestable();
        // Either both the text and what it finds are there, or neither is.
        expect(
          shown == all,
          field.evaluate().isEmpty ||
              tester.widget<EditableText>(field.first).controller.text.isEmpty,
        );
      });
    });
  });

  group('a page over a tab', () {
    Future<void> open(TestApp app) async {
      await app.go(AppTab.library);
      pushPage<void>(
        app.tester.element(find.byType(Scaffold).first),
        const PaperPage(paperId: 'p-hybrid'),
      );
      await app.run(900);
      expect(find.byType(PaperPage), findsOneWidget);
    }

    for (final (name, size) in [
      ('on a desktop', TestApp.wide),
      ('on a phone', TestApp.phone),
    ]) {
      testWidgets('is left by Escape and by Alt with an arrow, $name', (
        tester,
      ) async {
        await check(tester, size: size, (app) async {
          await open(app);
          await app.press(_escape);
          expect(find.byType(PaperPage), findsNothing);
          await open(app);
          await app.press(
            LogicalKeyboardKey.arrowLeft,
            held: LogicalKeyboardKey.altLeft,
          );
          expect(find.byType(PaperPage), findsNothing);
        });
      });
    }

    testWidgets('keeps an Escape that ends writing', (tester) async {
      await check(tester, (app) async {
        await open(app);
        await app.tap('笔记');
        final field = find.byType(EditableText).hitTestable().last;
        await tester.tap(field);
        await app.run(500);
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
        await app.press(_escape);
        expect(find.byType(PaperPage), findsOneWidget);
        await app.press(_escape);
        expect(find.byType(PaperPage), findsNothing);
      });
    });

    testWidgets('a name it refuses keeps the cursor', (tester) async {
      await check(tester, (app) async {
        await open(app);
        await tester.ensureVisible(find.text('标题').last);
        await app.run(500);
        await app.tap('标题');
        final field = find.byType(EditableText).hitTestable().last;
        await app.type('');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await app.run(900);
        expect(find.text('标题不能为空'), findsOneWidget);
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
        await app.type('Another title');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await app.run(900);
        expect(app.state.library.papers['p-hybrid']!.title, 'Another title');
      });
    });
  });

  testWidgets('a Mac has the same by ⌘, and ⌥ left to its text fields', (
    tester,
  ) async {
    const command = LogicalKeyboardKey.metaLeft;
    await check(tester, platform: TargetPlatform.macOS, (app) async {
      await app.press(LogicalKeyboardKey.digit2, held: _control);
      expect(app.state.read(navProvider), AppTab.overview);
      await app.press(LogicalKeyboardKey.digit2, held: command);
      expect(app.state.read(navProvider), AppTab.library);

      await app.press(LogicalKeyboardKey.arrowDown);
      final id = app.state.read(focusedPaperProvider)!;
      await app.press(LogicalKeyboardKey.backspace);
      expect(app.state.library.papers.keys, contains(id));
      await app.press(LogicalKeyboardKey.backspace, held: command);
      expect(app.state.library.papers.keys, isNot(contains(id)));
      await app.press(LogicalKeyboardKey.keyA, held: command);
      expect(
        app.state.read(selectionProvider),
        hasLength(app.state.read(visiblePapersProvider).length),
      );
      await app.press(_escape);

      pushPage<void>(
        tester.element(find.byType(Scaffold).first),
        const PaperPage(paperId: 'p-hybrid'),
      );
      await app.run(900);
      await app.press(
        LogicalKeyboardKey.arrowLeft,
        held: LogicalKeyboardKey.altLeft,
      );
      expect(find.byType(PaperPage), findsOneWidget);
      await app.press(LogicalKeyboardKey.bracketLeft, held: command);
      expect(find.byType(PaperPage), findsNothing);

      await app.openTool('快捷键');
      expect(find.text('⌘ ⌫'), findsOneWidget);
      expect(find.textContaining('Ctrl'), findsNothing);
    });
  });

  testWidgets('letters and arrows decide on what a review found', (
    tester,
  ) async {
    await check(tester, (app) async {
      await app.go(AppTab.review);
      final id = app.state.library.reviews.first.id;
      await tester.tap(find.text(app.state.library.reviews.first.title).last);
      await app.run(900);
      expect(find.byType(ReviewDetailPage), findsOneWidget);
      List<Finding> findings() => app.state.library.reviews.first.findings;
      Decision of(String finding) =>
          findings().firstWhere((entry) => entry.id == finding).decision;
      await app.press(LogicalKeyboardKey.arrowDown);
      await app.press(LogicalKeyboardKey.keyA);
      final accepted = findings()
          .where((entry) => entry.decision == Decision.accepted)
          .map((entry) => entry.id)
          .toSet();
      expect(accepted, isNotEmpty);
      await app.press(LogicalKeyboardKey.arrowDown);
      await app.press(LogicalKeyboardKey.keyX);
      expect(
        findings().where((entry) => entry.decision == Decision.dismissed),
        isNotEmpty,
      );
      expect(of(accepted.first), Decision.accepted);
      await app.press(_escape);
      expect(find.byType(ReviewDetailPage), findsOneWidget, reason: 'its pane');
      await app.press(_escape);
      expect(find.byType(ReviewDetailPage), findsNothing);
      expect(app.state.library.reviews.first.id, id);
    });
  });
}
