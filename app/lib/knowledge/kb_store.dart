import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'kb_models.dart';
import 'kb_search.dart';

/// Persistent background Isolate worker holding memory-mapped read-only SQLite
/// handles and an in-worker LRU query cache so KB searches avoid Isolate spawn
/// and DB open/close latency on every turn.
class _KbWorker {
  final Isolate _isolate;
  final SendPort _sendPort;
  final ReceivePort _receivePort;
  int _nextId = 1;
  final _pending = <int, Completer<Object?>>{};
  bool _closed = false;

  static Future<_KbWorker> spawn() async {
    final initPort = ReceivePort();
    final exitPort = ReceivePort();
    final errorPort = ReceivePort();
    final isolate = await Isolate.spawn(
      _workerMain,
      initPort.sendPort,
      onExit: exitPort.sendPort,
      onError: errorPort.sendPort,
    );
    final sendPort = await initPort.first as SendPort;
    initPort.close();
    final receivePort = ReceivePort();
    sendPort.send({'op': 'attach', 'replyPort': receivePort.sendPort});
    final worker = _KbWorker._(isolate, sendPort, receivePort, exitPort, errorPort);
    exitPort.listen((_) {
      worker._handleCrash('KB worker exited unexpectedly');
    });
    errorPort.listen((err) {
      worker._handleCrash('KB worker crashed: $err');
    });
    return worker;
  }

  _KbWorker._(this._isolate, this._sendPort, this._receivePort, this._exitPort, this._errorPort) {
    _receivePort.listen(_onMessage);
  }

  final ReceivePort _exitPort;
  final ReceivePort _errorPort;

  void _handleCrash(String reason) {
    if (_closed) return;
    _closed = true;
    _receivePort.close();
    _exitPort.close();
    _errorPort.close();
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(StateError(reason));
    }
    _pending.clear();
    if (KbStore._activeWorkerInstance == this) {
      KbStore._activeWorkerInstance = null;
      KbStore._sharedWorker = null;
    }
  }

  void _onMessage(Object? message) {
    if (message is! Map) return;
    final id = message['id'] as int?;
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer == null) return;
    final err = message['error'] as String?;
    if (err != null) {
      completer.completeError(StateError(err));
    } else {
      completer.complete(message['result']);
    }
  }

  Future<Object?> call(Map<String, Object?> payload) {
    if (_closed) {
      return Future.error(StateError('KB worker closed'));
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _sendPort.send({...payload, 'id': id});
    return completer.future;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _sendPort.send({'op': 'close'});
    _receivePort.close();
    _exitPort.close();
    _errorPort.close();
    _isolate.kill(priority: Isolate.beforeNextEvent);
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(StateError('KB worker closed'));
    }
    _pending.clear();
    if (KbStore._activeWorkerInstance == this) {
      KbStore._activeWorkerInstance = null;
      KbStore._sharedWorker = null;
    }
  }

  static void _workerMain(SendPort initReply) {
    final port = ReceivePort();
    initReply.send(port.sendPort);
    SendPort? replyPort;
    KbPreparedHandle? activeHandle;
    int activeLength = -1;
    int activeMtimeMs = -1;

    KbPreparedHandle? ensureHandle(String path) {
      final file = File(path);
      if (!file.existsSync()) {
        activeHandle?.close();
        activeHandle = null;
        activeLength = -1;
        activeMtimeMs = -1;
        return null;
      }
      final stat = file.statSync();
      final mtimeMs = stat.modified.millisecondsSinceEpoch;
      if (activeHandle != null &&
          activeHandle!.path == path &&
          activeLength == stat.size &&
          activeMtimeMs == mtimeMs) {
        return activeHandle;
      }
      activeHandle?.close();
      activeHandle = null;
      activeHandle = KbPreparedHandle.open(path);
      activeLength = stat.size;
      activeMtimeMs = mtimeMs;
      return activeHandle;
    }

    port.listen((raw) {
      if (raw is! Map) return;
      final op = raw['op'] as String?;
      if (op == 'attach') {
        replyPort = raw['replyPort'] as SendPort?;
        return;
      }
      if (op == 'close') {
        activeHandle?.close();
        activeHandle = null;
        port.close();
        return;
      }
      final id = raw['id'] as int?;
      try {
        switch (op) {
          case 'warmup':
            final path = raw['path'] as String;
            final handle = ensureHandle(path);
            replyPort?.send({'id': id, 'result': handle != null});
          case 'validate':
            final path = raw['path'] as String;
            final v = validateDatabaseFile(path);
            replyPort?.send({
              'id': id,
              'result': {
                'path': v.path,
                'format': v.format.wire,
                'docCount': v.docCount,
                'chunkCount': v.chunkCount,
                'fileBytes': v.fileBytes,
                'ftsAvailable': v.ftsAvailable,
              },
            });
          case 'search':
            final path = raw['path'] as String;
            final query = raw['query'] as String;
            final limit = (raw['limit'] as int?) ?? 6;
            final maxTotalChars = (raw['maxTotalChars'] as int?) ?? 4500;
            final handle = ensureHandle(path);
            final hits = handle == null
                ? const <KbHit>[]
                : handle.search(query, limit: limit, maxTotalChars: maxTotalChars);
            replyPort?.send({
              'id': id,
              'result': [
                for (final h in hits)
                  {
                    'title': h.title,
                    'path': h.path,
                    'kind': h.kind,
                    'locator': h.locator,
                    'snippet': h.snippet,
                    'score': h.score,
                  },
              ],
            });
          case 'evict':
            activeHandle?.close();
            activeHandle = null;
            replyPort?.send({'id': id, 'result': true});
        }
      } catch (e) {
        replyPort?.send({'id': id, 'error': e.toString()});
      }
    });
  }
}

/// High-throughput Isolate-backed interface to validate, warm up, and query
/// a Project SQLite database without blocking UI frames.
class KbStore {
  const KbStore();

  static Future<_KbWorker>? _sharedWorker;
  static _KbWorker? _activeWorkerInstance;

  static Future<_KbWorker> _worker() {
    return _sharedWorker ??= _KbWorker.spawn().then((w) {
      _activeWorkerInstance = w;
      return w;
    });
  }

  /// Pre-opens and memory-maps [path] in the persistent worker isolate so the
  /// first user query hits warm pages immediately.
  Future<void> warmup(String path) async {
    try {
      final w = await _worker();
      await w.call({'op': 'warmup', 'path': path});
    } catch (_) {
      // Warmup is best-effort.
    }
  }

  /// Releases the cached SQLite handle inside the worker (e.g., when KB is
  /// disabled or replaced).
  Future<void> evict() async {
    final pending = _sharedWorker;
    if (pending == null) return;
    try {
      final w = await pending;
      await w.call({'op': 'evict'});
    } catch (_) {}
  }

  /// Validates [path] in the background worker and returns database metadata.
  Future<KbValidation> validate(String path) async {
    final w = await _worker();
    final map = (await w.call({'op': 'validate', 'path': path}))! as Map;
    return KbValidation(
      path: map['path'] as String,
      format: KbFormat.parse(map['format'] as String?) ?? KbFormat.fullV1,
      docCount: map['docCount'] as int,
      chunkCount: map['chunkCount'] as int,
      fileBytes: map['fileBytes'] as int,
      ftsAvailable: map['ftsAvailable'] as bool,
    );
  }

  /// Queries [path] in the persistent worker isolate for up to [limit] excerpts
  /// within [maxTotalChars].
  Future<List<KbHit>> search(
    String path,
    String query, {
    int limit = 6,
    int maxTotalChars = 4500,
  }) async {
    final w = await _worker();
    final rawList = (await w.call({
      'op': 'search',
      'path': path,
      'query': query,
      'limit': limit,
      'maxTotalChars': maxTotalChars,
    }))! as List;
    return List.unmodifiable([
      for (final item in rawList)
        KbHit(
          title: (item as Map)['title'] as String,
          path: item['path'] as String,
          kind: item['kind'] as String,
          locator: item['locator'] as String,
          snippet: item['snippet'] as String,
          score: (item['score'] as num).toDouble(),
        ),
    ]);
  }
}
