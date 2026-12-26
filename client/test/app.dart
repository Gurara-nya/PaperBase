import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/app/application.dart';
import 'package:paper_base/data/backend.dart';
import 'package:paper_base/data/openai_service.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:prism_ui/theme_data.dart' show systemFontOf;

import '../tool/jumps.dart';
import 'support.dart';

/// Keeps everything in memory: a test's own time does not wait for files.
class _NoStore extends LibraryStore {
  _NoStore() : super(scratch());

  @override
  void write(String name, Json Function() content) {}

  @override
  Future<void> flush() async {}
}

/// Has text take about the room it does on a screen: Latin letters that of a
/// real font, Chinese ones, which that font has not got, a square each.
Future<void> loadFonts() async {
  final font = File(
    p.join(
      Platform.environment['FLUTTER_ROOT']!,
      'bin/cache/artifacts/material_fonts/roboto-regular.ttf',
    ),
  ).readAsBytesSync();
  final data = ByteData.sublistView(font);
  final tables = {
    for (var at = 12; at < 12 + data.getUint16(4) * 16; at += 16)
      String.fromCharCodes(font, at, at + 4): data.getUint32(at + 8),
  };
  // What stands for a missing letter gets the width of an em.
  data.setUint16(tables['hmtx']!, data.getUint16(tables['head']! + 18));
  for (final family in {
    for (final platform in TargetPlatform.values) systemFontOf(platform).family,
  }) {
    await (FontLoader(family)..addFont(Future.value(data))).load();
  }
}

/// The whole app with the sample library, frame by frame.
class TestApp {
  TestApp._(this.tester, this.state);

  final WidgetTester tester;
  final ProviderContainer state;
  final _watch = JumpWatch();

  /// What changed place or size, appeared or was gone within one frame.
  final jumps = <String>[];

  static const wide = Size(1280, 828);
  static const phone = Size(416, 828);
  static const frame = Duration(milliseconds: 16);

  static Future<TestApp> open(
    WidgetTester tester, {
    Size size = wide,
    AppSettings settings = const AppSettings(autoIndex: false),
    Library? library,
    PaperBackend? answering,
    OpenAiService? mockAi,
    LibraryStore? store,
    TargetPlatform platform = TargetPlatform.windows,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    // No engine to draw pages with, so covers stay blank.
    Pdfrx.loadAsset = (_) => Completer<Uint8List>().future;
    final backend = demoBackend();
    final demo = backend.library();
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    final state = ProviderContainer(
      overrides: [
        storeProvider.overrideWithValue(store ?? _NoStore()),
        savedLibraryProvider.overrideWithValue(
          library ??
              Library(
                papers: {for (final paper in demo.papers) paper.id: paper},
                collections: demo.collections,
                highlights: demo.highlights,
                reviews: demo.reviews,
                keys: demo.keys,
              ),
        ),
        savedSettingsProvider.overrideWithValue(settings),
        backendProvider.overrideWithValue(answering ?? backend),
        if (mockAi != null) ...[
          savedAiApiKeyProvider.overrideWithValue('offline-test'),
          openAiServiceProvider.overrideWithValue(mockAi),
        ],
      ],
    );
    addTearDown(state.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: state, child: const Application()),
    );
    final app = TestApp._(tester, state);
    await app.run(1500);
    app.forget();
    return app;
  }

  /// Lets [milliseconds] go by, looking at every frame.
  Future<void> run(int milliseconds) async {
    for (var at = 0; at < milliseconds; at += frame.inMilliseconds) {
      await tester.pump(frame);
      for (final line in _look()) {
        jumps.add('$at ms: $line');
      }
    }
  }

  List<String> _look() =>
      _watch.look(RendererBinding.instance.renderViews.first, 16);

  /// Starts afresh from what is on the screen now.
  void forget() {
    _watch.reset();
    for (var frame = 0; frame < JumpWatch.settling; frame++) {
      _look();
    }
    jumps.clear();
  }

  /// What stands under a [name] and can be clicked: a button by its tooltip or
  /// label, or the text itself.
  Finder named(String name) {
    final button = find
        .byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              (widget.properties.label == name ||
                  widget.properties.tooltip == name),
        )
        .hitTestable();
    return button.evaluate().isNotEmpty
        ? button.last
        : find.text(name).hitTestable().last;
  }

  Future<void> tap(String name, [int milliseconds = 900]) async {
    await tester.tap(named(name));
    await run(milliseconds);
  }

  Future<void> tapAt(Offset place, [int milliseconds = 900]) async {
    await tester.tapAt(place);
    await run(milliseconds);
  }

  Future<void> type(String text, [int milliseconds = 900]) async {
    tester.testTextInput.enterText(text);
    await run(milliseconds);
  }

  Future<void> press(
    LogicalKeyboardKey key, {
    LogicalKeyboardKey? held,
    int milliseconds = 900,
  }) async {
    if (held != null) {
      await tester.sendKeyDownEvent(held);
    }
    await tester.sendKeyEvent(key);
    if (held != null) {
      await tester.sendKeyUpEvent(held);
    }
    await run(milliseconds);
  }

  Future<void> go(AppTab tab) async {
    state.read(navProvider.notifier).to(tab);
    await run(900);
  }

  Future<void> openTool(String name) async {
    await go(AppTab.tools);
    await tester.ensureVisible(find.text(name).last);
    await run(500);
    await tester.tap(find.text(name).hitTestable().last);
    await run(900);
  }

  Future<void> change(AppSettings Function(AppSettings settings) edit) async {
    state.read(settingsProvider.notifier).change(edit);
    await run(1100);
  }

  /// Drags the edge of the window to [width], a little every frame.
  Future<void> dragTo(double width) async {
    final height = tester.view.physicalSize.height;
    var at = tester.view.physicalSize.width;
    while (at != width) {
      at += (width - at).clamp(-8, 8);
      tester.view.physicalSize = Size(at, height);
      await run(frame.inMilliseconds);
    }
    await run(900);
  }

  /// Fails if anything jumped since the last time, during [what].
  void expectSmooth(String what) {
    final seen = [...jumps];
    forget();
    expect(seen, isEmpty, reason: what);
  }

  /// Takes the app down and lets what it still had to do run out.
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    debugDefaultTargetPlatformOverride = null;
  }
}
