import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/importer.dart' show newId;
import '../model/model.dart';
import 'base.dart';

const notebookFile = 'notebook';

/// Independent of paper indexing and bootstrap. Unsent edits and tombstones are
/// persisted in the same atomic write as the text, even when NAS is offline.
@immutable
class Notebook {
  const Notebook({
    this.notes = const {},
    this.pending = const {},
    this.accepted = const {},
    this.cursor = 0,
    this.conflicts = 0,
  });

  final Map<String, Memo> notes;
  final Map<String, String> pending;
  final Map<String, String> accepted;
  final int cursor;
  final int conflicts;

  factory Notebook.fromJson(Json json) {
    Map<String, String> revisions(String key) => {
      for (final e in (json.object(key) ?? const <String, dynamic>{}).entries)
        if (e.value is String) e.key: e.value as String,
    };
    return Notebook(
      notes: {
        for (final memo in json.list('memos', Memo.fromJson))
          if (memo.id.isNotEmpty) memo.id: memo,
      },
      accepted: revisions('accepted'),
      pending: revisions('pending'),
      cursor: json.integer('cursor'),
    );
  }

  List<Memo> get sorted => [...notes.values]
    ..sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });

  Json toJson() => {
    'version': 1,
    'memos': notes.values.toList(),
    'accepted': accepted,
    'pending': pending,
    'cursor': cursor,
  };

  Json request({bool full = false}) => {
    'since': full ? 0 : cursor,
    'changes': [
      for (final entry in pending.entries)
        {
          'id': entry.key,
          'revision': entry.value,
          'base': accepted[entry.key] ?? '',
          'data': notes[entry.key]?.toJson(),
        },
    ],
  };
}

final savedNotebookProvider = Provider<Notebook>((ref) => const Notebook());

class NotebookNotifier extends Notifier<Notebook> {
  @override
  Notebook build() => ref.read(savedNotebookProvider);

  void _save(Notebook next) {
    state = next;
    ref.read(storeProvider).write(notebookFile, () => next.toJson());
  }

  void _update(Map<String, Memo> notes, Iterable<String> changed) {
    final edits = {...state.pending};
    for (final id in changed) {
      edits[id] = newId('rev');
    }
    _save(
      Notebook(
        notes: notes,
        pending: edits,
        accepted: state.accepted,
        cursor: state.cursor,
        conflicts: state.conflicts,
      ),
    );
  }

  void put(Memo memo, {bool touch = true}) {
    if (memo.isEmpty && !state.notes.containsKey(memo.id)) return;
    final next = touch
        ? memo.copyWith(updatedAt: DateTime.now().toUtc())
        : memo;
    _update({...state.notes, next.id: next}, [next.id]);
  }

  void remove(String id) {
    if (state.notes.containsKey(id)) {
      _update({...state.notes}..remove(id), [id]);
    }
  }

  void replaceAll(Iterable<Memo> entries) {
    final notes = {for (final m in entries) m.id: m};
    _update(notes, {...state.notes.keys, ...notes.keys});
  }

  /// Preserve the original occurrence and paper ID when a merge is undone.
  void remapSources(MemoSource Function(MemoSource) map) {
    final changed = <String, Memo>{};
    for (final memo in state.notes.values) {
      final next = memo.sources.map(map).toList();
      if (!listEquals(next, memo.sources)) {
        changed[memo.id] = memo.copyWith(sources: next);
      }
    }
    if (changed.isNotEmpty) _update({...state.notes, ...changed}, changed.keys);
  }

  /// A reply acknowledges only the revision actually sent. A keystroke while
  /// a request was in flight stays pending. On a genuine cross-device conflict
  /// save the local text separately instead of silently overwriting either copy.
  void receive(Notebook sent, Json reply) {
    if (!reply.flag('ok') ||
        reply.numeric('cursor') == null ||
        reply['entries'] is! List) {
      throw const FormatException('笔记同步返回不完整');
    }
    final notes = {...state.notes};
    final edits = {...state.pending};
    final accepted = {...state.accepted};
    var conflicts = state.conflicts;
    final acknowledged = <String>{};
    for (final row in reply.list('entries', (r) => r)) {
      final id = row.str('id');
      final revision = row.str('revision');
      final data = row.object('data');
      if (id.isEmpty ||
          revision.isEmpty ||
          !row.containsKey('data') ||
          (row['data'] != null && (data == null || data.str('id') != id))) {
        throw const FormatException('笔记同步条目无效');
      }
      acknowledged.add(id);
      if (sent.pending[id] == revision) {
        accepted[id] = revision;
        if (edits[id] == revision) edits.remove(id);
        continue;
      }
      if (accepted[id] == revision) continue;
      if (edits.containsKey(id)) {
        if (notes[id] case final local?) {
          final copy = local.copyWith(
            id: newId('memo'),
            title: '${local.displayTitle}（本机副本）',
          );
          notes[copy.id] = copy;
          edits[copy.id] = newId('rev');
          conflicts++;
        }
        edits.remove(id);
      }
      if (data == null) {
        notes.remove(id);
      } else {
        notes[id] = Memo.fromJson(data);
      }
      accepted[id] = revision;
    }
    if (!acknowledged.containsAll(sent.pending.keys)) {
      throw const FormatException('服务端未确认全部笔记修改');
    }
    _save(
      Notebook(
        notes: notes,
        pending: edits,
        accepted: accepted,
        cursor: reply.integer('cursor'),
        conflicts: conflicts,
      ),
    );
  }

  /// Applies a memo mutation accepted by the built-in desktop LAN sync host
  /// from a peer mobile/desktop device, saving a local conflict copy if this
  /// desktop also had an unsent edit to the same memo.
  void applyLanPeerEntry(String id, String revision, Memo? incoming) {
    if (state.accepted[id] == revision && state.pending[id] == null) {
      return;
    }
    final notes = {...state.notes};
    final edits = {...state.pending};
    final accepted = {...state.accepted};
    var conflicts = state.conflicts;
    if (edits.containsKey(id) && edits[id] != revision) {
      if (notes[id] case final local?) {
        final copy = local.copyWith(
          id: newId('memo'),
          title: '${local.displayTitle}（本机副本）',
        );
        notes[copy.id] = copy;
        edits[copy.id] = newId('rev');
        conflicts++;
      }
      edits.remove(id);
    } else {
      edits.remove(id);
    }
    if (incoming == null) {
      notes.remove(id);
    } else {
      notes[id] = incoming;
    }
    accepted[id] = revision;
    _save(
      Notebook(
        notes: notes,
        pending: edits,
        accepted: accepted,
        cursor: state.cursor,
        conflicts: conflicts,
      ),
    );
  }
}

final notebookProvider = NotifierProvider<NotebookNotifier, Notebook>(
  NotebookNotifier.new,
);

final memoProvider = Provider.family<Memo?, String>(
  (ref, id) => ref.watch(notebookProvider.select((book) => book.notes[id])),
);

final linkedMemosProvider = Provider.family<List<Memo>, String>(
  (ref, paperId) => ref
      .watch(notebookProvider)
      .sorted
      .where((memo) => memo.mentions(paperId))
      .toList(),
);
