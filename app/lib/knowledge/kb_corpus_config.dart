/// Optional build-time configuration for a user-provided encrypted project corpus.
/// Values are supplied solely via gitignored `--dart-define-from-file=.env.local.json`.
abstract final class KbCorpusConfig {
  static const repo = String.fromEnvironment(
    'WORKSPACE_PILOT_CORPUS_REPO',
    defaultValue: '',
  );
  static const tag = String.fromEnvironment(
    'WORKSPACE_PILOT_CORPUS_TAG',
    defaultValue: 'v1.0.0',
  );
  static const mirrorBaseUrl = String.fromEnvironment(
    'WORKSPACE_PILOT_CORPUS_MIRROR_URL',
    defaultValue: '',
  );
  static const aesKeyHex = String.fromEnvironment(
    'WORKSPACE_PILOT_CORPUS_AES_KEY',
    defaultValue: '',
  );

  static bool get isConfigured =>
      RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$').hasMatch(repo.trim()) &&
      RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(tag.trim()) &&
      RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(aesKeyHex.trim());

  /// Returns configured asset URIs in mirror-first order.
  static List<Uri> assetUris(String name) {
    if (name != 'corpus-v1.manifest.json' &&
        !RegExp(r'^corpus-v1\.(?:index\.bin|part\d{2,}\.bin)$').hasMatch(name)) {
      throw ArgumentError.value(name, 'name', 'Invalid corpus asset name');
    }
    final uris = <Uri>[];
    final mirror = mirrorBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (mirror.isNotEmpty) {
      uris.add(Uri.parse('$mirror/$name'));
    }
    if (RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$').hasMatch(repo.trim()) &&
        RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(tag.trim())) {
      uris.add(Uri.parse('https://github.com/${repo.trim()}/releases/download/${tag.trim()}/$name'));
    }
    if (uris.isEmpty) {
      throw StateError('Invalid encrypted corpus repository configuration');
    }
    return uris;
  }

  static Uri assetUri(String name) => assetUris(name).first;
}
