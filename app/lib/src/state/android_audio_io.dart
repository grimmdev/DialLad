import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:ooma_client/ooma_client.dart';

/// Android `AudioTrack` output bridge via `MethodChannel` (zero extra plugins).
class AndroidAudioIO implements AudioIO {
  static const _channel = MethodChannel('io.loperlabs.diallad/audio');
  bool _started = false;

  @override
  Future<void> start(
    void Function(Int16List pcmSamples) onMicSamples, {
    bool captureMic = true,
  }) async {
    await _channel.invokeMethod<void>('start');
    _started = true;
  }

  @override
  void playSamples(Int16List pcmSamples) {
    if (!_started || pcmSamples.isEmpty) return;
    final bytes = Uint8List.fromList(
      pcmSamples.buffer.asUint8List(
        pcmSamples.offsetInBytes,
        pcmSamples.length * 2,
      ),
    );
    _channel.invokeMethod<void>('play', {'pcm': bytes});
  }

  @override
  void setMuted(bool muted) {}

  @override
  Future<void> stop() async {
    _started = false;
    await _channel.invokeMethod<void>('stop');
  }
}

/// Opens Android's native system folder picker (`ACTION_OPEN_DOCUMENT_TREE`).
Future<String?> pickAndroidFolder() async {
  const picker = MethodChannel('io.loperlabs.diallad/picker');
  return picker.invokeMethod<String>('pickFolder');
}

/// Manages the Android foreground service & incoming call heads-up notification.
class AndroidBackgroundService {
  static const _channel = MethodChannel('io.loperlabs.diallad/service');

  static Future<void> start() => _channel.invokeMethod<void>('startForeground');

  static Future<void> stop() => _channel.invokeMethod<void>('stopForeground');

  static Future<void> notifyIncomingCall(String caller) =>
      _channel.invokeMethod<void>('notifyIncomingCall', {'caller': caller});
}

class AndroidPermissionStatus {
  const AndroidPermissionStatus({
    required this.microphone,
    required this.notifications,
    required this.batteryUnrestricted,
  });

  final bool microphone;
  final bool notifications;
  final bool batteryUnrestricted;

  bool get allCoreGranted => microphone && notifications;

  factory AndroidPermissionStatus.fromMap(Map<dynamic, dynamic>? map) {
    return AndroidPermissionStatus(
      microphone: map?['microphone'] == true,
      notifications: map?['notifications'] == true,
      batteryUnrestricted: map?['batteryUnrestricted'] == true,
    );
  }
}

/// Checks and requests Android runtime permissions via `MethodChannel`.
class AndroidPermissions {
  static const _channel = MethodChannel('io.loperlabs.diallad/permissions');

  static Future<AndroidPermissionStatus> getStatus() async {
    final map = await _channel.invokeMapMethod<dynamic, dynamic>('getStatus');
    return AndroidPermissionStatus.fromMap(map);
  }

  static Future<AndroidPermissionStatus> requestMissing() async {
    final map =
        await _channel.invokeMapMethod<dynamic, dynamic>('requestMissing');
    return AndroidPermissionStatus.fromMap(map);
  }

  static Future<void> requestBatteryUnrestricted() =>
      _channel.invokeMethod<void>('requestBatteryUnrestricted');
}
