import 'kb_models.dart';

const _openPrefix = '<project-kb';
final _blockPattern = RegExp(r'<project-kb\b[^>]*>([\s\S]*?)<\/project-kb>');
final _citationLinePattern = RegExp(r'^\[(\d+)\]\s*《([^》]+)》(?:\s+(.+))?$');

String _escapeTag(String value) => value.replaceAll('</project-kb>', r'<\/project-kb>');
String _unescapeTag(String value) => value.replaceAll(r'<\/project-kb>', '</project-kb>');

/// Formats retrieved [hits] into the prompt context block appended after the
/// user's question.
String buildProjectKbBlock(List<KbHit> hits) {
  final buffer = StringBuffer()
    ..writeln('<project-kb version="1">')
    ..writeln(
      '[指示] 以下是從已配置的项目知识库检索到的片段。优先依据片段回答，并在末尾标注文件标题与页码或时间码。资料不足时请说明缺少的信息，不要推断未提供的事实；使用用户提问的语言作答。',
    );
  for (var i = 0; i < hits.length; i++) {
    final hit = hits[i];
    final title = _escapeTag(hit.title.trim());
    final locator = _escapeTag(hit.locator.trim());
    final snippet = _escapeTag(hit.snippet.trim());
    if (locator.isEmpty) {
      buffer.writeln('[${i + 1}] 《$title》');
    } else {
      buffer.writeln('[${i + 1}] 《$title》 $locator');
    }
    buffer.writeln(snippet);
  }
  buffer.write('</project-kb>');
  return buffer.toString();
}

/// Appends the `<project-kb>` context block to [prompt] when [hits] is non-empty.
String attachProjectKb(String prompt, List<KbHit> hits) {
  if (hits.isEmpty) return prompt;
  return '${prompt.trimRight()}\n\n${buildProjectKbBlock(hits)}';
}

/// Extracts `<project-kb>` blocks from [text], returning the user's clean text
/// alongside parsed [KbCitation] entries for bubble chips and source sheets.
({String cleanText, List<KbCitation> citations}) parseProjectKb(String text) {
  if (!text.contains(_openPrefix)) {
    return (cleanText: text, citations: const []);
  }
  final citations = <KbCitation>[];
  for (final match in _blockPattern.allMatches(text)) {
    final body = match.group(1) ?? '';
    for (final rawLine in body.split('\n')) {
      final line = rawLine.trim();
      final lineMatch = _citationLinePattern.firstMatch(line);
      if (lineMatch == null) continue;
      final index = int.tryParse(lineMatch.group(1) ?? '') ?? (citations.length + 1);
      final title = _unescapeTag((lineMatch.group(2) ?? '').trim());
      final locator = _unescapeTag((lineMatch.group(3) ?? '').trim());
      if (title.isNotEmpty) {
        citations.add(KbCitation(index: index, title: title, locator: locator));
      }
    }
  }
  var clean = text.replaceAll(_blockPattern, '');
  clean = clean.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  return (cleanText: clean, citations: List.unmodifiable(citations));
}

/// Strips `<project-kb>` blocks so user bubbles, copies, quotes, edits, exports,
/// and titles show only what the person typed.
String stripProjectKb(String text) => text.contains(_openPrefix) ? parseProjectKb(text).cleanText : text;
