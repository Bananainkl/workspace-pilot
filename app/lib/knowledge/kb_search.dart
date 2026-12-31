import 'dart:io';
import 'dart:math' as math;

import 'package:sqlite3/sqlite3.dart';

import 'kb_models.dart';
import 'kb_s2t.dart';

final _latinTokenRe = RegExp(r'[A-Za-z0-9][A-Za-z0-9_.-]*');
final _cjkRunRe = RegExp(r'[\u4E00-\u9FFF\u3400-\u4DBF]+');
final _pageMarkerRe = RegExp(r'<!--\s*p(\d+)\s*-->');
final _timecodeRe = RegExp(r'\[(\d{1,2}:\d{2}:\d{2})\]');
final _asciiLettersRe = RegExp(r'[A-Za-z]');

const _multiStopwords = <String>[
  '為什麼',
  '为什么',
  '怎麼樣',
  '怎么样',
  '有沒有',
  '有没有',
  '什麼是',
  '什么是',
  '有什麼',
  '有什么',
  '什麼',
  '甚麼',
  '什么',
  '怎麼',
  '怎樣',
  '怎么',
  '請問',
  '请问',
  '詳細介紹',
  '详细介绍',
  '介紹一下',
  '介绍一下',
  '幫我介紹',
  '帮我介绍',
  '介紹',
  '介绍',
  '幫我',
  '帮我',
  '這份',
  '这份',
  '這個',
  '这个',
  '那份',
  '那個',
  '那个',
  '講解',
  '讲解',
  '講講',
  '讲讲',
  '詳細',
  '详细',
  '告訴',
  '告诉',
  '一下',
  '可以',
  '能否',
  '可否',
  '有冇',
  '哪些',
  '哪個',
  '哪个',
  '多少',
  '關於',
  '关于',
  '應該',
  '应该',
  '需要',
  '如何',
  '理解',
  '內容',
  '内容',
];

const _genericDomainTerms = <String>{
  '项目', 'project', '资料', '文件', '文档', '报告', '计划',
  'document', 'report', 'plan', 'overview', 'summary',
};

final _particleStopwordsRe = RegExp(r'[的嗎吗呢啊吧了嘛呀哦]+');
final _earlyPageRe = RegExp(r'^p\.([1-6])$');
final _dupSuffixRe = RegExp(r'_dup\d*', caseSensitive: false);
final _disclaimerRe = RegExp(r'(FOR INTERNAL USE ONLY|CONFIDENTIAL|不得对外发布|不得對外發布|仅供内部参考|僅供內部參考)', caseSensitive: false);
final _sourceHeaderLineRe = RegExp(r'^>\s*來源[^\n]*\n?', caseSensitive: false);
final _pageHeaderLineRe = RegExp(r'^第\s*\d+\s*頁', multiLine: true);
final _whitespaceRunRe = RegExp(r'\s+');
final _multiNewlineRe = RegExp(r'\n{3,}');

/// Configures read-only SQLite performance pragmas (256 MB mmap, 32 MB cache,
/// in-memory temp store) so repeated FTS5 & indexed queries stay in memory.
void configureKbReadOnlyPragmas(Database db) {
  try {
    db.execute('PRAGMA query_only = ON');
    db.execute('PRAGMA temp_store = MEMORY');
    db.execute('PRAGMA mmap_size = 268435456');
    db.execute('PRAGMA cache_size = -32768');
  } catch (_) {
    // Ignore unsupported pragmas on minimal SQLite builds.
  }
}

/// Persistent read-only handle for a Project KB SQLite file.
///
/// Caches database format, FTS5 availability, and an LRU table of recent query
/// results so steady-state lookups avoid Isolate/open overhead and repeat
/// queries return in sub-millisecond time.
class KbPreparedHandle {
  KbPreparedHandle._(this.path, this.db, this.format, this.hasFts);

  final String path;
  final Database db;
  final KbFormat? format;
  final bool hasFts;

  static const int _maxCacheEntries = 64;
  final _cache = <String, List<KbHit>>{};

  static KbPreparedHandle open(String path) {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    configureKbReadOnlyPragmas(db);
    final metaRows = db.select("SELECT value FROM meta WHERE key = 'format'");
    final format = metaRows.isEmpty ? null : KbFormat.parse(metaRows.first['value'] as String?);
    final hasFts = format == KbFormat.fullV1 && _canUseChunksFts(db);
    return KbPreparedHandle._(path, db, format, hasFts);
  }

  List<KbHit> search(
    String query, {
    int limit = 6,
    int maxTotalChars = 4500,
  }) {
    if (format == null) return const [];
    final cacheKey = '${query.trim()}|$limit|$maxTotalChars';
    final cached = _cache.remove(cacheKey);
    if (cached != null) {
      // Refresh LRU recency.
      _cache[cacheKey] = cached;
      return cached;
    }
    final terms = extractSearchTerms(query);
    if (terms.isEmpty) return const [];
    final candidates = format == KbFormat.fullV1
        ? _searchFull(db, terms, limit: limit, hasFtsOverride: hasFts)
        : _searchCompact(db, terms, limit: limit);
    final hits = _applyBudget(candidates, limit: limit, maxTotalChars: maxTotalChars);
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[cacheKey] = hits;
    return hits;
  }

  void close() {
    _cache.clear();
    db.close();
  }
}

class KbQueryTerms {
  const KbQueryTerms({
    required this.scanTerms,
    required this.ftsTerms,
    this.specificTerms = const [],
    this.genericTerms = const {},
    this.rawQuery = '',
  });

  /// Terms used for substring scanning and Dart-side re-ranking (includes
  /// original + Simplified->Traditional variants and case variants for ASCII).
  final List<String> scanTerms;

  /// Specific (non-generic) scan terms; empty when query only has filler/generic words.
  final List<String> specificTerms;

  /// Lowercase set of common project-document query nouns.
  final Set<String> genericTerms;

  /// Terms of length >= 3 suitable for SQLite FTS5 trigram queries.
  final List<String> ftsTerms;

  /// Original query used for transliteration variants and ranking.
  final String rawQuery;

  bool get isEmpty => scanTerms.isEmpty && ftsTerms.isEmpty;
  bool get hasSpecificTerms => specificTerms.isNotEmpty;
}

/// Extracts search terms from [query], removing Chinese filler words, keeping
/// <=4-char CJK runs intact, splitting longer CJK runs into bigrams (scan) and
/// trigrams (FTS5), and expanding Simplified queries to Hong Kong Traditional.
KbQueryTerms extractSearchTerms(String query) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) {
    return const KbQueryTerms(scanTerms: [], ftsTerms: []);
  }

  final latinBase = <String>[];
  for (final m in _latinTokenRe.allMatches(trimmed)) {
    final token = m.group(0)!.replaceAll(RegExp(r'^[._-]+|[._-]+$'), '');
    if (token.length >= 2) latinBase.add(token);
  }

  var cjkText = trimmed;
  for (final stop in _multiStopwords) {
    cjkText = cjkText.replaceAll(stop, ' ');
  }
  cjkText = cjkText.replaceAll(_particleStopwordsRe, ' ');

  final cjkScanBase = <String>[];
  final cjkFtsBase = <String>[];
  final singleFallback = <String>[];

  for (final m in _cjkRunRe.allMatches(cjkText)) {
    final run = m.group(0)!;
    if (run.length == 1) {
      singleFallback.add(run);
      continue;
    }
    if (run.length <= 4) {
      cjkScanBase.add(run);
      if (run.length >= 3) {
        cjkFtsBase.add(run);
      }
      continue;
    }
    // Longer runs: distinct bigrams for instr/ranking and trigrams for FTS5.
    for (var i = 0; i <= run.length - 2; i++) {
      cjkScanBase.add(run.substring(i, i + 2));
    }
    for (var i = 0; i <= run.length - 3; i++) {
      cjkFtsBase.add(run.substring(i, i + 3));
    }
  }

  final combinedBase = <String>[...latinBase, ...cjkScanBase];
  if (combinedBase.isEmpty && singleFallback.isNotEmpty) {
    combinedBase.addAll(singleFallback);
  }

  // Deduplicate and cap base terms (longest first, stable order on equal length).
  final seenBase = <String>{};
  final dedupBase = <String>[];
  for (final t in combinedBase) {
    if (seenBase.add(t)) dedupBase.add(t);
  }
  dedupBase.sort((a, b) => b.length.compareTo(a.length));
  final cappedBase = dedupBase.take(8).toList(growable: false);

  final scanOut = <String>[];
  final seenScan = <String>{};
  void addScan(String term) {
    if (term.isNotEmpty && seenScan.add(term)) scanOut.add(term);
  }

  for (final term in cappedBase) {
    addScan(term);
    if (_asciiLettersRe.hasMatch(term)) {
      addScan(term.toLowerCase());
      addScan(term.toUpperCase());
    } else {
      addScan(toTraditional(term));
      addScan(toSimplified(term));
    }
  }

  final genericSet = <String>{};
  final specificScan = <String>[];
  for (final term in scanOut) {
    final lower = term.toLowerCase();
    final tradLower = toTraditional(lower);
    if (_genericDomainTerms.contains(lower) || _genericDomainTerms.contains(tradLower)) {
      genericSet.add(lower);
    } else {
      specificScan.add(term);
    }
  }

  final ftsBase = <String>[
    for (final t in latinBase)
      if (t.length >= 3) t.toLowerCase(),
    ...cjkFtsBase,
  ];
  // Prioritize specific trigrams before generic project terms.
  ftsBase.sort((a, b) {
    final genA = _genericDomainTerms.contains(a.toLowerCase()) || _genericDomainTerms.contains(toTraditional(a)) ? 1 : 0;
    final genB = _genericDomainTerms.contains(b.toLowerCase()) || _genericDomainTerms.contains(toTraditional(b)) ? 1 : 0;
    return genA.compareTo(genB);
  });

  final seenFts = <String>{};
  final ftsOut = <String>[];
  for (final term in ftsBase) {
    if (ftsOut.length >= 10) break;
    if (seenFts.add(term)) ftsOut.add(term);
    final trad = toTraditional(term);
    if (ftsOut.length < 10 && seenFts.add(trad)) ftsOut.add(trad);
    final simp = toSimplified(term);
    if (ftsOut.length < 10 && seenFts.add(simp)) ftsOut.add(simp);
  }

  return KbQueryTerms(
    scanTerms: List.unmodifiable(scanOut),
    specificTerms: List.unmodifiable(specificScan),
    genericTerms: Set.unmodifiable(genericSet),
    ftsTerms: List.unmodifiable(ftsOut),
    rawQuery: trimmed,
  );
}

/// Returns the nearest preceding page marker (`p.N`) or video timecode
/// (`HH:MM:SS`) for [offset] inside [body], or the first marker inside
/// `[offset, maxEnd)` if none precedes it.
String nearestLocatorInBody(String body, int offset, {int? maxEnd}) {
  var bestPos = -1;
  var bestLabel = '';

  void consider(int pos, String label) {
    if (pos <= offset + 16 && pos >= bestPos) {
      bestPos = pos;
      bestLabel = label;
    }
  }

  for (final m in _pageMarkerRe.allMatches(body)) {
    consider(m.start, 'p.${m.group(1)}');
  }
  for (final m in _timecodeRe.allMatches(body)) {
    consider(m.start, m.group(1)!);
  }
  if (bestLabel.isNotEmpty) return bestLabel;

  final limit = maxEnd ?? body.length;
  var firstPos = limit;
  var firstLabel = '';
  for (final m in _pageMarkerRe.allMatches(body)) {
    if (m.start < firstPos) {
      firstPos = m.start;
      firstLabel = 'p.${m.group(1)}';
    }
    break;
  }
  for (final m in _timecodeRe.allMatches(body)) {
    if (m.start < firstPos) {
      firstPos = m.start;
      firstLabel = m.group(1)!;
    }
    break;
  }
  return firstLabel;
}

/// Extracts a readable excerpt around the densest match region in [body].
({String snippet, String locator}) extractDenseSnippet(
  String body,
  List<String> terms, {
  int radius = 320,
  int maxChars = 720,
}) {
  final lowerBody = body.toLowerCase();
  final hits = <int>[];
  // Skip the metadata blockquote header when body has actual content below.
  final firstNewline = body.indexOf('\n');
  final minSearchOffset = body.startsWith('> ') && firstNewline > 0 && firstNewline < 260 ? firstNewline + 1 : 0;

  for (final term in terms) {
    final needle = term.toLowerCase();
    if (needle.isEmpty) continue;
    var from = minSearchOffset;
    var count = 0;
    while (count < 24) {
      final idx = lowerBody.indexOf(needle, from);
      if (idx < 0) break;
      hits.add(idx);
      from = idx + needle.length;
      count++;
    }
  }

  if (hits.isEmpty) {
    final end = math.min(body.length, maxChars);
    final raw = end == body.length ? body : body.substring(0, end);
    return (
      snippet: '${_cleanSnippet(raw)}${end < body.length ? '…' : ''}',
      locator: nearestLocatorInBody(body, 0, maxEnd: end),
    );
  }

  hits.sort();
  var bestCenter = hits.first;
  var bestScore = -1;
  var right = 0;
  for (var left = 0; left < hits.length; left++) {
    while (right < hits.length && hits[right] - hits[left] <= radius * 2) {
      right++;
    }
    final windowCount = right - left;
    if (windowCount > bestScore) {
      bestScore = windowCount;
      bestCenter = hits[(left + right - 1) >> 1];
    }
  }

  if (body.length <= maxChars) {
    return (
      snippet: _cleanSnippet(body),
      locator: nearestLocatorInBody(body, bestCenter),
    );
  }

  var start = math.max(0, bestCenter - radius);
  var end = math.min(body.length, bestCenter + radius);
  if (end - start > maxChars) {
    end = start + maxChars;
  }

  if (start > 0) {
    final nl = body.lastIndexOf('\n', start);
    if (nl >= 0 && start - nl <= 60) {
      start = nl + 1;
    }
  }
  if (end < body.length) {
    final nl = body.indexOf('\n', end);
    if (nl >= 0 && nl - end <= 60) {
      end = nl;
    }
  }
  if (end <= start) {
    end = math.min(body.length, start + maxChars);
  }

  final locator = nearestLocatorInBody(body, bestCenter, maxEnd: end);
  final prefix = start > 0 ? '…' : '';
  final suffix = end < body.length ? '…' : '';
  return (snippet: '$prefix${_cleanSnippet(body.substring(start, end))}$suffix', locator: locator);
}

String _cleanSnippet(String raw) {
  return raw
      .replaceAll(_pageMarkerRe, '')
      .replaceAll(_multiNewlineRe, '\n\n')
      .trim();
}

/// Validates that [path] is a readable Project KB SQLite database (`compact-v1`
/// or `full-v1`) and returns its summary metadata.
KbValidation validateDatabaseFile(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    throw const FileSystemException('知識庫檔案不存在');
  }
  final stat = file.statSync();
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
    throw const FileSystemException('請選擇有效的 SQLite 知識庫檔案');
  }

  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    final tables = <String>{
      for (final row in db.select("SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"))
        row['name'] as String,
    };
    if (!tables.contains('meta') || !tables.contains('documents') || !tables.contains('contents')) {
      throw const FormatException('資料庫缺少 documents / contents / meta 資料表');
    }
    final meta = <String, String>{
      for (final row in db.select('SELECT key, value FROM meta'))
        row['key'] as String: row['value'] as String,
    };
    final format = KbFormat.parse(meta['format']);
    if (format == null) {
      throw FormatException('不支援的知識庫格式：${meta['format'] ?? '未知'}');
    }

    var docCount = int.tryParse(meta['document_count'] ?? '') ?? 0;
    if (docCount <= 0) {
      docCount = (db.select('SELECT COUNT(*) AS c FROM documents').first['c'] as num).toInt();
    }

    var chunkCount = 0;
    var ftsAvailable = false;
    if (format == KbFormat.fullV1) {
      if (!tables.contains('chunks')) {
        throw const FormatException('完整版知識庫缺少 chunks 資料表');
      }
      chunkCount = int.tryParse(meta['chunk_count'] ?? '') ??
          (db.select('SELECT COUNT(*) AS c FROM chunks').first['c'] as num).toInt();
      if (tables.contains('chunks_fts')) {
        try {
          db.select('SELECT rowid FROM chunks_fts WHERE chunks_fts MATCH ? LIMIT 1', ['"abc"']);
          ftsAvailable = true;
        } catch (_) {
          ftsAvailable = false;
        }
      }
    }

    return KbValidation(
      path: path,
      format: format,
      docCount: docCount,
      chunkCount: chunkCount,
      fileBytes: stat.size,
      ftsAvailable: ftsAvailable,
    );
  } finally {
    db.close();
  }
}

/// Searches the SQLite database at [path] for [query], respecting sensitive-path
/// exclusions and the total character budget [maxTotalChars].
List<KbHit> searchKbFile(
  String path,
  String query, {
  int limit = 6,
  int maxTotalChars = 4500,
}) {
  final file = File(path);
  if (!file.existsSync()) return const [];
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    configureKbReadOnlyPragmas(db);
    return searchKbDatabase(db, query, limit: limit, maxTotalChars: maxTotalChars);
  } finally {
    db.close();
  }
}

/// Searches an already-open [db] (`project-kb-compact-v1` or `project-kb-full-v1`).
List<KbHit> searchKbDatabase(
  Database db,
  String query, {
  int limit = 6,
  int maxTotalChars = 4500,
}) {
  final terms = extractSearchTerms(query);
  if (terms.isEmpty) return const [];

  final metaRows = db.select("SELECT value FROM meta WHERE key = 'format'");
  final format = metaRows.isEmpty ? null : KbFormat.parse(metaRows.first['value'] as String?);
  if (format == null) return const [];

  final candidates = format == KbFormat.fullV1
      ? _searchFull(db, terms, limit: limit)
      : _searchCompact(db, terms, limit: limit);

  return _applyBudget(candidates, limit: limit, maxTotalChars: maxTotalChars);
}

List<KbHit> _searchFull(
  Database db,
  KbQueryTerms terms, {
  required int limit,
  bool? hasFtsOverride,
}) {
  final hasFts = hasFtsOverride ?? _canUseChunksFts(db);
  final byId = <int, _FullCandidate>{};

  void addRow(Map<String, Object?> row, double bm25Bonus) {
    final path = row['path'] as String;
    if (isSensitiveKbPath(path)) return;
    final id = (row['id'] as num).toInt();
    final existing = byId[id];
    if (existing == null || bm25Bonus > existing.bm25Bonus) {
      byId[id] = _FullCandidate(
        id: id,
        path: path,
        title: row['title'] as String,
        kind: row['kind'] as String,
        locator: row['locator'] as String,
        text: row['text'] as String,
        bm25Bonus: bm25Bonus,
      );
    }
  }

  // Search indexed document metadata and chunks for user-provided project materials.
  final domainTerms =
      (terms.specificTerms.isNotEmpty ? terms.specificTerms : terms.scanTerms).take(6).toList(growable: false);
  if (domainTerms.isNotEmpty) {
    final docWhere = <String>[];
    final docArgs = <Object?>[];
    final chunkWhere = <String>[];
    final chunkArgs = <Object?>[];
    for (final term in domainTerms) {
      docWhere.add('(instr(title, ?) > 0 OR instr(path, ?) > 0)');
      docArgs.addAll([term, term]);
      chunkWhere.add('(instr(title, ?) > 0 OR instr(text, ?) > 0)');
      chunkArgs.addAll([term, term]);
    }
    final matchedDocPaths = db
        .select(
          'SELECT path FROM documents '
          'WHERE (${docWhere.join(' OR ')}) '
          'LIMIT 24',
          docArgs,
        )
        .map((r) => r['path'] as String)
        .toList(growable: false);

    if (matchedDocPaths.isNotEmpty) {
      final placeholders = List.filled(matchedDocPaths.length, '?').join(',');
      final rows = db.select(
        'SELECT id, path, title, kind, locator, text FROM chunks '
        'WHERE path IN ($placeholders) '
        'AND (${chunkWhere.join(' OR ')}) '
        'LIMIT 70',
        [...matchedDocPaths, ...chunkArgs],
      );
      for (final row in rows) {
        addRow(row, 2.0);
      }
    }

    // Search project quick-reference and note documents by indexed path.
    final quickrefPaths = db
        .select("SELECT path FROM documents WHERE kind IN ('quickref', 'note') LIMIT 80")
        .map((r) => r['path'] as String)
        .toList(growable: false);
    if (quickrefPaths.isNotEmpty) {
      final placeholders = List.filled(quickrefPaths.length, '?').join(',');
      final qrRows = db.select(
        'SELECT id, path, title, kind, locator, text FROM chunks '
        'WHERE path IN ($placeholders) '
        'AND (${chunkWhere.join(' OR ')}) '
        'LIMIT 40',
        [...quickrefPaths, ...chunkArgs],
      );
      for (final row in qrRows) {
        addRow(row, 2.0);
      }
    }
  }

  // Stage B: Precision FTS5 AND (top 2-3 specific trigrams) followed by broader FTS5 OR.
  if (hasFts && terms.ftsTerms.isNotEmpty) {
    final specificFts = terms.ftsTerms
        .where((t) => !_genericDomainTerms.contains(t.toLowerCase()) && !_genericDomainTerms.contains(toTraditional(t)))
        .toList(growable: false);
    final activeFts = specificFts.isNotEmpty ? specificFts : terms.ftsTerms;

    if (activeFts.length >= 2) {
      final andExpr = activeFts.take(3).map((t) => '"${t.replaceAll('"', '""')}"').join(' AND ');
      try {
        final andRows = db.select(
          'SELECT c.id, c.path, c.title, c.kind, c.locator, c.text, bm25(chunks_fts) AS rank '
          'FROM chunks c JOIN chunks_fts f ON c.id = f.rowid '
          'WHERE chunks_fts MATCH ? '
          'ORDER BY rank LIMIT 60',
          [andExpr],
        );
        for (final row in andRows) {
          final rank = (row['rank'] as num?)?.toDouble() ?? 0.0;
          addRow(row, math.max(0.0, -rank).clamp(0.0, 20.0) + 6.0);
        }
      } catch (_) {}
    }

    final orExpr = activeFts.map((t) => '"${t.replaceAll('"', '""')}"').join(' OR ');
    try {
      final rows = db.select(
        'SELECT c.id, c.path, c.title, c.kind, c.locator, c.text, bm25(chunks_fts) AS rank '
        'FROM chunks c JOIN chunks_fts f ON c.id = f.rowid '
        'WHERE chunks_fts MATCH ? '
        'ORDER BY rank LIMIT 120',
        [orExpr],
      );
      for (final row in rows) {
        final rank = (row['rank'] as num?)?.toDouble() ?? 0.0;
        addRow(row, math.max(0.0, -rank).clamp(0.0, 20.0));
      }
    } catch (_) {}
  }

  // Stage C: Supplement 2-char terms (below FTS5 trigram minimum) via indexed
  // documents lookup first (< 0.5 ms); only fall back to scanning chunks when
  // earlier indexed stages produced sparse recall (< limit * 2).
  final shortOrFallbackTerms = hasFts
      ? terms.scanTerms.where((t) => t.length < 3).take(6).toList(growable: false)
      : terms.scanTerms.take(8).toList(growable: false);

  if (shortOrFallbackTerms.isNotEmpty) {
    final docWhere = <String>[];
    final docArgs = <Object?>[];
    for (final term in shortOrFallbackTerms) {
      docWhere.add('(instr(title, ?) > 0 OR instr(path, ?) > 0)');
      docArgs.addAll([term, term]);
    }
    final shortDocPaths = db
        .select(
          'SELECT path FROM documents '
          'WHERE (${docWhere.join(' OR ')}) '
          'LIMIT 24',
          docArgs,
        )
        .map((r) => r['path'] as String)
        .toList(growable: false);
    if (shortDocPaths.isNotEmpty) {
      final placeholders = List.filled(shortDocPaths.length, '?').join(',');
      final rows = db.select(
        'SELECT id, path, title, kind, locator, text FROM chunks '
        'WHERE path IN ($placeholders) LIMIT 60',
        shortDocPaths,
      );
      for (final row in rows) {
        addRow(row, 0.5);
      }
    }

    if (!hasFts || byId.length < limit * 2) {
      final whereParts = <String>[];
      final args = <Object?>[];
      for (final term in shortOrFallbackTerms) {
        whereParts.add('(instr(title, ?) > 0 OR instr(path, ?) > 0 OR instr(text, ?) > 0)');
        args.add(term);
        args.add(term);
        args.add(term);
      }
      final rows = db.select(
        'SELECT id, path, title, kind, locator, text FROM chunks '
        'WHERE (${whereParts.join(' OR ')}) '
        'LIMIT 80',
        args,
      );
      for (final row in rows) {
        addRow(row, 0.0);
      }
    }
  }

  final scored = <KbHit>[];
  for (final cand in byId.values) {
    final baseScore = _scoreCandidate(cand.title, cand.path, cand.text, terms);
    final domainAdjustment = _domainAuthorityAdjustment(
      path: cand.path,
      title: cand.title,
      kind: cand.kind,
      locator: cand.locator,
    );
    final total = baseScore + cand.bm25Bonus + domainAdjustment;
    if (total <= 0) continue;
    scored.add(
      KbHit(
        title: cand.title,
        path: cand.path,
        kind: cand.kind,
        locator: cand.locator,
        snippet: _cleanSnippet(cand.text),
        score: total,
      ),
    );
  }
  scored.sort((a, b) => b.score.compareTo(a.score));

  return _dedupAndDiversifyHits(scored, limit: limit);
}

bool _canUseChunksFts(Database db) {
  final hasFtsTable = db
      .select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'chunks_fts'")
      .isNotEmpty;
  if (!hasFtsTable) return false;
  try {
    db.select('SELECT rowid FROM chunks_fts WHERE chunks_fts MATCH ? LIMIT 1', ['"abc"']);
    return true;
  } catch (_) {
    return false;
  }
}

List<KbHit> _searchCompact(Database db, KbQueryTerms terms, {required int limit}) {
  final scanTerms = terms.scanTerms.take(12).toList(growable: false);
  if (scanTerms.isEmpty) return const [];

  final scoreExprs = <String>[];
  final scoreArgs = <Object?>[];
  final whereExprs = <String>[];
  final whereArgs = <Object?>[];

  for (final term in scanTerms) {
    scoreExprs.add(
      '(CASE WHEN instr(d.title, ?) > 0 THEN 5 ELSE 0 END) + '
      '(CASE WHEN instr(c.body, ?) > 0 THEN 3 ELSE 0 END) + '
      r"MIN(15, (LENGTH(c.body) - LENGTH(REPLACE(c.body, ?, ''))) / ?)",
    );
    scoreArgs.addAll([term, term, term, term.length]);
    whereExprs.add('(instr(d.title, ?) > 0 OR instr(c.body, ?) > 0)');
    whereArgs.addAll([term, term]);
  }

  final rows = db.select(
    'SELECT d.path, d.title, d.kind, c.body, (${scoreExprs.join(' + ')}) AS score '
    'FROM documents d JOIN contents c ON d.content_id = c.id '
    'WHERE (${whereExprs.join(' OR ')}) '
    'ORDER BY score DESC LIMIT 16',
    [...scoreArgs, ...whereArgs],
  );

  final hits = <KbHit>[];
  for (final row in rows) {
    final path = row['path'] as String;
    if (isSensitiveKbPath(path)) continue;
    final title = row['title'] as String;
    final kind = row['kind'] as String;
    final body = row['body'] as String;
    final excerpt = extractDenseSnippet(body, scanTerms);
    final score = (row['score'] as num).toDouble() + _scoreText(title, excerpt.snippet, scanTerms);
    hits.add(
      KbHit(
        title: title,
        path: path,
        kind: kind,
        locator: excerpt.locator,
        snippet: excerpt.snippet,
        score: score,
      ),
    );
    if (hits.length >= math.max(limit, 8)) break;
  }
  hits.sort((a, b) => b.score.compareTo(a.score));
  return hits;
}

double _scoreCandidate(String title, String path, String body, KbQueryTerms terms) {
  final lowerTitle = '$title $path'.toLowerCase();
  final lowerBody = body.toLowerCase();
  var score = 0.0;
  var specificHits = 0;
  var genericHits = 0;
  for (final term in terms.scanTerms) {
    final needle = term.toLowerCase();
    if (needle.isEmpty) continue;
    final isGeneric = terms.genericTerms.contains(needle);
    final weightMult = isGeneric ? 0.35 : 1.0;
    final inTitle = lowerTitle.contains(needle);
    final inBody = lowerBody.contains(needle);
    if (inTitle) score += 5.0 * needle.length.clamp(1, 4) * weightMult;
    if (inBody) {
      if (isGeneric) {
        genericHits++;
      } else {
        specificHits++;
      }
      score += 2.0 * needle.length.clamp(1, 4) * weightMult;
    } else if (inTitle) {
      if (isGeneric) {
        genericHits++;
      } else {
        specificHits++;
      }
    }
  }
  return score + specificHits * 5.0 + genericHits * 1.0;
}

double _domainAuthorityAdjustment({
  required String path,
  required String title,
  required String kind,
  required String locator,
}) {
  var adjustment = 0.0;
  final lowerPath = path.toLowerCase();
  final lowerTitle = title.toLowerCase();
  if (kind == 'quickref' || lowerPath.contains('/quickref/') || lowerPath.contains('/reference/')) {
    adjustment += 12.0;
  } else if (kind == 'note' || lowerPath.contains('/notes/')) {
    adjustment += 6.0;
  }
  if (lowerTitle.contains('overview') || lowerTitle.contains('summary')) {
    adjustment += 4.0;
  }
  if (_earlyPageRe.hasMatch(locator.trim())) {
    adjustment += 3.0;
  }
  return adjustment;
}

List<KbHit> _dedupAndDiversifyHits(List<KbHit> scored, {required int limit}) {
  final deduped = <KbHit>[];
  final seenTitleLoc = <String>{};
  final seenBodySig = <String>{};

  for (final hit in scored) {
    final cleanTitle = hit.title.replaceAll(_dupSuffixRe, '').trim().toLowerCase();
    final titleLocKey = '$cleanTitle|${hit.locator.trim().toLowerCase()}';
    if (!seenTitleLoc.add(titleLocKey)) continue;

    final bodyNorm = hit.snippet
        .replaceFirst(_sourceHeaderLineRe, '')
        .replaceAll(_pageHeaderLineRe, '')
        .replaceAll(_disclaimerRe, '')
        .replaceAll(_whitespaceRunRe, '');
    final sigLen = math.min(140, bodyNorm.length);
    final bodySig = sigLen >= 30 ? bodyNorm.substring(0, sigLen) : '$cleanTitle:${hit.locator}:$bodyNorm';
    if (!seenBodySig.add(bodySig)) continue;

    deduped.add(hit);
  }

  final picked = <KbHit>[];
  final perCanonPath = <String, int>{};
  final overflow = <KbHit>[];
  for (final hit in deduped) {
    final canonPath = hit.path.replaceAll(_dupSuffixRe, '');
    final seen = perCanonPath[canonPath] ?? 0;
    if (seen < 2) {
      perCanonPath[canonPath] = seen + 1;
      picked.add(hit);
      if (picked.length >= limit) break;
    } else {
      overflow.add(hit);
    }
  }
  for (final hit in overflow) {
    if (picked.length >= limit) break;
    picked.add(hit);
  }
  return picked;
}

double _scoreText(String title, String body, List<String> terms) {
  final lowerTitle = title.toLowerCase();
  final lowerBody = body.toLowerCase();
  var score = 0.0;
  var distinctHits = 0;
  for (final term in terms) {
    final needle = term.toLowerCase();
    if (needle.isEmpty) continue;
    final inTitle = lowerTitle.contains(needle);
    final inBody = lowerBody.contains(needle);
    if (inTitle) score += 5.0 * needle.length.clamp(1, 4);
    if (inBody) {
      distinctHits++;
      score += 2.0 * needle.length.clamp(1, 4);
    } else if (inTitle) {
      distinctHits++;
    }
  }
  return score + distinctHits * 3.0;
}

List<KbHit> _applyBudget(
  List<KbHit> sorted, {
  required int limit,
  required int maxTotalChars,
}) {
  final result = <KbHit>[];
  var usedChars = 0;
  for (final hit in sorted) {
    if (result.length >= limit) break;
    final snippet = hit.snippet.trim();
    if (snippet.isEmpty) continue;
    final remaining = maxTotalChars - usedChars;
    if (remaining <= 80 && result.isNotEmpty) break;
    final trimmed = snippet.length <= remaining
        ? snippet
        : '${snippet.substring(0, math.max(60, remaining - 1)).trimRight()}…';
    result.add(
      KbHit(
        title: hit.title,
        path: hit.path,
        kind: hit.kind,
        locator: hit.locator,
        snippet: trimmed,
        score: hit.score,
      ),
    );
    usedChars += trimmed.length;
  }
  return List.unmodifiable(result);
}

class _FullCandidate {
  const _FullCandidate({
    required this.id,
    required this.path,
    required this.title,
    required this.kind,
    required this.locator,
    required this.text,
    required this.bm25Bonus,
  });

  final int id;
  final String path;
  final String title;
  final String kind;
  final String locator;
  final String text;
  final double bm25Bonus;
}
