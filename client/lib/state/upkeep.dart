import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/demo_backend.dart';
import '../data/library_backend.dart';
import '../model/model.dart';
import 'base.dart';
import 'library.dart';

/// What in the library wants a hand. A paper stands under its first trouble
/// only, so nothing is counted twice.
@immutable
class Troubles {
  const Troubles({
    this.twins = const [],
    this.failed = const [],
    this.nameless = const [],
    this.fileless = const [],
  });

  /// The later of two records of one work, with the earlier.
  final List<({Paper paper, Paper original})> twins;
  final List<Paper> failed;
  final List<Paper> nameless;
  final List<Paper> fileless;

  int get total =>
      twins.length + failed.length + nameless.length + fileless.length;
}

final troublesProvider = Provider<Troubles>((ref) {
  final library = ref.watch(libraryProvider);
  final twins = <({Paper paper, Paper original})>[];
  final failed = <Paper>[];
  final nameless = <Paper>[];
  final fileless = <Paper>[];
  for (final paper in library.works) {
    if (library.papers[paper.duplicateOf] case final original?) {
      twins.add((paper: paper, original: original));
    } else if (paper.state == IndexState.failed) {
      failed.add(paper);
    } else if (paper.lacksMetadata) {
      nameless.add(paper);
    } else if (!paper.hasFile) {
      fileless.add(paper);
    }
  }
  return Troubles(
    twins: twins,
    failed: failed,
    nameless: nameless,
    fileless: fileless,
  );
});

/// Puts the sample library in or takes it out again.
void setDemo(WidgetRef ref, {required bool on}) {
  final library = ref.read(libraryProvider.notifier);
  if (!on) {
    library.removeDemo();
  } else if (ref.read(backendProvider)
      case final DemoBackend sample ||
          LibraryBackend(:final DemoBackend sample)) {
    library.addDemo(sample.library());
  }
}
