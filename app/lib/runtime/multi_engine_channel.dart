import 'dart:io' show Platform;

import 'package:workspace_pilot_agent_core/workspace_pilot_agent_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

@immutable
class LocalEnginePackStatus {
  const LocalEnginePackStatus({
    required this.engine,
    required this.installed,
    required this.running,
    required this.defaultPort,
    this.packPath = '',
  });

  final EngineKind engine;
  final bool installed;
  final bool running;
  final int defaultPort;
  final String packPath;

  factory LocalEnginePackStatus.fromMap(Map<Object?, Object?> m) => LocalEnginePackStatus(
    engine: EngineKind.parse(m['id'] as String?),
    installed: m['installed'] == true,
    running: m['running'] == true,
    defaultPort: (m['defaultPort'] as num?)?.toInt() ?? 3080,
    packPath: (m['packPath'] as String?) ?? '',
  );
}

@immutable
class LocalEngineInventory {
  const LocalEngineInventory({
    this.totalRamGb = 8,
    this.concurrencyLimit = 1,
    this.engines = const [],
  });

  final int totalRamGb;
  final int concurrencyLimit;
  final List<LocalEnginePackStatus> engines;

  LocalEnginePackStatus? statusOf(EngineKind kind) {
    for (final e in engines) {
      if (e.engine == kind) return e;
    }
    return null;
  }

  factory LocalEngineInventory.fromMap(Map<Object?, Object?> m) {
    final list = <LocalEnginePackStatus>[];
    if (m['engines'] is List) {
      for (final item in m['engines'] as List) {
        if (item is Map<Object?, Object?>) {
          list.add(LocalEnginePackStatus.fromMap(item));
        }
      }
    }
    return LocalEngineInventory(
      totalRamGb: (m['totalRamGb'] as num?)?.toInt() ?? 8,
      concurrencyLimit: (m['concurrencyLimit'] as num?)?.toInt() ?? 1,
      engines: List.unmodifiable(list),
    );
  }
}

class MultiEngineChannel {
  const MultiEngineChannel();

  static const _channel = MethodChannel('workspace_pilot/engines');

  Future<LocalEngineInventory> inventory() async {
    if (!Platform.isAndroid) return const LocalEngineInventory();
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('inventory');
      if (raw == null) return const LocalEngineInventory();
      return LocalEngineInventory.fromMap(raw);
    } on MissingPluginException {
      return const LocalEngineInventory();
    } on PlatformException {
      return const LocalEngineInventory();
    }
  }

  Future<({bool ok, String? endpoint, String? error})> startEngine(EngineKind engine, {int? port}) async {
    if (!Platform.isAndroid) return (ok: false, endpoint: null, error: 'android_only');
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('startEngine', {
        'engine': engine.name,
        'port': ?port,
      });
      if (raw == null) return (ok: false, endpoint: null, error: 'no_response');
      return (
        ok: raw['ok'] == true,
        endpoint: raw['endpoint'] as String?,
        error: raw['error'] as String?,
      );
    } on MissingPluginException {
      return (ok: false, endpoint: null, error: 'plugin_missing');
    } on PlatformException catch (e) {
      return (ok: false, endpoint: null, error: e.message ?? 'platform_error');
    }
  }

  Future<bool> stopEngine(EngineKind engine) async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _channel.invokeMethod<bool>('stopEngine', {'engine': engine.name})) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

final multiEngineChannelProvider = Provider<MultiEngineChannel>((ref) => const MultiEngineChannel());
