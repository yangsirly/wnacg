/// Small, dependency-free query preparation for matching a JM title on WNACG.
String jmTitleQuery(String title, {String? author}) {
  final folded = _foldWidth(title);
  final core = _stripTrailingTags(
    _stripExternalBlocks(folded, author: author),
  );
  final cleaned = _words(core);
  if (cleaned.isNotEmpty) return cleaned;
  final fallback = _words(folded);
  return fallback.isNotEmpty ? fallback : folded.trim();
}

/// Optional user-invoked author + distinctive-title alternative; never a
/// replacement for [jmTitleQuery] and never an author-only query.
String? jmRelatedQuery(String title, String? author) {
  if (author == null || author.trim().isEmpty) return null;
  final core = jmTitleQuery(title, author: author);
  final titleWords = core.split(' ').where((word) =>
      word.runes.length >= 2 &&
      !word.runes.any((r) => r >= 0x30 && r <= 0x39) &&
      !_looksLikeIndexToken(word)).toList();
  if (titleWords.isEmpty) return null;
  titleWords.sort((a, b) => b.runes.length.compareTo(a.runes.length));
  final authorPart = _firstAuthor(author);
  if (authorPart.isEmpty || authorPart.toLowerCase() == core.toLowerCase()) return null;
  titleWords.removeWhere((word) => word.toLowerCase() == authorPart.toLowerCase());
  if (titleWords.isEmpty) return null;
  titleWords.sort((a, b) => b.runes.length.compareTo(a.runes.length));
  final tokenRunes = titleWords.first.runes.toList();
  final token = String.fromCharCodes(tokenRunes.take(16));
  return '$authorPart $token';
}

String _stripExternalBlocks(String text, {String? author}) {
  final normalizedAuthor = author == null ? '' : _words(_foldWidth(author));
  final out = StringBuffer();
  final stack = <int>[];
  var start = -1;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (_isOpen(c)) {
      if (stack.isEmpty) start = i;
      stack.add(i);
    } else if (_isClose(c) && stack.isNotEmpty && _matches(text[stack.last], c)) {
      stack.removeLast();
      if (stack.isEmpty) {
        final block = text.substring(start + 1, i);
        final wholeTitle = text.substring(0, start).trim().isEmpty &&
            text.substring(i + 1).trim().isEmpty;
        final squareMetadata = _isSquare(text[start]) && !wholeTitle &&
            !block.runes.any((r) => r >= 0x30 && r <= 0x39);
        final leadingAuthor = normalizedAuthor.isNotEmpty &&
            (text[start] == '(' || text[start] == '（') &&
            out.toString().trim().isEmpty &&
            _words(_foldWidth(block)).toLowerCase() ==
                normalizedAuthor.toLowerCase();
        if (!_isMetadata(block) && !squareMetadata && !leadingAuthor) {
          out.write(text.substring(start, i + 1));
        }
        out.write(' ');
        start = -1;
      }
    } else if (stack.isEmpty) {
      out.write(c);
    }
  }
  if (stack.isNotEmpty) out.write(text.substring(start));
  return out.toString();
}

bool _isMetadata(String block) {
  final s = block.toLowerCase();
  const markers = <String>[
    '作者', '作家', '翻译', '翻譯', '汉化', '漢化', '中文', '中国翻訳', '中国翻译',
    '中文翻訳', '中文翻译', '個人漢化', '个人汉化', '無修正', '无修正', '修正版',
    'イベント', '同人誌即売会',
  ];
  return markers.any(s.contains) ||
      RegExp(r'^(artist|circle|scan)\s*[:：]').hasMatch(s.trim()) ||
      <String>['scanlation', 'translation', 'translated', 'event',
        'comic market', 'comiket', 'digital', 'uncensored']
          .any((word) => _hasAsciiWord(s, word));
}

bool _hasAsciiWord(String text, String word) {
  var at = text.indexOf(word);
  while (at >= 0) {
    final beforeOk = at == 0 || !_isAsciiLetter(text.codeUnitAt(at - 1));
    final end = at + word.length;
    final afterOk = end == text.length || !_isAsciiLetter(text.codeUnitAt(end));
    if (beforeOk && afterOk) return true;
    at = text.indexOf(word, at + 1);
  }
  return false;
}

bool _isAsciiLetter(int c) =>
    (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

String _stripTrailingTags(String text) {
  const tags = <String>[
    '中国翻訳', '中国翻译', '中文翻訳', '中文翻译', '中文版', '漢化版', '汉化版',
    '個人漢化', '个人汉化', '漢化', '汉化', '翻訳', '翻译', '無修正', '无修正',
    '無修', '无修', '修正版', 'DL版', 'デジタル版', 'デジタル', 'digital',
    'カラー化', '全彩', '彩版', '生肉', '嵌字', '掃圖', '扫图',
  ];
  var result = text.trimRight();
  for (var pass = 0; pass < 4; pass++) {
    final lower = result.toLowerCase();
    var removed = false;
    for (final tag in tags) {
      final index = lower.length - tag.length;
      if (index <= 0 || !lower.endsWith(tag.toLowerCase())) continue;
      final previous = result.substring(0, index).runes.last;
      if (_isLetterOrDigit(previous)) continue;
      result = result.substring(0, index).trimRight();
      removed = true;
      break;
    }
    if (!removed) break;
  }
  return result;
}

bool _looksLikeIndexToken(String word) {
  final lower = word.toLowerCase();
  return lower.startsWith('第') || lower.startsWith('vol') ||
      lower.startsWith('ch') || lower.startsWith('part') ||
      lower.startsWith('ep') || lower.endsWith('巻') ||
      lower.endsWith('話') || lower.endsWith('章');
}

String _firstAuthor(String raw) {
  final folded = _foldWidth(raw).trim();
  // Author lists commonly use commas, slashes, ampersands, or semicolons.
  final first = folded.split(RegExp(r'[,，、/&＋+;；|]')).first;
  return _words(first);
}

String _words(String text) {
  final out = StringBuffer();
  var pendingSpace = false;
  for (final rune in text.runes) {
    final isWord = _isLetterOrDigit(rune);
    if (isWord) {
      if (pendingSpace && out.isNotEmpty) out.write(' ');
      out.writeCharCode(rune);
      pendingSpace = false;
    } else {
      pendingSpace = true;
    }
  }
  return out.toString().trim();
}

String _foldWidth(String text) {
  final out = StringBuffer();
  for (final r in text.runes) {
    if (r == 0x3000) {
      out.write(' ');
    } else if (r >= 0xFF01 && r <= 0xFF5E) {
      out.writeCharCode(r - 0xFEE0);
    } else {
      out.writeCharCode(r);
    }
  }
  return out.toString();
}

bool _isLetterOrDigit(int r) =>
    (r >= 0x30 && r <= 0x39) ||
    (r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A) ||
    (r >= 0x3040 && r <= 0x30FF && r != 0x30FB) ||
    (r >= 0x3400 && r <= 0x9FFF) ||
    (r >= 0xAC00 && r <= 0xD7AF) || (r >= 0xF900 && r <= 0xFAFF) ||
    (r >= 0x20000 && r <= 0x3134F);

bool _isSquare(String c) => '[［【'.contains(c);
bool _isOpen(String c) => '([{（［｛【'.contains(c);
bool _isClose(String c) => ')]}）］｝】'.contains(c);
bool _matches(String open, String close) =>
    (open == '(' && close == ')') || (open == '[' && close == ']') ||
    (open == '{' && close == '}') || (open == '（' && close == '）') ||
    (open == '［' && close == '］') || (open == '｛' && close == '｝') ||
    (open == '【' && close == '】');
