/// The parts of the reader that move by themselves, apart from the engine that
/// draws the pages.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/pages/reader/located_text.dart';
import 'package:paper_base/pages/reader/reader_controller.dart';
import 'package:paper_base/pages/reader/reader_finds.dart';
import 'package:paper_base/pages/reader/reader_glide.dart';
import 'package:paper_base/pages/reader/reader_outline.dart';
import 'package:paper_base/pages/reader/reader_selection.dart';
import 'package:paper_base/ui/ui.dart';
import 'package:pdfrx/pdfrx.dart';

const _dt = 1 / 60;

/// Looks at a paper of 1000 × 5000 through a window of 500 × 400.
class _Viewer extends Fake implements PdfViewerController {
  static const _paper = Size(1000, 5000);

  _Viewer() {
    value = calcMatrixFor(const Offset(500, 400), viewSize: viewSize);
  }

  @override
  Matrix4 value = Matrix4.identity();

  @override
  bool isReady = true;

  @override
  Size get viewSize => const Size(500, 400);

  @override
  double get currentZoom => value.storage[0];

  @override
  Offset get centerPosition => Offset(
    (viewSize.width / 2 - value.storage[12]) / currentZoom,
    (viewSize.height / 2 - value.storage[13]) / currentZoom,
  );

  @override
  Matrix4 calcMatrixFor(Offset position, {double? zoom, Size? viewSize}) {
    final scale = zoom ?? currentZoom;
    return Matrix4.identity()
      ..translateByDouble(
        viewSize!.width / 2 - position.dx * scale,
        viewSize.height / 2 - position.dy * scale,
        0,
        1,
      )
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Matrix4 calcMatrixForClampedToNearestBoundary(
    Matrix4 candidate, {
    required Size viewSize,
  }) {
    final scale = candidate.storage[0];
    final half = Offset(viewSize.width, viewSize.height) / 2 / scale;
    return calcMatrixFor(
      Offset(
        ((viewSize.width / 2 - candidate.storage[12]) / scale).clamp(
          half.dx,
          _paper.width - half.dx,
        ),
        ((viewSize.height / 2 - candidate.storage[13]) / scale).clamp(
          half.dy,
          _paper.height - half.dy,
        ),
      ),
      zoom: scale,
      viewSize: viewSize,
    );
  }
}

/// A page of [lines], every letter 10 wide and 12 high, a line every 20.
PdfPageText _pageOf(List<String> lines, {int number = 1}) => PdfPageText(
  pageNumber: number,
  fullText: lines.join(),
  charRects: [
    for (final (row, line) in lines.indexed)
      for (var at = 0; at < line.length; at++)
        PdfRect(at * 10, 800 - row * 20, at * 10 + 10, 788 - row * 20),
  ],
  fragments: const [],
);

class _Page extends Fake implements PdfPage {
  _Page([this.pageNumber = 1]);

  @override
  final int pageNumber;

  @override
  double get width => 600;

  @override
  double get height => 800;

  @override
  PdfPageRotation get rotation => PdfPageRotation.none;
}

/// A paper of [length] pages that notes which of them it was asked to draw.
class _Document extends Fake implements PdfDocument {
  _Document(int length) {
    pages = [for (var at = 1; at <= length; at++) _DrawnPage(this, at)];
  }

  final drawn = <int>[];

  @override
  late final List<PdfPage> pages;

  @override
  Stream<PdfDocumentEvent> get events => const Stream.empty();

  @override
  Future<List<PdfOutlineNode>> loadOutline() async => const [];
}

class _DrawnPage extends _Page {
  _DrawnPage(this.document, super.pageNumber);

  @override
  final _Document document;

  @override
  PdfPageRenderCancellationToken createCancellationToken() {
    document.drawn.add(pageNumber);
    return _Token();
  }
}

class _Token extends Fake implements PdfPageRenderCancellationToken {
  @override
  void cancel() {}
}

class _Reading extends Fake implements ReaderController {
  _Reading(this.document);

  @override
  final _Document document;

  @override
  final viewer = _Turned();
}

class _Turned extends Fake with ChangeNotifier implements PdfViewerController {
  @override
  int? pageNumber = 1;
}

class _Searcher extends Fake implements PdfTextSearcher {
  _Searcher(this.text);

  final PdfPageText text;

  @override
  String? pattern;

  @override
  int searchSession = 0;

  @override
  int? currentIndex;

  @override
  List<PdfPageTextRange> matches = [];

  bool scanned = true;

  void search(String? word, {int? current}) {
    pattern = word;
    searchSession++;
    currentIndex = current;
    matches = [
      if (word != null)
        for (final match in word.allMatches(text.fullText))
          PdfPageTextRange(pageText: text, start: match.start, end: match.end),
    ];
  }

  @override
  ({int start, int end})? getMatchesRangeForPage(int pageNumber) =>
      scanned ? (start: 0, end: matches.length) : null;
}

/// Three pages of 600 × 800 above one another, seen through a window of
/// 600 × 500, of which some text is picked.
class _PickingViewer extends Fake
    implements PdfViewerController, PdfTextSelectionDelegate {
  @override
  PdfTextSelectionRange? textSelectionPointRange;

  @override
  PdfTextSelectionDelegate get textSelectionDelegate => this;

  @override
  bool isReady = true;

  @override
  Matrix4 value = Matrix4.identity();

  @override
  double currentZoom = 1;

  @override
  Size get viewSize => const Size(600, 500);

  @override
  final layout = PdfPageLayout(
    pageLayouts: [
      for (var page = 0; page < 3; page++)
        Rect.fromLTWH(0, page * 800, 600, 800),
    ],
    documentSize: const Size(600, 2400),
  );

  @override
  final List<PdfPage> pages = [_Page(), _Page(2), _Page(3)];

  @override
  Rect calcRectForRectInsidePage({
    required int pageNumber,
    required PdfRect rect,
  }) => rect.toRectInDocument(
    page: pages[pageNumber - 1],
    pageRect: layout.pageLayouts[pageNumber - 1],
  );
}

class _Texts extends Fake implements PageTexts {
  _Texts(this._texts);

  final List<PdfPageText> _texts;
  final _read = <int>{};

  @override
  PdfPageText? operator [](int page) =>
      _read.contains(page) ? _texts[page - 1] : null;

  @override
  Future<PdfPageText?> of(int page) async {
    _read.add(page);
    return _texts[page - 1];
  }
}

/// Notes what is painted.
class _Canvas extends Fake implements Canvas {
  final marks = <({Rect at, double strength})>[];

  @override
  void drawRRect(RRect rrect, Paint paint) =>
      marks.add((at: rrect.outerRect, strength: paint.color.a));
}

void main() {
  testWidgets('the pages of a long paper are drawn as they come into view', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final document = _Document(400);
    await tester.pumpWidget(
      PrismApp(home: ReaderOutline(reader: _Reading(document))),
    );
    await tester.pump();
    expect(document.drawn, containsAll([1, 2, 3, 9]));
    expect(document.drawn, hasLength(lessThan(40)));
    await tester.drag(find.byType(ReaderOutline), const Offset(0, -5000));
    await tester.pump();
    final kept = tester
        .widgetList<PdfPageView>(find.byType(PdfPageView, skipOffstage: false))
        .map((view) => view.pageNumber);
    expect(kept, contains(greaterThan(80)));
    expect(kept, isNot(contains(1)), reason: 'nor are those gone by kept');
    expect(kept, hasLength(lessThan(40)));
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  group('the way to another place', () {
    late _Viewer viewer;
    late ReaderGlide glide;
    var woken = 0;

    setUp(() {
      viewer = _Viewer();
      woken = 0;
      glide = ReaderGlide(viewer: viewer, wake: () => woken++);
    });

    /// Where the middle of the window is after each frame.
    List<double> follow([int frames = 200]) => [
      viewer.centerPosition.dy,
      for (var i = 0; i < frames && glide.step(_dt); i++)
        viewer.centerPosition.dy,
      viewer.centerPosition.dy,
    ];

    test('leads there without a leap and says when', () async {
      var arrived = false;
      final arrival = glide
          .to(const Offset(500, 2000))
          .then((_) => arrived = true);
      expect(woken, 1);
      expect(viewer.centerPosition.dy, 400, reason: 'not yet');
      final course = follow();
      expect(course.last, moreOrLessEquals(2000, epsilon: 0.1));
      for (var i = 1; i < course.length; i++) {
        expect(course[i] - course[i - 1], inInclusiveRange(-0.01, 160));
      }
      await arrival;
      expect(arrived, isTrue);
      expect(glide.isUnderway, isFalse);
    });

    test('changed midway goes on from its place and speed', () {
      glide.to(const Offset(500, 2000));
      for (var i = 0; i < 10; i++) {
        glide.step(_dt);
      }
      final before = viewer.centerPosition.dy;
      glide.step(_dt);
      final speed = viewer.centerPosition.dy - before;
      final from = viewer.centerPosition.dy;
      glide.to(const Offset(500, 400));
      expect(viewer.centerPosition.dy, from);
      glide.step(_dt);
      final next = viewer.centerPosition.dy - from;
      expect(next, inExclusiveRange(0, speed), reason: 'slows down first');
      expect(follow().last, moreOrLessEquals(400, epsilon: 0.1));
    });

    test('is told by where it is to end, so quick turns add up', () {
      for (var i = 0; i < 3; i++) {
        glide
          ..to(glide.goal.center + const Offset(0, 1000))
          ..step(_dt);
      }
      expect(glide.goal.center.dy, 3400);
      expect(follow(400).last, moreOrLessEquals(3400, epsilon: 0.1));
      expect(glide.goal.center.dy, moreOrLessEquals(3400, epsilon: 0.1));
    });

    test('ends inside the paper, zoomed as asked', () {
      glide.to(const Offset(900, 99999), zoom: 2);
      follow(400);
      expect(viewer.currentZoom, moreOrLessEquals(2, epsilon: 0.01));
      expect(viewer.centerPosition.dx, moreOrLessEquals(875, epsilon: 0.5));
      expect(viewer.centerPosition.dy, moreOrLessEquals(4900, epsilon: 0.5));
    });

    test('is given up where the hand takes the page', () async {
      final arrival = glide.to(const Offset(500, 2000));
      glide.step(_dt);
      final own = viewer.value = viewer.calcMatrixFor(
        const Offset(500, 777),
        viewSize: viewer.viewSize,
      );
      expect(glide.step(_dt), isFalse);
      expect(viewer.value, own);
      await arrival;
      expect(glide.goal.center.dy, moreOrLessEquals(777));
    });
  });

  group('text on a page', () {
    test('is found line by line, without the blanks between', () {
      final text = _pageOf(['one two', ' three']);
      final found = LocatedText.of(text, 4, 13);
      expect(found.page, 1);
      expect(
        [for (final line in found.lines) (line.left, line.right, line.top)],
        [(40, 70, 800), (10, 60, 780)],
      );
      expect((found.bounds.left, found.bounds.right), (10, 70));
    });

    test('of another column is a line of its own', () {
      final text = _pageOf(['ab${' ' * 9}cd']);
      expect(LocatedText.of(text, 0, 13).lines, hasLength(2));
    });
  });

  group('what a search finds', () {
    late _Searcher searcher;
    late ReaderFinds finds;
    var seen = true;

    setUp(() {
      seen = true;
      searcher = _Searcher(_pageOf(['retrieval and a return', 'to retrieval']));
      finds = ReaderFinds(searcher: searcher, isSeen: (_) => seen, wake: () {});
    });

    List<({Rect at, double strength})> marks() {
      final canvas = _Canvas();
      finds.paint(canvas, const Rect.fromLTWH(0, 0, 600, 800), _Page());
      // Line by line; the lines stand 20 apart.
      return canvas.marks..sort(
        (a, b) => (a.at.top * 1000 + a.at.left).compareTo(
          b.at.top * 1000 + b.at.left,
        ),
      );
    }

    void rest() {
      for (var i = 0; i < 200 && finds.step(_dt); i++) {}
    }

    test('comes up bit by bit', () {
      searcher.search('ret');
      finds.sync();
      expect(marks(), isEmpty, reason: 'nothing to be seen of it yet');
      finds.step(_dt);
      final first = marks();
      expect(first, hasLength(3));
      rest();
      final last = marks();
      for (final (index, mark) in last.indexed) {
        expect(first[index].strength, lessThan(mark.strength / 2));
      }
    });

    test('grows with the word instead of being found anew', () {
      searcher.search('ret');
      finds.sync();
      marks();
      rest();
      final short = marks().first;
      searcher.search('retrieval');
      finds.sync();
      final began = marks();
      expect(began, hasLength(3), reason: 'one of them is on its way out');
      expect(began.first.at, short.at);
      expect(began.first.strength, short.strength);
      finds.step(_dt);
      final after = marks().first.at;
      expect(after.left, short.at.left);
      expect(after.right - short.at.right, inExclusiveRange(0, 30));
      rest();
      expect(marks(), hasLength(2));
      expect(marks().first.at.width, moreOrLessEquals(90, epsilon: 2));
    });

    test('fades once the search is over', () {
      searcher.search('retrieval');
      finds.sync();
      marks();
      rest();
      final before = marks();
      searcher.search(null);
      finds.sync();
      expect(marks(), before);
      finds.step(_dt);
      expect(marks().first.strength, lessThan(before.first.strength));
      rest();
      expect(marks(), isEmpty);
    });

    test('stays while the next search is still under way', () {
      searcher.search('retrieval');
      finds.sync();
      marks();
      rest();
      final before = marks();
      searcher
        ..search('return')
        ..scanned = false;
      finds.sync();
      expect(marks(), before);
      searcher.scanned = true;
      finds.sync();
      rest();
      expect(marks(), hasLength(1));
    });

    test('is lit gradually when it is its turn', () {
      searcher.search('retrieval', current: 0);
      finds.sync();
      marks();
      rest();
      final lit = marks();
      expect(lit.first.strength, greaterThan(lit.last.strength));
      searcher.currentIndex = 1;
      finds.sync();
      expect(marks().last.strength, moreOrLessEquals(lit.last.strength));
      finds.step(_dt);
      final next = marks().last;
      expect(
        next.strength,
        inExclusiveRange(lit.last.strength, lit.first.strength),
      );
      rest();
      expect(marks().last.strength, moreOrLessEquals(lit.first.strength));
    });

    test('is simply there on a page nobody sees', () {
      seen = false;
      searcher.search('retrieval');
      finds.sync();
      expect(marks(), hasLength(2));
      expect(marks().first.strength, greaterThan(0.2));
      expect(finds.step(_dt), isFalse);
    });
  });

  group('the text picked', () {
    late _PickingViewer viewer;
    late List<PdfPageText> pages;
    late _Texts texts;
    late ReaderSelection selection;

    setUp(() {
      viewer = _PickingViewer();
      pages = [
        for (var number = 1; number <= 3; number++)
          _pageOf(['one two three ', 'four five six'], number: number),
      ];
      texts = _Texts(pages);
      selection = ReaderSelection(viewer: viewer, texts: texts, wake: () {});
    });

    void pick(int from, int to, {int page = 1, int? lastPage}) =>
        viewer.textSelectionPointRange = PdfTextSelectionRange.fromPoints(
          PdfTextSelectionPoint(pages[page - 1], from),
          PdfTextSelectionPoint(pages[(lastPage ?? page) - 1], to - 1),
        );

    List<({Rect at, double strength})> marks([int page = 1]) {
      final canvas = _Canvas();
      selection.paint(
        canvas,
        viewer.layout.pageLayouts[page - 1],
        viewer.pages[page - 1],
        onDark: true,
      );
      return canvas.marks;
    }

    void rest() {
      for (var i = 0; i < 300 && selection.step(_dt); i++) {}
    }

    List<Offset> hanging() => [
      for (final drop in selection.drops)
        if (drop.size > 0) drop.at,
    ];

    test('comes up where it is, without handles for a mouse', () {
      pick(4, 7);
      expect(marks(), isEmpty, reason: 'nothing to be seen of it yet');
      selection.step(_dt);
      final first = marks().single;
      rest();
      final last = marks().single;
      expect(first.at, last.at);
      expect(last.at.left, moreOrLessEquals(39));
      expect(last.at.right, moreOrLessEquals(71));
      expect(first.strength, lessThan(last.strength / 2));
      expect(hanging(), isEmpty);
    });

    test('runs along the lines to where it is to end', () {
      pick(4, 7);
      marks();
      rest();
      // To the middle of the line below.
      pick(4, 17);
      final widths = <double>[];
      double width() => marks().fold(0, (sum, mark) => sum + mark.at.width - 2);
      widths.add(width());
      while (selection.step(_dt)) {
        widths.add(width());
      }
      widths.add(width());
      expect(widths.first, moreOrLessEquals(30));
      expect(widths.last, moreOrLessEquals(120, epsilon: 0.5));
      expect(widths.length, greaterThan(6));
      for (var i = 1; i < widths.length; i++) {
        expect(widths[i] - widths[i - 1], inInclusiveRange(-0.5, 40));
      }
      expect(marks(), hasLength(2));
    });

    test('fades where it was as another comes up elsewhere', () {
      pick(0, 3);
      marks();
      rest();
      final own = marks().single;
      pick(19, 23);
      expect(marks().single, own);
      selection.step(_dt);
      final both = marks();
      expect(both, hasLength(2));
      expect(both.first.at, own.at);
      expect(both.first.strength, lessThan(own.strength));
      expect(both.last.strength, lessThan(own.strength / 2));
      rest();
      expect(marks().single.at.top, greaterThan(own.at.bottom));
      viewer.textSelectionPointRange = null;
      expect(marks().single.strength, moreOrLessEquals(own.strength));
      rest();
      expect(marks(), isEmpty);
    });

    test('reaches over the pages between, once their text is there', () async {
      pick(4, 7, lastPage: 3);
      marks();
      selection.step(_dt);
      expect(marks(2), isEmpty);
      await pumpEventQueue();
      marks();
      rest();
      expect(marks(), hasLength(2));
      expect(marks(2), hasLength(2));
      expect(marks(3).single.at.right, moreOrLessEquals(71, epsilon: 0.5));
      // Taken back from below, it leaves the other pages upward.
      pick(4, 7);
      final before = marks(2);
      expect(before, hasLength(2));
      selection.step(_dt);
      final after = marks(2);
      expect(after.first.at.left, before.first.at.left);
      rest();
      expect(marks(2), isEmpty);
      expect(marks(), hasLength(1));
    });

    test('has handles at both ends for a finger', () {
      selection.byTouch = true;
      pick(4, 7);
      marks();
      expect(hanging(), isEmpty);
      selection.step(_dt);
      expect(hanging(), hasLength(2));
      rest();
      // The first line is 12 high and at the very top of the page.
      expect(hanging(), [const Offset(40, 12), const Offset(70, 12)]);
      expect(selection.isOnDrop(const Offset(30, 24)), isTrue);
      expect(selection.isOnDrop(const Offset(80, 24)), isTrue);
      expect(selection.isOnDrop(const Offset(200, 24)), isFalse);
      selection.byTouch = false;
      expect(selection.isOnDrop(const Offset(30, 24)), isFalse);
      expect(hanging(), hasLength(2), reason: 'they go bit by bit');
      rest();
      expect(hanging(), isEmpty);
    });

    test('lets a handle pass the other without a leap', () {
      selection.byTouch = true;
      pick(8, 13);
      marks();
      rest();
      var before = hanging();
      // The end is pulled to the first word, past the start.
      for (final (from, to) in [(8, 11), (8, 9), (6, 9), (2, 9), (0, 9)]) {
        pick(from, to);
        for (var frame = 0; frame < 4; frame++) {
          marks();
          selection.step(_dt);
          final now = hanging();
          expect(now, hasLength(2));
          for (final (index, at) in now.indexed) {
            expect((at - before[index]).distance, lessThan(30));
          }
          before = now;
        }
      }
      rest();
      expect(hanging(), [const Offset(0, 12), const Offset(90, 12)]);
      expect(
        [for (final drop in selection.drops) drop.side],
        [
          moreOrLessEquals(-1, epsilon: 0.02),
          moreOrLessEquals(1, epsilon: 0.02),
        ],
      );
    });

    test('is seen larger while a finger pulls at it', () {
      selection.byTouch = true;
      pick(4, 7);
      marks();
      rest();
      expect(selection.lens, 0);
      selection.grab(end: true);
      expect(selection.lens, 0);
      selection.step(_dt);
      expect(selection.lens, inExclusiveRange(0, 0.5));
      rest();
      expect(selection.lens, 1);
      expect(selection.lensView.center, const Offset(70, 6));
      final place = selection.lensPlace & ReaderSelection.lensSize;
      expect(place.left, greaterThanOrEqualTo(8));
      expect(place.top, greaterThanOrEqualTo(8));
      pick(4, 13);
      marks();
      selection.step(_dt);
      expect(
        selection.lensView.center.dx,
        inExclusiveRange(70, 100),
        reason: 'it follows',
      );
      rest();
      expect(selection.lensView.center.dx, moreOrLessEquals(130, epsilon: 0.5));
      selection.release();
      expect(selection.lens, 1);
      rest();
      expect(selection.lens, 0);
    });

    test('is the word closest to a finger', () async {
      String? words(PdfTextSelectionRange? range) => range?.start.text.fullText
          .substring(range.start.index, range.end.index + 1);
      // Between the two lines, closer to the one, and below both.
      expect(
        words(await selection.wordNear(const Offset(52, 14), reach: 30)),
        'two',
      );
      expect(
        words(await selection.wordNear(const Offset(52, 34), reach: 30)),
        'five',
      );
      expect(
        await selection.wordNear(const Offset(300, 300), reach: 30),
        isNull,
      );
      final held = await selection.wordNear(const Offset(52, 6), reach: 30);
      expect(
        words(selection.wordsBetween(held!, const Offset(110, 6))),
        'two three',
      );
      expect(
        words(selection.wordsBetween(held, const Offset(2, 6))),
        'one two',
      );
      expect(
        words(selection.wordsBetween(held, const Offset(66, 28))),
        'two three four five',
      );
    });
  });
}
