import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/state/state.dart';

import 'app.dart';

void main() {
  setUpAll(loadFonts);

  for (final tab in AppTab.values) {
    testWidgets('${tab.name} in a window made narrow and wide again', (
      tester,
    ) async {
      final app = await TestApp.open(tester);
      await app.go(tab);
      app.forget();
      for (final width in [900.0, 560.0, 900.0, 1280.0]) {
        await app.dragTo(width);
        app.expectSmooth('to $width');
      }
      await app.close();
    });
  }

  testWidgets('the watch sees what jumps', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final app = await TestApp.open(tester);
    await app.go(AppTab.library);
    expect(app.jumps, isNotEmpty);
    await app.close();
  });
}
