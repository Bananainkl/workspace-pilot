import 'dart:io';

import 'package:workspace_pilot/knowledge/kb_models.dart';
import 'package:workspace_pilot/knowledge/kb_prompt.dart';
import 'package:workspace_pilot/knowledge/kb_search.dart';
import 'package:workspace_pilot/knowledge/kb_s2t.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('query normalization', () {
    test('converts common Simplified phrases to Hong Kong Traditional Chinese', () {
      expect(toTraditional('复杂项目计划'), '複雜項目計劃');
      expect(toTraditional('税务居民身份'), '稅務居民身份');
    });

    test('keeps short CJK runs and Latin tokens for search', () {
      final terms = extractSearchTerms('请问项目 API SSE 的说明');
      expect(terms.scanTerms, containsAll(['API', 'api', 'SSE', 'sse']));
      expect(terms.ftsTerms, contains('api'));
      expect(terms.isEmpty, isFalse);
    });

    test('filters system junk and optionally excludes personal project paths', () {
      expect(isSensitiveKbPath('99_系统文件/tmp.txt'), isTrue);
      expect(isSensitiveKbPath('project/.DS_Store'), isTrue);
      expect(isSensitiveKbPath('project/overview.pdf'), isFalse);
      expect(isSensitiveKbPath('private/notes.pdf'), isFalse);
      expect(isSensitiveKbPath('private/notes.pdf', excludeConfidential: true), isTrue);
      expect(isSensitiveKbPath('project/confidential-draft.pdf', excludeConfidential: true), isTrue);
    });
  });

  group('SQLite validation and retrieval', () {
    late Directory tempDirectory;

    setUp(() {
      tempDirectory = Directory.systemTemp.createTempSync('project_kb_test_');
    });

    tearDown(() {
      if (tempDirectory.existsSync()) tempDirectory.deleteSync(recursive: true);
    });

    String createCompactDatabase() {
      final path = '${tempDirectory.path}/compact.sqlite';
      final db = sqlite3.open(path);
      try {
        db.execute('''
          CREATE TABLE contents (id INTEGER PRIMARY KEY, sha256 TEXT UNIQUE NOT NULL, body TEXT NOT NULL);
          CREATE TABLE documents (
            path TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            heading TEXT NOT NULL,
            kind TEXT NOT NULL,
            pages INTEGER NOT NULL DEFAULT 0,
            content_id INTEGER NOT NULL REFERENCES contents(id)
          );
          CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        ''');
        db.execute("INSERT INTO meta VALUES ('format', 'project-kb-compact-v1')");
        db.execute(
          'INSERT INTO contents(id, sha256, body) VALUES (1, ?, ?)',
          ['sample-hash', '> Source PDF: project-plan.pdf\n<!-- p1 -->\nProject overview\n<!-- p4 -->\nArchitecture and deployment notes.'],
        );
        db.execute(
          "INSERT INTO documents VALUES ('project/project-plan.pdf', 'Project Plan', 'Overview', 'pdf', 4, 1)",
        );
      } finally {
        db.close();
      }
      return path;
    }

    String createFullDatabase() {
      final path = '${tempDirectory.path}/full.sqlite';
      final db = sqlite3.open(path);
      try {
        db.execute('''
          CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
          CREATE TABLE contents (id INTEGER PRIMARY KEY, sha256 TEXT UNIQUE NOT NULL, body TEXT NOT NULL);
          CREATE TABLE documents (
            path TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            kind TEXT NOT NULL,
            pages INTEGER NOT NULL DEFAULT 0
          );
          CREATE TABLE chunks (
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL,
            title TEXT NOT NULL,
            kind TEXT NOT NULL,
            locator TEXT NOT NULL DEFAULT '',
            text TEXT NOT NULL
          );
          CREATE VIRTUAL TABLE chunks_fts USING fts5(
            text, title, content='chunks', content_rowid='id', tokenize='trigram'
          );
        ''');
        db.execute("INSERT INTO meta VALUES ('format', 'project-kb-full-v1')");
        db.execute("INSERT INTO meta VALUES ('document_count', '2')");
        db.execute("INSERT INTO meta VALUES ('chunk_count', '2')");
        db.execute(
          'INSERT INTO documents VALUES (?, ?, ?, ?)',
          ['project/overview.pdf', 'Project Overview', 'pdf', 6],
        );
        db.execute(
          'INSERT INTO documents VALUES (?, ?, ?, ?)',
          ['project/notes.pdf', 'Project Notes', 'pdf', 2],
        );
        db.execute(
          'INSERT INTO chunks VALUES (?, ?, ?, ?, ?, ?)',
          [1, 'project/overview.pdf', 'Project Overview', 'pdf', 'p.2', 'Architecture decisions and deployment steps.'],
        );
        db.execute(
          'INSERT INTO chunks VALUES (?, ?, ?, ?, ?, ?)',
          [2, 'project/notes.pdf', 'Project Notes', 'pdf', 'p.1', 'A short note about release checks.'],
        );
        db.execute("INSERT INTO chunks_fts(chunks_fts) VALUES ('rebuild')");
      } finally {
        db.close();
      }
      return path;
    }

    test('validates and searches a compact database with page locators', () {
      final path = createCompactDatabase();
      final validation = validateDatabaseFile(path);
      expect(validation.format, KbFormat.compactV1);
      expect(validation.docCount, 1);

      final hits = searchKbFile(path, 'architecture deployment');
      expect(hits, isNotEmpty);
      expect(hits.first.title, 'Project Plan');
      expect(hits.first.path, 'project/project-plan.pdf');
      expect(hits.first.locator, 'p.4');
      expect(hits.first.snippet, contains('Architecture'));
    });

    test('searches a full FTS5 database and returns source metadata', () {
      final path = createFullDatabase();
      final validation = validateDatabaseFile(path);
      expect(validation.format, KbFormat.fullV1);
      expect(validation.ftsAvailable, isTrue);

      final hits = searchKbFile(path, 'architecture deployment');
      expect(hits, isNotEmpty);
      expect(hits.first.title, 'Project Overview');
      expect(hits.first.locator, 'p.2');
    });

    test('rejects databases without the supported project schema', () {
      final path = '${tempDirectory.path}/invalid.sqlite';
      final db = sqlite3.open(path);
      try {
        db.execute('CREATE TABLE other (id INTEGER PRIMARY KEY)');
      } finally {
        db.close();
      }
      expect(() => validateDatabaseFile(path), throwsFormatException);
    });
  });

  test('prompt blocks round-trip citations and strip injected context from user text', () {
    const hits = [
      KbHit(
        title: 'Project Plan',
        path: 'project/project-plan.pdf',
        kind: 'pdf',
        locator: 'p.4',
        snippet: 'Project notes include </project-kb> as literal text.',
        score: 10,
      ),
    ];
    const userText = 'Summarize the project plan.';
    final attached = attachProjectKb(userText, hits);
    expect(attached, contains('<project-kb version="1">'));
    expect(attached, contains(r'<\/project-kb>'));

    final parsed = parseProjectKb(attached);
    expect(parsed.cleanText, userText);
    expect(parsed.citations, hasLength(1));
    expect(parsed.citations.single.title, 'Project Plan');
    expect(parsed.citations.single.locator, 'p.4');
    expect(stripProjectKb(attached), userText);
  });
}
