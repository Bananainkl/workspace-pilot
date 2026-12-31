import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show FlutterError, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../runtime/local_paths.dart';
import '../share_code/guest_fs.dart';
import '../state/app_info.dart';

const builtInKbAssetPath = 'assets/knowledge/project-kb-full.sqlite.gz';
const builtInKbFilename = 'project-kb-full.sqlite';
const _legacyBuiltInKbFilename = 'project-kb.sqlite';
const _metaFilename = '.project-kb.meta.json';

enum KbExtractStage {
  idle,
  checking,
  loadingAsset,
  decompressing,
  verifying,
  ready,
  missingAsset,
  error,
}

class KbAssetResult {
  const KbAssetResult({
    required this.stage,
    this.dbPath,
    this.guestDbPath,
    this.error,
  });

  final KbExtractStage stage;
  final String? dbPath;
  final String? guestDbPath;
  final String? error;
}

/// Manages an optional compressed built-in project knowledge-base asset.
class KbAssetManager {
  const KbAssetManager();

  /// Resolves where the built-in SQLite should live on this device.
  ///
  /// Prefers the on-device engine's `$DSH_HOME/dsh-app/kb/` directory so the
  /// app runtime can access it directly; falls back to the application support
  /// directory when the runtime rootfs is not installed yet.
  Future<({Directory dir, String? guestPath})> resolveBuiltInDir() async {
    final guestFs = await GuestFs.local();
    if (guestFs != null) {
      final dshHomeDir = guestFs.dir(GuestFs.dshHome);
      if (dshHomeDir.existsSync()) {
        final kbDir = guestFs.dir('${GuestFs.dshHome}/dsh-app/kb');
        final guestPath = LocalPaths.noGuest
            ? '${kbDir.path}/$builtInKbFilename'
            : '${GuestFs.dshHome}/dsh-app/kb/$builtInKbFilename';
        return (dir: kbDir, guestPath: guestPath);
      }
    }
    final support = await getApplicationSupportDirectory();
    final kbDir = Directory('${support.path}/kb');
    return (dir: kbDir, guestPath: LocalPaths.noGuest ? '${kbDir.path}/$builtInKbFilename' : null);
  }

  /// Finds an already-extracted built-in SQLite file without triggering
  /// decompression.
  Future<String?> findExistingBuiltInPath() async {
    final preferred = await resolveBuiltInDir();
    final primary = File('${preferred.dir.path}/$builtInKbFilename');
    if (primary.existsSync()) return primary.path;

    final support = await getApplicationSupportDirectory();
    final fallback = File('${support.path}/kb/$builtInKbFilename');
    if (fallback.existsSync()) return fallback.path;
    return null;
  }

  /// Ensures the built-in compressed asset is unpacked and verified with
  /// `PRAGMA quick_check`. Runs decompression in a background isolate.
  Future<KbAssetResult> ensureExtracted({
    void Function(KbExtractStage stage)? onStage,
  }) async {
    try {
      onStage?.call(KbExtractStage.checking);
      final resolved = await resolveBuiltInDir();
      final targetDir = resolved.dir;
      final targetFile = File('${targetDir.path}/$builtInKbFilename');
      final metaFile = File('${targetDir.path}/$_metaFilename');

      // Fast path (< 1 ms): when this exact app build already unpacked and
      // verified the built-in DB and the file size matches, skip loading the
      // 23.5 MB compressed asset into RAM and recomputing SHA-256 on launch.
      if (targetFile.existsSync() && metaFile.existsSync()) {
        try {
          final rawMeta = jsonDecode(metaFile.readAsStringSync());
          final diskBytes = targetFile.lengthSync();
          if (rawMeta is Map &&
              rawMeta['appVersion'] == AppInfo.version &&
              rawMeta['targetBytes'] == diskBytes &&
              diskBytes > 0) {
            onStage?.call(KbExtractStage.ready);
            return KbAssetResult(
              stage: KbExtractStage.ready,
              dbPath: targetFile.path,
              guestDbPath: resolved.guestPath,
            );
          }
        } catch (_) {
          // Fall through to full asset digest check.
        }
      }

      onStage?.call(KbExtractStage.loadingAsset);
      final ByteData data;
      try {
        data = await rootBundle.load(builtInKbAssetPath);
      } on FlutterError {
        onStage?.call(KbExtractStage.missingAsset);
        return const KbAssetResult(stage: KbExtractStage.missingAsset);
      } catch (_) {
        onStage?.call(KbExtractStage.missingAsset);
        return const KbAssetResult(stage: KbExtractStage.missingAsset);
      }

      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (bytes.isEmpty) {
        onStage?.call(KbExtractStage.missingAsset);
        return const KbAssetResult(stage: KbExtractStage.missingAsset);
      }

      final digest = await Isolate.run(() => sha256.convert(bytes).toString());
      if (targetFile.existsSync() && metaFile.existsSync()) {
        try {
          final rawMeta = jsonDecode(metaFile.readAsStringSync());
          if (rawMeta is Map &&
              rawMeta['assetBytes'] == bytes.length &&
              rawMeta['assetSha256'] == digest &&
              targetFile.lengthSync() > 0) {
            // Upgrade legacy meta marker with appVersion & targetBytes for instant future launches.
            try {
              final tmpMeta = File('${metaFile.path}.tmp');
              tmpMeta.writeAsStringSync(
                jsonEncode({
                  'assetBytes': bytes.length,
                  'assetSha256': digest,
                  'appVersion': AppInfo.version,
                  'targetBytes': targetFile.lengthSync(),
                }),
                flush: true,
              );
              tmpMeta.renameSync(metaFile.path);
            } catch (_) {}
            onStage?.call(KbExtractStage.ready);
            return KbAssetResult(
              stage: KbExtractStage.ready,
              dbPath: targetFile.path,
              guestDbPath: resolved.guestPath,
            );
          }
        } catch (_) {
          // Re-extract if marker is unreadable.
        }
      }

      // If the file was previously extracted to appSupport before runtime install
      // and now runtime exists, promote it into $DSH_HOME/dsh-app/kb/ and remove duplicate.
      final support = await getApplicationSupportDirectory();
      final fallbackDir = Directory('${support.path}/kb');
      if (fallbackDir.path != targetDir.path) {
        final fallbackFile = File('${fallbackDir.path}/$builtInKbFilename');
        final fallbackMeta = File('${fallbackDir.path}/$_metaFilename');
        if (fallbackFile.existsSync() && fallbackMeta.existsSync()) {
          try {
            final rawMeta = jsonDecode(fallbackMeta.readAsStringSync());
            if (rawMeta is Map &&
                rawMeta['assetBytes'] == bytes.length &&
                rawMeta['assetSha256'] == digest &&
                fallbackFile.lengthSync() > 0) {
              targetDir.createSync(recursive: true);
              final tmpCopy = File('${targetFile.path}.copy-tmp');
              fallbackFile.copySync(tmpCopy.path);
              tmpCopy.renameSync(targetFile.path);
              fallbackMeta.copySync(metaFile.path);
              try {
                fallbackFile.deleteSync();
                fallbackMeta.deleteSync();
              } catch (_) {}
              onStage?.call(KbExtractStage.ready);
              return KbAssetResult(
                stage: KbExtractStage.ready,
                dbPath: targetFile.path,
                guestDbPath: resolved.guestPath,
              );
            }
          } catch (_) {
            // Fall through to full decompress.
          }
        }
      }

      onStage?.call(KbExtractStage.decompressing);
      await Isolate.run(() => _unpackAndVerify(bytes, targetDir.path, targetFile.path, metaFile.path, digest));
      onStage?.call(KbExtractStage.ready);
      return KbAssetResult(
        stage: KbExtractStage.ready,
        dbPath: targetFile.path,
        guestDbPath: resolved.guestPath,
      );
    } catch (error) {
      onStage?.call(KbExtractStage.error);
      return KbAssetResult(stage: KbExtractStage.error, error: error.toString());
    }
  }


}

/// Unpacks a bundled `.sqlite.gz` database, builds `chunks_fts` if omitted from
/// the asset archive, verifies `PRAGMA quick_check`, and reclaims legacy `.sqlite`.
@visibleForTesting
void unpackBuiltInKbForTest(
  Uint8List gzBytes,
  String dirPath,
  String targetPath,
  String metaPath,
  String shaDigest,
) =>
    _unpackAndVerify(gzBytes, dirPath, targetPath, metaPath, shaDigest);

void _unpackAndVerify(
  Uint8List gzBytes,
  String dirPath,
  String targetPath,
  String metaPath,
  String shaDigest,
) {
  Directory(dirPath).createSync(recursive: true);
  final tmpPath = '$targetPath.unpack-${DateTime.now().microsecondsSinceEpoch}.tmp';
  final tmpFile = File(tmpPath);
  try {
    final raf = tmpFile.openSync(mode: FileMode.writeOnly);
    try {
      final gzSink = gzip.decoder.startChunkedConversion(_RafByteSink(raf));
      const chunkBytes = 256 * 1024;
      for (var offset = 0; offset < gzBytes.length; offset += chunkBytes) {
        final end = offset + chunkBytes > gzBytes.length ? gzBytes.length : offset + chunkBytes;
        gzSink.add(Uint8List.sublistView(gzBytes, offset, end));
      }
      gzSink.close();
    } finally {
      raf.closeSync();
    }

    final db = sqlite3.open(tmpPath, mode: OpenMode.readWrite);
    try {
      final hasChunks = db.select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'chunks'").isNotEmpty;
      final hasFts = db.select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'chunks_fts'").isNotEmpty;
      if (hasChunks && !hasFts) {
        db.execute('''
          CREATE VIRTUAL TABLE chunks_fts USING fts5(
            text,
            title,
            content='chunks',
            content_rowid='id',
            tokenize='trigram'
          )
        ''');
        db.execute("INSERT INTO chunks_fts(chunks_fts) VALUES ('rebuild')");
      }
      final check = db.select('PRAGMA quick_check').first.columnAt(0);
      if (check != 'ok') {
        throw StateError('SQLite quick_check failed: $check');
      }
    } finally {
      db.close();
    }

    tmpFile.renameSync(targetPath);
    final unpackedBytes = File(targetPath).lengthSync();
    final tmpMeta = File('$metaPath.tmp');
    tmpMeta.writeAsStringSync(
      jsonEncode({
        'assetBytes': gzBytes.length,
        'assetSha256': shaDigest,
        'appVersion': AppInfo.version,
        'targetBytes': unpackedBytes,
      }),
      flush: true,
    );
    tmpMeta.renameSync(metaPath);

    // Reclaim the legacy v2.1 compact built-in DB (~52 MB) on upgraded devices.
    final legacy = File('$dirPath/$_legacyBuiltInKbFilename');
    if (legacy.existsSync() && legacy.path != targetPath) {
      try {
        legacy.deleteSync();
      } catch (_) {}
    }
  } finally {
    if (tmpFile.existsSync()) {
      try {
        tmpFile.deleteSync();
      } catch (_) {}
    }
  }
}

class _RafByteSink implements Sink<List<int>> {
  _RafByteSink(this._raf);
  final RandomAccessFile _raf;

  @override
  void add(List<int> data) {
    if (data.isNotEmpty) _raf.writeFromSync(data);
  }

  @override
  void close() {}
}
