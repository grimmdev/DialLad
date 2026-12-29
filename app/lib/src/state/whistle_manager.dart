import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// Downloads and runs Cactus Compute's **Whistle** (`whistle.cact`, 16.9 MB)
/// with the standalone `cactus` runtime across Windows, Linux, and Android.
class WhistleManager {
  static const String modelFileName = 'whistle.cact';
  static const String cactusVersion = '4.2.2';
  static const String modelUrl =
      'https://huggingface.co/Cactus-Compute/whistle/resolve/main/whistle.cact';
  static const _storageChannel = MethodChannel('io.loperlabs.diallad/storage');

  bool _downloading = false;
  double _progress = 0.0;
  String _stage = '';
  bool _ready = false;
  String? _error;
  String? _modelPath;
  String? _binaryPath;

  bool get isDownloading => _downloading;
  double get progress => _progress;
  String get stage => _stage;
  bool get isReady => _ready;
  String? get error => _error;
  String? get modelPath => _modelPath;
  String? get binaryPath => _binaryPath;

  static bool get isSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isAndroid);

  static ({String target, String fileName}) _platformBinary() {
    if (Platform.isWindows) {
      final isArm = Platform.version.toLowerCase().contains('arm64');
      return (
        target: isArm ? 'windows-arm64' : 'windows-x86_64',
        fileName: 'cactus.exe',
      );
    }
    if (Platform.isAndroid) {
      final isArm32 = Platform.version.toLowerCase().contains('arm"') ||
          Platform.version.toLowerCase().contains('_arm');
      return (
        target: isArm32 ? 'android-armv7' : 'android-arm64',
        fileName: 'cactus',
      );
    }
    final isArm64 = Platform.version.toLowerCase().contains('arm64');
    return (
      target: isArm64 ? 'linux-arm64' : 'linux-x86_64',
      fileName: 'cactus',
    );
  }

  Future<Directory?> _resolveDir() async {
    if (!isSupported) return null;
    if (Platform.isAndroid) {
      final dir = await _storageChannel.invokeMethod<String>('getAppFilesDir');
      if (dir == null || dir.isEmpty) return null;
      return Directory('$dir${Platform.pathSeparator}whistle');
    }
    final base = Platform.isWindows
        ? Platform.environment['APPDATA']
        : Platform.environment['HOME'];
    if (base == null || base.isEmpty) return null;
    return Directory(
      Platform.isWindows
          ? '$base\\DialLad\\whistle'
          : '$base/.config/diallad/whistle',
    );
  }

  Future<void> _downloadFile({
    required String url,
    required File destination,
    required double baseProgress,
    required double weight,
    required void Function()? onChanged,
  }) async {
    final part = File('${destination.path}.part');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    IOSink? sink;
    try {
      await destination.parent.create(recursive: true);
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'DialLad/1.0');
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode} downloading ${destination.uri.pathSegments.last}');
      }
      final total = res.contentLength;
      var received = 0;
      sink = part.openWrite();
      var lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
      await for (final chunk in res) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          _progress = (baseProgress + (received / total) * weight).clamp(0.0, 1.0);
        }
        final now = DateTime.now();
        if (now.difference(lastNotify) > const Duration(milliseconds: 200)) {
          lastNotify = now;
          onChanged?.call();
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (await destination.exists()) await destination.delete();
      await part.rename(destination.path);
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  /// Ensures both `whistle.cact` (16.9 MB) and the platform `cactus` binary
  /// are downloaded locally. Safe to call on startup.
  Future<void> ensureReady({void Function()? onChanged}) async {
    if (!isSupported || _downloading) return;
    final dir = await _resolveDir();
    if (dir == null) return;

    final binInfo = _platformBinary();
    final modelFile = File('${dir.path}${Platform.pathSeparator}$modelFileName');
    final binFile = File('${dir.path}${Platform.pathSeparator}${binInfo.fileName}');
    _modelPath = modelFile.path;
    _binaryPath = binFile.path;

    final hasModel =
        await modelFile.exists() && await modelFile.length() > 5 * 1024 * 1024;
    final hasBin = await binFile.exists() && await binFile.length() > 100 * 1024;
    if (hasModel && hasBin) {
      _ready = true;
      _progress = 1.0;
      _stage = '';
      _error = null;
      onChanged?.call();
      return;
    }

    _downloading = true;
    _progress = 0.0;
    _error = null;
    onChanged?.call();

    try {
      if (!hasBin) {
        _stage = 'Downloading Cactus engine...';
        onChanged?.call();
        final binUrl =
            'https://huggingface.co/Cactus-Compute/cactus/resolve/main/releases/$cactusVersion/${binInfo.target}/${binInfo.fileName}';
        await _downloadFile(
          url: binUrl,
          destination: binFile,
          baseProgress: 0.0,
          weight: hasModel ? 1.0 : 0.3,
          onChanged: onChanged,
        );
        if (!Platform.isWindows) {
          await Process.run('chmod', ['+x', binFile.path]);
        }
      }

      if (!hasModel) {
        _stage = 'Downloading Whistle model (16.9 MB)...';
        onChanged?.call();
        await _downloadFile(
          url: modelUrl,
          destination: modelFile,
          baseProgress: hasBin ? 0.0 : 0.3,
          weight: hasBin ? 1.0 : 0.7,
          onChanged: onChanged,
        );
      }

      _ready = true;
      _progress = 1.0;
      _stage = '';
      _error = null;
    } catch (e) {
      _error = e.toString();
    } finally {
      _downloading = false;
      onChanged?.call();
    }
  }

  /// Writes 8 kHz mono 16-bit PCM samples as a standard RIFF WAVE file.
  static Future<File> writePcmWav(
    String path,
    List<int> pcmSamples, {
    int sampleRate = 8000,
  }) async {
    final dataBytes = pcmSamples.length * 2;
    final out = ByteData(44 + dataBytes);
    // RIFF header
    out.setUint8(0, 0x52); out.setUint8(1, 0x49); out.setUint8(2, 0x46); out.setUint8(3, 0x46);
    out.setUint32(4, 36 + dataBytes, Endian.little);
    out.setUint8(8, 0x57); out.setUint8(9, 0x41); out.setUint8(10, 0x56); out.setUint8(11, 0x45);
    // fmt chunk
    out.setUint8(12, 0x66); out.setUint8(13, 0x6D); out.setUint8(14, 0x74); out.setUint8(15, 0x20);
    out.setUint32(16, 16, Endian.little);
    out.setUint16(20, 1, Endian.little); // PCM
    out.setUint16(22, 1, Endian.little); // Mono
    out.setUint32(24, sampleRate, Endian.little);
    out.setUint32(28, sampleRate * 2, Endian.little);
    out.setUint16(32, 2, Endian.little);
    out.setUint16(34, 16, Endian.little);
    // data chunk
    out.setUint8(36, 0x64); out.setUint8(37, 0x61); out.setUint8(38, 0x74); out.setUint8(39, 0x61);
    out.setUint32(40, dataBytes, Endian.little);
    for (var i = 0; i < pcmSamples.length; i++) {
      out.setInt16(44 + i * 2, pcmSamples[i].clamp(-32768, 32767), Endian.little);
    }
    final file = File(path);
    await file.writeAsBytes(out.buffer.asUint8List(), flush: true);
    return file;
  }

  /// Transcribes a RIFF WAV file directly with `cactus --model whistle.cact`.
  Future<({String? text, String? error})> transcribeWav(String wavPath) async {
    final bin = _binaryPath;
    final model = _modelPath;
    if (!_ready || bin == null || model == null) {
      return (text: null, error: 'Whistle speech engine is not ready yet.');
    }
    try {
      final res = await Process.run(bin, [
        '--model',
        model,
        '--audio',
        wavPath,
        '--audio-language',
        'en',
      ]);
      if (res.exitCode != 0) {
        final err = res.stderr.toString().trim();
        return (
          text: null,
          error: err.isEmpty ? 'Cactus exited with code ${res.exitCode}' : err,
        );
      }
      final raw = res.stdout.toString().trim();
      final text = _extractText(raw);
      return (text: text, error: null);
    } catch (e) {
      return (text: null, error: 'Whistle failed: $e');
    }
  }

  /// Transcribes an audio file (WAV natively, or MP3 via `ffmpeg` when available).
  Future<({String? text, String? error})> transcribeFile(String audioPath) async {
    if (!audioPath.toLowerCase().endsWith('.mp3')) {
      return transcribeWav(audioPath);
    }
    final wavPath = '$audioPath.wav';
    final tempWav = File(wavPath);
    try {
      final ff = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
      final conv = await Process.run(ff, [
        '-y',
        '-i',
        audioPath,
        '-ar',
        '16000',
        '-ac',
        '1',
        '-c:a',
        'pcm_s16le',
        wavPath,
      ]);
      if (conv.exitCode != 0 || !await tempWav.exists()) {
        return (
          text: null,
          error: 'Install ffmpeg to convert MP3 voicemails for Whistle.',
        );
      }
      return await transcribeWav(wavPath);
    } catch (_) {
      return (
        text: null,
        error: 'ffmpeg not found (needed to convert MP3 voicemails for Whistle).',
      );
    } finally {
      try {
        if (await tempWav.exists()) await tempWav.delete();
      } catch (_) {}
    }
  }

  static String _extractText(String raw) {
    if (raw.isEmpty) return '';
    // Cactus prints JSON (`{"text":"..."}`) or plain text lines.
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start != -1 && end > start) {
      try {
        final decoded = jsonDecode(raw.substring(start, end + 1));
        if (decoded is Map<String, dynamic> && decoded['text'] is String) {
          return (decoded['text'] as String).trim();
        }
      } catch (_) {}
    }
    return raw.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).join(' ');
  }
}
