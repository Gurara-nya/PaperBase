import '../model/model.dart';
import 'backend.dart';
import 'demo_backend.dart';
import 'knowledge_search.dart';
import 'store.dart';

/// Answers from the knowledge kept with the library, in
/// `index/knowledge.json`. It draws nothing from papers itself: that, reviews
/// and the service for agents are still to come, and until then only the
/// [sample] library has them played.
class LibraryBackend with KnowledgeAnswers {
  LibraryBackend(this.sample, {KnowledgeBase own = const KnowledgeBase()})
    : knowledge = own.and(sample.knowledge);

  static Future<LibraryBackend> open(
    LibraryStore store,
    DemoBackend sample,
  ) async {
    final json = await store.read('index/knowledge');
    return LibraryBackend(
      sample,
      own: json == null ? const KnowledgeBase() : KnowledgeBase.fromJson(json),
    );
  }

  final DemoBackend sample;

  @override
  final KnowledgeBase knowledge;

  @override
  Set<BackendPart> get missing => sample.missing;

  @override
  bool canIndex(Paper paper) => sample.canIndex(paper);

  @override
  Stream<IndexProgress> index(Paper paper) => sample.index(paper);

  @override
  Future<Paper?> lookUp(Paper paper) => sample.lookUp(paper);

  @override
  bool canReview(Paper manuscript) => sample.canReview(manuscript);

  @override
  Stream<ReviewEvent> review(ReviewTask task) => sample.review(task);

  @override
  List<AgentCall> get recentCalls => sample.recentCalls;

  @override
  List<int> get dailyCalls => sample.dailyCalls;
}
