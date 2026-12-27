import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:ooma_client/ooma_client.dart';

/// Android `AudioTrack` + `AudioRecord` two-way audio bridge via `MethodChannel`.
class AndroidAudioIO implements AudioIO {
  static const _channel = MethodChannel('io.loperlabs.diallad/audio');
  bool _started = false;
  bool _muted = false;
  void Function(Int16List pcmSamples)? _onMic;

  @override
  Future<void> start(
    void Function(Int16List pcmSamples) onMicSamples, {
    bool captureMic = true,
  }) async {
    _onMic = onMicSamples;
    if (captureMic) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'mic' && _started && !_muted) {
          final bytes = call.arguments;
          if (bytes is Uint8List && bytes.length >= 2) {
            final aligned = Uint8List.fromList(bytes);
            _onMic?.call(aligned.buffer.asInt16List());
          }
        }
      });
    }
    await _channel.invokeMethod<void>('start', {'captureMic': captureMic});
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
  void setMuted(bool muted) {
    _muted = muted;
  }

  static Future<void> setSpeakerphone(bool enabled) =>
      _channel.invokeMethod<void>('setSpeakerphone', {'enabled': enabled});

  static Future<void> playFile(String path) =>
      _channel.invokeMethod<void>('playFile', {'path': path});

  static Future<void> stopFile() => _channel.invokeMethod<void>('stopFile');

  static Future<void> seekFile(int ms) =>
      _channel.invokeMethod<void>('seekFile', {'ms': ms});

  static Future<({int positionMs, int durationMs})> getFilePosition() async {
    final map = await _channel.invokeMapMethod<dynamic, dynamic>('getFilePosition');
    return (
      positionMs: (map?['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (map?['durationMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<void> stop() async {
    _started = false;
    _onMic = null;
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
