import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app/version.dart';
import '../model/model.dart';
import 'backend.dart';

typedef HttpFetch =
    Future<({int status, String body})> Function(
      Uri uri,
      Map<String, String> headers,
    );

/// Resolves registered bibliographic metadata from Crossref (DOI) and arXiv,
/// without searching the open web.
class MetadataLookup {
  const MetadataLookup({HttpFetch? fetch}) : _fetch = fetch ?? _defaultFetch;

  static const _userAgent =
      'PaperBase/$kCurrentAppVersion (https://github.com/Gurara-nya/PaperBase)';
  static const _timeout = Duration(seconds: 12);

  final HttpFetch _fetch;

  Future<Paper?> lookUp(Paper paper, {bool enabled = true}) async {
    if (!enabled) {
      throw const BackendMissing('已在“工具 → 模型与解析”里关闭联网查题录');
    }
    final doi = _cleanDoi(paper.doi);
    final arxiv = _cleanArxiv(paper.arxiv);
    if (doi.isNotEmpty) {
      final found = await _fromCrossref(paper, doi);
      if (found != null) {
        return found;
      }
    }
    if (arxiv.isNotEmpty) {
      return _fromArxiv(paper, arxiv);
    }
    return null;
  }

  Future<Paper?> _fromCrossref(Paper paper, String doi) async {
    final uri = Uri(
      scheme: 'https',
      host: 'api.crossref.org',
      pathSegments: ['works', doi],
    );
    final response = await _fetch(uri, const {
      'Accept': 'application/json',
      'User-Agent': _userAgent,
    });
    if (response.status == 404) {
      return null;
    }
    if (response.status < 200 || response.status >= 300) {
      throw BackendMissing('Crossref 暂时没有回应（HTTP ${response.status}）');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) {
      return null;
    }
    final message = decoded.cast<String, dynamic>().object('message');
    if (message == null) {
      return null;
    }
    final titles = message.strings('title');
    final title = _cleanText(titles.firstOrNull ?? '');
    if (title.isEmpty) {
      return null;
    }
    final authors = <String>[
      for (final entry in message.list('author', (a) => a))
        if (_authorOf(entry) case final name when name.isNotEmpty) name,
    ];
    final year =
        _yearOf(message.object('published-print')) ??
        _yearOf(message.object('published-online')) ??
        _yearOf(message.object('issued'));
    final containers = message.strings('container-title');
    final venue = _cleanText(
      containers.firstOrNull ?? message.str('publisher'),
    );
    final kind = switch (message.str('type')) {
      'proceedings-article' => PaperKind.conference,
      'posted-content' => PaperKind.preprint,
      'dissertation' => PaperKind.thesis,
      'book' || 'monograph' || 'edited-book' => PaperKind.book,
      'report' => PaperKind.report,
      _ => PaperKind.article,
    };
    return Paper(
      id: paper.id,
      title: title,
      authors: authors,
      year: year,
      venue: venue,
      kind: kind,
      doi: message.str('DOI', doi),
      arxiv: paper.arxiv,
      volume: message.str('volume'),
      issue: message.str('issue'),
      pagesRange: message.str('page'),
      abstract: _cleanText(message.str('abstract')),
      addedAt: paper.addedAt,
    );
  }

  Future<Paper?> _fromArxiv(Paper paper, String arxiv) async {
    final base = arxiv.replaceFirst(RegExp(r'^arXiv:', caseSensitive: false), '');
    final uri = Uri.https('export.arxiv.org', '/api/query', {'id_list': base});
    final response = await _fetch(uri, const {
      'Accept': 'application/atom+xml, application/xml, text/xml',
      'User-Agent': _userAgent,
    });
    if (response.status == 404) {
      return null;
    }
    if (response.status < 200 || response.status >= 300) {
      throw BackendMissing('arXiv 暂时没有回应（HTTP ${response.status}）');
    }
    final entryMatch = RegExp(
      r'<entry\b[^>]*>([\s\S]*?)</entry>',
      caseSensitive: false,
    ).firstMatch(response.body);
    if (entryMatch == null) {
      return null;
    }
    final entry = entryMatch.group(1)!;
    final idUrl = _xmlTag(entry, 'id');
    if (idUrl.isEmpty || idUrl.contains('/api/errors')) {
      return null;
    }
    final title = _cleanText(_xmlTag(entry, 'title'));
    if (title.isEmpty || title.toLowerCase() == 'error') {
      return null;
    }
    final authors = <String>[
      for (final match in RegExp(
        r'<author\b[^>]*>([\s\S]*?)</author>',
        caseSensitive: false,
      ).allMatches(entry))
        if (_cleanText(_xmlTag(match.group(1)!, 'name'))
            case final name when name.isNotEmpty)
          name,
    ];
    final published = _xmlTag(entry, 'published');
    final year = published.length >= 4
        ? int.tryParse(published.substring(0, 4))
        : null;
    final summary = _cleanText(_xmlTag(entry, 'summary'));
    final doi = _cleanText(_xmlTag(entry, 'arxiv:doi'));
    final journal = _cleanText(_xmlTag(entry, 'arxiv:journal_ref'));
    return Paper(
      id: paper.id,
      title: title,
      authors: authors,
      year: year,
      venue: journal.isEmpty ? 'arXiv' : journal,
      kind: journal.isEmpty ? PaperKind.preprint : PaperKind.article,
      doi: doi.isEmpty ? paper.doi : doi,
      arxiv: base,
      abstract: summary,
      addedAt: paper.addedAt,
    );
  }

  static String _cleanDoi(String raw) => raw
      .trim()
      .replaceFirst(
        RegExp(r'^(https?://(dx\.)?doi\.org/|doi:\s*)', caseSensitive: false),
        '',
      )
      .trim();

  static String _cleanArxiv(String raw) => raw
      .trim()
      .replaceFirst(
        RegExp(
          r'^(https?://arxiv\.org/(abs|pdf)/|arXiv:\s*)',
          caseSensitive: false,
        ),
        '',
      )
      .replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')
      .trim();

  static String _authorOf(Json author) {
    final given = _cleanText(author.str('given'));
    final family = _cleanText(author.str('family'));
    if (given.isNotEmpty && family.isNotEmpty) {
      return '$given $family';
    }
    if (family.isNotEmpty) {
      return family;
    }
    return _cleanText(author.str('name'));
  }

  static int? _yearOf(Json? dateField) {
    final parts = dateField?['date-parts'];
    if (parts is List && parts.isNotEmpty && parts.first is List) {
      final first = (parts.first as List).firstOrNull;
      if (first is num) {
        return first.toInt();
      }
    }
    return null;
  }

  static String _xmlTag(String xml, String tag) {
    final escaped = RegExp.escape(tag);
    final match = RegExp(
      '<$escaped\\b[^>]*>([\\s\\S]*?)</$escaped>',
      caseSensitive: false,
    ).firstMatch(xml);
    return match?.group(1) ?? '';
  }

  static String _cleanText(String raw) {
    if (raw.isEmpty) {
      return '';
    }
    return _decodeEntities(raw.replaceAll(RegExp(r'<[^>]+>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _decodeEntities(String input) => input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (match) {
        final code = int.tryParse(match.group(1)!, radix: 16);
        return code == null ? match.group(0)! : String.fromCharCode(code);
      })
      .replaceAllMapped(RegExp(r'&#(\d+);'), (match) {
        final code = int.tryParse(match.group(1)!);
        return code == null ? match.group(0)! : String.fromCharCode(code);
      });

  static Future<({int status, String body})> _defaultFetch(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(uri).timeout(_timeout);
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(_timeout);
      final body = await utf8.decodeStream(response).timeout(_timeout);
      return (status: response.statusCode, body: body);
    } on TimeoutException {
      throw const BackendMissing('联网查询题录超时');
    } on SocketException {
      throw const BackendMissing('连不上网络，无法查询题录');
    } on HttpException {
      throw const BackendMissing('网络响应异常，无法查询题录');
    } finally {
      client.close(force: true);
    }
  }
}
