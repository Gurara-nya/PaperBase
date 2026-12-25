import 'dart:async';

import 'package:flutter/foundation.dart';

import '../model/model.dart';
import 'settings.dart';

/// Thrown, or sent through a stream, for work no backend is there to do.
class BackendMissing implements Exception {
  const BackendMissing(this.message);

  final String message;

  @override
  String toString() => message;
}

@immutable
class IndexProgress {
  const IndexProgress(
    this.state,
    this.share, {
    this.note = '',
    this.read = const [],
  });

  final IndexState state;

  /// 0 … 1 within [state].
  final double share;
  final String note;

  /// What has been made out about papers of the library by now, each under its
  /// id: as a rule the one in hand, with its title, its authors, the year and
  /// so on, and others that turn out to cite it. A field left empty says
  /// nothing.
  final List<Paper> read;
}

/// A paper close to another one: how close, 0 … 1, and by what.
typedef Similar = ({String paperId, double score, String reason});

@immutable
class SearchQuery {
  const SearchQuery({
    required this.text,
    this.mode = SearchMode.hybrid,
    this.collections = const [],
    this.kinds = const {},
    this.limit = 20,
  });

  final String text;
  final SearchMode mode;
  final List<String> collections;
  final Set<KnowledgeKind> kinds;
  final int limit;
}

@immutable
class SearchHit {
  const SearchHit({
    required this.item,
    required this.score,
    this.matched = const [],
  });

  final KnowledgeItem item;

  /// 0 … 1, comparable within one result only.
  final double score;

  /// The words of the query found in the passage.
  final List<String> matched;
}

@immutable
class SearchResult {
  const SearchResult({
    required this.query,
    this.hits = const [],
    this.claims = const [],
    this.elapsed = Duration.zero,
  });

  final SearchQuery query;
  final List<SearchHit> hits;
  final List<Claim> claims;
  final Duration elapsed;
}

/// One step of a review as it happens.
sealed class ReviewEvent {
  const ReviewEvent();
}

class ReviewStep extends ReviewEvent {
  const ReviewStep(this.index, this.label);

  final int index;
  final String label;
}

class ReviewFound extends ReviewEvent {
  const ReviewFound(this.finding);

  final Finding finding;
}

/// A tool call the review made, for the log.
class ReviewCalled extends ReviewEvent {
  const ReviewCalled(this.call);

  final AgentCall call;
}

/// A growing answer; [passages] are what it rests on, by their mark `[n]`.
@immutable
class AnswerPart {
  const AnswerPart(this.text, {this.passages = const [], this.done = false});

  final String text;
  final List<Passage> passages;
  final bool done;
}

/// What a backend may not be able to do yet. The pages concerned say so.
enum BackendPart {
  /// Drawing text and knowledge from the papers people add.
  indexing,

  /// Reviewing manuscripts of theirs.
  review,

  /// Answering agents.
  service,
}

/// What the app needs from the backend, and all it knows about it.
/// `docs/backend.md` describes each call, and what else there is to do for a
/// new one.
abstract interface class PaperBackend {
  /// Is played with the sample library, or not there at all.
  Set<BackendPart> get missing;

  /// Whether [paper] can be processed at all.
  bool canIndex(Paper paper);

  /// Parses, indexes and extracts; the last event is `ready`.
  Stream<IndexProgress> index(Paper paper);

  /// What is registered under the DOI or arXiv number of [paper], under the
  /// same id; null when nothing is.
  Future<Paper?> lookUp(Paper paper);

  /// Everything extracted so far.
  KnowledgeBase get knowledge;

  Future<SearchResult> search(SearchQuery query, KnowledgeBase within);

  /// Papers close to [paper], best first.
  FutureOr<List<Similar>> similarTo(Paper paper, KnowledgeBase within);

  bool canReview(Paper manuscript);

  Stream<ReviewEvent> review(ReviewTask task);

  Stream<AnswerPart> ask(Paper paper, String question);

  List<AgentCall> get recentCalls;

  /// Agent queries per day, oldest first, today last.
  List<int> get dailyCalls;
}

const reviewSteps = ['解析稿件', '拆出论断', '到库内取证', '核对引用与数字', '整理意见'];
