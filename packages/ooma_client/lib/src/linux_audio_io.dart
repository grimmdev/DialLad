import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'audio_io.dart';

/// Zero-dependency Linux desktop `AudioIO` using PulseAudio/PipeWire
/// (`parec` / `pacat`) with ALSA fallback (`arecord` / `aplay`) at 8 kHz mono `s16le`.
class LinuxAudioIO implements AudioIO {
  static const int _frameBytes = 320; // 20 ms at 8 kHz mono 16-bit PCM

  Process? _captureProc;
  Process? _playbackProc;
  StreamSubscription<List<int>>? _captureSub;
  final List<int> _micBuf = [];
  bool _running = false;
  bool _muted = false;

  Future<Process?> _startFirst(List<List<String>> candidates) async {
    for (final cmd in candidates) {
      try {
        return await Process.start(cmd.first, cmd.sublist(1));
      } catch (_) {}
    }
    return null;
  }

  @override
  Future<void> start(
    void Function(Int16List pcmSamples) onMicSamples, {
    bool captureMic = true,
  }) async {
    await stop();
    _running = true;
    _micBuf.clear();

    _playbackProc = await _startFirst(const [
      ['pacat', '--playback', '--format=s16le', '--rate=8000', '--channels=1', '--latency-msec=40'],
      ['aplay', '-q', '-f', 'S16_LE', '-r', '8000', '-c', '1', '-t', 'raw'],
    ]);

    if (captureMic) {
      _captureProc = await _startFirst(const [
        ['parec', '--format=s16le', '--rate=8000', '--channels=1', '--latency-msec=40'],
        ['arecord', '-q', '-f', 'S16_LE', '-r', '8000', '-c', '1', '-t', 'raw'],
      ]);
      _captureSub = _captureProc?.stdout.listen((chunk) {
        if (!_running || _muted) return;
        _micBuf.addAll(chunk);
        while (_micBuf.length >= _frameBytes) {
          final frame = Uint8List.fromList(_micBuf.sublist(0, _frameBytes));
          _micBuf.removeRange(0, _frameBytes);
          onMicSamples(frame.buffer.asInt16List());
        }
      });
    }
  }

  @override
  void playSamples(Int16List pcmSamples) {
    final proc = _playbackProc;
    if (!_running || proc == null || pcmSamples.isEmpty) return;
    final bytes = pcmSamples.buffer.asUint8List(
      pcmSamples.offsetInBytes,
      pcmSamples.length * 2,
    );
    try {
      proc.stdin.add(bytes);
    } catch (_) {}
  }

  @override
  void setMuted(bool muted) {
    _muted = muted;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _micBuf.clear();
    await _captureSub?.cancel();
    _captureSub = null;
    _captureProc?.kill();
    _captureProc = null;
    try {
      await _playbackProc?.stdin.close();
    } catch (_) {}
    _playbackProc?.kill();
    _playbackProc = null;
  }
}
