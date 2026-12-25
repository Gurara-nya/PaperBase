import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/start_trouble.dart';

import '../tool/jumps.dart';
import 'app.dart';

const _noDrive = FileSystemException(
  'Creation failed',
  r'Z:\PaperBase\papers',
  OSError('系统找不到指定的路径。', 3),
);

void main() {
  setUpAll(loadFonts);

  testWidgets('a library that cannot be opened is told, tried again and '
      'replaced', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = TestApp.wide;
    addTearDown(tester.view.reset);

    final watch = JumpWatch();
    final jumps = <String>[];
    Future<void> run(int milliseconds) async {
      for (var at = 0; at < milliseconds; at += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        jumps.addAll(
          watch.look(RendererBinding.instance.renderViews.first, 16),
        );
      }
    }

    final asked = <String?>[];
    await tester.pumpWidget(
      StartTrouble(
        error: _noDrive,
        choose: () async => r'D:\PaperBase',
        open: ({folder}) async {
          asked.add(folder);
          if (folder == null) {
            throw _noDrive;
          }
          return const ColoredBox(
            key: Key('library'),
            color: Color(0xFFEEEEEE),
          );
        },
      ),
    );
    await run(1500);
    expect(find.text('打不开文库'), findsOneWidget);
    expect(find.text('Z:\\PaperBase\\papers\n系统找不到指定的路径'), findsOneWidget);

    jumps.clear();
    await tester.tap(find.text('再试一次'));
    await run(100);
    // A second press meanwhile is none.
    await tester.tap(find.text('再试一次'), warnIfMissed: false);
    await run(900);
    expect(asked, [null]);
    expect(find.text('打不开文库'), findsOneWidget);

    await tester.tap(find.text('换个文件夹'));
    await run(560);
    expect(asked, [null, r'D:\PaperBase']);
    expect(find.byKey(const Key('library')), findsOneWidget);
    expect(find.text('打不开文库'), findsOneWidget, reason: 'fades out');
    await run(900);
    expect(find.text('打不开文库'), findsNothing);
    expect(jumps, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('anything else that goes wrong is told too', (tester) async {
    await tester.pumpWidget(
      StartTrouble(
        error: StateError('no engine'),
        open: ({folder}) => Completer<Widget>().future,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('PaperBase 没能启动'), findsOneWidget);
    expect(find.textContaining('no engine'), findsOneWidget);
  });
}
