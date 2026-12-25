import 'dart:io';
import 'dart:typed_data';

import 'package:ooma_client/ooma_client.dart';
import 'package:test/test.dart';

void main() {
  test('ToneGenerator renders non-empty PCM for audible profiles and empty for silent', () {
    for (final profile in ToneProfile.values) {
      final pcm = ToneGenerator.getCachedProfile(profile);
      if (profile == ToneProfile.silent) {
        expect(pcm, isEmpty);
      } else {
        expect(pcm, isNotEmpty);
      }
    }
  });

  test('WavRecorder writes a valid 44-byte RIFF/WAVE header', () async {
    final tmpDir = await Directory.systemTemp.createTemp('diallad_wav_test');
    final wavPath = '${tmpDir.path}${Platform.pathSeparator}test.wav';
    try {
      final recorder = WavRecorder()..start(wavPath);
      recorder.addSamples(Int16List.fromList([0, 1000, -1000, 2000]));
      final saved = await recorder.stop();
      expect(saved, wavPath);

      final bytes = await File(wavPath).readAsBytes();
      expect(bytes.length, 44 + 8);
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(bytes.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(bytes.sublist(12, 16)), 'fmt ');
      expect(String.fromCharCodes(bytes.sublist(36, 40)), 'data');
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });
}
