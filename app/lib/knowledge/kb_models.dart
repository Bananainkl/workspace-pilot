/// Source selection for the Project knowledge base.
enum KbSourceKind { builtin, external }

/// Recognized SQLite schema versions.
enum KbFormat {
  compactV1('project-kb-compact-v1'),
  fullV1('project-kb-full-v1');

  const KbFormat(this.wire);
  final String wire;

  static KbFormat? parse(String? raw) {
    for (final value in values) {
      if (value.wire == raw) return value;
    }
    return null;
  }
}

/// Validation summary of a Project SQLite knowledge base file.
class KbValidation {
  const KbValidation({
    required this.path,
    required this.format,
    required this.docCount,
    required this.chunkCount,
    required this.fileBytes,
    required this.ftsAvailable,
  });

  final String path;
  final KbFormat format;
  final int docCount;
  final int chunkCount;
  final int fileBytes;
  final bool ftsAvailable;

  bool get isFull => format == KbFormat.fullV1;
}

/// One retrieved knowledge base excerpt.
class KbHit {
  const KbHit({
    required this.title,
    required this.path,
    required this.kind,
    required this.locator,
    required this.snippet,
    required this.score,
  });

  final String title;
  final String path;
  final String kind;
  final String locator;
  final String snippet;
  final double score;
}

/// A citation parsed from a `<project-kb>` prompt block for UI display.
class KbCitation {
  const KbCitation({
    required this.index,
    required this.title,
    this.locator = '',
  });

  final int index;
  final String title;
  final String locator;
}

const _systemJunkPrefixes = <String>[
  '99_系统文件/',
];

const _sensitivePrefixes = <String>[
  'private/',
  'personal/',
  'customer-data/',
];

const _sensitiveKeywords = <String>[
  'confidential',
  'private',
  'passport',
  '护照',
  '身份證',
  '身份证',
];

final _sensitiveIdCardRe = RegExp(r'身份[證证](?!明)');

/// Filters system-junk paths (`99_系统文件/`, `.DS_Store`) unconditionally.
/// Personal and customer data can be excluded with `excludeConfidential: true`.
bool isSensitiveKbPath(String path, {bool excludeConfidential = false}) {
  final lower = path.toLowerCase();
  for (final prefix in _systemJunkPrefixes) {
    if (path.startsWith(prefix)) return true;
  }
  if (lower.endsWith('.ds_store') || lower.contains('/.ds_store')) return true;
  if (!excludeConfidential) return false;
  for (final prefix in _sensitivePrefixes) {
    if (path.startsWith(prefix)) return true;
  }
  for (final keyword in _sensitiveKeywords) {
    if (path.contains(keyword)) return true;
  }
  return _sensitiveIdCardRe.hasMatch(path);
}
