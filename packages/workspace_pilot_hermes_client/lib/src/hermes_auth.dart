import 'dart:convert';
import 'dart:io';

/// Connection & security configuration for a Hermes Agent gateway (modeled after
/// `Hy4ri/hermes-mobile` local-first security options: Bearer token, private CA, mTLS).
class HermesEndpointConfig {
  const HermesEndpointConfig({
    required this.baseUri,
    this.bearerToken,
    this.caCertPem,
    this.clientCertPem,
    this.clientKeyPem,
    this.requestTimeout = const Duration(seconds: 25),
  });

  final Uri baseUri;
  final String? bearerToken;
  final String? caCertPem;
  final String? clientCertPem;
  final String? clientKeyPem;
  final Duration requestTimeout;

  bool get usesMtls =>
      clientCertPem != null && clientCertPem!.isNotEmpty && clientKeyPem != null && clientKeyPem!.isNotEmpty;

  /// Builds an [HttpClient] honoring optional private CA / mTLS certificates and
  /// bypassing system proxies for loopback PRoot / SSH-forwarded endpoints.
  HttpClient createHttpClient() {
    SecurityContext? securityContext;
    if ((caCertPem != null && caCertPem!.isNotEmpty) || usesMtls) {
      securityContext = SecurityContext(withTrustedRoots: true);
      if (caCertPem != null && caCertPem!.isNotEmpty) {
        securityContext.setTrustedCertificatesBytes(utf8.encode(caCertPem!));
      }
      if (usesMtls) {
        securityContext.useCertificateChainBytes(utf8.encode(clientCertPem!));
        securityContext.usePrivateKeyBytes(utf8.encode(clientKeyPem!));
      }
    }
    final client = HttpClient(context: securityContext);
    client.connectionTimeout = requestTimeout;
    if (_isLoopbackHost(baseUri.host)) {
      client.findProxy = (_) => 'DIRECT';
    }
    return client;
  }

  Uri resolveHttp(String path) {
    final normalizedBase = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    return baseUri.replace(path: '$normalizedBase$normalizedPath');
  }

  Uri resolveWebSocket(String path) {
    final httpUri = resolveHttp(path);
    final wsScheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(scheme: wsScheme);
  }

  static bool _isLoopbackHost(String host) =>
      host == '127.0.0.1' || host == 'localhost' || host == '::1';
}
