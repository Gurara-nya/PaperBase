import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/settings.dart';
import 'package:paper_base/model/model.dart';
import 'package:paper_base/state/state.dart';

import 'support.dart';

/// Exercises the production HTTP, SQLite and Flutter sync paths on loopback.
/// No actual service, credentials, profile, or paper library is used.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test(
    'two offline readers sync stars, groups, exact citations and conflicts',
    () async {
      final root = scratch();
      final server = await Process.start(
        Platform.isWindows ? 'python' : 'python3',
        [
          '-u',
          '-c',
          r'''
from paperbase_server.db import PaperBaseDB
from paperbase_server.api import PaperBaseHTTPServer
import sys, pathlib, threading
root = pathlib.Path(sys.argv[1])
db = PaperBaseDB(root / 'test.sqlite3', root / 'nas')
db.bootstrap_from_library()
server = PaperBaseHTTPServer(('127.0.0.1',0),db=db,auth_token='notebook-test-only',watch_inbox_sec=0)
threading.Thread(target=server.serve_forever,daemon=True).start()
print(server.server_address[1])
sys.stdin.readline()
server.shutdown()
server.server_close()
db.close_thread_conn()
''',
          root.path,
        ],
        workingDirectory: '../server',
        environment: {'PYTHONUTF8': '1'},
      );
      final diagnostics = server.stderr.transform(utf8.decoder).join();
      addTearDown(() async {
        await server.stdin.close();
        await server.exitCode.timeout(
          const Duration(seconds: 7),
          onTimeout: () {
            server.kill();
            return -1;
          },
        );
      });
      final ready = Completer<String>();
      server.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (!ready.isCompleted) ready.complete(line);
            },
            onDone: () async {
              if (!ready.isCompleted) {
                ready.completeError(StateError(await diagnostics));
              }
            },
          );
      // A cold Windows runner can take longer than ten seconds to import
      // Python and open SQLite alongside the rest of the Flutter suite.
      // Bound just startup. An early process exit still fails immediately.
      final startup = Duration(seconds: Platform.isWindows ? 25 : 10);
      final port = await ready.future.timeout(
        startup,
        onTimeout: () => throw TimeoutException(
          'Local PaperBase test server did not announce its port',
          startup,
        ),
      );
      ProviderContainer device(String name) {
        final folder = Directory('${root.path}/$name')..createSync();
        Directory('${folder.path}/index').createSync();
        return stateOver(
          const Library(),
          folder: folder,
          settings: AppSettings(
            nasEnabled: true,
            nasToken: 'notebook-test-only',
            nasLanUrl: 'http://127.0.0.1:$port',
            deviceName: name,
            autoIndex: false,
            demoOffered: true,
          ),
        );
      }

      Future<void> sync(ProviderContainer d, {bool full = false}) async {
        final ok = await d
            .read(nasSyncProvider.notifier)
            .syncNow(forceFullBootstrap: full);
        if (!ok) {
          await server.stdin.close();
          fail('${d.read(nasSyncProvider).lastError}\n${await diagnostics}');
        }
      }

      final a = device('A');
      final b = device('B');
      await sync(a);
      final paperA = paper('ref-one');
      final paperB = paper('ref-two').copyWith(starred: true);
      a.edits.addPapers([paperA, paperB]);
      final group = a.edits.addCollection('下次读', 1);
      a.edits.putInCollection([paperA.id, paperB.id], group.id, true);
      final h = a.edits.addHighlight(
        paperId: paperA.id,
        page: 5,
        at: 124,
        quote: '同一页有两次',
        color: 1,
        note: '关注此段',
      );
      final m = Memo.empty('memo-1')
          .attach([MemoSource.highlight(h, paperA), MemoSource.paper(paperB)])
          .$1
          .copyWith(body: '对比 [1] 与 [2]');
      final left = a.read(notebookProvider.notifier);
      final right = b.read(notebookProvider.notifier);
      left.put(m);
      bool changedDuringUpload = false;
      final observe = a.listen(nasSyncProvider, (_, status) {
        if (!changedDuringUpload && status.progressNote.contains('同步本地修改')) {
          changedDuringUpload = true;
          scheduleMicrotask(() {
            a.edits.editPaper(paperA.id, (p) => p.copyWith(starred: true));
            a.edits.editHighlight(h.id, (old) => old.copyWith(note: '紧接着写的批注'));
          });
        }
      });
      await sync(a);
      observe.close();
      expect(changedDuringUpload, isTrue);
      expect(a.library.papers[paperA.id]!.starred, isTrue);
      expect(a.library.highlights.single.note, '紧接着写的批注');
      await sync(a);
      await sync(b, full: true);
      expect(b.library.papers[paperA.id]!.starred, isTrue);
      expect(b.library.highlights.single.note, '紧接着写的批注');
      expect(b.library.papers[paperB.id]!.starred, isTrue);
      expect(b.library.papers[paperA.id]!.collections, [group.id]);
      expect(b.library.highlights.single.at, 124);
      expect(b.read(memoProvider(m.id))!.sources.first.at, 124);
      expect(b.read(memoProvider(m.id))!.sources.first.annotation, h.note);
      a.edits.mergePapers(paperB.id, paperA.id);
      await sync(a);
      await sync(b);
      expect(b.library.highlights.single.paperId, paperB.id);
      expect(b.read(memoProvider(m.id))!.sources.first.paperId, paperB.id);
      final merged = b.read(memoProvider(m.id))!;
      left.put(merged.copyWith(body: '桌面离线改动 [1]'));
      right.put(merged.copyWith(body: '平板离线改动 [2]'));
      await sync(a);
      await sync(b);
      expect(b.read(notebookProvider).notes.length, 2);
      await sync(b);
      await sync(a);
      expect(a.read(notebookProvider).sorted.map((m) => m.body).toSet(), {
        '桌面离线改动 [1]',
        '平板离线改动 [2]',
      });
      left.remove(m.id);
      await sync(a);
      await sync(b);
      expect(b.read(memoProvider(m.id)), isNull);
      left.put(merged);
      await sync(a);
      await sync(b, full: true);
      expect(b.read(memoProvider(m.id))!.body, merged.body);
      expect(a.read(notebookProvider).pending, isEmpty);
      expect(b.read(notebookProvider).pending, isEmpty);
      await server.stdin.close();
      expect(await server.exitCode, 0, reason: await diagnostics);
    },
  );
}
