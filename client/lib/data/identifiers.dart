import '../model/paper.dart';

/// A complete identifier pasted on its own, including resolver and PDF URLs.
/// Free text containing an identifier stays a multi-word library search.
class PaperIdentifier {
  const PaperIdentifier._(this.value, {required this.isDoi});

  final String value;
  final bool isDoi;

  String get searchTerm => isDoi ? value : value.replaceFirst(_version, '');

  Uri get link => isDoi
      ? Uri.https('doi.org', '/$value')
      : Uri.https('arxiv.org', '/abs/$value');

  static final _doi = RegExp(r'^10\.\d{4,9}/\S+$');
  static final _embeddedDoi = RegExp(r'10\.\d{4,9}/\S+');
  static final _embeddedArxiv = RegExp(r'\d{4}\.\d{4,5}(v\d+)?');
  static final _arxiv = RegExp(
    r'^(?:\d{4}\.\d{4,5}|[a-z\-]+(?:\.[a-z]{2})?/\d{7})(?:v\d+)?$',
    caseSensitive: false,
  );
  static final _version = RegExp(r'v\d+$', caseSensitive: false);
  static final _prefix = RegExp(
    r'^(?:doi|arxiv)\s*[:：]\s*',
    caseSensitive: false,
  );
  static final _resolver = RegExp(
    r'^(?:https?://)?(?:(?:dx\.)?doi\.org/|(?:www\.)?arxiv\.org/(?:abs|pdf|html)/)',
    caseSensitive: false,
  );

  static PaperIdentifier? parse(String text) {
    var id = text.trim().replaceFirst(_prefix, '');
    if (id.isEmpty) return null;
    final url = _resolver.firstMatch(id);
    if (url != null) {
      id = id.substring(url.end).split(RegExp(r'[?#]')).first;
      try {
        id = Uri.decodeComponent(id);
      } on ArgumentError {
        return null;
      } on FormatException {
        return null;
      }
      if (url[0]!.toLowerCase().contains('arxiv.org')) {
        id = id.replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');
      }
    }
    if (_doi.hasMatch(id)) return PaperIdentifier._(id, isDoi: true);
    if (_arxiv.hasMatch(id)) return PaperIdentifier._(id, isDoi: false);
    return null;
  }

  /// The import dialog also accepts a number embedded in a longer citation.
  static PaperIdentifier? fromCitation(String text) {
    final direct = parse(text);
    if (direct != null) return direct;
    final match =
        _embeddedDoi.firstMatch(text) ?? _embeddedArxiv.firstMatch(text);
    return match == null ? null : parse(match[0]!);
  }

  static PaperIdentifier? of(Paper paper) =>
      parse(paper.doi) ?? parse(paper.arxiv);
}
