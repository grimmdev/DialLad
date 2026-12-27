import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// Downloads and stores the quantized `whisper.cpp` model (`ggml-tiny.en.bin`)
/// locally per platform so on-device voicemail transcription stays offline.
class WhisperModelManager {
  static const String modelFileName = 'ggml-tiny.en.bin';
  static const String modelUrl =
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin';
  static const String windowsBinUrl =
      'https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip';
  static const String linuxBinUrl =
      'https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-ubuntu-x64.tar.gz';
  static const _storageChannel = MethodChannel('io.loperlabs.diallad/storage');

  bool _downloading = false;
  double _progress = 0.0;
  bool _ready = false;
  String? _error;
  String? _modelPath;

  bool get isDownloading => _downloading;
  double get progress => _progress;
  bool get isReady => _ready;
  String? get error => _error;
  String? get modelPath => _modelPath;

  static bool get isSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux);

  Future<File?> _resolveModelFile() async {
    if (!isSupported) return null;
    if (Platform.isAndroid) {
      final dir = await _storageChannel.invokeMethod<String>('getAppFilesDir');
      if (dir == null || dir.isEmpty) return null;
      return File('$dir${Platform.pathSeparator}models${Platform.pathSeparator}$modelFileName');
    }
    final base = Platform.isWindows
        ? Platform.environment['APPDATA']
        : Platform.environment['HOME'];
    if (base == null || base.isEmpty) return null;
    final dir = Platform.isWindows
        ? '$base\\DialLad\\models'
        : '$base/.config/diallad/models';
    return File('$dir${Platform.pathSeparator}$modelFileName');
  }

  /// Checks if the model exists locally; if not, downloads it in the background.
  Future<void> ensureModel({void Function()? onChanged}) async {
    if (!isSupported || _downloading) return;
    final target = await _resolveModelFile();
    if (target == null) return;
    _modelPath = target.path;

    if (await target.exists() && await target.length() > 10 * 1024 * 1024) {
      _ready = true;
      _progress = 1.0;
      _error = null;
      await _ensureDesktopBinary();
      onChanged?.call();
      return;
    }

    _downloading = true;
    _progress = 0.0;
    _error = null;
    onChanged?.call();

    final partFile = File('${target.path}.part');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    IOSink? sink;
    try {
      await target.parent.create(recursive: true);
      final req = await client.getUrl(Uri.parse(modelUrl));
      req.headers.set('User-Agent', 'DialLad/1.0');
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        throw HttpException('Download failed with HTTP ${res.statusCode}');
      }

      final total = res.contentLength;
      var received = 0;
      sink = partFile.openWrite();
      var lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
      await for (final chunk in res) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          _progress = (received / total).clamp(0.0, 1.0);
        }
        final now = DateTime.now();
        if (now.difference(lastNotify) > const Duration(milliseconds: 250)) {
          lastNotify = now;
          onChanged?.call();
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (await target.exists()) await target.delete();
      await partFile.rename(target.path);
      _ready = true;
      _progress = 1.0;
      _error = null;
      await _ensureDesktopBinary();
    } catch (e) {
      _error = e.toString();
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
    } finally {
      _downloading = false;
      client.close(force: true);
      onChanged?.call();
    }
  }

  /// Downloads and extracts the prebuilt `whisper-cli` binary on Windows/Linux
  /// into `<app_dir>/bin/` if it is not already installed.
  Future<void> _ensureDesktopBinary() async {
    if (kIsWeb || !(Platform.isWindows || Platform.isLinux)) return;
    final base = Platform.isWindows
        ? Platform.environment['APPDATA']
        : Platform.environment['HOME'];
    if (base == null || base.isEmpty) return;
    final binDir = Directory(
      Platform.isWindows ? '$base\\DialLad\\bin' : '$base/.config/diallad/bin',
    );
    final exeName = Platform.isWindows ? 'whisper-cli.exe' : 'whisper-cli';
    final exeFile = File('${binDir.path}${Platform.pathSeparator}$exeName');
    if (await exeFile.exists()) return;

    final archiveUrl = Platform.isWindows ? windowsBinUrl : linuxBinUrl;
    final ext = Platform.isWindows ? 'zip' : 'tar.gz';
    final archiveFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}diallad_whisper_bin.$ext',
    );
    final tmpDir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}diallad_whisper_extract',
    );

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    IOSink? sink;
    try {
      await binDir.create(recursive: true);
      final req = await client.getUrl(Uri.parse(archiveUrl));
      req.headers.set('User-Agent', 'DialLad/1.0');
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return;

      sink = archiveFile.openWrite();
      await for (final chunk in res) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      await tmpDir.create(recursive: true);

      if (Platform.isWindows) {
        await Process.run('powershell', [
          '-NoProfile',
          '-Command',
          "Expand-Archive -Path '${archiveFile.path}' -DestinationPath '${tmpDir.path}' -Force",
        ]);
        await for (final entity in tmpDir.list(recursive: true)) {
          if (entity is File) {
            final lower = entity.path.toLowerCase();
            if (lower.endsWith('.exe') || lower.endsWith('.dll')) {
              final name = entity.uri.pathSegments.last;
              await entity.copy('${binDir.path}\\$name');
            }
          }
        }
      } else {
        await Process.run('tar', ['-xzf', archiveFile.path, '-C', tmpDir.path]);
        await for (final entity in tmpDir.list(recursive: true)) {
          if (entity is File) {
            final name = entity.uri.pathSegments.last;
            if (name == 'whisper-cli' || name.contains('.so')) {
              final dest = '${binDir.path}/$name';
              await entity.copy(dest);
              await Process.run('chmod', ['+x', dest]);
            }
          }
        }
      }
    } catch (_) {
      // Non-fatal: user can still place whisper-cli manually in bin/ or PATH.
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await archiveFile.exists()) await archiveFile.delete();
      } catch (_) {}
      try {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      } catch (_) {}
      client.close(force: true);
    }
  }
}
