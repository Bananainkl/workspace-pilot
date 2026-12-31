import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Description of an external display (e.g. USB-C DP Alt Mode on Xiaomi Pad 8 Pro).
@immutable
class ExternalDisplayInfo {
  const ExternalDisplayInfo({
    required this.displayId,
    required this.name,
    required this.widthPx,
    required this.heightPx,
    required this.refreshRate,
  });

  final int displayId;
  final String name;
  final int widthPx;
  final int heightPx;
  final double refreshRate;

  factory ExternalDisplayInfo.fromMap(Map<Object?, Object?> map) => ExternalDisplayInfo(
    displayId: (map['displayId'] as num?)?.toInt() ?? 0,
    name: (map['name'] as String?) ?? 'External',
    widthPx: (map['widthPx'] as num?)?.toInt() ?? 0,
    heightPx: (map['heightPx'] as num?)?.toInt() ?? 0,
    refreshRate: (map['refreshRate'] as num?)?.toDouble() ?? 60.0,
  );

  @override
  bool operator ==(Object other) =>
      other is ExternalDisplayInfo &&
      other.displayId == displayId &&
      other.name == name &&
      other.widthPx == widthPx &&
      other.heightPx == heightPx &&
      other.refreshRate == refreshRate;

  @override
  int get hashCode => Object.hash(displayId, name, widthPx, heightPx, refreshRate);
}

/// Hardware, windowing, and peripheral snapshot for Xiaomi Pad 8 Pro & large-screen devices.
@immutable
class TabletCapabilities {
  const TabletCapabilities({
    this.manufacturer = '',
    this.model = '',
    this.device = '',
    this.sdkInt = 0,
    this.isHyperOs = false,
    this.isXiaomiPad8Pro = false,
    this.isThreeByTwo = false,
    this.aspectRatio = 1.5,
    this.inMultiWindow = false,
    this.inWorkstationFreeform = false,
    this.activeDisplayId = 0,
    this.currentRefreshRate = 60.0,
    this.maxRefreshRate = 60.0,
    this.externalDisplays = const [],
    this.hasHardwareKeyboard = false,
    this.hasTrackpadOrMouse = false,
    this.hasStylus = false,
    this.totalRamGb = 8,
    this.recommendedLocalEngineConcurrency = 1,
  });

  final String manufacturer;
  final String model;
  final String device;
  final int sdkInt;
  final bool isHyperOs;
  final bool isXiaomiPad8Pro;
  final bool isThreeByTwo;
  final double aspectRatio;
  final bool inMultiWindow;
  final bool inWorkstationFreeform;
  final int activeDisplayId;
  final double currentRefreshRate;
  final double maxRefreshRate;
  final List<ExternalDisplayInfo> externalDisplays;
  final bool hasHardwareKeyboard;
  final bool hasTrackpadOrMouse;
  final bool hasStylus;
  final int totalRamGb;
  final int recommendedLocalEngineConcurrency;

  bool get hasExternalDisplay => externalDisplays.isNotEmpty;
  bool get hasDesktopPeripherals => hasHardwareKeyboard || hasTrackpadOrMouse;

  factory TabletCapabilities.fromMap(Map<Object?, Object?> map) {
    final rawDisplays = map['externalDisplays'];
    final displays = <ExternalDisplayInfo>[];
    if (rawDisplays is List) {
      for (final item in rawDisplays) {
        if (item is Map<Object?, Object?>) {
          displays.add(ExternalDisplayInfo.fromMap(item));
        }
      }
    }
    return TabletCapabilities(
      manufacturer: (map['manufacturer'] as String?) ?? '',
      model: (map['model'] as String?) ?? '',
      device: (map['device'] as String?) ?? '',
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      isHyperOs: map['isHyperOs'] == true,
      isXiaomiPad8Pro: map['isXiaomiPad8Pro'] == true,
      isThreeByTwo: map['isThreeByTwo'] == true,
      aspectRatio: (map['aspectRatio'] as num?)?.toDouble() ?? 1.5,
      inMultiWindow: map['inMultiWindow'] == true,
      inWorkstationFreeform: map['inWorkstationFreeform'] == true,
      activeDisplayId: (map['activeDisplayId'] as num?)?.toInt() ?? 0,
      currentRefreshRate: (map['currentRefreshRate'] as num?)?.toDouble() ?? 60.0,
      maxRefreshRate: (map['maxRefreshRate'] as num?)?.toDouble() ?? 60.0,
      externalDisplays: List.unmodifiable(displays),
      hasHardwareKeyboard: map['hasHardwareKeyboard'] == true,
      hasTrackpadOrMouse: map['hasTrackpadOrMouse'] == true,
      hasStylus: map['hasStylus'] == true,
      totalRamGb: (map['totalRamGb'] as num?)?.toInt() ?? 8,
      recommendedLocalEngineConcurrency: (map['recommendedLocalEngineConcurrency'] as num?)?.toInt() ?? 1,
    );
  }
}

/// Staged file dropped into Workspace Pilot from another window or Xiaomi HyperConnect.
@immutable
class DroppedFile {
  const DroppedFile({
    required this.path,
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
  });

  final String path;
  final String name;
  final String mimeType;
  final int sizeBytes;

  bool get isImage => mimeType.startsWith('image/');

  factory DroppedFile.fromMap(Map<Object?, Object?> map) => DroppedFile(
    path: (map['path'] as String?) ?? '',
    name: (map['name'] as String?) ?? 'file',
    mimeType: (map['mimeType'] as String?) ?? 'application/octet-stream',
    sizeBytes: (map['sizeBytes'] as num?)?.toInt() ?? 0,
  );
}

enum DragDropEventKind { started, entered, location, exited, drop, ended }

@immutable
class CrossWindowDragEvent {
  const CrossWindowDragEvent({
    required this.kind,
    this.x,
    this.y,
    this.files = const [],
    this.texts = const [],
    this.accepted = false,
  });

  final DragDropEventKind kind;
  final double? x;
  final double? y;
  final List<DroppedFile> files;
  final List<String> texts;
  final bool accepted;

  static CrossWindowDragEvent? fromMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final kind = switch (raw['type']) {
      'started' => DragDropEventKind.started,
      'entered' => DragDropEventKind.entered,
      'location' => DragDropEventKind.location,
      'exited' => DragDropEventKind.exited,
      'drop' => DragDropEventKind.drop,
      'ended' => DragDropEventKind.ended,
      _ => null,
    };
    if (kind == null) return null;
    final files = <DroppedFile>[];
    if (raw['files'] is List) {
      for (final f in raw['files'] as List) {
        if (f is Map<Object?, Object?>) {
          final parsed = DroppedFile.fromMap(f);
          if (parsed.path.isNotEmpty) files.add(parsed);
        }
      }
    }
    final texts = <String>[];
    if (raw['texts'] is List) {
      for (final t in raw['texts'] as List) {
        if (t is String && t.isNotEmpty) texts.add(t);
      }
    }
    return CrossWindowDragEvent(
      kind: kind,
      x: (raw['x'] as num?)?.toDouble(),
      y: (raw['y'] as num?)?.toDouble(),
      files: List.unmodifiable(files),
      texts: List.unmodifiable(texts),
      accepted: raw['result'] == true,
    );
  }
}

/// Platform channel wrapper for `dsh/tablet` and `dsh/drag_drop/events`.
class TabletChannel {
  const TabletChannel();

  static const _method = MethodChannel('workspace_pilot/tablet');
  static const _events = EventChannel('workspace_pilot/tablet/events');
  static const _dragEvents = EventChannel('workspace_pilot/drag_drop/events');

  Future<TabletCapabilities> query() async {
    if (!Platform.isAndroid && !Platform.isIOS) return const TabletCapabilities();
    try {
      final raw = await _method.invokeMapMethod<Object?, Object?>('getCapabilities');
      if (raw == null) return const TabletCapabilities();
      return TabletCapabilities.fromMap(raw);
    } on MissingPluginException {
      return const TabletCapabilities();
    } on PlatformException {
      return const TabletCapabilities();
    }
  }

  Stream<TabletCapabilities> watchCapabilities() {
    if (!Platform.isAndroid && !Platform.isIOS) return const Stream.empty();
    return _events
        .receiveBroadcastStream()
        .where((e) => e is Map<Object?, Object?>)
        .map((e) => TabletCapabilities.fromMap(e as Map<Object?, Object?>))
        .handleError((_) {});
  }

  Stream<CrossWindowDragEvent> watchDragDrop() {
    if (!Platform.isAndroid) return const Stream.empty();
    return _dragEvents
        .receiveBroadcastStream()
        .map(CrossWindowDragEvent.fromMap)
        .where((e) => e != null)
        .cast<CrossWindowDragEvent>()
        .handleError((_) {});
  }
}

final tabletChannelProvider = Provider<TabletChannel>((ref) => const TabletChannel());

class TabletCapabilitiesController extends Notifier<TabletCapabilities> {
  StreamSubscription<TabletCapabilities>? _sub;

  @override
  TabletCapabilities build() {
    final channel = ref.watch(tabletChannelProvider);
    unawaited(
      channel.query().then((caps) {
        if (ref.mounted) state = caps;
      }),
    );
    _sub = channel.watchCapabilities().listen((caps) {
      if (ref.mounted) state = caps;
    });
    ref.onDispose(() => unawaited(_sub?.cancel()));
    return const TabletCapabilities();
  }
}

final tabletCapabilitiesProvider = NotifierProvider<TabletCapabilitiesController, TabletCapabilities>(
  TabletCapabilitiesController.new,
);

final crossWindowDragProvider = StreamProvider<CrossWindowDragEvent>((ref) {
  return ref.watch(tabletChannelProvider).watchDragDrop();
});
