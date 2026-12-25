import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/store.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  File fileIn(Directory folder, String name) =>
      File(p.joinAll([folder.path, ...name.split('/')]));

  test('a burst of changes becomes one write of the last of them', () async {
    final folder = scratch();
    final store = LibraryStore(folder);
    var asked = 0;
    for (var i = 0; i < 5; i++) {
      store.write('library', () {
        asked++;
        return {'n': i};
      });
    }
    expect(fileIn(folder, 'library.json').existsSync(), isFalse);
    await until(fileIn(folder, 'library.json').existsSync);
    expect(asked, 1);
    expect(await store.read('library'), {'n': 4});
    expect(await store.read('settings'), isNull);
  });

  test('a large library is put into words bit by bit', () async {
    final folder = scratch();
    final store = LibraryStore(folder);
    final library = Library(
      papers: {
        for (var i = 0; i < 4000; i++)
          'p$i': paper('p$i', title: 'Größe “$i” 论文', note: 'word ' * 200),
      },
      collections: const [Collection(id: 'c', name: '合集')],
    );
    var turns = 0;
    final pulse = Timer.periodic(
      const Duration(milliseconds: 1),
      (_) => turns++,
    );
    store.write('library', library.toJson);
    await store.flush();
    pulse.cancel();
    expect(turns, greaterThan(5), reason: 'others had their turn');
    final text = fileIn(folder, 'library.json').readAsStringSync();
    expect(text, jsonEncode(library.toJson()));
    expect(
      Library.fromJson((await store.read('library'))!).papers,
      hasLength(4000),
    );
  });

  test('keeps the version before, and falls back on it', () async {
    final folder = scratch();
    final store = LibraryStore(folder);
    for (var i = 1; i <= 2; i++) {
      store.write('library', () => {'n': i});
      await store.flush();
    }
    fileIn(folder, 'library.json').writeAsStringSync('{"n": 3, ');
    expect(await store.read('library'), {'n': 1});
    // What could not be read is put aside, never thrown away.
    final aside = folder.listSync().where(
      (file) => file.path.contains('library.json.broken-'),
    );
    expect(File(aside.single.path).readAsStringSync(), '{"n": 3, ');
  });

  test('what cannot be written is kept until it can', () async {
    final folder = scratch();
    final store = LibraryStore(folder);
    // A folder of that name stands in the way.
    final obstacle = Directory(p.join(folder.path, 'library.json'))
      ..createSync();
    final told = <bool>[];
    store.trouble.addListener(() => told.add(store.trouble.value != null));
    store
      ..write('library', () => {'n': 1})
      ..write('settings', () => {'n': 1});
    await store.flush();
    expect(told, [true]);
    expect(await store.read('settings'), {'n': 1}, reason: 'the rest goes on');
    await store.flush();
    expect(told, [true], reason: 'once is enough');
    store.write('library', () => {'n': 2});
    obstacle.deleteSync();
    await store.flush();
    expect(told, [true, false]);
    expect(await store.read('library'), {'n': 2});
  });

  test('what is no text at all is put aside as well', () async {
    final folder = scratch();
    final store = LibraryStore(folder);
    fileIn(folder, 'library.json').writeAsBytesSync([0xff, 0xfe, 0x7b]);
    expect(await store.read('library'), isNull);
    expect(store.unread, isEmpty);
    expect(
      folder.listSync().where((file) => file.path.contains('.broken-')),
      hasLength(1),
    );
  });

  test('a file that others keep to themselves is left alone', () async {
    final folder = scratch();
    final store = LibraryStore(folder);
    final file = fileIn(folder, 'library.json')..writeAsStringSync('{"n":1}');
    final held = file.openSync(mode: FileMode.append)..lockSync();
    expect(await store.read('library'), isNull);
    expect(store.unread, {'library'});
    held
      ..unlockSync()
      ..closeSync();
    store.write('library', () => {});
    await store.flush();
    expect(file.readAsStringSync(), '{"n":1}');
  }, testOn: 'windows');

  test('the reason the system gives fits into a sentence', () {
    String of(String message) => reasonOf(
      FileSystemException('', 'a', OSError(message, 32)),
      otherwise: 'nobody knows',
    );
    expect(of('另一个程序正在使用此文件，进程无法访问。\r\n'), '另一个程序正在使用此文件，进程无法访问');
    expect(of('Permission denied'), 'Permission denied');
    expect(of(' '), 'nobody knows');
    expect(
      reasonOf(const FileSystemException('x'), otherwise: 'nobody knows'),
      'nobody knows',
    );
  });

  group('where the library is', () {
    late Directory home;
    late Directory app;

    setUp(() {
      home = scratch();
      app = scratch();
      keepAppFilesIn(app);
    });

    Future<LibraryStore> open([Map<String, String> more = const {}]) =>
        LibraryStore.open(
          environment: {'USERPROFILE': home.path, 'HOME': home.path, ...more},
        );

    test('at first in the home folder', () async {
      final store = await open();
      expect(store.root.path, p.join(home.path, 'PaperBase'));
      expect(store.papers.existsSync(), isTrue);
      expect(store.given, isFalse);
      expect(store.missing, isNull);
    });

    test('where it was last', () async {
      final other = scratch();
      await LibraryStore.pointTo(other.path);
      final store = await open();
      expect(store.root.path, other.path);
      expect(store.missing, isNull);
    });

    test('says so where that is not to be found', () async {
      final gone = p.join(home.path, 'gone');
      await LibraryStore.pointTo(gone);
      final store = await open();
      expect(store.root.path, p.join(home.path, 'PaperBase'));
      expect(store.missing, gone);
      expect(Directory(gone).existsSync(), isFalse);
    });

    test('an argument comes before the environment, and both before the '
        'last place', () async {
      final (a, b, c) = (scratch().path, scratch().path, scratch().path);
      await LibraryStore.pointTo(c);
      expect((await open({'PAPERBASE_HOME': b})).root.path, b);
      final store = await LibraryStore.open(
        path: a,
        environment: {'PAPERBASE_HOME': b},
      );
      expect(store.root.path, a);
      expect(store.given, isTrue);
    });

    test('a folder that cannot be had is no library', () async {
      final file = File(p.join(home.path, 'file'))..writeAsStringSync('');
      final wished = p.join(file.path, 'PaperBase');
      await expectLater(
        LibraryStore.open(path: wished),
        throwsA(
          isA<FileSystemException>().having((it) => it.path, 'path', wished),
        ),
      );
    });

    test('in the home folder where the app has none of its own', () async {
      keepAppFilesIn(null);
      expect((await open()).root.path, p.join(home.path, 'PaperBase'));
      await expectLater(
        LibraryStore.pointTo(home.path),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('moving', () {
    late Directory from;
    late Directory app;
    late LibraryStore store;

    setUp(() {
      from = scratch();
      app = scratch();
      keepAppFilesIn(app);
      store = LibraryStore(from);
      for (final (name, text) in [
        ('library.json', '{"n":1}'),
        ('papers/a.pdf', 'A'),
        ('papers/b.pdf', 'B'),
        ('backups/old.json', '{}'),
        ('settings.json.tmp', 'half'),
      ]) {
        fileIn(from, name)
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
      }
    });

    test('takes everything along and goes on there', () async {
      final target = Directory(p.join(scratch().path, 'PaperBase'));
      store.write('library', () => {'n': 2});
      final steps = <(int, int)>[];
      final copied = await store.moveTo(
        target.path,
        onProgress: (done, total) => steps.add((done, total)),
      );
      expect(store.root.path, target.path);
      expect(copied, 5, reason: 'the version before is a file as well');
      expect(steps, [for (var i = 0; i < 5; i++) (i, 5)]);
      expect(fileIn(target, 'papers/b.pdf').readAsStringSync(), 'B');
      expect(fileIn(target, 'library.json').readAsStringSync(), '{"n":2}');
      expect(fileIn(target, 'settings.json.tmp').existsSync(), isFalse);
      expect(
        target.listSync(recursive: true).where((f) => f.path.endsWith('.tmp')),
        isEmpty,
      );

      // What is written from now on goes there, and there only.
      store.write('library', () => {'n': 3});
      await store.flush();
      expect(jsonDecode(fileIn(target, 'library.json').readAsStringSync()), {
        'n': 3,
      });
      expect(fileIn(from, 'library.json').readAsStringSync(), '{"n":2}');
      expect((await LibraryStore.open(environment: {})).root.path, target.path);
    });

    test('the index comes last, so half a copy is no library', () async {
      final target = Directory(p.join(scratch().path, 'PaperBase'));
      var seen = false;
      await store.moveTo(
        target.path,
        onProgress: (done, total) {
          seen |= fileIn(target, 'library.json').existsSync();
        },
      );
      expect(seen, isFalse);
      expect(await LibraryStore.isLibrary(target.path), isTrue);
    });

    test('goes on with a copy that was broken off and leaves what is there '
        'alone', () async {
      final target = Directory(p.join(scratch().path, 'PaperBase'));
      fileIn(target, 'papers/a.pdf')
        ..createSync(recursive: true)
        ..writeAsStringSync('theirs');
      fileIn(target, 'papers/b.pdf.tmp').writeAsStringSync('hal');
      expect(await store.moveTo(target.path), 3);
      expect(fileIn(target, 'papers/a.pdf').readAsStringSync(), 'theirs');
      expect(fileIn(target, 'papers/b.pdf').readAsStringSync(), 'B');
      expect(fileIn(target, 'papers/b.pdf.tmp').existsSync(), isFalse);
    });

    test('a file that comes in meanwhile is not left behind', () async {
      final target = Directory(p.join(scratch().path, 'PaperBase'));
      await store.moveTo(
        target.path,
        onProgress: (done, total) {
          if (done == 0) {
            fileIn(from, 'papers/late.pdf').writeAsStringSync('L');
          }
        },
      );
      expect(fileIn(target, 'papers/late.pdf').readAsStringSync(), 'L');
    });

    test('names a folder of its own in the one chosen', () async {
      final chosen = scratch();
      final own = p.join(chosen.path, 'PaperBase');
      expect(await LibraryStore.homeIn(chosen.path), own);
      expect(await LibraryStore.homeIn(own), own);
      expect(await LibraryStore.homeIn(from.path), from.path);
    });
  });
}
