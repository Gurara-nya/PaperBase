/// Inline code is matched first so delimiters in examples stay literal.
/// Requiring a non-space before the closer and no following digit keeps
/// e.g. "$50 or $80" from being interpreted as one equation.
const inlineDollarPattern =
    r'(?<![\\$])(\$(?![\s$])([^`\n$]*?[^\s\\`$])\$)(?![\d$])';
const inlineParenthesisPattern = r'(?<!\\)(\\\((.+?)\\\))';
final _protectedCell = RegExp(
  r'`[^`\n]*`|\\\||'
  '$inlineDollarPattern|$inlineParenthesisPattern',
);

String withoutInlineMathOrCode(String text) =>
    text.replaceAll(_protectedCell, ' ');

/// Math absolute values and escaped pipes are not table column separators.
List<String> splitAcademicRow(String row) {
  var text = row.trim();
  if (text.startsWith('|')) text = text.substring(1);
  if (text.endsWith('|') && !text.endsWith(r'\|')) {
    text = text.substring(0, text.length - 1);
  }
  final fields = <String>[];
  var offset = 0;
  void add(String part) {
    final pieces = part.split('|');
    fields.last += pieces.first;
    fields.addAll(pieces.skip(1));
  }

  fields.add('');
  for (final match in _protectedCell.allMatches(text)) {
    add(text.substring(offset, match.start));
    fields.last += match[0] == r'\|' ? '|' : match[0]!;
    offset = match.end;
  }
  add(text.substring(offset));
  return fields.map((s) => s.trim()).toList();
}

final _opening = RegExp(
  r'`[^`\n]*`|(?<!\\)(?:\$\$|\\\[|\\begin\{(equation\*?|align\*?|aligned|gather\*?|gathered|matrix|pmatrix|bmatrix|vmatrix|Vmatrix|Bmatrix|cases|split|multline\*?|array)\})',
);
final _fence = RegExp(r'^\s*(`{3,}|~{3,})(.*)$');

/// A display is isolated before block parsing. Unclosed streaming expressions
/// fall back to the original text, never a parser error or a lost next line.
typedef AcademicPart = ({String text, bool math, String? codeLanguage});

Iterable<AcademicPart> academicParts(String raw) sync* {
  final lines = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final pending = <String>[];
  AcademicPart prose() {
    final text = pending.join('\n');
    pending.clear();
    return (text: text, math: false, codeLanguage: null);
  }

  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    final fence = _fence.firstMatch(line);
    if (fence != null) {
      if (pending.isNotEmpty) yield prose();
      final language = fence[2]!.trim();
      final delimiter = fence[1]!;
      final start = ++i;
      while (i < lines.length && !lines[i].trim().startsWith(delimiter)) {
        i++;
      }
      final code = lines.sublist(start, i).join('\n');
      final math =
          i < lines.length &&
          const {
            'math',
            'tex',
            'latex',
            'katex',
          }.contains(language.toLowerCase());
      yield (
        text: math ? stripMathDelimiters(code) : code,
        math: math,
        codeLanguage: language,
      );
      continue;
    }
    var cursor = 0;
    // Keep inline expressions in table cells on the row that owns them.
    while (cursor < line.length) {
      final start = _opening.allMatches(line, cursor).firstOrNull;
      if (start == null) break;
      if (start[0]!.startsWith('`')) {
        cursor = start.end;
        continue;
      }
      final env = start[1];
      final end = env != null
          ? '\\end{$env}'
          : start[0] == r'$$'
          ? r'$$'
          : r'\]';
      var j = i;
      var closeAt = line.indexOf(end, start.end);
      while (closeAt < 0 &&
          j + 1 < lines.length &&
          !_fence.hasMatch(lines[j + 1])) {
        closeAt = lines[++j].indexOf(end);
      }
      if (closeAt < 0) break;
      final before = line.substring(0, start.start);
      final first = env == null ? start.end : start.start;
      final last = env == null ? closeAt : closeAt + end.length;
      final expression = j == i
          ? line.substring(first, last)
          : [
              line.substring(first),
              ...lines.sublist(i + 1, j),
              lines[j].substring(0, last),
            ].join('\n');
      final after = (j == i ? line : lines[j]).substring(closeAt + end.length);
      if (j == i &&
          line.contains('|') &&
          (line.trimLeft().startsWith('|') || line.trimRight().endsWith('|'))) {
        final inline = r'\(' + expression + r'\)';
        line = before + inline + after;
        cursor = before.length + inline.length;
        continue;
      }
      if (before.trim().isNotEmpty) pending.add(before);
      if (pending.isNotEmpty) yield prose();
      if (expression.trim().isNotEmpty) {
        yield (text: expression.trim(), math: true, codeLanguage: null);
      }
      i = j;
      line = after;
      cursor = 0;
    }
    pending.add(line);
  }
  if (pending.isNotEmpty) yield prose();
}

String stripMathDelimiters(String source) {
  final text = source.trim();
  for (final (start, end) in const [
    (r'$$', r'$$'),
    (r'\[', r'\]'),
    (r'\(', r'\)'),
    (r'$', r'$'),
  ]) {
    if (text.length >= start.length + end.length &&
        text.startsWith(start) &&
        text.endsWith(end)) {
      return text.substring(start.length, text.length - end.length).trim();
    }
  }
  return text;
}

/// Normalize outer LaTeX environments to the subset used by the Flutter
/// renderer. The original source is the one displayed/exported on request.
String mathForDisplay(String original) {
  var text = original.trim();
  text = text.replaceAll(
    RegExp(
      r'\\(?:begin|end)\{equation\*?\}|\\label\{[^{}]*\}|\\(?:notag|nonumber)\b',
    ),
    '',
  );
  text = text.replaceAllMapped(
    RegExp(
      r'\\(begin|end)\{(?:align\*?|gather\*?|gathered|split|multline\*?)\}',
    ),
    (m) => '\\${m[1]}{aligned}',
  );
  return text.trim();
}

/// Expands the same citation syntax in generated answers, excerpts and the reader.
List<int> expandNumberSpec(String spec, {int maxIndex = 64}) {
  final result = <int>[];
  for (final part in spec.split(RegExp(r'[,，、]'))) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) {
      continue;
    }
    final rangeMatch = RegExp(r'^(\d{1,6})\s*[\-–—~]\s*(\d{1,6})$')
        .firstMatch(trimmed);
    if (rangeMatch != null) {
      final start = int.parse(rangeMatch.group(1)!);
      final end = int.parse(rangeMatch.group(2)!);
      if (start >= 1 &&
          end >= start &&
          end <= maxIndex &&
          (end - start) <= 12) {
        for (var i = start; i <= end; i++) {
          result.add(i);
        }
      }
    } else {
      final v = int.tryParse(trimmed);
      if (v != null && v >= 1 && v <= maxIndex) {
        result.add(v);
      }
    }
  }
  return result;
}
