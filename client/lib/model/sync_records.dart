import 'package:flutter/foundation.dart';

import 'json.dart';
import 'knowledge.dart';

/// A persisted question-and-answer record tied to a single paper, synchronized
/// across devices via the NAS SQLite database (`qa_records`).
@immutable
class PaperQaRecord {
  const PaperQaRecord({
    required this.id,
    required this.paperId,
    required this.question,
    required this.answer,
    this.passages = const [],
    this.actor = '',
    required this.createdAt,
    DateTime? updatedAt,
    this.revision = 1,
  }) : updatedAt = updatedAt ?? createdAt;

  factory PaperQaRecord.fromJson(Json json) {
    final created = json.time('createdAt') ?? DateTime.now();
    return PaperQaRecord(
      id: json.str('id'),
      paperId: json.str('paperId', json.str('paper_id')),
      question: json.str('question'),
      answer: json.str('answer'),
      passages: json.list('passages', Passage.fromJson),
      actor: json.str('actor'),
      createdAt: created,
      updatedAt: json.time('updatedAt') ?? created,
      revision: json.integer('revision', 1),
    );
  }

  final String id;
  final String paperId;
  final String question;
  final String answer;
  final List<Passage> passages;
  final String actor;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int revision;

  Json toJson() => {
    'id': id,
    'paperId': paperId,
    'question': question,
    'answer': answer,
    'passages': [for (final p in passages) p.toJson()],
    if (actor.isNotEmpty) 'actor': actor,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'revision': revision,
  };
}

/// A chronological history event for a paper (or library-wide sync timeline)
/// backed by monotonic `seq` on the NAS SQLite `paper_history` table.
@immutable
class PaperHistoryEntry {
  const PaperHistoryEntry({
    required this.seq,
    required this.paperId,
    required this.entityType,
    required this.entityId,
    required this.action,
    required this.summary,
    this.actor = '',
    required this.createdAt,
  });

  factory PaperHistoryEntry.fromJson(Json json) => PaperHistoryEntry(
    seq: json.integer('seq'),
    paperId: json.str('paperId', json.str('paper_id')),
    entityType: json.str('entityType', json.str('entity_type', 'paper')),
    entityId: json.str('entityId', json.str('entity_id')),
    action: json.str('action', 'update'),
    summary: json.str('summary'),
    actor: json.str('actor'),
    createdAt: json.time('createdAt') ?? DateTime.now(),
  );

  final int seq;
  final String paperId;
  final String entityType;
  final String entityId;
  final String action;
  final String summary;
  final String actor;
  final DateTime createdAt;

  Json toJson() => {
    'seq': seq,
    'paperId': paperId,
    'entityType': entityType,
    'entityId': entityId,
    'action': action,
    'summary': summary,
    if (actor.isNotEmpty) 'actor': actor,
    'createdAt': createdAt.toIso8601String(),
  };
}

/// Metadata tracking a locally cached PDF file on this device so unchanged
/// files stay cached permanently (`cacheMaxBytes == 0`) without re-downloading.
@immutable
class CachedPdfMeta {
  const CachedPdfMeta({
    required this.paperId,
    required this.sha256,
    required this.bytes,
    required this.cachedAt,
    required this.lastAccessedAt,
  });

  factory CachedPdfMeta.fromJson(String paperId, Json json) {
    final now = DateTime.now();
    return CachedPdfMeta(
      paperId: paperId,
      sha256: json.str('sha256'),
      bytes: json.integer('bytes'),
      cachedAt: json.time('cachedAt') ?? now,
      lastAccessedAt: json.time('lastAccessedAt') ?? now,
    );
  }

  final String paperId;
  final String sha256;
  final int bytes;
  final DateTime cachedAt;
  final DateTime lastAccessedAt;

  CachedPdfMeta touched([DateTime? when]) => CachedPdfMeta(
    paperId: paperId,
    sha256: sha256,
    bytes: bytes,
    cachedAt: cachedAt,
    lastAccessedAt: when ?? DateTime.now(),
  );

  Json toJson() => {
    'sha256': sha256,
    'bytes': bytes,
    'cachedAt': cachedAt.toIso8601String(),
    'lastAccessedAt': lastAccessedAt.toIso8601String(),
  };
}
