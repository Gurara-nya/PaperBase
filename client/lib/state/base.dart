import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/backend.dart';
import '../data/settings.dart';
import '../data/store.dart';

/// Set in `main` once the library folder is open.
final storeProvider = Provider<LibraryStore>(
  (ref) => throw StateError('storeProvider is overridden in main'),
);

final backendProvider = Provider<PaperBackend>(
  (ref) => throw StateError('backendProvider is overridden in main'),
);

final savedSettingsProvider = Provider<AppSettings>(
  (ref) => const AppSettings(),
);

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.read(savedSettingsProvider);

  void change(AppSettings Function(AppSettings settings) edit) {
    state = edit(state);
    save();
  }

  void save() =>
      ref.read(storeProvider).write('settings', () => state.toJson());
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);
