import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/importer.dart';
import '../model/json.dart';
import 'base.dart';
import 'library.dart';
import 'work.dart';

/// How a followed folder is doing.
@immutable
class WatchState {
  const WatchState({this.reachable = true, this.busy = false, this.checkedAt});

  final bool reachable;
  final bool busy;
  final DateTime? checkedAt;
}

/// What came in from the followed folders, for the message about it.
typedef WatchNews = ({int added, String folder});

class WatchNewsNotifier extends Notifier<WatchNews?> {
  @override
  WatchNews? build() => null;

  void tell(WatchNews news) => state = news;
}

final watchNewsProvider = NotifierProvider<WatchNewsNotifier, WatchNews?>(
  WatchNewsNotifier.new,
);

/// Takes in every PDF that turns up in the folders the user named. What was
/// looked at once is remembered, so a paper removed from the library does not
/// come back and a start does not read a whole folder again.
class FolderWatch extends Notifier<Map<String, WatchState>> {
  /// A file has to keep its size this long before it is taken in, so a
  /// download is not read halfway.
  static const _settle = Duration(milliseconds: 1500);

  final _streams = <String, StreamSubscription<FileSystemEvent>>{};
  final _arriving = <String, int>{};
  Timer? _timer;
  Map<String, String>? _seen;
  Future<void> _work = Future.value();
  bool _gone = false;

  @override
  Map<String, WatchState> build() {
    ref
      ..onDispose(() {
        _gone = true;
        _timer?.cancel();
        for (final stream in _streams.values) {
          unawaited(stream.cancel());
        }
      })
      ..listen(
        settingsProvider.select((state) => state.watchedFolders),
        (_, folders) => _follow(folders),
      );
    if (readsFolders) {
      scheduleMicrotask(
        () => _follow(ref.read(settingsProvider).watchedFolders),
      );
    }
    return const {};
  }

  void _follow(List<String> folders) {
    if (!readsFolders) {
      return;
    }
    for (final folder in [...state.keys]) {
      if (!folders.contains(folder)) {
        unawaited(_streams.remove(folder)?.cancel());
        state = {...state}..remove(folder);
      }
    }
    for (final folder in folders) {
      if (!state.containsKey(folder)) {
        check(folder);
      }
    }
  }

  /// Goes through [folder] from the start and follows it from then on.
  void check(String folder) {
    _put(folder, const WatchState(busy: true));
    _inTurn(() async {
      final there = await Directory(folder).exists();
      if (there) {
        await _take(folder, await filesUnder(folder));
        _listen(folder);
      }
      _put(folder, WatchState(reachable: there, checkedAt: DateTime.now()));
    });
  }

  /// One after the other, and none kept from its turn by what became of those
  /// before.
  void _inTurn(Future<void> Function() job) =>
      _work = _work.then((_) => job()).onError<FileSystemException>((_, _) {});

  void _put(String folder, WatchState next) {
    if (!_gone && ref.read(settingsProvider).watchedFolders.contains(folder)) {
      state = {...state, folder: next};
    }
  }

  void _listen(String folder) {
    if (_gone ||
        _streams.containsKey(folder) ||
        !ref.read(settingsProvider).watchedFolders.contains(folder)) {
      return;
    }
    void lost() {
      unawaited(_streams.remove(folder)?.cancel());
      _put(folder, WatchState(reachable: false, checkedAt: DateTime.now()));
    }

    _streams[folder] = Directory(folder)
        .watch(recursive: true)
        .listen(
          (event) {
            final path = event is FileSystemMoveEvent
                ? event.destination ?? event.path
                : event.path;
            if (event is! FileSystemDeleteEvent &&
                p.extension(path).toLowerCase() == '.pdf') {
              _arriving[path] = -1;
              _timer ??= Timer(_settle, _receive);
            }
          },
          onError: (Object _) => lost(),
          onDone: lost,
        );
  }

  Future<void> _receive() async {
    _timer = null;
    final ready = <String>[];
    for (final MapEntry(key: path, value: before) in {..._arriving}.entries) {
      final stat = await FileStat.stat(path);
      if (stat.type == FileSystemEntityType.notFound) {
        _arriving.remove(path);
      } else if (stat.size == before && before > 0) {
        _arriving.remove(path);
        ready.add(path);
      } else {
        _arriving[path] = stat.size;
      }
    }
    if (_gone) {
      return;
    }
    if (_arriving.isNotEmpty) {
      _timer ??= Timer(_settle, _receive);
    }
    for (final folder in state.keys) {
      final own = [
        for (final path in ready)
          if (p.isWithin(folder, path)) path,
      ];
      if (own.isNotEmpty) {
        _inTurn(() => _take(folder, own));
      }
    }
  }

  Future<void> _take(String folder, List<String> paths) async {
    if (_gone) {
      return;
    }
    final store = ref.read(storeProvider);
    final seen = _seen ??= {
      ...?(await store.read('watch'))
          ?.object('seen')
          ?.map((path, mark) => MapEntry(path, '$mark')),
    };
    final marks = <String, String>{};
    for (final path in paths) {
      // The library's own copies are not news.
      if (p.isWithin(store.root.path, path)) {
        continue;
      }
      final stat = await FileStat.stat(path);
      final mark = '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
      if (seen[path] != mark) {
        marks[path] = mark;
      }
    }
    if (marks.isEmpty || _gone) {
      return;
    }
    final report = await ref
        .read(libraryProvider.notifier)
        .importFiles(marks.keys.toList());
    seen.addAll(marks);
    store.write('watch', () => {'seen': seen});
    final brought = report.added.length + report.completed.length;
    if (brought == 0 || _gone) {
      return;
    }
    if (ref.read(settingsProvider).autoIndex) {
      ref.read(queueProvider.notifier).start();
    }
    ref.read(watchNewsProvider.notifier).tell((added: brought, folder: folder));
  }
}

final folderWatchProvider =
    NotifierProvider<FolderWatch, Map<String, WatchState>>(FolderWatch.new);
