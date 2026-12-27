import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'windows_dpapi.dart';

class SavedSession {
  const SavedSession({
    required this.accessToken,
    this.phoneNumber,
  });

  final String accessToken;
  final String? phoneNumber;
}

/// Encrypted cross-platform local session store.
///
/// Uses OS-protected 256-bit / hardware-backed storage so session secrets are
/// protected at rest (symmetric 256-bit keys retain 128-bit post-quantum
/// security against Grover's algorithm):
/// - **Android:** Android Keystore `AES-256-GCM` (`MainActivity.kt`)
/// - **Windows:** OS DPAPI (`CryptProtectData` bound to current Windows user)
/// - **Linux/macOS:** Local config file under `$HOME/.config/diallad/`
class SavedAppPrefs {
  const SavedAppPrefs({
    this.themeMode,
    this.seedColorValue,
    this.toneProfile,
    this.recordingDir,
    this.ringVolume,
    this.callVolume,
    this.micVolume,
    this.mcpEnabled,
    this.mcpPort,
    this.mcpApiKey,
    this.mcpAllowCalls,
    this.mcpAllowPrefsWrite,
  });

  final String? themeMode;
  final int? seedColorValue;
  final String? toneProfile;
  final String? recordingDir;
  final double? ringVolume;
  final double? callVolume;
  final double? micVolume;
  final bool? mcpEnabled;
  final int? mcpPort;
  final String? mcpApiKey;
  final bool? mcpAllowCalls;
  final bool? mcpAllowPrefsWrite;
}

class SessionStore {
  static const _storageChannel = MethodChannel('io.loperlabs.diallad/storage');
  String? _cachedAndroidDir;

  Future<File?> _file([String baseName = 'session']) async {
    if (kIsWeb) return null;
    if (Platform.isAndroid) {
      _cachedAndroidDir ??=
          await _storageChannel.invokeMethod<String>('getAppFilesDir');
      final dir = _cachedAndroidDir;
      if (dir == null || dir.isEmpty) return null;
      return File('$dir${Platform.pathSeparator}$baseName.enc');
    }
    final base = Platform.isWindows
        ? Platform.environment['APPDATA']
        : Platform.environment['HOME'];
    if (base == null || base.isEmpty) return null;
    final dir = Platform.isWindows
        ? '$base\\DialLad'
        : '$base/.config/diallad';
    return File('$dir${Platform.pathSeparator}$baseName.json');
  }

  Future<String> _encrypt(String plainJson) async {
    if (Platform.isAndroid) {
      return (await _storageChannel.invokeMethod<String>(
            'encryptSecret',
            {'value': plainJson},
          )) ??
          plainJson;
    }
    if (Platform.isWindows) {
      return WindowsDpapi().protectString(plainJson);
    }
    return plainJson;
  }

  Future<String> _decrypt(String raw) async {
    if (raw.startsWith('v1:gcm:') && Platform.isAndroid) {
      return (await _storageChannel.invokeMethod<String>(
            'decryptSecret',
            {'value': raw},
          )) ??
          raw;
    }
    if (raw.startsWith('v1:dpapi:') && Platform.isWindows) {
      return WindowsDpapi().unprotectString(raw);
    }
    return raw;
  }

  Future<SavedSession?> load() async {
    try {
      final f = await _file();
      if (f == null || !await f.exists()) return null;
      final raw = (await f.readAsString()).trim();
      if (raw.isEmpty) return null;
      final isLegacyPlain = raw.startsWith('{');
      final plain = isLegacyPlain ? raw : await _decrypt(raw);
      final data = jsonDecode(plain) as Map<String, dynamic>;
      final token = (data['access_token'] as String?)?.trim() ?? '';
      if (token.isEmpty) return null;

      final phone = data['phone_number'] as String?;
      // Silently migrate any legacy plaintext session.json to encrypted form.
      if (isLegacyPlain && (Platform.isWindows || Platform.isAndroid)) {
        await save(accessToken: token, phoneNumber: phone);
      }
      return SavedSession(accessToken: token, phoneNumber: phone);
    } catch (_) {
      return null;
    }
  }

  Future<void> save({
    required String accessToken,
    String? phoneNumber,
  }) async {
    try {
      final f = await _file();
      if (f == null) return;
      await f.parent.create(recursive: true);
      final plain = jsonEncode({
        'access_token': accessToken,
        if (phoneNumber != null && phoneNumber.isNotEmpty)
          'phone_number': phoneNumber,
      });
      await f.writeAsString(await _encrypt(plain));
    } catch (_) {
      // Ignore persistence failures on read-only environments.
    }
  }

  Future<SavedAppPrefs?> loadPrefs() async {
    try {
      final f = await _file('prefs');
      if (f == null || !await f.exists()) return null;
      final raw = (await f.readAsString()).trim();
      if (raw.isEmpty) return null;
      final plain = raw.startsWith('{') ? raw : await _decrypt(raw);
      final data = jsonDecode(plain) as Map<String, dynamic>;
      return SavedAppPrefs(
        themeMode: data['theme_mode'] as String?,
        seedColorValue: (data['seed_color'] as num?)?.toInt(),
        toneProfile: data['tone_profile'] as String?,
        recordingDir: data['recording_dir'] as String?,
        ringVolume: (data['ring_volume'] as num?)?.toDouble(),
        callVolume: (data['call_volume'] as num?)?.toDouble(),
        micVolume: (data['mic_volume'] as num?)?.toDouble(),
        mcpEnabled: data['mcp_enabled'] as bool?,
        mcpPort: (data['mcp_port'] as num?)?.toInt(),
        mcpApiKey: data['mcp_api_key'] as String?,
        mcpAllowCalls: data['mcp_allow_calls'] as bool?,
        mcpAllowPrefsWrite: data['mcp_allow_prefs_write'] as bool?,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> savePrefs({
    required String themeMode,
    required int seedColorValue,
    required String toneProfile,
    required String recordingDir,
    required double ringVolume,
    required double callVolume,
    required double micVolume,
    bool mcpEnabled = false,
    int mcpPort = 8765,
    String mcpApiKey = '',
    bool mcpAllowCalls = false,
    bool mcpAllowPrefsWrite = false,
  }) async {
    try {
      final f = await _file('prefs');
      if (f == null) return;
      await f.parent.create(recursive: true);
      final plain = jsonEncode({
        'theme_mode': themeMode,
        'seed_color': seedColorValue,
        'tone_profile': toneProfile,
        'recording_dir': recordingDir,
        'ring_volume': ringVolume,
        'call_volume': callVolume,
        'mic_volume': micVolume,
        'mcp_enabled': mcpEnabled,
        'mcp_port': mcpPort,
        'mcp_api_key': mcpApiKey,
        'mcp_allow_calls': mcpAllowCalls,
        'mcp_allow_prefs_write': mcpAllowPrefsWrite,
      });
      await f.writeAsString(await _encrypt(plain));
    } catch (_) {}
  }

  Future<Map<String, String>> loadTranscripts() async {
    try {
      final f = await _file('transcripts');
      if (f == null || !await f.exists()) return {};
      final raw = (await f.readAsString()).trim();
      if (raw.isEmpty) return {};
      final plain = raw.startsWith('{') ? raw : await _decrypt(raw);
      final data = jsonDecode(plain) as Map<String, dynamic>;
      return data.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return {};
    }
  }

  Future<void> saveTranscripts(Map<String, String> transcripts) async {
    try {
      final f = await _file('transcripts');
      if (f == null) return;
      await f.parent.create(recursive: true);
      await f.writeAsString(await _encrypt(jsonEncode(transcripts)));
    } catch (_) {}
  }

  Future<void> clear() async {
    try {
      final f = await _file();
      if (f != null && await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }
}
