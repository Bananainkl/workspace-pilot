import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Error thrown when the remote Codex `app-server` returns a JSON-RPC error object.
class JsonRpcException implements Exception {
  const JsonRpcException(this.code, this.message, [this.data]);

  final int code;
  final String message;
  final Object? data;

  @override
  String toString() => 'JsonRpcException($code): $message';
}

/// Incoming JSON-RPC 2.0 notification (`method` without `id`).
class JsonRpcNotification {
  const JsonRpcNotification(this.method, this.params);
  final String method;
  final Map<String, Object?> params;
}

/// Incoming Server -> Client JSON-RPC 2.0 request (`method` + `id`), e.g. `approval/request`.
class JsonRpcServerRequest {
  const JsonRpcServerRequest(this.id, this.method, this.params);
  final Object id;
  final String method;
  final Map<String, Object?> params;
}

/// Bidirectional JSON-RPC 2.0 transport contract.
abstract interface class JsonRpcTransport {
  bool get isConnected;
  Stream<JsonRpcNotification> get notifications;
  Stream<JsonRpcServerRequest> get serverRequests;
  Future<void> connect();
  Future<Object?> call(String method, [Map<String, Object?> params = const {}]);
  void notify(String method, [Map<String, Object?> params = const {}]);
  void respondResult(Object id, Object? result);
  void respondError(Object id, int code, String message);
  Future<void> close();
}

/// Bidirectional JSON-RPC 2.0 transport over WebSocket (`ws://` or `wss://`).
class BidirectionalJsonRpcTransport implements JsonRpcTransport {
  BidirectionalJsonRpcTransport({
    required this.uri,
    this.bearerToken,
    this.requestTimeout = const Duration(seconds: 30),
  });

  final Uri uri;
  final String? bearerToken;
  final Duration requestTimeout;

  WebSocket? _socket;
  HttpClient? _httpClient;
  StreamSubscription<Object?>? _sub;
  int _nextId = 1;
  final Map<Object, Completer<Object?>> _pending = {};
  final _notifications = StreamController<JsonRpcNotification>.broadcast();
  final _serverRequests = StreamController<JsonRpcServerRequest>.broadcast();
  bool _closed = false;

  bool get isConnected => _socket != null && !_closed;
  Stream<JsonRpcNotification> get notifications => _notifications.stream;
  Stream<JsonRpcServerRequest> get serverRequests => _serverRequests.stream;

  static bool _isLoopbackHost(String host) =>
      host == '127.0.0.1' || host == 'localhost' || host == '::1';

  Future<void> connect() async {
    if (_socket != null) return;
    final headers = <String, Object>{
      if (bearerToken != null && bearerToken!.isNotEmpty)
        'Authorization': 'Bearer $bearerToken',
    };
    final client = HttpClient();
    if (_isLoopbackHost(uri.host)) {
      // Never route local PRoot / SSH-forwarded loopback sockets through a system proxy.
      client.findProxy = (_) => 'DIRECT';
    }
    _httpClient = client;
    _socket = await WebSocket.connect(
      uri.toString(),
      headers: headers,
      customClient: client,
    );
    _closed = false;
    _sub = _socket!.listen(
      _onMessage,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: false,
    );
  }

  /// Sends a Client -> Server JSON-RPC 2.0 request and awaits its response result.
  Future<Object?> call(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final socket = _socket;
    if (socket == null || _closed) {
      throw StateError('Codex JSON-RPC transport is not connected');
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    return completer.future.timeout(
      requestTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException(
          'JSON-RPC call "$method" timed out',
          requestTimeout,
        );
      },
    );
  }

  /// Sends a Client -> Server notification (no response expected).
  void notify(String method, [Map<String, Object?> params = const {}]) {
    final socket = _socket;
    if (socket == null || _closed) return;
    socket.add(
      jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params}),
    );
  }

  /// Replies to a Server -> Client bidirectional request (such as `approval/request`).
  void respondResult(Object id, Object? result) {
    final socket = _socket;
    if (socket == null || _closed) return;
    socket.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
  }

  /// Replies with an error to a Server -> Client bidirectional request.
  void respondError(Object id, int code, String message) {
    final socket = _socket;
    if (socket == null || _closed) return;
    socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': code, 'message': message},
      }),
    );
  }

  void _onMessage(Object? raw) {
    if (raw is! String) return;
    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      Object? decoded;
      try {
        decoded = jsonDecode(trimmed);
      } catch (_) {
        continue;
      }
      if (decoded is! Map) continue;
      final map = decoded.cast<String, Object?>();
      final hasId = map.containsKey('id') && map['id'] != null;
      final method = map['method'];
      if (method is String) {
        final params = (map['params'] is Map)
            ? (map['params']! as Map).cast<String, Object?>()
            : const <String, Object?>{};
        if (hasId) {
          _serverRequests.add(JsonRpcServerRequest(map['id']!, method, params));
        } else {
          _notifications.add(JsonRpcNotification(method, params));
        }
      } else if (hasId) {
        final completer = _pending.remove(map['id']);
        if (completer == null || completer.isCompleted) continue;
        final err = map['error'];
        if (err is Map) {
          final errMap = err.cast<String, Object?>();
          completer.completeError(
            JsonRpcException(
              (errMap['code'] as num?)?.toInt() ?? -32000,
              (errMap['message'] as String?) ?? 'Unknown JSON-RPC error',
              errMap['data'],
            ),
          );
        } else {
          completer.complete(map['result']);
        }
      }
    }
  }

  void _onError(Object error, StackTrace stack) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error, stack);
    }
    _pending.clear();
  }

  void _onDone() {
    _closed = true;
    final err = StateError('Codex JSON-RPC WebSocket closed');
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(err);
    }
    _pending.clear();
  }

  Future<void> close() async {
    _closed = true;
    await _sub?.cancel();
    _sub = null;
    await _socket?.close();
    _socket = null;
    _httpClient?.close(force: true);
    _httpClient = null;
    await _notifications.close();
    await _serverRequests.close();
  }
}

/// JSON-lines stdio transport used by a locally spawned Codex CLI app-server.
/// The process' stdout is protocol-only. Diagnostics remain on stderr.
class StdioJsonRpcTransport implements JsonRpcTransport {
  StdioJsonRpcTransport({
    required this.executable,
    List<String> arguments = const ['app-server', '--stdio'],
    this.environment,
    this.workingDirectory,
    this.requestTimeout = const Duration(seconds: 30),
  }) : arguments = List.unmodifiable(arguments);

  final String executable;
  final List<String> arguments;
  final Map<String, String>? environment;
  final String? workingDirectory;
  final Duration requestTimeout;

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  int _nextId = 1;
  final Map<Object, Completer<Object?>> _pending = {};
  final _notifications = StreamController<JsonRpcNotification>.broadcast();
  final _serverRequests = StreamController<JsonRpcServerRequest>.broadcast();
  bool _closed = false;

  @override
  bool get isConnected => _process != null && !_closed;
  @override
  Stream<JsonRpcNotification> get notifications => _notifications.stream;
  @override
  Stream<JsonRpcServerRequest> get serverRequests => _serverRequests.stream;

  @override
  Future<void> connect() async {
    if (isConnected) return;
    _closed = false;
    final process = await Process.start(
      executable,
      arguments,
      environment: environment,
      workingDirectory: workingDirectory,
    );
    _process = process;
    _stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine, onError: _onStreamError, onDone: _onDone);
    // Drain stderr so the child cannot block. Callers can supply a wrapper that
    // redirects diagnostics to a private log if they need to display them.
    _stderrSub = process.stderr.transform(utf8.decoder).listen((_) {});
    unawaited(process.exitCode.then((_) => _onDone()));
  }

  @override
  Future<Object?> call(
    String method, [
    Map<String, Object?> params = const {},
  ]) {
    final process = _process;
    if (process == null || _closed) {
      throw StateError('Codex stdio transport is not connected');
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    process.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    return completer.future.timeout(
      requestTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException(
          'JSON-RPC call "$method" timed out',
          requestTimeout,
        );
      },
    );
  }

  @override
  void notify(String method, [Map<String, Object?> params = const {}]) =>
      _write({'jsonrpc': '2.0', 'method': method, 'params': params});

  @override
  void respondResult(Object id, Object? result) =>
      _write({'jsonrpc': '2.0', 'id': id, 'result': result});

  @override
  void respondError(Object id, int code, String message) => _write({
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  });

  void _write(Map<String, Object?> message) {
    final process = _process;
    if (process != null && !_closed) process.stdin.writeln(jsonEncode(message));
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException catch (error, stack) {
      _onStreamError(error, stack);
      return;
    }
    if (decoded is! Map) return;
    final map = decoded.cast<String, Object?>();
    final hasId = map.containsKey('id') && map['id'] != null;
    final method = map['method'];
    if (method is String) {
      final params = map['params'] is Map
          ? (map['params']! as Map).cast<String, Object?>()
          : const <String, Object?>{};
      if (hasId) {
        _serverRequests.add(JsonRpcServerRequest(map['id']!, method, params));
      } else {
        _notifications.add(JsonRpcNotification(method, params));
      }
    } else if (hasId) {
      final completer = _pending.remove(map['id']);
      if (completer == null || completer.isCompleted) return;
      final error = map['error'];
      if (error is Map) {
        final details = error.cast<String, Object?>();
        completer.completeError(
          JsonRpcException(
            (details['code'] as num?)?.toInt() ?? -32000,
            details['message'] as String? ?? 'Unknown JSON-RPC error',
            details['data'],
          ),
        );
      } else {
        completer.complete(map['result']);
      }
    }
  }

  void _onStreamError(Object error, StackTrace stack) {
    for (final pending in _pending.values) {
      if (!pending.isCompleted) pending.completeError(error, stack);
    }
    _pending.clear();
  }

  void _onDone() {
    if (_closed) return;
    _closed = true;
    final error = StateError('Codex app-server stdio process exited');
    for (final pending in _pending.values) {
      if (!pending.isCompleted) pending.completeError(error);
    }
    _pending.clear();
  }

  @override
  Future<void> close() async {
    if (_closed && _process == null) return;
    _closed = true;
    final process = _process;
    _process = null;
    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();
    _stdoutSub = null;
    _stderrSub = null;
    if (process != null) {
      await process.stdin.close();
      final exited = await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () => -1,
      );
      if (exited == -1) process.kill();
    }
    _onDone();
    await _notifications.close();
    await _serverRequests.close();
  }
}
