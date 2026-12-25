import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/messages.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/pages/tools/shortcuts_page.dart';
import 'package:paper_base/state/state.dart';
import 'package:prism_ui/prism_ui.dart' show rootNavigatorKey;

import 'app.dart';
import 'support.dart';

typedef _Item = Map<Object?, Object?>;

/// A Mac's menu bar as the app last asked for it.
class _Bar {
  _Bar(this._tester) {
    _tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.menu,
      (call) async {
        asked++;
        menus = ((call.arguments as Map)['0'] as List).cast<_Item>();
        return null;
      },
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.menu, null),
    );
  }

  final WidgetTester _tester;
  List<_Item> menus = [];
  int asked = 0;

  static List<_Item> under(_Item menu) =>
      (menu['children'] as List? ?? const []).cast<_Item>();

  Iterable<_Item> get items => menus.expand(under);

  _Item operator [](String label) =>
      items.singleWhere((item) => item['label'] == label);

  bool offers(String label) =>
      items.any((item) => item['label'] == label && item['enabled'] == true);

  Future<void> choose(String label) async {
    expect(offers(label), isTrue, reason: label);
    await _tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.menu.name,
      SystemChannels.menu.codec.encodeMethodCall(
        MethodCall('Menu.selectedCallback', this[label]['id']),
      ),
      (_) {},
    );
  }
}

/// Writes nothing, as on a full disk, for as long as it is [full].
class _FullStore extends LibraryStore {
  _FullStore() : super(scratch());

  bool full = true;

  @override
  void write(String name, Object? Function() content) {}

  @override
  Future<void> flush() async => trouble.value = full
      ? const FileSystemException(
          'write',
          'library.json',
          OSError('磁盘空间不足', 112),
        )
      : null;
}

void main() {
  setUpAll(loadFonts);

  Future<void> check(
    WidgetTester tester,
    Future<void> Function(TestApp app, _Bar bar) act, {
    LibraryStore? store,
  }) async {
    final bar = _Bar(tester);
    final app = await TestApp.open(
      tester,
      platform: TargetPlatform.macOS,
      store: store,
    );
    await act(app, bar);
    app.expectSmooth('on the way');
    await app.close();
  }

  testWidgets('the menu bar follows what is open', (tester) async {
    await check(tester, (app, bar) async {
      await app.go(AppTab.library);
      await app.press(
        LogicalKeyboardKey.keyF,
        held: LogicalKeyboardKey.metaLeft,
      );
      expect(bar.offers('粘贴'), isTrue);
      expect(bar.offers('文库'), isTrue);
      await app.type('retrieval');
      final field = tester
          .state<EditableTextState>(find.byType(EditableText).hitTestable())
          .widget
          .controller;
      field.selection = const TextSelection.collapsed(offset: 0);
      await bar.choose('全选');
      await app.run(900);
      expect(
        field.selection,
        const TextSelection(baseOffset: 0, extentOffset: 9),
      );
      final asked = bar.asked;
      await app.press(LogicalKeyboardKey.escape);
      await app.press(LogicalKeyboardKey.escape);
      expect(bar.asked, greaterThan(asked));
      expect(bar.offers('粘贴'), isFalse);

      await bar.choose('知识');
      await app.run(900);
      expect(app.state.read(navProvider), AppTab.knowledge);
      await bar.choose('设置…');
      await app.run(900);
      expect(app.state.read(navProvider), AppTab.tools);

      await bar.choose('快捷键');
      await app.run(900);
      expect(find.byType(ShortcutsPage), findsOneWidget);
      expect(bar.offers('快捷键'), isFalse);
      expect(bar.offers('知识'), isFalse);
      expect(bar.offers('导入论文…'), isTrue);
      await bar.choose('关闭');
      await app.run(900);
      expect(find.byType(ShortcutsPage), findsNothing);
      expect(bar.offers('快捷键'), isTrue);
      expect(bar.offers('知识'), isTrue);
      expect(bar.offers('关闭窗口'), isTrue);

      final answer = confirm(
        rootNavigatorKey.currentContext!,
        title: '真的？',
        message: '想好了再说。',
      );
      await app.run(900);
      expect(bar.offers('知识'), isFalse);
      expect(bar.offers('导入论文…'), isFalse);
      expect(bar.offers('关闭'), isFalse);
      await app.press(LogicalKeyboardKey.escape);
      expect(await answer, isFalse);
      expect(bar.offers('导入论文…'), isTrue);
    });
  });

  testWidgets('the menus take over from those the app starts with', (
    tester,
  ) async {
    await check(tester, (app, bar) async {
      final start = File('macos/Runner/Base.lproj/MainMenu.xib')
          .readAsStringSync();
      expect(
        [for (final menu in bar.menus) menu['label']],
        [
          for (final title in RegExp(
            '^ {16}<menuItem title="([^"]*)"',
            multiLine: true,
          ).allMatches(start))
            title[1]!.replaceAll('APP_NAME', 'PaperBase'),
        ],
      );
      // The system's own items are looked up in it.
      const selectors = {
        PlatformProvidedMenuItemType.about: 'orderFrontStandardAboutPanel:',
        PlatformProvidedMenuItemType.quit: 'terminate:',
        PlatformProvidedMenuItemType.hide: 'hide:',
        PlatformProvidedMenuItemType.hideOtherApplications:
            'hideOtherApplications:',
        PlatformProvidedMenuItemType.showAllApplications:
            'unhideAllApplications:',
        PlatformProvidedMenuItemType.toggleFullScreen: 'toggleFullScreen:',
        PlatformProvidedMenuItemType.minimizeWindow: 'performMiniaturize:',
        PlatformProvidedMenuItemType.zoomWindow: 'performZoom:',
        PlatformProvidedMenuItemType.arrangeWindowsInFront: 'arrangeInFront:',
      };
      final wanted = {
        for (final item in bar.items)
          if (item['platformProvidedMenu'] case final int index)
            PlatformProvidedMenuItemType.values[index],
      };
      expect(wanted, {
        ...selectors.keys,
        PlatformProvidedMenuItemType.servicesSubmenu,
      });
      for (final selector in selectors.values) {
        expect(start, contains('selector="$selector"'));
      }
      expect(start, contains('systemMenu="services"'));
    });
  });

  testWidgets('the app ends once everything is written, or when told so', (
    tester,
  ) async {
    final store = _FullStore();
    await check(tester, store: store, (app, bar) async {
      for (final (button, response) in [
        ('取消', AppExitResponse.cancel),
        ('仍然关闭', AppExitResponse.exit),
      ]) {
        final answer = tester.binding.handleRequestAppExit();
        await app.run(900);
        expect(find.textContaining('磁盘空间不足'), findsWidgets);
        await app.tap(button);
        expect(await answer, response);
      }
      store.full = false;
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
    });
  });
}
