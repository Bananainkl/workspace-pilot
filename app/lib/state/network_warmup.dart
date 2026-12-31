import 'dart:async';
import 'dart:io';

import 'openai_relay_setup.dart';

/// Performs a lightweight off-frame DNS + TCP + TLS 1.3 handshake warmup to
/// the configured OpenAI relay host at app startup so the first user prompt
/// skips cold connection setup latency (~150-400 ms).
class NetworkWarmup {
  static HttpClient? _client;
  static bool _started = false;

  static void prewarmRelay() {
    if (_started) return;
    _started = true;
    final normalized = normalizeOpenAiRelayUrl(kDefaultOpenAiRelayUrl);
    final uri = Uri.tryParse(normalized);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) return;

    unawaited(_runWarmup(uri));
  }

  static Future<void> _runWarmup(Uri baseUri) async {
    try {
      final client = _client ??= HttpClient()
        ..connectionTimeout = const Duration(seconds: 4)
        ..idleTimeout = const Duration(seconds: 45);
      final target = baseUri.replace(path: '/');
      final req = await client.headUrl(target).timeout(const Duration(seconds: 4));
      req.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
      final resp = await req.close().timeout(const Duration(seconds: 4));
      await resp.drain<void>();
    } catch (_) {
      // Best-effort warmup; never blocks startup or logs noise offline.
    }
  }
}
