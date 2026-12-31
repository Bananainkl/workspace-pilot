import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../runtime/local_paths.dart';
import '../share_code/guest_fs.dart';
import 'kb_corpus_config.dart';
import 'kb_store.dart';

enum KbCorpusPhase { idle, fetchingMeta, downloading, paused, verifying, ready, error }

class KbCorpusAssetRef {
  const KbCorpusAssetRef({required this.name, required this.bytes, required this.sha256});

  factory KbCorpusAssetRef.fromJson(Map<String, Object?> j) {
    final name = j['name'];
    final byteCount = j['bytes'];
    final digest = j['sha256'];
    if (name is! String || !_isSafeCorpusAssetName(name)) {
      throw const FormatException('Invalid encrypted corpus asset name');
    }
    if (byteCount is! num || byteCount <= 0 || byteCount > 2 * 1024 * 1024 * 1024) {
      throw const FormatException('Invalid encrypted corpus asset size');
    }
    if (digest is! String || !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Invalid encrypted corpus asset SHA-256');
    }
    return KbCorpusAssetRef(name: name, bytes: byteCount.toInt(), sha256: digest.toLowerCase());
  }
  final String name;
  final int bytes;
  final String sha256;
}

class KbCorpusManifest {
  const KbCorpusManifest({
    required this.format,
    required this.version,
    required this.uniqueFiles,
    required this.totalLogicalFiles,
    required this.totalRawBytes,
    required this.totalEncryptedBytes,
    required this.index,
    required this.parts,
  });

  factory KbCorpusManifest.fromJson(Map<String, Object?> j) {
    final format = j['format'];
    final version = j['version'];
    final uniqueFiles = j['uniqueFiles'];
    final totalLogicalFiles = j['totalLogicalFiles'];
    final totalRawBytes = j['totalRawBytes'];
    final totalEncryptedBytes = j['totalEncryptedBytes'];
    final indexMap = j['index'];
    final partsJson = j['parts'];
    if (format is! String || format != 'workspace-pilot-corpus-v1' || version is! String || version.trim().isEmpty) {
      throw const FormatException('Unsupported encrypted corpus manifest');
    }
    if (uniqueFiles is! num || totalLogicalFiles is! num || totalRawBytes is! num || totalEncryptedBytes is! num ||
        ![uniqueFiles, totalLogicalFiles, totalRawBytes, totalEncryptedBytes].every(_isWholeNonNegativeNumber)) {
      throw const FormatException('Invalid encrypted corpus counts');
    }
    if (indexMap is! Map || partsJson is! List || partsJson.isEmpty) {
      throw const FormatException('Encrypted corpus manifest is missing assets');
    }
    final index = KbCorpusAssetRef.fromJson(indexMap.cast<String, Object?>());
    if (index.name != 'corpus-v1.index.bin' || index.bytes > 64 * 1024 * 1024) {
      throw const FormatException('Invalid encrypted corpus index name');
    }
    if (partsJson.length > 128) throw const FormatException('Encrypted corpus has too many parts');
    final parts = [
      for (final item in partsJson)
        if (item is Map) KbCorpusAssetRef.fromJson(item.cast<String, Object?>()) else throw const FormatException('Invalid corpus part'),
    ];
    final partNames = parts.map((part) => part.name).toSet();
    if (partNames.length != parts.length || parts.any((part) => !part.name.startsWith('corpus-v1.part'))) {
      throw const FormatException('Invalid or duplicate encrypted corpus part');
    }
    final partBytes = parts.fold<int>(0, (sum, part) => sum + part.bytes);
    if (uniqueFiles < 0 || totalLogicalFiles < 0 || totalRawBytes < 0 || totalEncryptedBytes != partBytes) {
      throw const FormatException('Inconsistent encrypted corpus manifest totals');
    }
    return KbCorpusManifest(
      format: format,
      version: version,
      uniqueFiles: uniqueFiles.toInt(),
      totalLogicalFiles: totalLogicalFiles.toInt(),
      totalRawBytes: totalRawBytes.toInt(),
      totalEncryptedBytes: totalEncryptedBytes.toInt(),
      index: index,
      parts: parts,
    );
  }

  final String format;
  final String version;
  final int uniqueFiles;
  final int totalLogicalFiles;
  final int totalRawBytes;
  final int totalEncryptedBytes;
  final KbCorpusAssetRef index;
  final List<KbCorpusAssetRef> parts;
}

bool _isSafeCorpusAssetName(String name) =>
    RegExp(r'^corpus-v1\.(?:index\.bin|part\d{2,}\.bin)$').hasMatch(name);

bool _isWholeNonNegativeNumber(Object? value) =>
    value is num && value.isFinite && value >= 0 && value.truncateToDouble() == value;

class KbCorpusState {
  const KbCorpusState({
    this.phase = KbCorpusPhase.idle,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.uniqueFiles = 0,
    this.readyParts = 0,
    this.totalParts = 0,
    this.corpusDir,
    this.guestCorpusDir,
    this.message,
    this.error,
  });

  final KbCorpusPhase phase;
  final int downloadedBytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final int uniqueFiles;
  final int readyParts;
  final int totalParts;
  final String? corpusDir;
  final String? guestCorpusDir;
  final String? message;
  final String? error;

  double get fraction => totalBytes <= 0 ? 0 : (downloadedBytes / totalBytes).clamp(0.0, 1.0);

  KbCorpusState copyWith({
    KbCorpusPhase? phase,
    int? downloadedBytes,
    int? totalBytes,
    double? speedBytesPerSec,
    int? uniqueFiles,
    int? readyParts,
    int? totalParts,
    String? corpusDir,
    String? guestCorpusDir,
    String? message,
    bool clearMessage = false,
    String? error,
    bool clearError = false,
  }) =>
      KbCorpusState(
        phase: phase ?? this.phase,
        downloadedBytes: downloadedBytes ?? this.downloadedBytes,
        totalBytes: totalBytes ?? this.totalBytes,
        speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
        uniqueFiles: uniqueFiles ?? this.uniqueFiles,
        readyParts: readyParts ?? this.readyParts,
        totalParts: totalParts ?? this.totalParts,
        corpusDir: corpusDir ?? this.corpusDir,
        guestCorpusDir: guestCorpusDir ?? this.guestCorpusDir,
        message: clearMessage ? null : (message ?? this.message),
        error: clearError ? null : (error ?? this.error),
      );
}

/// Pure AES-256-GCM decryptor matching Python/Swift/Node combined wire format:
/// `[12-byte random IV][ciphertext][16-byte GCM authentication tag]`.
Future<Uint8List> decryptCorpusBlobCombined(
  Uint8List combined, {
  required String keyHex,
  bool zlibCompressed = false,
}) async {
  if (combined.length < 28) {
    throw const FormatException('Encrypted blob shorter than 28-byte AES-GCM overhead');
  }
  if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(keyHex.trim())) {
    throw const FormatException('AES-256 key must be 64 hexadecimal characters');
  }
  final keyBytes = _hexToBytes(keyHex);
  final nonce = combined.sublist(0, 12);
  final cipherText = combined.sublist(12, combined.length - 16);
  final macBytes = combined.sublist(combined.length - 16);
  final algo = AesGcm.with256bits();
  final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));
  final plain = await algo.decrypt(secretBox, secretKey: SecretKey(keyBytes));
  if (!zlibCompressed) return Uint8List.fromList(plain);
  return Uint8List.fromList(zlib.decode(plain));
}

Uint8List _hexToBytes(String hex) {
  final clean = hex.trim();
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

/// Manages resumable HTTP `Range` download and SHA-256 verification of the
/// encrypted original Project corpus for Android Phone & Tablet.
class KbCorpusManager extends ChangeNotifier {
  KbCorpusManager();

  static final KbCorpusManager shared = KbCorpusManager();

  KbCorpusState _state = const KbCorpusState();
  KbCorpusState get state => _state;

  final List<http.Client> _activeClients = [];
  Completer<void>? _activeRun;
  bool _cancelRequested = false;

  Future<({Directory dir, String? guestPath})> resolveCorpusDir() async {
    final guestFs = await GuestFs.local();
    if (guestFs != null) {
      final home = guestFs.dir(GuestFs.dshHome);
      if (home.existsSync()) {
        final dir = guestFs.dir('${GuestFs.dshHome}/dsh-app/kb_corpus');
        final guestPath = LocalPaths.noGuest ? dir.path : '${GuestFs.dshHome}/dsh-app/kb_corpus';
        return (dir: dir, guestPath: guestPath);
      }
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/kb_corpus');
    return (dir: dir, guestPath: LocalPaths.noGuest ? dir.path : null);
  }

  Future<void> refreshLocalState() async {
    final loc = await resolveCorpusDir();
    final manifestFile = File('${loc.dir.path}/corpus-v1.manifest.json');
    if (!manifestFile.existsSync()) {
      _setState(KbCorpusState(corpusDir: loc.dir.path, guestCorpusDir: loc.guestPath));
      return;
    }
    try {
      final mf = KbCorpusManifest.fromJson(
        (jsonDecode(manifestFile.readAsStringSync()) as Map).cast<String, Object?>(),
      );
      var haveBytes = 0;
      var readyParts = 0;
      for (final part in mf.parts) {
        final f = File('${loc.dir.path}/${part.name}');
        final dl = File('${loc.dir.path}/${part.name}.download');
        if (_hasValidPartMarker(f, part)) {
          haveBytes += part.bytes;
          readyParts++;
        } else if (f.existsSync() && f.lengthSync() <= part.bytes) {
          haveBytes += f.lengthSync();
        } else if (dl.existsSync()) {
          haveBytes += dl.lengthSync().clamp(0, part.bytes);
        }
      }
      final done = readyParts == mf.parts.length && mf.parts.isNotEmpty;
      _setState(
        KbCorpusState(
          phase: done
              ? KbCorpusPhase.ready
              : (haveBytes > 0 ? KbCorpusPhase.paused : KbCorpusPhase.idle),
          downloadedBytes: haveBytes,
          totalBytes: mf.totalEncryptedBytes,
          uniqueFiles: mf.uniqueFiles,
          readyParts: readyParts,
          totalParts: mf.parts.length,
          corpusDir: loc.dir.path,
          guestCorpusDir: loc.guestPath,
          message: done ? '${mf.uniqueFiles} 份唯一原件已离线就绪' : null,
        ),
      );
    } catch (error) {
      _setState(KbCorpusState(
        phase: KbCorpusPhase.error,
        corpusDir: loc.dir.path,
        guestCorpusDir: loc.guestPath,
        error: '本地原件库清单无效：$error',
      ));
    }
  }

  bool _deleting = false;

  Future<void> startOrResume() async {
    if (!KbCorpusConfig.isConfigured) {
      _setState(_state.copyWith(phase: KbCorpusPhase.error, error: '当前构建未注入资料库解密配置'));
      return;
    }
    if (_deleting) return;
    if (_activeRun != null) {
      if (!_cancelRequested) return;
      final prev = _activeRun!;
      await prev.future;
      if (_deleting) return;
    }
    if (_activeClients.isNotEmpty || _activeRun != null) return;
    _cancelRequested = false;
    final client = http.Client();
    final settled = Completer<void>();
    _activeClients.add(client);
    _activeRun = settled;

    try {
      final loc = await resolveCorpusDir();
      await loc.dir.create(recursive: true);
      _setState(
        _state.copyWith(
          phase: KbCorpusPhase.fetchingMeta,
          corpusDir: loc.dir.path,
          guestCorpusDir: loc.guestPath,
          clearError: true,
          message: '正在获取原件库清单…',
        ),
      );

      final manifestFile = File('${loc.dir.path}/corpus-v1.manifest.json');
      final mfResp = await _getWithFallback(client, 'corpus-v1.manifest.json');
      if (mfResp.bodyBytes.length > 1024 * 1024) {
        throw const FormatException('Encrypted corpus manifest exceeds 1 MiB');
      }
      final mf = KbCorpusManifest.fromJson(
        (jsonDecode(utf8.decode(mfResp.bodyBytes)) as Map).cast<String, Object?>(),
      );
      await manifestFile.writeAsBytes(mfResp.bodyBytes, flush: true);
      await _ensureIndexDownloaded(client, loc.dir, mf.index);

      var completedPrior = 0;
      var readyCount = 0;
      final pendingParts = <KbCorpusAssetRef>[];
      final partBytesMap = <String, int>{};

      for (final part in mf.parts) {
        if (_cancelRequested) throw const _CancelledDownload();
        final finalFile = File('${loc.dir.path}/${part.name}');
        if (finalFile.existsSync() && finalFile.lengthSync() == part.bytes) {
          final isVerified = _hasValidPartMarker(finalFile, part) || await _verifyPart(finalFile, part);
          if (!isVerified) {
            finalFile.deleteSync();
            final marker = _partMarker(finalFile);
            if (marker.existsSync()) marker.deleteSync();
          } else {
            if (!_hasValidPartMarker(finalFile, part)) await _writePartMarker(finalFile, part);
            completedPrior += part.bytes;
            readyCount++;
            continue;
          }
        }
        final partial = File('${loc.dir.path}/${part.name}.download');
        var existing = partial.existsSync() ? partial.lengthSync() : 0;
        if (existing == part.bytes && await _verifyPart(partial, part)) {
          partial.renameSync(finalFile.path);
          await _writePartMarker(finalFile, part);
          completedPrior += part.bytes;
          readyCount++;
          continue;
        }
        if (existing >= part.bytes) {
          partial.deleteSync();
          existing = 0;
        }
        partBytesMap[part.name] = existing;
        pendingParts.add(part);
      }

      int currentTotalBytes() => completedPrior + partBytesMap.values.fold<int>(0, (a, b) => a + b);

      _setState(
        _state.copyWith(
          phase: KbCorpusPhase.downloading,
          downloadedBytes: currentTotalBytes(),
          totalBytes: mf.totalEncryptedBytes,
          uniqueFiles: mf.uniqueFiles,
          readyParts: readyCount,
          totalParts: mf.parts.length,
          message: pendingParts.isEmpty ? null : '正在高速并行下载 ${pendingParts.length} 个加密分卷…',
        ),
      );

      if (pendingParts.isNotEmpty) {
        final remainingBytes = pendingParts.fold<int>(
          0,
          (sum, p) => sum + (p.bytes - (partBytesMap[p.name] ?? 0)).clamp(0, p.bytes),
        );
        final availBytes = await _queryAvailableDiskBytes(loc.dir.path);
        const headroomBytes = 256 * 1024 * 1024;
        if (availBytes != null && availBytes < remainingBytes + headroomBytes) {
          final needGb = (remainingBytes / (1024 * 1024 * 1024)).toStringAsFixed(2);
          throw StateError('存储空间不足：还需约 $needGb GB（含校验余量），请清理设备空间后重试');
        }

        var lastTick = DateTime.now();
        var prevTotal = currentTotalBytes();
        var verifiedNew = 0;

        void emitProgress({bool force = false}) {
          if (_cancelRequested) return;
          final now = DateTime.now();
          final dtMs = now.difference(lastTick).inMilliseconds;
          if (!force && dtMs < 400) return;
          final totalNow = currentTotalBytes();
          final delta = (totalNow - prevTotal).clamp(0, mf.totalEncryptedBytes);
          final speed = dtMs > 0 ? (delta * 1000.0 / dtMs) : _state.speedBytesPerSec;
          lastTick = now;
          prevTotal = totalNow;
          _setState(
            _state.copyWith(
              downloadedBytes: totalNow.clamp(0, mf.totalEncryptedBytes),
              speedBytesPerSec: speed,
              readyParts: readyCount + verifiedNew,
              totalParts: mf.parts.length,
            ),
          );
        }

        Future<void> downloadOnePart(KbCorpusAssetRef part) async {
          final partClient = http.Client();
          _activeClients.add(partClient);
          try {
            final finalFile = File('${loc.dir.path}/${part.name}');
            final partial = File('${loc.dir.path}/${part.name}.download');
            final uris = KbCorpusConfig.assetUris(part.name);
            Object? lastError;
            var downloaded = false;

            for (final uri in uris) {
              if (_cancelRequested) throw const _CancelledDownload();
              var existing = partial.existsSync() ? partial.lengthSync() : 0;
              if (existing > part.bytes) {
                partial.deleteSync();
                existing = 0;
              }
              if (existing == part.bytes) {
                downloaded = true;
                break;
              }
              try {
                final req = http.Request('GET', uri);
                if (existing > 0) req.headers['Range'] = 'bytes=$existing-';
                final streamed = await partClient.send(req).timeout(const Duration(seconds: 20));
                if (streamed.statusCode == 200 && existing > 0) {
                  partial.deleteSync();
                  existing = 0;
                } else if (streamed.statusCode != 200 && streamed.statusCode != 206) {
                  throw HttpException('下载分卷 ${part.name} 失败：HTTP ${streamed.statusCode}');
                }

                final sink = partial.openWrite(mode: existing > 0 ? FileMode.append : FileMode.write);
                var written = existing;
                try {
                  await for (final chunk in streamed.stream.timeout(const Duration(seconds: 30))) {
                    if (_cancelRequested) throw const _CancelledDownload();
                    if (written + chunk.length > part.bytes) {
                      throw StateError('分卷 ${part.name} 超出清单声明的字节数');
                    }
                    sink.add(chunk);
                    written += chunk.length;
                    partBytesMap[part.name] = written;
                    emitProgress();
                  }
                  await sink.flush();
                } finally {
                  await sink.close();
                }
                if (written != part.bytes) {
                  throw StateError('分卷 ${part.name} 下载未达到清单声明的字节数');
                }
                downloaded = true;
                break;
              } on _CancelledDownload {
                rethrow;
              } catch (err) {
                if (_cancelRequested) throw const _CancelledDownload();
                lastError = err;
              }
            }

            if (!downloaded) {
              throw lastError ?? StateError('下载分卷 ${part.name} 失败');
            }

            final digest = await sha256.bind(partial.openRead()).first;
            if (_cancelRequested) throw const _CancelledDownload();
            if (digest.toString().toLowerCase() != part.sha256.toLowerCase()) {
              partial.deleteSync();
              throw StateError('分卷 ${part.name} SHA-256 校验失败，请重试');
            }
            if (finalFile.existsSync()) finalFile.deleteSync();
            partial.renameSync(finalFile.path);
            await _writePartMarker(finalFile, part);
            partBytesMap[part.name] = part.bytes;
            verifiedNew++;
            emitProgress(force: true);
          } finally {
            _activeClients.remove(partClient);
            partClient.close();
          }
        }

        // Download up to 3 parts concurrently across mirror/fallback.
        final workers = pendingParts.length.clamp(1, 3);
        var nextIndex = 0;
        await Future.wait(List.generate(workers, (_) async {
          while (true) {
            if (_cancelRequested) throw const _CancelledDownload();
            final idx = nextIndex++;
            if (idx >= pendingParts.length) break;
            await downloadOnePart(pendingParts[idx]);
          }
        }));
      }

      if (_cancelRequested) throw const _CancelledDownload();
      _setState(
        _state.copyWith(
          phase: KbCorpusPhase.ready,
          downloadedBytes: mf.totalEncryptedBytes,
          totalBytes: mf.totalEncryptedBytes,
          speedBytesPerSec: 0,
          readyParts: mf.parts.length,
          totalParts: mf.parts.length,
          message: '${mf.uniqueFiles} 份唯一原件已离线就绪',
          clearError: true,
        ),
      );
    } on _CancelledDownload {
      _setState(_state.copyWith(phase: KbCorpusPhase.paused, speedBytesPerSec: 0, message: '已暂停（支持断点续传）'));
    } catch (e) {
      if (_cancelRequested) {
        _setState(_state.copyWith(phase: KbCorpusPhase.paused, speedBytesPerSec: 0, message: '已暂停（支持断点续传）'));
        return;
      }
      _setState(_state.copyWith(phase: KbCorpusPhase.error, speedBytesPerSec: 0, error: e.toString(), clearMessage: true));
    } finally {
      _activeClients.remove(client);
      client.close();
      if (identical(_activeRun, settled)) _activeRun = null;
      if (!settled.isCompleted) settled.complete();
    }
  }

  void pause() {
    _cancelRequested = true;
    for (final c in List<http.Client>.from(_activeClients)) {
      c.close();
    }
    _activeClients.clear();
    if (_state.phase == KbCorpusPhase.downloading || _state.phase == KbCorpusPhase.fetchingMeta) {
      _setState(_state.copyWith(phase: KbCorpusPhase.paused, speedBytesPerSec: 0, message: '已暂停（支持断点续传）'));
    }
  }

  Future<void> deleteOffline() async {
    if (_deleting) return;
    _deleting = true;
    try {
      pause();
      final activeRun = _activeRun;
      if (activeRun != null) await activeRun.future;
      await const KbStore().evict();
      final loc = await resolveCorpusDir();
      if (loc.dir.existsSync()) loc.dir.deleteSync(recursive: true);
      _setState(KbCorpusState(corpusDir: loc.dir.path, guestCorpusDir: loc.guestPath));
    } finally {
      _deleting = false;
    }
  }

  void _setState(KbCorpusState next) {
    _state = next;
    notifyListeners();
  }

  Future<http.Response> _getWithFallback(http.Client client, String name) async {
    Object? lastError;
    for (final uri in KbCorpusConfig.assetUris(name)) {
      if (_cancelRequested) throw const _CancelledDownload();
      try {
        final resp = await client.get(uri).timeout(const Duration(seconds: 20));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          return resp;
        }
        lastError = HttpException('获取 $name 失败：HTTP ${resp.statusCode}');
      } on _CancelledDownload {
        rethrow;
      } catch (err) {
        if (_cancelRequested) throw const _CancelledDownload();
        lastError = err;
      }
    }
    throw lastError ?? HttpException('获取 $name 失败');
  }

  Future<void> _ensureIndexDownloaded(http.Client client, Directory dir, KbCorpusAssetRef ref) async {
    final indexFile = File('${dir.path}/${ref.name}');
    if (indexFile.existsSync() && indexFile.lengthSync() == ref.bytes) {
      final digest = await sha256.bind(indexFile.openRead()).first;
      if (digest.toString().toLowerCase() == ref.sha256) return;
      indexFile.deleteSync();
    }

    final response = await _getWithFallback(client, ref.name);
    if (response.bodyBytes.length != ref.bytes) {
      throw StateError('加密索引字节数不符');
    }
    final digest = sha256.convert(response.bodyBytes).toString().toLowerCase();
    if (digest != ref.sha256) throw StateError('加密索引 SHA-256 校验失败');
    final partial = File('${indexFile.path}.download');
    await partial.writeAsBytes(response.bodyBytes, flush: true);
    if (indexFile.existsSync()) indexFile.deleteSync();
    await partial.rename(indexFile.path);
  }

  Future<bool> _verifyPart(File file, KbCorpusAssetRef part) async {
    if (!file.existsSync() || file.lengthSync() != part.bytes) return false;
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase() == part.sha256;
  }

  bool _hasValidPartMarker(File file, KbCorpusAssetRef part) {
    if (!file.existsSync() || file.lengthSync() != part.bytes) return false;
    final marker = _partMarker(file);
    if (!marker.existsSync()) return false;
    try {
      final lines = marker.readAsLinesSync();
      return lines.length == 3 &&
          lines[0] == part.sha256 &&
          int.tryParse(lines[1]) == part.bytes &&
          int.tryParse(lines[2]) == file.statSync().modified.microsecondsSinceEpoch;
    } on FileSystemException {
      return false;
    }
  }

  Future<void> _writePartMarker(File file, KbCorpusAssetRef part) async {
    final modifiedAt = file.statSync().modified.microsecondsSinceEpoch;
    await _partMarker(file).writeAsString('${part.sha256}\n${part.bytes}\n$modifiedAt\n', flush: true);
  }

  File _partMarker(File file) => File('${file.path}.verified');

  Future<int?> _queryAvailableDiskBytes(String dirPath) async {
    try {
      final result = await Process.run('df', ['-Pk', dirPath]);
      if (result.exitCode != 0) return null;
      final lines = (result.stdout as String).trim().split('\n');
      if (lines.length < 2) return null;
      final cols = lines.last.trim().split(RegExp(r'\s+'));
      if (cols.length < 4) return null;
      final availKb = int.tryParse(cols[3]);
      return availKb == null ? null : availKb * 1024;
    } catch (_) {
      return null;
    }
  }
}

class _CancelledDownload implements Exception {
  const _CancelledDownload();
}
