import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../knowledge/kb_asset.dart';
import '../knowledge/kb_models.dart';
import '../knowledge/kb_prompt.dart';
import '../knowledge/kb_search.dart';
import '../knowledge/kb_store.dart';
import '../l10n/l10n.dart';
import '../runtime/runtime_bridge.dart';
import '../runtime/runtime_state.dart';

class KnowledgeState {
  const KnowledgeState({
    this.loaded = false,
    this.enabled = true,
    this.builtinPath,
    this.extractStage = KbExtractStage.idle,
    this.extractError,
    this.validation,
    this.validating = false,
    this.validationError,
  });

  final bool loaded;
  final bool enabled;
  final String? builtinPath;
  final KbExtractStage extractStage;
  final String? extractError;
  final KbValidation? validation;
  final bool validating;
  final String? validationError;

  KbSourceKind get source => KbSourceKind.builtin;

  String? get activeDbPath => builtinPath;

  bool get ready => activeDbPath != null && validation != null && validationError == null;

  KnowledgeState copyWith({
    bool? loaded,
    bool? enabled,
    String? builtinPath,
    bool clearBuiltinPath = false,
    KbExtractStage? extractStage,
    String? extractError,
    bool clearExtractError = false,
    KbValidation? validation,
    bool clearValidation = false,
    bool? validating,
    String? validationError,
    bool clearValidationError = false,
  }) =>
      KnowledgeState(
        loaded: loaded ?? this.loaded,
        enabled: enabled ?? this.enabled,
        builtinPath: clearBuiltinPath ? null : (builtinPath ?? this.builtinPath),
        extractStage: extractStage ?? this.extractStage,
        extractError: clearExtractError ? null : (extractError ?? this.extractError),
        validation: clearValidation ? null : (validation ?? this.validation),
        validating: validating ?? this.validating,
        validationError: clearValidationError ? null : (validationError ?? this.validationError),
      );
}

class KnowledgeController extends Notifier<KnowledgeState> {
  static const _enabledKey = 'knowledge_project_enabled';
  static const _defaultOnV23Key = 'knowledge_project_default_on_v23';
  static const _sourceKey = 'knowledge_project_source';
  static const _externalPathKey = 'knowledge_project_external_path';
  static const _validationKey = 'knowledge_project_validation';

  final KbAssetManager _assets = const KbAssetManager();
  final KbStore _store = const KbStore();
  late Future<void> _loaded;
  Future<KbAssetResult>? _extracting;

  @override
  KnowledgeState build() {
    ref.listen<RuntimePhase>(
      localRuntimeProvider.select((s) => s.status.phase),
      (_, next) {
        if (next == RuntimePhase.running) {
          unawaited(_onRuntimeStarted());
        }
      },
    );
    _loaded = _load();
    unawaited(_bootstrapAfterLoad());
    return const KnowledgeState();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted) return;
    final migratedDefaultOn = prefs.getBool(_defaultOnV23Key) == true;
    final bool enabled;
    if (!migratedDefaultOn) {
      enabled = true;
      await prefs.setBool(_enabledKey, true);
      await prefs.setBool(_defaultOnV23Key, true);
    } else {
      enabled = prefs.getBool(_enabledKey) ?? true;
    }
    // Clean up legacy v2.1 external KB prefs when migrating to built-in full KB.
    if (prefs.containsKey(_externalPathKey)) {
      await prefs.remove(_externalPathKey);
    }
    if (prefs.getString(_sourceKey) == KbSourceKind.external.name) {
      await prefs.setString(_sourceKey, KbSourceKind.builtin.name);
      await prefs.remove(_validationKey);
    }
    var cachedValidation = _decodeValidation(prefs.getString(_validationKey));
    String? existingBuiltin;
    try {
      existingBuiltin = await _assets.findExistingBuiltInPath();
    } catch (_) {
      existingBuiltin = null;
    }
    if (existingBuiltin == null) {
      cachedValidation = null;
      await prefs.remove(_validationKey);
    }
    if (!ref.mounted) return;

    state = state.copyWith(
      loaded: true,
      enabled: enabled,
      builtinPath: existingBuiltin,
      validation: cachedValidation,
      extractStage: existingBuiltin != null ? KbExtractStage.ready : KbExtractStage.idle,
    );
  }

  Future<void> _bootstrapAfterLoad() async {
    try {
      await _loaded;
    } catch (_) {
      return;
    }
    if (!ref.mounted) return;
    await ensureBuiltInReady();
    if (!ref.mounted) return;
    if (ref.read(localRuntimeProvider).status.phase == RuntimePhase.running) {
      await _onRuntimeStarted();
    }
  }

  Future<void> _onRuntimeStarted() async {
    await _loaded;
    final inflight = _extracting;
    if (inflight != null) {
      await inflight;
    }
    if (!ref.mounted) return;
    final currentPath = state.builtinPath;
    if (currentPath == null || !currentPath.contains('/.dsh/')) {
      await ensureBuiltInReady();
    } else {
    }
  }

  Future<void> setEnabled(bool next) async {
    await _loaded;
    if (!ref.mounted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, next);
    if (!ref.mounted) return;
    state = state.copyWith(enabled: next, clearExtractError: true);

    if (!next) {
      unawaited(const KbStore().evict());
      return;
    }

    await ensureBuiltInReady();
  }

  /// Ensures the compressed built-in database is extracted, FTS5-indexed, and
  /// validated in state. Safe to call concurrently.
  Future<KbAssetResult> ensureBuiltInReady() async {
    await _loaded;
    if (_extracting != null) return _extracting!;
    final future = _runExtraction();
    _extracting = future;
    try {
      return await future;
    } finally {
      if (identical(_extracting, future)) _extracting = null;
    }
  }

  Future<KbAssetResult> _runExtraction() async {
    final result = await _assets.ensureExtracted(
      onStage: (stage) {
        if (ref.mounted) state = state.copyWith(extractStage: stage, clearExtractError: true);
      },
    );
    if (!ref.mounted) return result;

    if (result.stage == KbExtractStage.ready && result.dbPath != null) {
      final dbPath = result.dbPath!;
      state = state.copyWith(
        builtinPath: dbPath,
        extractStage: KbExtractStage.ready,
        clearExtractError: true,
      );
      final cached = state.validation;
      final diskBytes = File(dbPath).existsSync() ? File(dbPath).lengthSync() : -1;
      if (cached != null && cached.path == dbPath && cached.fileBytes == diskBytes && diskBytes > 0) {
        // Cached validation matches the unpacked file on disk: warm up the
        // persistent mmap worker immediately without re-scanning sqlite_master.
        unawaited(_store.warmup(dbPath));
      } else {
        await _validateFile(dbPath);
        unawaited(_store.warmup(dbPath));
      }
    } else {
      state = state.copyWith(
        extractStage: result.stage,
        extractError: result.error,
        clearBuiltinPath: result.stage == KbExtractStage.missingAsset,
      );
    }
    return result;
  }

  Future<KbValidation?> _validateFile(String path) async {
    if (!ref.mounted) return null;
    state = state.copyWith(validating: true, clearValidationError: true);
    try {
      final validation = await _store.validate(path);
      final prefs = await SharedPreferences.getInstance();
      await _persistValidation(prefs, validation);
      if (!ref.mounted) return validation;
      state = state.copyWith(
        validation: validation,
        validating: false,
        clearValidationError: true,
      );
      return validation;
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(
          validating: false,
          validationError: error.toString(),
          clearValidation: true,
        );
      }
      return null;
    }
  }

  /// Runs a test query against the built-in knowledge base for settings UI preview.
  Future<List<KbHit>> testSearch(String query, {int limit = 6}) async {
    await _loaded;
    var path = state.activeDbPath;
    if (path == null) {
      final res = await ensureBuiltInReady();
      path = res.dbPath;
    }
    if (path == null || path.isEmpty) return const [];
    return _store.search(path, query, limit: limit);
  }

  /// Retrieves context from the configured project knowledge base when enabled.
  ///
  /// Times out after 3 seconds on search (up to 15 seconds on cold first unpack
  /// + FTS5 build) and never blocks sending on failure.
  Future<({String promptText, List<KbHit> hits, String? notice})> preparePrompt(
    String userText, {
    bool hasAttachments = false,
  }) async {
    await _loaded;
    if (!state.enabled) {
      return (promptText: userText, hits: const <KbHit>[], notice: null);
    }

    if (hasAttachments && !extractSearchTerms(userText).hasSpecificTerms) {
      return (promptText: userText, hits: const <KbHit>[], notice: null);
    }

    var path = state.activeDbPath;
    if (path == null) {
      final res = await ensureBuiltInReady().timeout(
        const Duration(seconds: 35),
        onTimeout: () => const KbAssetResult(stage: KbExtractStage.error, error: 'timeout'),
      );
      if (res.stage == KbExtractStage.missingAsset) {
        return (
          promptText: userText,
          hits: const <KbHit>[],
          notice: appL10n.kbNoticeMissingAsset,
        );
      }
      path = res.dbPath;
    }

    if (path == null || path.isEmpty) {
      return (
        promptText: userText,
        hits: const <KbHit>[],
        notice: appL10n.kbNoticeNotReady,
      );
    }

    try {
      final hits = await _store
          .search(path, userText, limit: 8, maxTotalChars: 7500)
          .timeout(const Duration(seconds: 3));
      if (hits.isEmpty) {
        return (promptText: userText, hits: const <KbHit>[], notice: null);
      }
      return (
        promptText: attachProjectKb(userText, hits),
        hits: hits,
        notice: null,
      );
    } on TimeoutException {
      return (
        promptText: userText,
        hits: const <KbHit>[],
        notice: appL10n.kbNoticeTimeout,
      );
    } catch (_) {
      return (
        promptText: userText,
        hits: const <KbHit>[],
        notice: appL10n.kbNoticeReadFailed,
      );
    }
  }

  Future<void> _persistValidation(SharedPreferences prefs, KbValidation validation) async {
    await prefs.setString(
      _validationKey,
      jsonEncode({
        'path': validation.path,
        'format': validation.format.wire,
        'docCount': validation.docCount,
        'chunkCount': validation.chunkCount,
        'fileBytes': validation.fileBytes,
        'ftsAvailable': validation.ftsAvailable,
      }),
    );
  }

  KbValidation? _decodeValidation(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      final format = KbFormat.parse(map['format'] as String?);
      final path = map['path'] as String?;
      if (format == null || path == null) return null;
      return KbValidation(
        path: path,
        format: format,
        docCount: (map['docCount'] as num?)?.toInt() ?? 0,
        chunkCount: (map['chunkCount'] as num?)?.toInt() ?? 0,
        fileBytes: (map['fileBytes'] as num?)?.toInt() ?? 0,
        ftsAvailable: map['ftsAvailable'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}

final knowledgeProvider = NotifierProvider<KnowledgeController, KnowledgeState>(
  KnowledgeController.new,
);
