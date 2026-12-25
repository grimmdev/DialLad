import 'dart:io';
import 'dart:typed_data';

/// Lightweight 8 kHz, 16-bit signed mono `.wav` writer for call recordings.
class WavRecorder {
  final BytesBuilder _pcmBytes = BytesBuilder(copy: false);
  String? _outputPath;
  bool _recording = false;

  bool get isRecording => _recording;
  String? get outputPath => _outputPath;

  void start(String filePath) {
    _pcmBytes.clear();
    _outputPath = filePath;
    _recording = true;
  }

  void addSamples(Int16List samples) {
    if (!_recording || samples.isEmpty) return;
    _pcmBytes.add(
      samples.buffer.asUint8List(samples.offsetInBytes, samples.length * 2),
    );
  }

  /// Writes the RIFF/WAVE file to disk and returns the saved path.
  Future<String?> stop() async {
    if (!_recording) return null;
    _recording = false;
    final path = _outputPath;
    _outputPath = null;
    if (path == null) return null;

    final pcm = _pcmBytes.takeBytes();
    final header = ByteData(44);
    void writeAscii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        header.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    const sampleRate = 8000;
    const channels = 1;
    const bitsPerSample = 16;
    final byteRate = sampleRate * channels * (bitsPerSample ~/ 8);
    final blockAlign = channels * (bitsPerSample ~/ 8);

    writeAscii(0, 'RIFF');
    header.setUint32(4, 36 + pcm.length, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little); // PCM chunk size
    header.setUint16(20, 1, Endian.little); // audio format = PCM
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);
    writeAscii(36, 'data');
    header.setUint32(40, pcm.length, Endian.little);

    final file = File(path);
    await file.parent.create(recursive: true);
    final sink = file.openWrite();
    sink.add(header.buffer.asUint8List());
    sink.add(pcm);
    await sink.close();
    return path;
  }
}
