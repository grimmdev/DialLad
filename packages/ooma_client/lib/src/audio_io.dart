import 'dart:typed_data';

/// Platform-agnostic 8 kHz, 16-bit signed little-endian mono PCM audio IO.
///
/// Implementations:
/// - `WindowsAudioIO` (`winmm.dll` via `dart:ffi`) for Windows desktop.
/// - Future backends: CoreAudio/AVAudioEngine (macOS/iOS), Pulse/ALSA (Linux),
///   AudioRecord/AudioTrack (Android).
abstract interface class AudioIO {
  Future<void> start(
    void Function(Int16List pcmSamples) onMicSamples, {
    bool captureMic = true,
  });
  void playSamples(Int16List pcmSamples);
  void setMuted(bool muted);
  Future<void> stop();
}
