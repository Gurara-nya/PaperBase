import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/importer.dart';
import '../data/store.dart';
import '../ui/ui.dart';
import '../widgets/empty.dart';
import 'files.dart';
import 'theme.dart';
import 'ui_strings.dart';
import 'window.dart';

/// Stands in the app's place while its library cannot be opened: says why, and
/// offers to try again or to take another folder. Gives way to the app as soon
/// as that works.
class StartTrouble extends StatefulWidget {
  const StartTrouble({
    super.key,
    required this.error,
    required this.open,
    this.choose,
    this.window,
  });

  final Object error;

  /// Opens the library, the one in [folder] if given, and gives the app on it.
  final Future<Widget> Function({String? folder}) open;

  /// Asks for a folder with a library or for one; [pickFolder] by itself.
  final Future<String?> Function()? choose;
  final AppWindow? window;

  @override
  State<StartTrouble> createState() => _StartTroubleState();
}

class _StartTroubleState extends State<StartTrouble> {
  /// Or one could not tell that it was tried.
  static const _leastTime = Duration(milliseconds: 500);

  late Object _error = widget.error;
  Widget? _app;
  bool _trying = false;
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.window?.show());
  }

  Future<void> _try({String? folder}) async {
    setState(() => _trying = true);
    final shown = Future<void>.delayed(_leastTime);
    try {
      final app = await widget.open(folder: folder);
      await shown;
      _app = app;
    } on Object catch (error) {
      await shown;
      _error = error;
    }
    if (mounted) {
      setState(() => _trying = false);
    }
  }

  Future<void> _choose() async {
    final choose = widget.choose ?? () => pickFolder('选择文库所在的文件夹');
    if (await choose() case final folder? when mounted) {
      await _try(folder: await LibraryStore.homeIn(folder));
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    textDirection: TextDirection.ltr,
    children: [
      if (_app case final app?) KeyedSubtree(key: const Key('app'), child: app),
      if (!_gone)
        IgnorePointer(
          key: const Key('trouble'),
          ignoring: _app != null,
          child: SpringFade(
            visible: _app == null,
            onGone: () => setState(() => _gone = true),
            child: ProviderScope(
              overrides: [appWindowProvider.overrideWithValue(widget.window)],
              child: Consumer(
                builder: (context, ref, _) => PrismApp(
                  title: 'PaperBase',
                  debugShowCheckedModeBanner: false,
                  theme: watchTheme(ref, Brightness.light),
                  darkTheme: watchTheme(ref, Brightness.dark),
                  locale: appLocale,
                  supportedLocales: const [appLocale],
                  localizationsDelegates: const [
                    AppUiStrings.delegate,
                    GlobalWidgetsLocalizations.delegate,
                  ],
                  builder: (context, _) => PageFrame(child: _page(context)),
                ),
              ),
            ),
          ),
        ),
    ],
  );

  Widget _page(BuildContext context) {
    final busy = _trying || _app != null;
    final (title, detail) = switch (_error) {
      final FileSystemException error => (
        '打不开文库',
        [?error.path, reasonOf(error, otherwise: error.message)].join('\n'),
      ),
      final error => ('PaperBase 没能启动', '$error'),
    };
    return Surface(
      color: SurfaceLevel.page.colorOf(context.colorScheme),
      child: StateSwap(
        state: detail,
        child: EmptyState(
          glyph: PaperGlyphs.folder,
          isError: true,
          title: title,
          detail: detail,
          action: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              FilledButton(
                onPressed: busy ? null : () => unawaited(_try()),
                child: const Text('再试一次'),
              ),
              if (readsFolders)
                TonalButton(
                  onPressed: busy ? null : () => unawaited(_choose()),
                  label: '换个文件夹',
                ),
            ],
          ),
        ),
      ),
    );
  }
}
