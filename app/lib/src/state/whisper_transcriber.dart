import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;

/// Runs local `whisper.cpp` CLI inference on a downloaded voicemail audio file.
///
/// Requires:
/// - `ggml-tiny.en.bin` downloaded by `WhisperModelManager`
/// - `whisper-cli` (or `whisper` / `main`) in `<app_dir>/bin/` or on `PATH`
/// - `ffmpeg` on `PATH` (to convert MP3 voicemails to 16 kHz mono WAV)
class WhisperTranscriber {
  static Future<String?> _findExecutable(List<String> names) async {
    if (kIsWeb) return null;

    final appBinDir = _appBinDir();
    if (appBinDir != null) {
      for (final name in names) {
        final candidate = File('$appBinDir${Platform.pathSeparator}$name');
        if (await candidate.exists()) return candidate.path;
      }
    }

    final locator = Platform.isWindows ? 'where' : 'which';
    for (final name in names) {
      try {
        final res = await Process.run(locator, [name]);
        if (res.exitCode == 0) {
          final first = res.stdout.toString().split(RegExp(r'\r?\n')).first.trim();
          if (first.isNotEmpty) return first;
        }
      } catch (_) {}
    }
    return null;
  }

  static String? _appBinDir() {
    if (kIsWeb) return null;
    final base = Platform.isWindows
        ? Platform.environment['APPDATA']
        : Platform.environment['HOME'];
    if (base == null || base.isEmpty) return null;
    return Platform.isWindows
        ? '$base\\DialLad\\bin'
        : '$base/.config/diallad/bin';
  }

  static Future<({String? text, String? error})> transcribeFile({
    required String audioPath,
    required String modelPath,
  }) async {
    if (kIsWeb || Platform.isAndroid) {
      return (
        text: null,
        error: 'On-device transcription runner is currently desktop-only (Windows/Linux).',
      );
    }

    final whisperExe = await _findExecutable(
      Platform.isWindows
          ? const ['whisper-cli.exe', 'main.exe', 'whisper.exe']
          : const ['whisper-cli', 'whisper', 'main'],
    );
    if (whisperExe == null) {
      return (
        text: null,
        error: 'Whisper binary not found. Place whisper-cli in ${_appBinDir() ?? "bin/"} or on PATH.',
      );
    }

    try {
      // Modern whisper.cpp (b5907+) natively decodes flac, mp3, ogg, and wav.
      final res = await Process.run(whisperExe, [
        '-m',
        modelPath,
        '-f',
        audioPath,
        '-nt',
        '-np',
      ]);
      if (res.exitCode != 0) {
        final err = res.stderr.toString().trim();
        return (
          text: null,
          error: err.isEmpty ? 'Whisper exited with code ${res.exitCode}' : err,
        );
      }
      final lines = res.stdout
          .toString()
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      final text = lines.join(' ').trim();
      return (
        text: text.isEmpty ? '(No speech detected)' : text,
        error: null,
      );
    } catch (e) {
      return (text: null, error: 'Transcription failed: $e');
    }
  }
}
