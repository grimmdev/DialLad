import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'audio_io.dart';
import 'windows_audio_io.dart';

enum ToneProfile {
  softChime('Soft Chime'),
  warmPulse('Warm Pulse'),
  classicBell('Classic Bell'),
  minimalPing('Minimal Ping'),
  silent('Silent');

  const ToneProfile(this.label);
  final String label;
}

class _Note {
  const _Note(this.freqHz, this.startMs, this.durationMs, {this.gain = 0.24});
  final double freqHz;
  final int startMs;
  final int durationMs;
  final double gain;
}

/// Pure-Dart 8 kHz mono 16-bit PCM musical ringtone generator with smooth
/// attack/release envelopes (no harsh square/flat beeps).
class ToneGenerator {
  ToneGenerator({AudioIO? audioIO}) : _audioIO = audioIO ?? createPlatformAudioIO();

  static const int sampleRate = 8000;
  static final Map<ToneProfile, Int16List> _cache = {};
  final AudioIO? _audioIO;
  Timer? _timer;
  bool _playing = false;
  bool _audioReady = false;

  /// Legacy helper kept for simple dual-tone synthesis.
  static Int16List synthesize({
    required List<double> frequenciesHz,
    required int durationMs,
    double amplitude = 0.20,
  }) {
    final count = (sampleRate * durationMs) ~/ 1000;
    final out = Int16List(count);
    if (frequenciesHz.isEmpty || amplitude <= 0) return out;
    final scale = (32767 * amplitude) / frequenciesHz.length;
    for (var i = 0; i < count; i++) {
      final t = i / sampleRate;
      final env = _envelope(i, count);
      var sum = 0.0;
      for (final f in frequenciesHz) {
        sum += sin(2 * pi * f * t);
      }
      out[i] = (sum * scale * env).round().clamp(-32768, 32767);
    }
    return out;
  }

  static double _envelope(int i, int total) {
    final attack = (sampleRate * 0.015).round().clamp(1, total);
    final release = (sampleRate * 0.14).round().clamp(1, total);
    var env = 1.0;
    if (i < attack) {
      env = i / attack;
    } else if (i > total - release) {
      env = (total - i) / release;
    }
    // Exponential soft tail feels warmer than linear decay.
    return env * env;
  }

  static Int16List _renderSequence(List<_Note> notes, int totalMs) {
    final count = (sampleRate * totalMs) ~/ 1000;
    final mix = Float64List(count);
    for (final note in notes) {
      final start = (sampleRate * note.startMs) ~/ 1000;
      final len = (sampleRate * note.durationMs) ~/ 1000;
      final end = min(count, start + len);
      for (var i = start; i < end; i++) {
        final local = i - start;
        final t = local / sampleRate;
        final env = _envelope(local, len);
        // Fundamental + gentle 2nd harmonic warmth.
        final wave = 0.80 * sin(2 * pi * note.freqHz * t) +
            0.20 * sin(2 * pi * note.freqHz * 2 * t);
        mix[i] += wave * note.gain * env;
      }
    }
    final out = Int16List(count);
    for (var i = 0; i < count; i++) {
      out[i] = (mix[i] * 32767).round().clamp(-32768, 32767);
    }
    return out;
  }

  static Int16List renderProfile(ToneProfile profile) => switch (profile) {
        ToneProfile.softChime => _renderSequence(const [
            _Note(523.25, 0, 320, gain: 0.22), // C5
            _Note(659.25, 130, 360, gain: 0.20), // E5
            _Note(783.99, 260, 420, gain: 0.18), // G5
            _Note(1046.50, 390, 520, gain: 0.16), // C6
          ], 960),
        ToneProfile.warmPulse => _renderSequence(const [
            _Note(349.23, 0, 480, gain: 0.18), // F4
            _Note(440.00, 0, 480, gain: 0.15), // A4
            _Note(523.25, 0, 480, gain: 0.14), // C5
            _Note(392.00, 520, 480, gain: 0.16), // G4
            _Note(493.88, 520, 480, gain: 0.14), // B4
            _Note(587.33, 520, 480, gain: 0.12), // D5
          ], 1020),
        ToneProfile.classicBell => _renderSequence(const [
            _Note(440.0, 0, 260, gain: 0.14),
            _Note(480.0, 0, 260, gain: 0.14),
            _Note(440.0, 320, 260, gain: 0.14),
            _Note(480.0, 320, 260, gain: 0.14),
          ], 650),
        ToneProfile.minimalPing => _renderSequence(const [
            _Note(783.99, 0, 460, gain: 0.22), // G5 soft drop
          ], 500),
        ToneProfile.silent => Int16List(0),
      };

  /// Returns cached PCM samples for [profile] (synthesized once on first use).
  static Int16List getCachedProfile(ToneProfile profile) =>
      _cache.putIfAbsent(profile, () => renderProfile(profile));

  /// Plays a smooth, lag-free preview of [profile] using cached PCM buffers
  /// and speaker-only output (skips microphone initialization).
  Future<void> preview(ToneProfile profile, {double volume = 1.0}) async {
    _playing = false;
    _timer?.cancel();
    _timer = null;

    final audio = _audioIO;
    if (audio == null || profile == ToneProfile.silent) return;
    final rawPcm = getCachedProfile(profile);
    if (rawPcm.isEmpty) return;
    final v = volume.clamp(0.0, 1.0);
    if (v <= 0.0) return;
    final pcm = (v - 1.0).abs() < 0.01
        ? rawPcm
        : Int16List.fromList([
            for (final s in rawPcm) (s * v).round().clamp(-32768, 32767),
          ]);

    if (!_audioReady) {
      await audio.start((_) {}, captureMic: false);
      _audioReady = true;
    }

    const frameSamples = 160; // 20 ms
    var offset = 0;
    _playing = true;
    _timer = Timer.periodic(const Duration(milliseconds: 20), (t) {
      if (!_playing || offset >= pcm.length) {
        t.cancel();
        _playing = false;
        return;
      }
      final end = min(offset + frameSamples, pcm.length);
      final chunk = Int16List.sublistView(pcm, offset, end);
      audio.playSamples(chunk);
      offset = end;
    });
  }

  Future<void> stop() async {
    _playing = false;
    _timer?.cancel();
    _timer = null;
    if (_audioReady) {
      _audioReady = false;
      await _audioIO?.stop();
    }
  }
}
