import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../model/json.dart';

/// What the system gives as the reason, to go within a sentence, or
/// [otherwise] where it gives none.
String reasonOf(FileSystemException error, {required String otherwise}) {
  final reason = (error.osError?.message ?? '').trim();
  return reason.isEmpty
      ? otherwise
      : reason.replaceFirst(RegExp(r'[.。\s]+$'), '');
}

/// The folder a library lives in: `library.json`, `settings.json` and the
/// PDFs under `papers/`. Moving the folder moves the library.
class LibraryStore {
  LibraryStore(this._root, {this.given = false, this.missing});

  static const _delay = Duration(milliseconds: 500);
  static const _pause = Duration(seconds: 5);
  static const _index = 'library.json';

  Directory _root;

  /// Named for this start alone, by an argument or the environment. Where the
  /// library was last has no say then.
  final bool given;

  /// The folder the library was in last time, if it could not be found.
  final String? missing;

  /// What keeps changes from being written, while something does. They are
  /// kept and tried again until it works.
  final trouble = ValueNotifier<FileSystemException?>(null);

  /// The files that are there but could not be read at the start. They are not
  /// written to, or what they hold would be gone.
  final unread = <String>{};

  final _pending = <String, Json Function()>{};
  Timer? _timer;
  Future<void> _writing = Future.value();

  Directory get root => _root;

  Directory get papers => Directory(p.join(root.path, 'papers'));

  File _fileOf(String name) => File(p.join(root.path, '$name.json'));

  /// Throws a [FileSystemException] where the folder cannot be had.
  static Future<LibraryStore> open({
    String? path,
    Map<String, String>? environment,
  }) async {
    final variables = environment ?? Platform.environment;
    final given = path ?? variables['PAPERBASE_HOME'];
    final last = given == null ? await _readPointer() : null;
    final found = last != null && await Directory(last).exists();
    final store = LibraryStore(
      Directory(given ?? (found ? last : await _defaultPath(variables))),
      given: given != null,
      missing: found ? null : last,
    );
    try {
      await store.papers.create(recursive: true);
    } on FileSystemException catch (error) {
      // Which of the folders above it was the first to fail says little.
      throw FileSystemException(error.message, store.root.path, error.osError);
    }
    return store;
  }

  static Future<String> _defaultPath(Map<String, String> variables) async {
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      final home = variables['USERPROFILE'] ?? variables['HOME'];
      if (home != null) {
        return p.join(home, 'PaperBase');
      }
    }
    return p.join((await getApplicationDocumentsDirectory()).path, 'PaperBase');
  }

  static Future<File> _pointer() async {
    try {
      final folder = await getApplicationSupportDirectory();
      return File(p.join(folder.path, 'home.txt'));
    } on MissingPlatformDirectoryException catch (error) {
      throw FileSystemException(error.message);
    }
  }

  static Future<String?> _readPointer() async {
    try {
      final path = (await (await _pointer()).readAsString()).trim();
      return path.isEmpty ? null : path;
    } on FileSystemException {
      return null;
    }
  }

  /// Takes effect the next time the app starts.
  static Future<void> pointTo(String path) async {
    final file = await _pointer();
    await file.parent.create(recursive: true);
    await file.writeAsString(path, flush: true);
  }

  static Future<bool> isLibrary(String folder) =>
      File(p.join(folder, _index)).exists();

  /// The folder of the library in [folder], be it there already or yet to
  /// come: that folder itself if it is one or is named like one.
  static Future<String> homeIn(String folder) async =>
      p.basename(folder) == 'PaperBase' || await isLibrary(folder)
      ? folder
      : p.join(folder, 'PaperBase');

  /// Copies the library to [target] and goes on there. The folder it was in
  /// stays as it is, and so does anything already in [target].
  Future<int> moveTo(
    String target, {
    void Function(int done, int total)? onProgress,
  }) async {
    await flush();
    final from = root;
    var copied = await _copyMissing(from, target, onProgress);
    await pointTo(target);
    _root = Directory(target);
    // What came in while the rest was copied.
    copied += await _copyMissing(from, target, null);
    return copied;
  }

  static Future<int> _copyMissing(
    Directory from,
    String target,
    void Function(int done, int total)? onProgress,
  ) async {
    final files = [
      await for (final entry in from.list(recursive: true))
        if (entry is File && p.extension(entry.path) != '.tmp')
          (
            entry,
            File(p.join(target, p.relative(entry.path, from: from.path))),
          ),
    ];
    // The index goes last: without it an unfinished copy is no library.
    final index = files.indexWhere(
      (pair) => p.basename(pair.$2.path) == _index,
    );
    if (index != -1) {
      files.add(files.removeAt(index));
    }
    var copied = 0;
    for (final (done, (file, place)) in files.indexed) {
      onProgress?.call(done, files.length);
      if (await place.exists()) {
        continue;
      }
      await place.parent.create(recursive: true);
      final part = await file.copy('${place.path}.tmp');
      await part.rename(place.path);
      copied++;
    }
    return copied;
  }

  /// Null when there is nothing yet. A file that no longer parses is put
  /// aside, never overwritten, and the copy from before the last write used.
  Future<Json?> read(String name) async {
    final file = _fileOf(name);
    final backup = File('${file.path}.bak');
    for (final candidate in [file, backup]) {
      if (!await candidate.exists()) {
        continue;
      }
      try {
        final decoded = jsonDecode(
          await _patiently(() => candidate.readAsString()),
        );
        if (decoded is Map) {
          return decoded.cast<String, dynamic>();
        }
      } on Exception {
        final stamp = DateTime.now().millisecondsSinceEpoch;
        try {
          await candidate.copy('${file.path}.broken-$stamp');
        } on FileSystemException {
          unread.add(name);
        }
      }
    }
    return null;
  }

  /// Another program, one that looks for viruses or keeps folders in step, may
  /// have hold of a file for a moment.
  static Future<T> _patiently<T>(Future<T> Function() act) async {
    for (var pause = 50; ; pause *= 2) {
      try {
        return await act();
      } on FileSystemException {
        if (pause > 400) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: pause));
      }
    }
  }

  /// Writes what [content] gives a moment later; a burst of changes becomes
  /// one write.
  void write(String name, Json Function() content) {
    if (unread.contains(name)) {
      return;
    }
    _pending[name] = content;
    _timer ??= Timer(_delay, () => unawaited(flush()));
  }

  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    final pending = Map.of(_pending);
    _pending.clear();
    return _writing = _writing.then((_) async {
      if (pending.isEmpty) {
        return;
      }
      FileSystemException? failure;
      for (final MapEntry(key: name, value: content) in pending.entries) {
        final bytes = await _encode(content());
        try {
          await _patiently(() => _replace(_fileOf(name), bytes));
        } on FileSystemException catch (error) {
          failure = error;
          // Something newer may be waiting by now.
          _pending.putIfAbsent(name, () => content);
        }
      }
      // The first of a row of failures stands for all of them.
      trouble.value = failure == null ? null : trouble.value ?? failure;
      if (failure != null) {
        _timer ??= Timer(_pause, () => unawaited(flush()));
      }
    });
  }

  /// [content] as it goes into its file, worked out a few milliseconds at a
  /// time: a library of thousands of papers would else hold up whatever moves.
  static Future<Uint8List> _encode(Json content) async {
    const turn = Duration(milliseconds: 3);
    final encoder = JsonUtf8Encoder();
    final bytes = BytesBuilder(copy: false);
    final busy = Stopwatch()..start();
    void put(String text) => bytes.add(utf8.encode(text));
    put('{');
    for (final (index, MapEntry(:key, :value)) in content.entries.indexed) {
      put('${index == 0 ? '' : ','}${jsonEncode(key)}:');
      if (value is! List) {
        bytes.add(encoder.convert(value));
        continue;
      }
      put('[');
      for (final (index, entry) in value.indexed) {
        if (index > 0) {
          put(',');
        }
        bytes.add(encoder.convert(entry));
        if (busy.elapsed > turn) {
          await Future<void>.delayed(Duration.zero);
          busy.reset();
        }
      }
      put(']');
    }
    put('}');
    return bytes.takeBytes();
  }

  /// Can be tried again wherever it stopped.
  static Future<void> _replace(File file, Uint8List bytes) async {
    final next = File('${file.path}.tmp');
    await next.writeAsBytes(bytes, flush: true);
    if (await file.exists()) {
      final backup = File('${file.path}.bak');
      if (await backup.exists()) {
        await backup.delete();
      }
      await file.rename(backup.path);
    }
    await next.rename(file.path);
  }
}
