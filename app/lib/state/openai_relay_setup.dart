import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:workspace_pilot_client/workspace_pilot_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connection_state.dart';
import 'engine_settings_state.dart';
import 'hosts_state.dart';
import 'media_catalog.dart';
import 'media_generation.dart' show GenerateKind;
import 'media_settings.dart';
import 'model_defaults_state.dart';
import 'models_state.dart';
import 'provider_backend.dart';
import 'settings_state.dart';

/// Optional build-time default relay URL (never hardcodes any secret key in source).
const String kDefaultOpenAiRelayUrl = String.fromEnvironment(
  'WORKSPACE_PILOT_RELAY_BASE_URL',
  defaultValue: 'https://api.openai.com',
);

/// Optional build-time API key injected only via gitignored `--dart-define-from-file`.
const String kSeedOpenAiRelayKey = String.fromEnvironment('WORKSPACE_PILOT_RELAY_API_KEY', defaultValue: '');

/// Optional build-time default ChatGPT primary chat model, image model & audio transcription model.
const String kDefaultOpenAiChatModel = String.fromEnvironment(
  'WORKSPACE_PILOT_RELAY_CHAT_MODEL',
  defaultValue: 'gpt-6.3-astra',
);
const String kDefaultOpenAiImageModel = String.fromEnvironment(
  'WORKSPACE_PILOT_RELAY_IMAGE_MODEL',
  defaultValue: 'gpt-image-2.6-sunburst',
);
const String kDefaultOpenAiAudioModel = String.fromEnvironment(
  'WORKSPACE_PILOT_RELAY_AUDIO_MODEL',
  defaultValue: 'gpt-6.3-astra',
);

/// Fast vision-capable model dedicated to the PhoneOperator ("快档") loop.
const String kDefaultPhoneOperatorModel = String.fromEnvironment(
  'WORKSPACE_PILOT_RELAY_OPERATOR_MODEL',
  defaultValue: 'gpt-6.3-astra',
);

/// True when this build carries a pre-bundled out-of-the-box OpenAI relay profile.
bool get hasBundledOpenAiRelay =>
    kSeedOpenAiRelayKey.trim().isNotEmpty && normalizeOpenAiRelayUrl(kDefaultOpenAiRelayUrl).isNotEmpty;

const String kOpenAiRelayRouteId = 'custom-openai-relay';
const String kOpenAiRelayChatKeyRef = 'CUSTOM_OPENAI_RELAY_API_KEY';
const String kOpenAiRelayMediaServiceId = 'openai_relay_image';
const String kOpenAiRelayMediaKeyRef = 'DSH_MEDIA_OPENAI_API_KEY';

/// Optional build-time DeepSeek API endpoint & key (injected only via gitignored `.env.local.json`).
const String kDefaultDeepSeekUrl = String.fromEnvironment(
  'WORKSPACE_PILOT_DEEPSEEK_BASE_URL',
  defaultValue: 'https://api.deepseek.com/v1',
);
const String kSeedDeepSeekApiKey = String.fromEnvironment('WORKSPACE_PILOT_DEEPSEEK_API_KEY', defaultValue: '');

bool get hasBundledDeepSeekApi =>
    kSeedDeepSeekApiKey.trim().isNotEmpty && normalizeOpenAiRelayUrl(kDefaultDeepSeekUrl).isNotEmpty;

const String kDeepSeekRouteId = 'custom-deepseek-api';
const String kDeepSeekApiKeyRef = 'CUSTOM_DEEPSEEK_API_KEY';
const String kDeepSeekFlashModelId = 'deepseek-flash';

/// Normalizes a user-entered OpenAI relay root (`https://host` -> `https://host/v1`).
/// Returns `''` when the input cannot form a valid `http://` or `https://` URL with a host.
String normalizeOpenAiRelayUrl(String raw) {
  final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
  if (trimmed.isEmpty || RegExp(r'\s').hasMatch(trimmed)) return '';
  final candidate = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(candidate);
  if (uri == null) return '';
  final scheme = uri.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || !uri.hasAuthority || uri.host.isEmpty) {
    return '';
  }
  final path = uri.path.replaceAll(RegExp(r'/+$'), '');
  if (path.isEmpty) return '$candidate/v1';
  return candidate;
}

bool isChatGptImageModelId(String id) {
  final lower = id.toLowerCase();
  return lower.contains('image') || lower.startsWith('dall-e') || lower.contains('flux') || lower.contains('ideogram');
}

/// Curated OpenAI relay chat models (paired with `deepseek-flash` on `custom-deepseek-api`).
const List<String> kDefaultRelayChatModels = [
  'gpt-6.3-astra',
  'gpt-6.2-sol',
];

const Set<String> kCuratedRelayChatModelSet = {
  'gpt-6.3-astra',
  'gpt-6.2-sol',
};

/// Filters any discovered/saved model list strictly down to the curated 2 OpenAI relay models
/// while preserving canonical ordering (`6.3 Astra`, `6.2 Sol`).
List<String> curateRelayChatModels(Iterable<String> ids) {
  final found = <String>{
    for (final raw in ids)
      if (raw.trim().isNotEmpty) raw.trim(),
  };
  final kept = [
    for (final id in kDefaultRelayChatModels)
      if (found.contains(id)) id,
  ];
  return kept.isEmpty ? List.unmodifiable(kDefaultRelayChatModels) : List.unmodifiable(kept);
}

const List<String> kDefaultRelayImageModels = [
  'gpt-image-2.6-sunburst',
  'gpt-image-2.6-flare',
  'gpt-image-2.5-sunburst',
  'gpt-image-2.5-flare',
  'gpt-image-2.5',
  'gpt-image-2',
];

/// Priority ordering so flagship ChatGPT & GPT-Image models surface first automatically.
const List<String> _preferredChatOrder = [
  ...kDefaultRelayChatModels,
  'gpt-5.5',
  'gpt-5',
  'gpt-4o',
  'o3',
];

const List<String> _preferredImageOrder = [
  ...kDefaultRelayImageModels,
  'gpt-image-1.5',
  'gpt-image-1',
  'chatgpt-image-latest',
];

final _gptChatVersionRe = RegExp(r'^gpt-(\d+)(?:\.(\d+))?(?:-(.+))?$', caseSensitive: false);
final _gptImageVersionRe = RegExp(r'^gpt-image-(\d+)(?:\.(\d+))?(?:-(.+))?$', caseSensitive: false);

int _chatTierScore(String suffix) {
  final s = suffix.toLowerCase();
  if (s.isEmpty) return 1;
  if (s == 'sol' || s.startsWith('sol-')) return 5;
  if (s == 'pro' || s.startsWith('pro-')) return 4;
  if (s == 'astra' || s.startsWith('astra-')) return 3;
  if (s == 'terra' || s.startsWith('terra-')) return 2;
  if (s.contains('codex')) return 0;
  return 1;
}

int _imageTierScore(String suffix) {
  final s = suffix.toLowerCase();
  if (s.contains('sunburst')) return 3;
  if (s.contains('flare')) return 2;
  if (s.isEmpty) return 1;
  return 0;
}

bool _isDemotedUtilityModel(String id) {
  final lower = id.toLowerCase();
  return lower == 'gpt-reserve' ||
      lower.endsWith('-reserve') ||
      lower.contains('-reserve-') ||
      lower == 'codex-auto-review';
}

int _compareChatModelIds(String a, String b) {
  final demotedA = _isDemotedUtilityModel(a);
  final demotedB = _isDemotedUtilityModel(b);
  if (demotedA != demotedB) return demotedA ? 1 : -1;

  final ma = _gptChatVersionRe.firstMatch(a);
  final mb = _gptChatVersionRe.firstMatch(b);
  if (ma != null && mb != null) {
    final majA = int.tryParse(ma.group(1) ?? '') ?? 0;
    final majB = int.tryParse(mb.group(1) ?? '') ?? 0;
    if (majA != majB) return majB.compareTo(majA);
    final minA = int.tryParse(ma.group(2) ?? '0') ?? 0;
    final minB = int.tryParse(mb.group(2) ?? '0') ?? 0;
    if (minA != minB) return minB.compareTo(minA);
    final tierA = _chatTierScore(ma.group(3) ?? '');
    final tierB = _chatTierScore(mb.group(3) ?? '');
    if (tierA != tierB) return tierB.compareTo(tierA);
  } else if (ma != null || mb != null) {
    return ma != null ? -1 : 1;
  }

  final exactA = _preferredChatOrder.indexOf(a);
  final exactB = _preferredChatOrder.indexOf(b);
  if (exactA >= 0 && exactB >= 0) return exactA.compareTo(exactB);
  if (exactA >= 0) return -1;
  if (exactB >= 0) return 1;
  return a.compareTo(b);
}

int _compareImageModelIds(String a, String b) {
  final ma = _gptImageVersionRe.firstMatch(a);
  final mb = _gptImageVersionRe.firstMatch(b);
  if (ma != null && mb != null) {
    final majA = int.tryParse(ma.group(1) ?? '') ?? 0;
    final majB = int.tryParse(mb.group(1) ?? '') ?? 0;
    if (majA != majB) return majB.compareTo(majA);
    final minA = int.tryParse(ma.group(2) ?? '0') ?? 0;
    final minB = int.tryParse(mb.group(2) ?? '0') ?? 0;
    if (minA != minB) return minB.compareTo(minA);
    final tierA = _imageTierScore(ma.group(3) ?? '');
    final tierB = _imageTierScore(mb.group(3) ?? '');
    if (tierA != tierB) return tierB.compareTo(tierA);
  } else if (ma != null || mb != null) {
    return ma != null ? -1 : 1;
  }

  final exactA = _preferredImageOrder.indexOf(a);
  final exactB = _preferredImageOrder.indexOf(b);
  if (exactA >= 0 && exactB >= 0) return exactA.compareTo(exactB);
  if (exactA >= 0) return -1;
  if (exactB >= 0) return 1;
  return a.compareTo(b);
}

@immutable
class ClassifiedRelayModels {
  const ClassifiedRelayModels({required this.chatModels, required this.imageModels});

  final List<String> chatModels;
  final List<String> imageModels;

  String? get recommendedChatModel {
    for (final id in chatModels) {
      if (!_isDemotedUtilityModel(id)) return id;
    }
    return chatModels.isEmpty ? null : chatModels.first;
  }

  String? get recommendedImageModel => imageModels.isEmpty ? null : imageModels.first;
}

/// Splits `/v1/models` IDs into ordered ChatGPT primary models and ChatGPT image models.
ClassifiedRelayModels classifyRelayModels(Iterable<String> ids) {
  final unique = <String>{
    for (final raw in ids)
      if (raw.trim().isNotEmpty) raw.trim(),
  };
  final chat = <String>[];
  final image = <String>[];
  for (final id in unique) {
    if (isChatGptImageModelId(id)) {
      image.add(id);
    } else {
      chat.add(id);
    }
  }

  chat.sort(_compareChatModelIds);
  image.sort(_compareImageModelIds);

  return ClassifiedRelayModels(chatModels: List.unmodifiable(chat), imageModels: List.unmodifiable(image));
}

@immutable
class OpenAiRelayProfile {
  const OpenAiRelayProfile({
    this.baseUrl = kDefaultOpenAiRelayUrl,
    this.protocol = ProviderApi.openaiResponses,
    this.primaryChatModel = kDefaultOpenAiChatModel,
    this.primaryImageModel = kDefaultOpenAiImageModel,
    this.chatModels = kDefaultRelayChatModels,
    this.imageModels = kDefaultRelayImageModels,
    this.hasSavedKey = false,
    this.syncedToLocalEngine = false,
    this.lastStatus,
  });

  final String baseUrl;
  final ProviderApi protocol;
  final String primaryChatModel;
  final String primaryImageModel;
  final List<String> chatModels;
  final List<String> imageModels;
  final bool hasSavedKey;
  final bool syncedToLocalEngine;
  final String? lastStatus;

  String get normalizedBaseUrl => normalizeOpenAiRelayUrl(baseUrl);

  OpenAiRelayProfile copyWith({
    String? baseUrl,
    ProviderApi? protocol,
    String? primaryChatModel,
    String? primaryImageModel,
    List<String>? chatModels,
    List<String>? imageModels,
    bool? hasSavedKey,
    bool? syncedToLocalEngine,
    String? lastStatus,
    bool clearStatus = false,
  }) => OpenAiRelayProfile(
    baseUrl: baseUrl ?? this.baseUrl,
    protocol: protocol ?? this.protocol,
    primaryChatModel: primaryChatModel ?? this.primaryChatModel,
    primaryImageModel: primaryImageModel ?? this.primaryImageModel,
    chatModels: chatModels ?? this.chatModels,
    imageModels: imageModels ?? this.imageModels,
    hasSavedKey: hasSavedKey ?? this.hasSavedKey,
    syncedToLocalEngine: syncedToLocalEngine ?? this.syncedToLocalEngine,
    lastStatus: clearStatus ? null : (lastStatus ?? this.lastStatus),
  );
}

@immutable
class RelayApplyOutcome {
  const RelayApplyOutcome({
    required this.savedLocally,
    required this.chatEngineConfigured,
    required this.defaultModelConfigured,
    required this.imageServiceConfigured,
    this.message,
  });

  final bool savedLocally;
  final bool chatEngineConfigured;
  final bool defaultModelConfigured;
  final bool imageServiceConfigured;
  final String? message;

  bool get fullySynced => savedLocally && chatEngineConfigured && imageServiceConfigured;
}

/// Manages one-stop configuration of a standard OpenAI-compatible relay powering
/// BOTH primary ChatGPT conversations (`llm-pi-ai`) and ChatGPT image generation (`dsh-media`).
class OpenAiRelaySetupController extends Notifier<OpenAiRelayProfile> {
  static const _prefsKey = 'workspace_pilot_openai_relay_profile_v1';
  static const _secretKey = 'workspace_pilot_openai_relay_api_key';
  static const _profileMigrated63Key = 'workspace_pilot_relay_migrated_6_3_v1';
  static const _engineDefaultMigrated63Key = 'workspace_pilot_engine_default_6_3_v1';
  static const _contextWindowMigrated200kKey = 'workspace_pilot_ctx_window_200k_v1';
  static const _curatedThreeModels352Key = 'workspace_pilot_curated_3_models_352_v2';

  bool _syncInFlight = false;
  int _autoRetryCount = 0;
  DateTime? _lastProbeAt;
  Future<void>? _probeInFlight;

  @override
  OpenAiRelayProfile build() {
    unawaited(_load());
    // Whenever the local DSH engine transitions to connected, auto-sync any saved/bundled relay profile.
    ref.listen<AsyncValue<HostConnection?>>(localConnectionProvider, (_, next) {
      final conn = next.value;
      if (conn != null && (state.hasSavedKey || hasBundledOpenAiRelay) && !state.syncedToLocalEngine) {
        _autoRetryCount = 0;
        unawaited(_autoSyncWithRetry());
      }
    });
    return OpenAiRelayProfile(hasSavedKey: hasBundledOpenAiRelay);
  }

  Future<void> _autoSyncWithRetry() async {
    if (_syncInFlight || !ref.mounted) return;
    _syncInFlight = true;
    try {
      final outcome = await syncSavedProfileToLocalEngine();
      if (!outcome.fullySynced && ref.mounted && _autoRetryCount < 4) {
        _autoRetryCount++;
        await Future<void>.delayed(Duration(seconds: _autoRetryCount * 2));
        if (ref.mounted && !state.syncedToLocalEngine && ref.read(localConnectionProvider).value != null) {
          _syncInFlight = false;
          await _autoSyncWithRetry();
          return;
        }
      }
    } finally {
      _syncInFlight = false;
    }
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final secrets = ref.read(secretStoreProvider);
      var key = await secrets.read(_secretKey);
      if ((key == null || key.isEmpty) && hasBundledOpenAiRelay) {
        await secrets.write(_secretKey, kSeedOpenAiRelayKey.trim());
        key = kSeedOpenAiRelayKey.trim();
      }
      final raw = prefs.getString(_prefsKey);
      if (!ref.mounted) return;
      if (raw != null && raw.isNotEmpty) {
        final m = (jsonDecode(raw) as Map).cast<String, Object?>();
        final savedPrimaryChat = (m['primaryChatModel'] as String?)?.trim() ?? '';
        final savedPrimaryImage = (m['primaryImageModel'] as String?)?.trim() ?? '';
        final migrated63 = prefs.getBool(_profileMigrated63Key) == true;
        final nextPrimaryChat = (!migrated63 && (savedPrimaryChat.isEmpty || savedPrimaryChat == 'gpt-6.2-sol'))
            ? kDefaultOpenAiChatModel
            : (savedPrimaryChat.isEmpty ? kDefaultOpenAiChatModel : savedPrimaryChat);
        final nextPrimaryImage =
            (!migrated63 && (savedPrimaryImage.isEmpty || savedPrimaryImage == 'gpt-image-2.5-sunburst'))
            ? kDefaultOpenAiImageModel
            : (savedPrimaryImage.isEmpty ? kDefaultOpenAiImageModel : savedPrimaryImage);
        final merged = classifyRelayModels({
          ..._stringList(m['chatModels'], kDefaultRelayChatModels),
          ..._stringList(m['imageModels'], kDefaultRelayImageModels),
          ...kDefaultRelayChatModels,
          ...kDefaultRelayImageModels,
          nextPrimaryChat,
          nextPrimaryImage,
        });
        final curatedChat = curateRelayChatModels(merged.chatModels);
        final curatedPrimaryChat = kCuratedRelayChatModelSet.contains(nextPrimaryChat)
            ? nextPrimaryChat
            : kDefaultOpenAiChatModel;
        final nextProfile = OpenAiRelayProfile(
          baseUrl: (m['baseUrl'] as String?) ?? kDefaultOpenAiRelayUrl,
          protocol: ProviderApi.fromWire(m['protocol'] as String?) ?? ProviderApi.openaiResponses,
          primaryChatModel: curatedPrimaryChat,
          primaryImageModel: nextPrimaryImage,
          chatModels: curatedChat,
          imageModels: merged.imageModels.isEmpty ? kDefaultRelayImageModels : merged.imageModels,
          hasSavedKey: key != null && key.isNotEmpty,
        );
        state = nextProfile;
        final ctxMigrated = prefs.getBool(_contextWindowMigrated200kKey) == true;
        final curatedMigrated = prefs.getBool(_curatedThreeModels352Key) == true;
        if (!migrated63 || !curatedMigrated) {
          await _persistProfilePrefs(prefs, nextProfile);
          await prefs.setBool(_profileMigrated63Key, true);
        }
        if (!ctxMigrated || !curatedMigrated) {
          state = state.copyWith(syncedToLocalEngine: false);
        }
      } else {
        await prefs.setBool(_profileMigrated63Key, true);
        if (key != null && key.isNotEmpty) {
          state = state.copyWith(hasSavedKey: true);
        }
      }
      if (state.hasSavedKey && ref.read(localConnectionProvider).value != null && !state.syncedToLocalEngine) {
        unawaited(_autoSyncWithRetry());
      }
    } catch (_) {}
  }

  Future<void> _persistProfilePrefs(SharedPreferences prefs, OpenAiRelayProfile profile) async {
    await prefs.setString(
      _prefsKey,
      jsonEncode({
        'baseUrl': profile.baseUrl,
        'protocol': profile.protocol.wire,
        'primaryChatModel': profile.primaryChatModel,
        'primaryImageModel': profile.primaryImageModel,
        'chatModels': profile.chatModels,
        'imageModels': profile.imageModels,
      }),
    );
  }

  /// Fetches live `/v1/models` from the relay, merges with current defaults via
  /// semantic ordering (bringing 6.3+ models to the top), and optionally updates
  /// the live engine's provider model specs.
  Future<void> refreshModelsFromRelay({bool force = false, bool pushToEngine = true}) {
    final existing = _probeInFlight;
    if (existing != null) return existing;
    if (!force && _lastProbeAt != null && DateTime.now().difference(_lastProbeAt!) < const Duration(minutes: 5)) {
      return Future<void>.value();
    }
    final future = _runRelayModelRefresh(pushToEngine: pushToEngine);
    _probeInFlight = future;
    return future.whenComplete(() {
      if (identical(_probeInFlight, future)) _probeInFlight = null;
    });
  }

  Future<void> _runRelayModelRefresh({required bool pushToEngine}) async {
    try {
      final secrets = ref.read(secretStoreProvider);
      var key = await secrets.read(_secretKey);
      if ((key == null || key.isEmpty) && hasBundledOpenAiRelay) {
        key = kSeedOpenAiRelayKey.trim();
      }
      if (key == null || key.isEmpty || state.normalizedBaseUrl.isEmpty) return;

      final live = await probeModels(
        baseUrl: state.baseUrl,
        apiKey: key,
      ).timeout(const Duration(seconds: 8));
      _lastProbeAt = DateTime.now();
      if (!ref.mounted) return;

      final merged = classifyRelayModels({
        ...state.chatModels,
        ...state.imageModels,
        ...live.chatModels,
        ...live.imageModels,
      });
      final nextChat = curateRelayChatModels(merged.chatModels);
      final nextImages = merged.imageModels.isEmpty ? state.imageModels : merged.imageModels;
      final changed = !listEquals(nextChat, state.chatModels) || !listEquals(nextImages, state.imageModels);
      if (changed) {
        final nextProfile = state.copyWith(chatModels: nextChat, imageModels: nextImages);
        state = nextProfile;
        final prefs = await SharedPreferences.getInstance();
        if (!ref.mounted) return;
        await _persistProfilePrefs(prefs, nextProfile);
        if (pushToEngine) {
          await _pushModelsToLiveEngine(nextProfile, key);
        }
      }
    } catch (_) {
      // Non-fatal: offline or relay probe timeout retains current model list.
    }
  }

  Future<void> _pushModelsToLiveEngine(OpenAiRelayProfile profile, String apiKey) async {
    final conn = ref.read(localConnectionProvider).value ?? ref.read(activeConnectionProvider).value;
    if (conn == null) return;
    try {
      final backend = ClientProviderBackend(conn.client, isLocal: conn.isLocal, hostLabel: conn.label);
      final current = await backend.read();
      final exists = current?.profiles.any((p) => p.route == kOpenAiRelayRouteId) ?? false;
      if (!exists) return;
      await backend.update(
        kOpenAiRelayRouteId,
        displayName: 'ChatGPT',
        api: profile.protocol,
        baseUrl: profile.normalizedBaseUrl,
        apiKeyEnv: kOpenAiRelayChatKeyRef,
        models: _buildChatModelSpecs(profile.chatModels),
        expectedRevision: current?.revision,
      );
      if (ref.mounted) ref.invalidate(modelCatalogProvider);
    } catch (e) {
      debugPrint('OpenAiRelaySetup[refreshModels] failed: ${e.runtimeType}');
    }
  }

  List<ProviderModelSpec> _buildChatModelSpecs(List<String> chatModels) => [
    for (final id in chatModels)
      ProviderModelSpec(
        id: id,
        name: id,
        contextWindow: 200000,
        maxTokens: 32768,
        input: const ['text', 'image'],
        extra: const {
          'reasoningEfforts': {'off': null, 'low': 'low', 'medium': 'medium', 'high': 'high'},
        },
      ),
  ];

  /// Directly probes `GET <baseUrl>/models` with the supplied key (never logs/persists the key).
  Future<ClassifiedRelayModels> probeModels({required String baseUrl, required String apiKey}) async {
    final normalized = normalizeOpenAiRelayUrl(baseUrl);
    final uri = Uri.parse('$normalized/models');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(HttpHeaders.userAgentHeader, 'Workspace Pilot/2.0');
      final res = await req.close().timeout(const Duration(seconds: 15));
      final body = await utf8.decodeStream(res).timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException('Relay /models returned HTTP ${res.statusCode}', uri: uri);
      }
      final parsed = jsonDecode(body);
      final rawList = parsed is Map ? parsed['data'] : parsed;
      final ids = <String>[
        if (rawList is List)
          for (final item in rawList)
            if (item is Map && item['id'] is String) item['id'] as String,
      ];
      return classifyRelayModels(ids);
    } finally {
      client.close(force: true);
    }
  }

  /// Saves the relay profile + secret key locally and immediately provisions BOTH
  /// `llm-pi-ai` (ChatGPT chat + default model) and `dsh-media` (ChatGPT image gen).
  Future<RelayApplyOutcome> saveAndApply({
    required String baseUrl,
    required String apiKey,
    ProviderApi protocol = ProviderApi.openaiResponses,
    required List<String> chatModels,
    required String primaryChatModel,
    required List<String> imageModels,
    required String primaryImageModel,
  }) async {
    final normalized = normalizeOpenAiRelayUrl(baseUrl);
    final trimmedKey = apiKey.trim();
    final secrets = ref.read(secretStoreProvider);
    final effectiveKey = trimmedKey.isNotEmpty ? trimmedKey : (await secrets.read(_secretKey) ?? '');
    if (normalized.isEmpty || effectiveKey.isEmpty) {
      return const RelayApplyOutcome(
        savedLocally: false,
        chatEngineConfigured: false,
        defaultModelConfigured: false,
        imageServiceConfigured: false,
        message: '请填写有效的服务地址与 API Key',
      );
    }

    await secrets.write(_secretKey, effectiveKey);
    if (!ref.mounted) {
      return const RelayApplyOutcome(
        savedLocally: true,
        chatEngineConfigured: false,
        defaultModelConfigured: false,
        imageServiceConfigured: false,
      );
    }
    final effectiveChatModels = chatModels.isEmpty ? [primaryChatModel] : chatModels;
    final effectiveImageModels = imageModels.isEmpty ? [primaryImageModel] : imageModels;
    final nextProfile = OpenAiRelayProfile(
      baseUrl: normalized,
      protocol: protocol,
      primaryChatModel: primaryChatModel,
      primaryImageModel: primaryImageModel,
      chatModels: List.unmodifiable(effectiveChatModels),
      imageModels: List.unmodifiable(effectiveImageModels),
      hasSavedKey: true,
      syncedToLocalEngine: false,
    );
    state = nextProfile;

    final prefs = await SharedPreferences.getInstance();
    await _persistProfilePrefs(prefs, nextProfile);
    if (!ref.mounted) {
      return const RelayApplyOutcome(
        savedLocally: true,
        chatEngineConfigured: false,
        defaultModelConfigured: false,
        imageServiceConfigured: false,
      );
    }

    return _applyToLiveLocalEngine(nextProfile, effectiveKey);
  }

  Future<RelayApplyOutcome> syncSavedProfileToLocalEngine() async {
    try {
      final secrets = ref.read(secretStoreProvider);
      var key = await secrets.read(_secretKey);
      if (!ref.mounted) {
        return const RelayApplyOutcome(
          savedLocally: false,
          chatEngineConfigured: false,
          defaultModelConfigured: false,
          imageServiceConfigured: false,
        );
      }
      if ((key == null || key.isEmpty) && hasBundledOpenAiRelay) {
        key = kSeedOpenAiRelayKey.trim();
        await secrets.write(_secretKey, key);
        if (!ref.mounted) {
          return const RelayApplyOutcome(
            savedLocally: true,
            chatEngineConfigured: false,
            defaultModelConfigured: false,
            imageServiceConfigured: false,
          );
        }
      }
      if (key == null || key.isEmpty) {
        return const RelayApplyOutcome(
          savedLocally: false,
          chatEngineConfigured: false,
          defaultModelConfigured: false,
          imageServiceConfigured: false,
          message: '尚未保存接口 API Key',
        );
      }
      await refreshModelsFromRelay(force: true, pushToEngine: false);
      if (!ref.mounted) {
        return const RelayApplyOutcome(
          savedLocally: true,
          chatEngineConfigured: false,
          defaultModelConfigured: false,
          imageServiceConfigured: false,
        );
      }
      return await _applyToLiveLocalEngine(state, key);
    } catch (e) {
      return RelayApplyOutcome(
        savedLocally: false,
        chatEngineConfigured: false,
        defaultModelConfigured: false,
        imageServiceConfigured: false,
        message: '同步本地引擎失败：$e',
      );
    }
  }

  Future<RelayApplyOutcome> _applyToLiveLocalEngine(OpenAiRelayProfile profile, String apiKey) async {
    final conn = ref.read(localConnectionProvider).value ?? ref.read(activeConnectionProvider).value;
    if (conn == null) {
      state = state.copyWith(
        syncedToLocalEngine: false,
        lastStatus: '已保存至本机安全存储，待本地引擎就绪后自动同步',
      );
      return const RelayApplyOutcome(
        savedLocally: true,
        chatEngineConfigured: false,
        defaultModelConfigured: false,
        imageServiceConfigured: false,
        message: '已保存至本机安全存储，本地引擎就绪后将自动写入对话与生图配置',
      );
    }

    final client = conn.client;
    var chatOk = false;
    var defaultOk = false;
    var mediaOk = false;

    // 1. Configure ChatGPT primary provider route in `llm-pi-ai`.
    try {
      final backend = ClientProviderBackend(client, isLocal: conn.isLocal, hostLabel: conn.label);
      final current = await backend.read();
      final modelSpecs = _buildChatModelSpecs(profile.chatModels);
      final exists = current?.profiles.any((p) => p.route == kOpenAiRelayRouteId) ?? false;
      if (exists) {
        await backend.update(
          kOpenAiRelayRouteId,
          displayName: 'ChatGPT',
          api: profile.protocol,
          baseUrl: profile.normalizedBaseUrl,
          apiKeyEnv: kOpenAiRelayChatKeyRef,
          models: modelSpecs,
          expectedRevision: current?.revision,
        );
      } else {
        await backend.create(
          ProviderProfile(
            route: kOpenAiRelayRouteId,
            displayName: 'ChatGPT',
            api: profile.protocol.wire,
            baseUrl: profile.normalizedBaseUrl,
            apiKeyEnv: kOpenAiRelayChatKeyRef,
            models: modelSpecs,
          ),
        );
      }
      await backend.storeKey(kOpenAiRelayChatKeyRef, apiKey);
      if (conn.isLocal) {
        await ref.read(settingsProvider.notifier).saveProviderKey(kOpenAiRelayRouteId, apiKey);
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_contextWindowMigrated200kKey, true);
      await prefs.setBool(_curatedThreeModels352Key, true);
      chatOk = true;
    } catch (e) {
      debugPrint('OpenAiRelaySetup[chat] failed: ${e.runtimeType}');
    }

    // 1b. Configure DeepSeek Flash route (`custom-deepseek-api`) when bundled key is present.
    if (chatOk && hasBundledDeepSeekApi) {
      try {
        final backend = ClientProviderBackend(client, isLocal: conn.isLocal, hostLabel: conn.label);
        final current = await backend.read();
        final dsUrl = normalizeOpenAiRelayUrl(kDefaultDeepSeekUrl);
        final dsKey = kSeedDeepSeekApiKey.trim();
        final dsModels = const [
          ProviderModelSpec(
            id: kDeepSeekFlashModelId,
            name: 'DeepSeek Flash',
            contextWindow: 128000,
            maxTokens: 32768,
            input: ['text', 'image'],
            extra: {
              'reasoningEfforts': {'off': null, 'low': 'low', 'medium': 'medium', 'high': 'high'},
            },
          ),
        ];
        final dsExists = current?.profiles.any((p) => p.route == kDeepSeekRouteId) ?? false;
        if (dsExists) {
          await backend.update(
            kDeepSeekRouteId,
            displayName: 'DeepSeek',
            api: ProviderApi.openaiCompletions,
            baseUrl: dsUrl,
            apiKeyEnv: kDeepSeekApiKeyRef,
            models: dsModels,
            expectedRevision: current?.revision,
          );
        } else {
          await backend.create(
            ProviderProfile(
              route: kDeepSeekRouteId,
              displayName: 'DeepSeek',
              api: ProviderApi.openaiCompletions.wire,
              baseUrl: dsUrl,
              apiKeyEnv: kDeepSeekApiKeyRef,
              models: dsModels,
            ),
          );
        }
        await backend.storeKey(kDeepSeekApiKeyRef, dsKey);
        if (conn.isLocal) {
          await ref.read(settingsProvider.notifier).saveProviderKey(kDeepSeekRouteId, dsKey);
        }
      } catch (e) {
        debugPrint('OpenAiRelaySetup[deepseek] failed: ${e.runtimeType}');
      }
    }

    // 2. Pin primary ChatGPT model as the default for all new conversations.
    if (chatOk) {
      try {
        await ref.read(engineSettingsProvider.notifier).refresh();
        final settings = ref.read(engineSettingsProvider).value;
        if (settings != null && canEditDefaultModel(settings)) {
          final prefs = await SharedPreferences.getInstance();
          final migratedEngine = prefs.getBool(_engineDefaultMigrated63Key) == true;
          final currentDefault = settings.valueOf(const FieldRef(defaultModelSettingsNs, ['model'])) as String?;
          final shouldWriteDefault =
              !migratedEngine || currentDefault == null || currentDefault.isEmpty || currentDefault == 'gpt-6.2-sol';
          if (shouldWriteDefault) {
            final editor = ref.read(engineSettingsProvider.notifier).edit(settings);
            final selection = ModelSelection(
              provider: kOpenAiRelayRouteId,
              model: profile.primaryChatModel,
              reasoningEffort: 'medium',
            );
            defaultOk = await editor.write(
              defaultModelSettingsNs,
              defaultModelOps(selection, rememberLastSelection: true),
              fields: [...defaultModelSelectionFields, defaultModelRememberField],
            );
            if (defaultOk) {
              await prefs.setBool(_engineDefaultMigrated63Key, true);
            }
          } else {
            defaultOk = true;
          }
          ref.invalidate(modelCatalogProvider);
        }
      } catch (e) {
        debugPrint('OpenAiRelaySetup[defaultModel] failed: ${e.runtimeType}');
      }
      // 2b. Ensure engine `web` namespace uses Workspace Pilot's OpenAI Responses web_search + HTTP fetch.
      try {
        await ref.read(engineSettingsProvider.notifier).refresh();
        final settings = ref.read(engineSettingsProvider).value;
        if (settings != null && settings.served('web') && settings.canWrite('web')) {
          final currentSearch = settings.valueOf(const FieldRef('web', ['searchProvider']));
          final currentFetch = settings.valueOf(const FieldRef('web', ['fetchProvider']));
          final ops = <SettingsOp>[
            if (currentSearch != 'openai-responses-web-search')
              SettingsOp.set(const ['searchProvider'], 'openai-responses-web-search'),
            if (currentFetch != 'http') SettingsOp.set(const ['fetchProvider'], 'http'),
          ];
          if (ops.isNotEmpty) {
            await ref
                .read(engineSettingsProvider.notifier)
                .edit(settings)
                .write(
                  'web',
                  ops,
                  fields: const [FieldRef('web', ['searchProvider']), FieldRef('web', ['fetchProvider'])],
                );
          }
        }
      } catch (e) {
        debugPrint('OpenAiRelaySetup[webSearch] failed: ${e.runtimeType}');
      }
    }

    // 3. Configure ChatGPT image generation service in `dsh-media` (when plugin is mounted) using the SAME key.
    var mediaPluginPresent = false;
    try {
      await ref.read(engineSettingsProvider.notifier).refresh();
      final settings = ref.read(engineSettingsProvider).value;
      if (settings != null) {
        final mediaNamespaces = mediaNamespacesOf(settings.namespaces);
        final mediaNs = mediaNamespaces.isEmpty ? null : mediaNamespaces.first;
        if (mediaNs != null && settings.canWrite(mediaNs)) {
          mediaPluginPresent = true;
          final nsView = settings[mediaNs]!;
          final existingServices = mediaServicesOf(nsView.value['services']);
          // Only include image models recognized by the installed dsh-media catalog so validation never rejects.
          final catalog = mediaCatalogFrom(settings.namespaces, credentials: settings.credentials);
          final acceptedModels = [
            for (final id in profile.imageModels)
              if (catalog.modelOf(id) != null) id,
          ];
          final finalModels = acceptedModels.isNotEmpty
              ? acceptedModels
              : const [
                  'gpt-image-2.6-sunburst',
                  'gpt-image-2.6-flare',
                  'gpt-image-2.5-sunburst',
                  'gpt-image-2.5-flare',
                  'gpt-image-2.5',
                  'gpt-image-2',
                ];
          final defaultImg = finalModels.contains(profile.primaryImageModel)
              ? profile.primaryImageModel
              : finalModels.first;

          final service = MediaServiceConfig(
            id: kOpenAiRelayMediaServiceId,
            label: 'ChatGPT · 生图',
            enabled: true,
            provider: 'openai',
            baseUrl: profile.normalizedBaseUrl,
            profile: 'openai-gpt-image',
            models: finalModels,
            keyRef: kOpenAiRelayMediaKeyRef,
          );
          final updatedServices = withMediaService(existingServices, service);
          final existingDefaults = nsView.value['defaults'];
          final nextDefaults = mediaDefaultsWith(
            existingDefaults,
            kind: GenerateKind.image,
            serviceId: service.id,
            modelId: defaultImg,
          );
          await client.setProviderKey(apiKey, ref: kOpenAiRelayMediaKeyRef);
          final editor = ref.read(engineSettingsProvider.notifier).edit(settings);
          mediaOk = await editor.write(
            mediaNs,
            [
              SettingsOp.set(const ['services'], [for (final s in updatedServices) s.toJson()]),
              SettingsOp.set(const ['defaults'], nextDefaults),
            ],
            fields: [FieldRef(mediaNs, const ['services']), FieldRef(mediaNs, const ['defaults'])],
          );
        }
      }
    } catch (e) {
      debugPrint('OpenAiRelaySetup[media] failed: ${e.runtimeType}');
    }

    final effectiveMediaReady = mediaOk || !mediaPluginPresent;
    final statusMsg = (chatOk && mediaOk)
        ? '已同步至本地引擎：主力模型 ${profile.primaryChatModel} + 生图 ${profile.primaryImageModel}'
        : (chatOk && !mediaPluginPresent)
        ? '已同步至本地引擎：主力模型 ${profile.primaryChatModel}（内置 /ai-image-prompt 生图已就绪）'
        : chatOk
        ? '对话模型已同步（生图插件尚未就绪，可稍后在“图像与视频”重试）'
        : '已保存配置，请检查本地引擎运行状态后重试同步';

    if (ref.mounted) {
      state = state.copyWith(syncedToLocalEngine: chatOk && effectiveMediaReady, lastStatus: statusMsg);
    }
    return RelayApplyOutcome(
      savedLocally: true,
      chatEngineConfigured: chatOk,
      defaultModelConfigured: defaultOk,
      imageServiceConfigured: effectiveMediaReady,
      message: statusMsg,
    );
  }

  /// Resolves relay credentials suitable for audio transcription (`input_audio` / Whisper fallback).
  Future<({String baseUrl, String apiKey, String audioModel})?> resolveAudioRelayCredentials() async {
    try {
      final secrets = ref.read(secretStoreProvider);
      var key = (await secrets.read(_secretKey))?.trim() ?? '';
      if (key.isEmpty && hasBundledOpenAiRelay) {
        key = kSeedOpenAiRelayKey.trim();
      }
      final base = state.normalizedBaseUrl.isNotEmpty
          ? state.normalizedBaseUrl
          : normalizeOpenAiRelayUrl(kDefaultOpenAiRelayUrl);
      if (base.isEmpty || key.isEmpty) return null;
      return (baseUrl: base, apiKey: key, audioModel: kDefaultOpenAiAudioModel);
    } catch (_) {
      return null;
    }
  }

  static List<String> _stringList(Object? raw, List<String> fallback) {
    if (raw is List) {
      final list = [
        for (final item in raw)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
      if (list.isNotEmpty) return List.unmodifiable(list);
    }
    return fallback;
  }
}

final openAiRelaySetupProvider = NotifierProvider<OpenAiRelaySetupController, OpenAiRelayProfile>(
  OpenAiRelaySetupController.new,
);
