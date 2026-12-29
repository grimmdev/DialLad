import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ooma_client/ooma_client.dart';

import 'android_audio_io.dart';
import 'local_mcp_server.dart';
import 'session_store.dart';
import 'whistle_manager.dart';
import 'windows_mp3_player.dart';

enum AppTab { dashboard, dialer, calls, voicemail, contacts, settings }

/// Builds optional runtime signing config from `--dart-define` / `.env.local.json`.
///
/// No proprietary Ooma signing key is hardcoded in the repository.
OomaSigningConfig? _buildSigningConfigFromEnv() {
  const appId = String.fromEnvironment('OOMA_APP_ID', defaultValue: 'iphone_app');
  const versionId = String.fromEnvironment('OOMA_VERSION_ID', defaultValue: '462377');
  const deviceId = String.fromEnvironment('OOMA_DEVICE_ID', defaultValue: '');
  const rtKey = String.fromEnvironment('OOMA_REQUEST_TOKEN_SECRET', defaultValue: '');
  const sessKey = String.fromEnvironment('OOMA_SESSION_SECRET', defaultValue: '');

  if (rtKey.isEmpty || sessKey.isEmpty) {
    return null;
  }

  String md5Hex(String input) => md5.convert(utf8.encode(input)).toString();
  final resolvedDeviceId = deviceId.isEmpty ? 'diallad-desktop' : deviceId;

  return OomaSigningConfig(
    deviceId: resolvedDeviceId,
    appId: appId,
    versionId: versionId,
    signRequestToken: (timeUs, devId, aId, vId) =>
        md5Hex('$timeUs$devId$aId$vId$rtKey'),
    signSession: (reqToken, reqSecret, username, password) =>
        md5Hex('$reqToken$reqSecret$username$password$sessKey'),
  );
}

class AppController extends ChangeNotifier {
  AppController({
    OomaClient? client,
    CallEngine? callEngine,
    SessionStore? sessionStore,
  })  : _client = client ??
            OomaMobileClient(signingConfig: _buildSigningConfigFromEnv()),
        _callEngine = callEngine ??
            SipCallEngine(
              audioIO: (!kIsWeb && Platform.isAndroid) ? AndroidAudioIO() : null,
            ),
        _sessionStore = sessionStore ?? SessionStore(),
        _toneGenerator = ToneGenerator(
          audioIO: (!kIsWeb && Platform.isAndroid) ? AndroidAudioIO() : null,
        ) {
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      _mcpApiKey = LocalMcpServer.generateApiKey();
      _mcpServer = LocalMcpServer(
        client: _client,
        callEngine: _callEngine,
        getCallState: () => _callState,
      )..configure(
          port: _mcpPort,
          apiKey: _mcpApiKey,
          allowCalls: _mcpAllowCalls,
          allowPrefsWrite: _mcpAllowPrefsWrite,
        );
    }
    _bindCallEngine(_callEngine);
    if (client == null) {
      unawaited(tryRestorePrefs());
      unawaited(tryRestoreTranscripts());
      unawaited(tryRestoreSession());
      unawaited(ensureWhisperModel());
    }
  }

  Future<void> tryRestoreTranscripts() async {
    final loaded = await _sessionStore.loadTranscripts();
    if (loaded.isEmpty) return;
    _localTranscripts.addAll(loaded);
    notifyListeners();
  }

  Future<void> tryRestorePrefs() async {
    final prefs = await _sessionStore.loadPrefs();
    if (prefs == null) return;
    if (prefs.themeMode != null) {
      _themeMode = ThemeMode.values.firstWhere(
        (m) => m.name == prefs.themeMode,
        orElse: () => _themeMode,
      );
    }
    if (prefs.seedColorValue != null) {
      _seedColor = Color(prefs.seedColorValue!);
    }
    if (prefs.toneProfile != null) {
      _toneProfile = ToneProfile.values.firstWhere(
        (p) => p.name == prefs.toneProfile,
        orElse: () => _toneProfile,
      );
    }
    if (prefs.recordingDir != null && prefs.recordingDir!.isNotEmpty) {
      _recordingDir = prefs.recordingDir!;
    }
    if (prefs.ringVolume != null) {
      _ringVolume = prefs.ringVolume!.clamp(0.0, 1.0);
    }
    if (prefs.callVolume != null) {
      _callVolume = prefs.callVolume!.clamp(0.0, 1.0);
    }
    if (prefs.micVolume != null) {
      _micVolume = prefs.micVolume!.clamp(0.0, 1.0);
    }
    if (_mcpServer != null) {
      if (prefs.mcpPort != null) _mcpPort = prefs.mcpPort!.clamp(1024, 65535);
      if (prefs.mcpApiKey != null && prefs.mcpApiKey!.isNotEmpty) {
        _mcpApiKey = prefs.mcpApiKey!;
      }
      if (prefs.mcpAllowCalls != null) _mcpAllowCalls = prefs.mcpAllowCalls!;
      if (prefs.mcpAllowPrefsWrite != null) {
        _mcpAllowPrefsWrite = prefs.mcpAllowPrefsWrite!;
      }
      if (prefs.mcpEnabled != null) _mcpEnabled = prefs.mcpEnabled!;
      _mcpServer!.configure(
        port: _mcpPort,
        apiKey: _mcpApiKey,
        allowCalls: _mcpAllowCalls,
        allowPrefsWrite: _mcpAllowPrefsWrite,
      );
      if (_mcpEnabled) {
        unawaited(_mcpServer!.start().then((_) => notifyListeners()));
      }
    }
    _syncEngineGains();
    _syncWindowsTrayTheme();
    notifyListeners();
  }

  static const _trayChannel = MethodChannel('io.loperlabs.diallad/tray');

  void _syncWindowsTrayTheme() {
    if (kIsWeb || !Platform.isWindows) return;
    final platformDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
    final isDark = _themeMode == ThemeMode.dark ||
        (_themeMode == ThemeMode.system && platformDark);
    final statusText = switch (_callState) {
      CallState.ready => 'Ready to call',
      CallState.registering => 'Connecting...',
      CallState.dialing => 'Dialing...',
      CallState.ringing => 'Ringing...',
      CallState.incomingRinging => 'Incoming call',
      CallState.active => 'In call',
      CallState.ended => 'Call ended',
      CallState.idle => 'Offline',
    };
    unawaited(
      _trayChannel.invokeMethod<void>('updateTheme', {
        'isDark': isDark,
        'accentRgb': _seedColor.toARGB32() & 0x00FFFFFF,
        'statusText': statusText,
      }).catchError((_) {}),
    );
  }

  void _syncEngineGains() {
    final engine = _callEngine;
    if (engine is SipCallEngine) {
      engine.setSpeakerGain(_callVolume);
      engine.setMicGain(_micVolume);
    }
  }

  void _persistPrefs() {
    unawaited(
      _sessionStore.savePrefs(
        themeMode: _themeMode.name,
        seedColorValue: _seedColor.toARGB32(),
        toneProfile: _toneProfile.name,
        recordingDir: _recordingDir,
        ringVolume: _ringVolume,
        callVolume: _callVolume,
        micVolume: _micVolume,
        mcpEnabled: _mcpEnabled,
        mcpPort: _mcpPort,
        mcpApiKey: _mcpApiKey,
        mcpAllowCalls: _mcpAllowCalls,
        mcpAllowPrefsWrite: _mcpAllowPrefsWrite,
      ),
    );
  }

  final WhistleManager _whisper = WhistleManager();
  final Map<String, String> _localTranscripts = {};
  final Map<String, String> _transcriptErrors = {};
  final Set<String> _transcribingIds = {};
  bool _liveCaptionsEnabled = true;
  final List<int> _livePcmBuf = [];
  bool _liveCaptionBusy = false;
  String _liveCaptionText = '';

  bool get whisperSupported => WhistleManager.isSupported;
  bool get whisperReady => _whisper.isReady;
  bool get whisperDownloading => _whisper.isDownloading;
  double get whisperProgress => _whisper.progress;
  String get whisperStage => _whisper.stage;
  String? get whisperError => _whisper.error;
  String? get whisperModelPath => _whisper.modelPath;
  bool get liveCaptionsEnabled => _liveCaptionsEnabled;
  String get liveCaptionText => _liveCaptionText;

  void setLiveCaptionsEnabled(bool enabled) {
    _liveCaptionsEnabled = enabled;
    if (!enabled) {
      _livePcmBuf.clear();
      _liveCaptionText = '';
    }
    notifyListeners();
  }

  void _onRemoteCallPcm(Int16List pcm) {
    if (!_liveCaptionsEnabled ||
        !_whisper.isReady ||
        _callState != CallState.active) {
      return;
    }
    _livePcmBuf.addAll(pcm);
    // Process ~3 seconds of 8 kHz mono caller audio per chunk.
    if (_livePcmBuf.length < 24000 || _liveCaptionBusy) return;
    final chunk = List<int>.from(_livePcmBuf);
    _livePcmBuf.clear();
    _liveCaptionBusy = true;
    unawaited(_transcribeLiveChunk(chunk));
  }

  Future<void> _transcribeLiveChunk(List<int> pcmSamples) async {
    final path =
        '${Directory.systemTemp.path}${Platform.pathSeparator}diallad_live_chunk.wav';
    try {
      final wav = await WhistleManager.writePcmWav(path, pcmSamples);
      final res = await _whisper.transcribeWav(wav.path);
      final line = res.text?.trim() ?? '';
      if (line.isNotEmpty && _callState == CallState.active) {
        _liveCaptionText = _liveCaptionText.isEmpty
            ? line
            : '$_liveCaptionText $line';
        // Keep the rolling caption compact in the dialer UI.
        if (_liveCaptionText.length > 260) {
          _liveCaptionText =
              _liveCaptionText.substring(_liveCaptionText.length - 260).trimLeft();
        }
        notifyListeners();
      }
    } catch (_) {
    } finally {
      _liveCaptionBusy = false;
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  String? voicemailTranscript(OomaVoicemail vm) {
    final server = vm.transcript?.trim();
    if (server != null && server.isNotEmpty) return server;
    return _localTranscripts[vm.id];
  }

  String? voicemailTranscriptError(String id) => _transcriptErrors[id];
  bool isTranscribingVoicemail(String id) => _transcribingIds.contains(id);

  Future<void> transcribeVoicemail(
    OomaVoicemail vm, {
    String? existingAudioPath,
  }) async {
    if (_transcribingIds.contains(vm.id)) return;
    if (!_whisper.isReady || _whisper.modelPath == null) {
      _transcriptErrors[vm.id] = _whisper.isDownloading
          ? 'Whistle is still downloading (${(_whisper.progress * 100).round()}%).'
          : 'Whistle speech engine is not ready yet.';
      notifyListeners();
      return;
    }

    _transcribingIds.add(vm.id);
    _transcriptErrors.remove(vm.id);
    notifyListeners();

    String? ownedTempPath;
    try {
      final safeId = vm.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      ownedTempPath =
          '${Directory.systemTemp.path}${Platform.pathSeparator}diallad_vm_tx_$safeId.mp3';
      if (existingAudioPath != null && await File(existingAudioPath).exists()) {
        await File(existingAudioPath).copy(ownedTempPath);
      } else {
        final client = _client;
        if (client is! OomaMobileClient) {
          _transcriptErrors[vm.id] = 'Requires a live Ooma connection.';
          return;
        }
        final audio = await client.downloadVoicemailAudio(
          vm.id,
          folder: vm.folder,
        );
        await File(ownedTempPath).writeAsBytes(audio.bytes, flush: true);
      }

      final res = await _whisper.transcribeFile(ownedTempPath);
      if (res.text != null) {
        _localTranscripts[vm.id] = res.text!;
        unawaited(_sessionStore.saveTranscripts(_localTranscripts));
      } else if (res.error != null) {
        _transcriptErrors[vm.id] = res.error!;
      }
    } catch (e) {
      _transcriptErrors[vm.id] = 'Transcription failed: $e';
    } finally {
      _transcribingIds.remove(vm.id);
      if (ownedTempPath != null) {
        try {
          final f = File(ownedTempPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      notifyListeners();
    }
  }

  Future<void> ensureWhisperModel() =>
      _whisper.ensureReady(onChanged: notifyListeners);

  final OomaClient _client;
  final CallEngine _callEngine;
  final SessionStore _sessionStore;
  LocalMcpServer? _mcpServer;
  bool _mcpEnabled = false;
  int _mcpPort = 8765;
  String _mcpApiKey = '';
  bool _mcpAllowCalls = false;
  bool _mcpAllowPrefsWrite = false;
  StreamSubscription<CallState>? _callSub;
  StreamSubscription<String>? _sipLogSub;
  Timer? _callTimer;
  Timer? _sipReconnectTimer;
  int _sipReconnectAttempts = 0;
  bool _sipConnecting = false;
  bool _disposed = false;
  Duration _callElapsed = Duration.zero;
  bool _recording = false;
  String? _lastRecordingPath;
  String _recordingDir = _defaultRecordingDir();
  final List<String> _sipLogs = [];

  static String _defaultRecordingDir() {
    if (kIsWeb) return '';
    final home = Platform.isWindows
        ? Platform.environment['USERPROFILE']
        : Platform.environment['HOME'];
    if (home == null || home.isEmpty) return '';
    final sep = Platform.pathSeparator;
    return '$home${sep}Music${sep}DialLad Recordings';
  }

  void _bindCallEngine(CallEngine engine) {
    _callSub?.cancel();
    _sipLogSub?.cancel();
    _callSub = engine.stateStream.listen((next) {
      _callState = next;
      if (next == CallState.incomingRinging) {
        _tab = AppTab.dialer;
        if (!kIsWeb && Platform.isAndroid) {
          final caller = activeCallerName ?? activeCallNumber ?? 'Unknown';
          unawaited(AndroidBackgroundService.notifyIncomingCall(caller));
        }
      }
      if (next == CallState.ready) {
        _sipReconnectAttempts = 0;
        _cancelSipReconnect();
      } else if (next == CallState.registering) {
        _cancelSipReconnect();
      }
      if (next == CallState.active) {
        _startCallTimer();
      } else if (next == CallState.ended ||
          next == CallState.ready ||
          next == CallState.idle) {
        _stopCallTimer();
        _recording = false;
        if (next == CallState.ended) {
          _dialBuffer = '';
          _livePcmBuf.clear();
          _liveCaptionText = '';
        }
        if (_speakerphone) {
          _speakerphone = false;
          if (!kIsWeb && Platform.isAndroid) {
            unawaited(AndroidAudioIO.setSpeakerphone(false));
          }
        }
        if (next == CallState.idle && session != null && !_disposed) {
          _scheduleSipReconnect();
        }
      }
      _syncWindowsTrayTheme();
      notifyListeners();
    });
    if (engine is SipCallEngine) {
      engine.onRemotePcm = _onRemoteCallPcm;
      _sipLogSub = engine.logStream.listen((line) {
        _sipLogs.add(line);
        if (_sipLogs.length > 40) {
          _sipLogs.removeAt(0);
        }
        notifyListeners();
      });
    }
  }

  void _startCallTimer() {
    _callTimer?.cancel();
    _callElapsed = Duration.zero;
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _callElapsed += const Duration(seconds: 1);
      notifyListeners();
    });
  }

  void _stopCallTimer() {
    _callTimer?.cancel();
    _callTimer = null;
  }

  AppTab _tab = AppTab.dashboard;
  bool _busy = false;
  String? _error;
  String _dialBuffer = '';
  bool _muted = false;
  bool _speakerphone = false;
  CallState _callState = CallState.idle;
  OomaTeloStatus? _teloStatus;
  List<OomaCallLog> _callLogs = const [];
  List<OomaVoicemail> _voicemails = const [];
  List<OomaContact> _contacts = const [];
  ThemeMode _themeMode = ThemeMode.system;
  Color _seedColor = const Color(0xFF0F766E);
  ToneProfile _toneProfile = ToneProfile.softChime;
  double _ringVolume = 0.85;
  double _callVolume = 1.0;
  double _micVolume = 1.0;
  final ToneGenerator _toneGenerator;
  Map<String, dynamic>? _callForwarding;
  Map<String, dynamic>? _mobilePrefs;
  Map<String, dynamic>? _privacyPrefs;
  Map<String, dynamic>? _blacklist;
  Map<String, dynamic>? _voicemailPrefs;
  Map<String, dynamic>? _availableHours;
  Map<String, dynamic>? _phoneNumbers;

  String get adapterName => _client.adapterName;
  OomaSession? get session => _client.currentSession;
  ThemeMode get themeMode => _themeMode;
  Color get seedColor => _seedColor;
  ToneProfile get toneProfile => _toneProfile;
  double get ringVolume => _ringVolume;
  double get callVolume => _callVolume;
  double get micVolume => _micVolume;
  bool get mcpSupported => _mcpServer != null;
  bool get mcpEnabled => _mcpEnabled;
  bool get mcpRunning => _mcpServer?.isRunning ?? false;
  int get mcpPort => _mcpPort;
  String get mcpEndpointUrl => _mcpServer?.endpointUrl ?? 'http://127.0.0.1:$_mcpPort/mcp';
  String get mcpApiKey => _mcpApiKey;
  bool get mcpAllowCalls => _mcpAllowCalls;
  bool get mcpAllowPrefsWrite => _mcpAllowPrefsWrite;
  String? get mcpLastError => _mcpServer?.lastError;

  Future<void> setMcpEnabled(bool enabled) async {
    final srv = _mcpServer;
    if (srv == null) return;
    _mcpEnabled = enabled;
    srv.configure(
      port: _mcpPort,
      apiKey: _mcpApiKey,
      allowCalls: _mcpAllowCalls,
      allowPrefsWrite: _mcpAllowPrefsWrite,
    );
    if (enabled) {
      await srv.start();
    } else {
      await srv.stop();
    }
    _persistPrefs();
    notifyListeners();
  }

  Future<void> setMcpPort(int port) async {
    final srv = _mcpServer;
    if (srv == null) return;
    _mcpPort = port.clamp(1024, 65535);
    srv.configure(
      port: _mcpPort,
      apiKey: _mcpApiKey,
      allowCalls: _mcpAllowCalls,
      allowPrefsWrite: _mcpAllowPrefsWrite,
    );
    if (_mcpEnabled) {
      await srv.start();
    }
    _persistPrefs();
    notifyListeners();
  }

  void setMcpAllowCalls(bool allow) {
    final srv = _mcpServer;
    if (srv == null) return;
    _mcpAllowCalls = allow;
    srv.configure(
      port: _mcpPort,
      apiKey: _mcpApiKey,
      allowCalls: _mcpAllowCalls,
      allowPrefsWrite: _mcpAllowPrefsWrite,
    );
    _persistPrefs();
    notifyListeners();
  }

  void setMcpAllowPrefsWrite(bool allow) {
    final srv = _mcpServer;
    if (srv == null) return;
    _mcpAllowPrefsWrite = allow;
    srv.configure(
      port: _mcpPort,
      apiKey: _mcpApiKey,
      allowCalls: _mcpAllowCalls,
      allowPrefsWrite: _mcpAllowPrefsWrite,
    );
    _persistPrefs();
    notifyListeners();
  }

  void regenerateMcpApiKey() {
    final srv = _mcpServer;
    if (srv == null) return;
    _mcpApiKey = LocalMcpServer.generateApiKey();
    srv.configure(
      port: _mcpPort,
      apiKey: _mcpApiKey,
      allowCalls: _mcpAllowCalls,
      allowPrefsWrite: _mcpAllowPrefsWrite,
    );
    _persistPrefs();
    notifyListeners();
  }

  void setRingVolume(double value) {
    _ringVolume = value.clamp(0.0, 1.0);
    _persistPrefs();
    notifyListeners();
  }

  void setCallVolume(double value) {
    _callVolume = value.clamp(0.0, 1.0);
    _syncEngineGains();
    _persistPrefs();
    notifyListeners();
  }

  void setMicVolume(double value) {
    _micVolume = value.clamp(0.0, 1.0);
    _syncEngineGains();
    _persistPrefs();
    notifyListeners();
  }

  void setToneProfile(ToneProfile profile) {
    _toneProfile = profile;
    _persistPrefs();
    notifyListeners();
  }

  Future<void> previewTone([ToneProfile? profile]) =>
      _toneGenerator.preview(profile ?? _toneProfile, volume: _ringVolume);
  Map<String, dynamic>? get callForwarding => _callForwarding;
  Map<String, dynamic>? get mobilePrefs => _mobilePrefs;
  Map<String, dynamic>? get privacyPrefs => _privacyPrefs;
  Map<String, dynamic>? get blacklist => _blacklist;
  Map<String, dynamic>? get voicemailPrefs => _voicemailPrefs;
  Map<String, dynamic>? get availableHours => _availableHours;
  Map<String, dynamic>? get phoneNumbers => _phoneNumbers;

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    _persistPrefs();
    _syncWindowsTrayTheme();
    notifyListeners();
  }

  void setSeedColor(Color color) {
    _seedColor = color;
    _persistPrefs();
    _syncWindowsTrayTheme();
    notifyListeners();
  }
  bool get hasSigningConfig =>
      _client is OomaMobileClient && _client.signingConfig != null;
  AppTab get tab => _tab;
  bool get busy => _busy;
  String? get error => _error;
  String get dialBuffer => _dialBuffer;
  bool get muted => _muted;
  bool get speakerphone => _speakerphone;
  CallState get callState => _callState;
  Duration get callElapsed => _callElapsed;
  bool get isRecording => _recording;
  String get recordingDir => _recordingDir;
  String? get lastRecordingPath => _lastRecordingPath;
  String? get activeCallNumber => _callEngine.activeNumber;

  String? get activeCallerName {
    final engine = _callEngine;
    if (engine is SipCallEngine && engine.activeCallerName != null) {
      return engine.activeCallerName;
    }
    return lookupCallerName(_callEngine.activeNumber ?? _dialBuffer);
  }

  /// Resolves a Caller ID name from synced Contacts or recent Call Logs.
  String? lookupCallerName(String rawNumber) {
    final target = _tail10(rawNumber);
    if (target.isEmpty) return null;
    for (final c in _contacts) {
      if (_tail10(c.phoneNumber) == target && c.name.trim().isNotEmpty) {
        return c.name.trim();
      }
    }
    for (final log in _callLogs) {
      if (_tail10(log.phoneNumber) == target &&
          log.contactName != null &&
          log.contactName!.trim().isNotEmpty) {
        return log.contactName!.trim();
      }
    }
    return null;
  }

  static String _tail10(String raw) {
    final d = raw.replaceAll(RegExp(r'\D'), '');
    return d.length > 10 ? d.substring(d.length - 10) : d;
  }

  void setRecordingDir(String dir) {
    _recordingDir = dir.trim();
    _persistPrefs();
    notifyListeners();
  }

  Future<String?> pickRecordingFolder() async {
    if (!kIsWeb && Platform.isAndroid) {
      final picked = await pickAndroidFolder();
      if (picked != null && picked.isNotEmpty) {
        _recordingDir = picked;
        _persistPrefs();
        notifyListeners();
      }
      return picked;
    }
    return null;
  }

  Future<void> toggleRecording() async {
    final engine = _callEngine;
    if (engine is! SipCallEngine) return;
    if (_recording) {
      final saved = await engine.stopRecording();
      _recording = false;
      _lastRecordingPath = saved;
    } else {
      final dir = _recordingDir.isEmpty ? _defaultRecordingDir() : _recordingDir;
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final numPart = (activeCallNumber ?? 'call').replaceAll(RegExp(r'\D'), '');
      final sep = Platform.pathSeparator;
      final path = '$dir${sep}diallad_${numPart}_$stamp.wav';
      engine.startRecording(path);
      _recording = true;
      _lastRecordingPath = null;
    }
    notifyListeners();
  }
  OomaTeloStatus? get teloStatus => _teloStatus;
  List<OomaCallLog> get callLogs => _callLogs;
  List<OomaVoicemail> get voicemails => _voicemails;
  List<OomaContact> get contacts => _contacts;
  List<String> get sipLogs => List.unmodifiable(_sipLogs);

  void selectTab(AppTab tab) {
    _tab = tab;
    notifyListeners();
  }

  Future<void> tryRestoreSession() async {
    final saved = await _sessionStore.load();
    if (saved == null || _client is! OomaMobileClient) return;
    _busy = true;
    notifyListeners();
    try {
      await _client.loginWithToken(
        accessToken: saved.accessToken,
        phoneNumberHint: saved.phoneNumber,
      );
      await refreshAll();
    } catch (_) {
      await _sessionStore.clear();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> login({
    required String phoneNumber,
    required String password,
    bool rememberMe = true,
  }) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      final session = await _client.login(
        phoneNumber: phoneNumber.trim(),
        password: password,
        rememberMe: rememberMe,
      );
      if (rememberMe && session.sessionToken != null) {
        await _sessionStore.save(
          accessToken: session.sessionToken!,
          phoneNumber: session.phoneNumber,
        );
      } else {
        await _sessionStore.clear();
      }
      await refreshAll();
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> loginWithToken({
    required String accessToken,
    String? phoneNumberHint,
  }) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      if (_client is! OomaMobileClient) {
        throw StateError('Active client does not support token login.');
      }
      final session = await _client.loginWithToken(
        accessToken: accessToken,
        phoneNumberHint: phoneNumberHint,
      );
      if (session.sessionToken != null) {
        await _sessionStore.save(
          accessToken: session.sessionToken!,
          phoneNumber: session.phoneNumber,
        );
      }
      await refreshAll();
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    _cancelSipReconnect();
    _sipReconnectAttempts = 0;
    await _callEngine.hangUp();
    await _client.logout();
    await _sessionStore.clear();
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(AndroidBackgroundService.stop());
    }
    _teloStatus = null;
    _callLogs = const [];
    _voicemails = const [];
    _contacts = const [];
    _tab = AppTab.dashboard;
    notifyListeners();
  }

  void _cancelSipReconnect() {
    _sipReconnectTimer?.cancel();
    _sipReconnectTimer = null;
  }

  void _scheduleSipReconnect() {
    if (_disposed || session == null || _sipConnecting) return;
    if (_sipReconnectTimer != null) return;
    const delays = [3, 6, 12, 20, 30];
    final secs = delays[_sipReconnectAttempts.clamp(0, delays.length - 1)];
    _sipReconnectAttempts++;
    _sipReconnectTimer = Timer(Duration(seconds: secs), () {
      _sipReconnectTimer = null;
      if (!_disposed && session != null && _callState == CallState.idle) {
        unawaited(connectSip());
      }
    });
  }

  Future<void> connectSip() async {
    if (_disposed || session == null || _sipConnecting) return;
    _cancelSipReconnect();
    _sipConnecting = true;
    try {
      final baseCfg = await _client.getCallEngineConfig();
      final rawPhone =
          (baseCfg.username ?? session?.phoneNumber ?? '').replaceAll(RegExp(r'\D'), '');
      final sipUser = rawPhone.length == 10 ? '1$rawPhone' : rawPhone;

      String? ha1Hash;
      if (_client is OomaMobileClient) {
        final prefs = await _client.getMobilePreferences();
        ha1Hash = prefs['hash_a'] as String?;
      }
      if (ha1Hash == null || ha1Hash.isEmpty) {
        _sipLogs.add('Missing SIP credential (hash_a) from mobile prefs.');
        notifyListeners();
        return;
      }

      _sipLogs.add('Registering SIP account...');
      notifyListeners();
      await _callEngine.initialize(
        CallEngineConfig(
          protocol: baseCfg.protocol,
          serverHost: baseCfg.serverHost,
          serverPort: baseCfg.serverPort,
          realm: baseCfg.realm,
          username: sipUser,
          password: ha1Hash,
          passwordIsHa1: true,
          transport: baseCfg.transport,
          stunServers: baseCfg.stunServers,
          dnsServers: baseCfg.dnsServers,
        ),
      );
    } catch (e) {
      _sipLogs.add('SIP connect failed: $e');
      notifyListeners();
      _scheduleSipReconnect();
    } finally {
      _sipConnecting = false;
    }
  }

  Future<void> refreshAll() async {
    _teloStatus = await _client.getTeloStatus();
    if (_client is OomaMobileClient) {
      _callLogs = await _client.getAllCallLogs();
    } else {
      _callLogs = await _client.getCallLogs();
    }
    _voicemails = await _client.getVoicemails();
    try {
      _contacts = await _client.getContacts();
    } on UnimplementedError {
      _contacts = const [];
    }
    if (_client is OomaMobileClient) {
      try {
        _callForwarding = await _client.getCallForwarding();
      } catch (_) {}
      try {
        _mobilePrefs = await _client.getMobilePreferences();
      } catch (_) {}
      try {
        _privacyPrefs = await _client.getPrivacyPreferences();
      } catch (_) {}
      try {
        _blacklist = await _client.getBlacklist();
      } catch (_) {}
      try {
        _voicemailPrefs = await _client.getVoicemailPreferences();
      } catch (_) {}
      try {
        _availableHours = await _client.getAvailableHours();
      } catch (_) {}
      try {
        _phoneNumbers = await _client.getPhoneNumbers();
      } catch (_) {}
    }
    if (_callState == CallState.idle && session != null) {
      if (!kIsWeb && Platform.isAndroid) {
        unawaited(AndroidBackgroundService.start());
      }
      unawaited(connectSip());
    }
    notifyListeners();
  }

  Future<void> saveCallForwarding(Map<String, dynamic> payload) async {
    if (_client is! OomaMobileClient) return;
    await _client.updateCallForwarding(payload);
    _callForwarding = await _client.getCallForwarding();
    notifyListeners();
  }

  Future<void> saveMobilePreferences(Map<String, dynamic> mobilePrefs) async {
    if (_client is! OomaMobileClient) return;
    await _client.updateMobilePreferences(mobilePrefs);
    _mobilePrefs = await _client.getMobilePreferences();
    notifyListeners();
  }

  Future<void> savePrivacyPreferences(Map<String, dynamic> privacyPrefs) async {
    if (_client is! OomaMobileClient) return;
    await _client.updatePrivacyPreferences(privacyPrefs);
    _privacyPrefs = await _client.getPrivacyPreferences();
    notifyListeners();
  }

  Future<void> saveBlacklistSettings(Map<String, dynamic> settings) async {
    if (_client is! OomaMobileClient) return;
    await _client.updateBlacklistSettings(settings);
    _blacklist = await _client.getBlacklist();
    notifyListeners();
  }

  Future<void> saveVoicemailPreferences({
    required bool monitoring,
    required int pickupTime,
    required int minimumDuration,
  }) async {
    if (_client is! OomaMobileClient) return;
    await _client.updateVoicemailPreferences(
      monitoring: monitoring,
      pickupTime: pickupTime,
      minimumDuration: minimumDuration,
    );
    _voicemailPrefs = await _client.getVoicemailPreferences();
    notifyListeners();
  }

  void appendDigit(String digit) {
    _dialBuffer += digit;
    if (_callState == CallState.active) {
      _callEngine.sendDtmf(digit);
    }
    notifyListeners();
  }

  void backspaceDigit() {
    if (_dialBuffer.isNotEmpty) {
      _dialBuffer = _dialBuffer.substring(0, _dialBuffer.length - 1);
      notifyListeners();
    }
  }

  void setDialBuffer(String value) {
    _dialBuffer = value;
    notifyListeners();
  }

  Future<void> callNumber(String number) async {
    final target = number.trim();
    if (target.isEmpty) return;
    _dialBuffer = target;
    _tab = AppTab.dialer;
    notifyListeners();
    try {
      await _callEngine.placeCall(target);
    } catch (e) {
      _error = e.toString();
      notifyListeners();
    }
  }

  Future<void> answerCall() async {
    await _callEngine.answerCall();
    notifyListeners();
  }

  Future<void> declineCall() async {
    await _callEngine.declineCall();
    notifyListeners();
  }

  Future<void> hangUp() async {
    _muted = false;
    _dialBuffer = '';
    await _callEngine.hangUp();
    notifyListeners();
  }

  Future<void> toggleMute() async {
    _muted = !_muted;
    await _callEngine.setMuted(_muted);
    notifyListeners();
  }

  Future<void> toggleSpeakerphone() async {
    if (kIsWeb || !Platform.isAndroid) return;
    _speakerphone = !_speakerphone;
    await AndroidAudioIO.setSpeakerphone(_speakerphone);
    notifyListeners();
  }

  Future<void> addContact({
    required String name,
    required String phoneNumber,
    String? label,
    String? email,
  }) async {
    if (_client is! OomaMobileClient) return;
    await _client.addContact(
      name: name,
      phoneNumber: phoneNumber,
      label: label,
      email: email,
    );
    _contacts = await _client.getContacts();
    notifyListeners();
  }

  AudioIO? _vmAudio;
  Timer? _vmTimer;
  WindowsMp3Player? _winMp3;
  Process? _linuxMp3Process;
  String? _playingVoicemailId;
  String? _vmTempFilePath;
  Duration _vmPosition = Duration.zero;
  Duration _vmDuration = Duration.zero;
  String? get playingVoicemailId => _playingVoicemailId;
  Duration get voicemailPosition => _vmPosition;
  Duration get voicemailDuration => _vmDuration;

  Future<void> seekVoicemail(Duration position) async {
    if (_playingVoicemailId == null) return;
    final clampedMs = position.inMilliseconds.clamp(
      0,
      _vmDuration.inMilliseconds > 0 ? _vmDuration.inMilliseconds : 1 << 30,
    );
    _vmPosition = Duration(milliseconds: clampedMs);
    if (!kIsWeb && Platform.isWindows) {
      _winMp3?.seekToMs(clampedMs);
    } else if (!kIsWeb && Platform.isAndroid) {
      await AndroidAudioIO.seekFile(clampedMs);
    }
    notifyListeners();
  }

  /// Downloads and plays a voicemail (MP3 via native OS player, WAV via AudioIO).
  /// Returns an error message string if playback could not start, or `null` on success.
  Future<String?> togglePlayVoicemail(OomaVoicemail vm) async {
    if (_playingVoicemailId == vm.id) {
      await stopVoicemail();
      return null;
    }
    await stopVoicemail();
    final client = _client;
    if (client is! OomaMobileClient) {
      return 'Voicemail audio requires a live Ooma connection.';
    }
    try {
      final audio = await client.downloadVoicemailAudio(
        vm.id,
        folder: vm.folder,
      );
      final isMp3 = audio.contentType.toLowerCase().contains('mpeg') ||
          audio.contentType.toLowerCase().contains('mp3') ||
          (audio.bytes.length >= 3 &&
              ((audio.bytes[0] == 0x49 &&
                      audio.bytes[1] == 0x44 &&
                      audio.bytes[2] == 0x33) ||
                  (audio.bytes[0] == 0xFF && (audio.bytes[1] & 0xE0) == 0xE0)));

      if (isMp3) {
        final safeId = vm.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
        final tempPath =
            '${Directory.systemTemp.path}${Platform.pathSeparator}diallad_vm_$safeId.mp3';
        final file = File(tempPath);
        await file.writeAsBytes(audio.bytes, flush: true);
        _vmTempFilePath = tempPath;
        _playingVoicemailId = vm.id;
        notifyListeners();

        if (!kIsWeb && Platform.isWindows) {
          _winMp3 ??= WindowsMp3Player();
          final mciErr = _winMp3!.play(tempPath);
          if (mciErr != null) {
            await stopVoicemail();
            return '$mciErr (${audio.bytes.length} bytes, ${audio.contentType})';
          }
          _vmPosition = Duration.zero;
          final len = _winMp3!.lengthMs;
          _vmDuration = len > 0 ? Duration(milliseconds: len) : vm.duration;
          notifyListeners();
          _vmTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
            if (_playingVoicemailId != vm.id || !(_winMp3?.isPlaying ?? false)) {
              unawaited(stopVoicemail());
              return;
            }
            _vmPosition = Duration(milliseconds: _winMp3!.positionMs);
            final liveLen = _winMp3!.lengthMs;
            if (liveLen > 0) _vmDuration = Duration(milliseconds: liveLen);
            notifyListeners();
          });
        } else if (!kIsWeb && Platform.isAndroid) {
          await AndroidAudioIO.playFile(tempPath);
          _vmPosition = Duration.zero;
          _vmDuration = vm.duration;
          notifyListeners();
          _vmTimer = Timer.periodic(const Duration(milliseconds: 250), (_) async {
            if (_playingVoicemailId != vm.id) return;
            final info = await AndroidAudioIO.getFilePosition();
            if (info.durationMs > 0) {
              _vmDuration = Duration(milliseconds: info.durationMs);
            }
            _vmPosition = Duration(milliseconds: info.positionMs);
            if (info.durationMs > 0 && info.positionMs >= info.durationMs - 150) {
              await stopVoicemail();
              return;
            }
            notifyListeners();
          });
        } else if (!kIsWeb && Platform.isLinux) {
          Process? proc;
          for (final cmd in const [
            ['mpv', '--no-video'],
            ['ffplay', '-nodisp', '-autoexit', '-loglevel', 'quiet'],
          ]) {
            try {
              proc = await Process.start(cmd.first, [...cmd.skip(1), tempPath]);
              break;
            } catch (_) {}
          }
          if (proc == null) {
            await stopVoicemail();
            return 'Install mpv or ffplay to play MP3 voicemails on Linux.';
          }
          _linuxMp3Process = proc;
          unawaited(proc.exitCode.then((_) {
            if (_playingVoicemailId == vm.id) unawaited(stopVoicemail());
          }));
        } else {
          return 'MP3 downloaded ($tempPath), but MP3 playback is not supported on this platform yet.';
        }

        if (!vm.isRead) {
          unawaited(markVoicemailRead(vm.id, true, folder: vm.folder));
        }
        if (voicemailTranscript(vm) == null &&
            !isTranscribingVoicemail(vm.id) &&
            _whisper.isReady) {
          unawaited(transcribeVoicemail(vm, existingAudioPath: tempPath));
        }
        return null;
      }

      final pcm = _decodeWavTo8kPcm16(audio.bytes);
      if (pcm == null) {
        return 'Unsupported voicemail audio format (${audio.contentType}, ${audio.bytes.length} bytes).';
      }
      final io = (!kIsWeb && Platform.isAndroid)
          ? AndroidAudioIO()
          : createPlatformAudioIO();
      if (io == null) {
        return 'Audio playback is not available on this platform yet.';
      }
      _vmAudio = io;
      _playingVoicemailId = vm.id;
      notifyListeners();

      await io.start((_) {}, captureMic: false);
      const chunk = 160; // 20 ms at 8 kHz
      var offset = 0;
      _vmTimer = Timer.periodic(const Duration(milliseconds: 20), (t) {
        if (_playingVoicemailId != vm.id || offset >= pcm.length) {
          unawaited(stopVoicemail());
          return;
        }
        final end = (offset + chunk) > pcm.length ? pcm.length : offset + chunk;
        io.playSamples(Int16List.sublistView(pcm, offset, end));
        offset = end;
      });
      if (!vm.isRead) {
        unawaited(markVoicemailRead(vm.id, true, folder: vm.folder));
      }
      return null;
    } catch (e) {
      await stopVoicemail();
      return 'Could not play voicemail: $e';
    }
  }

  Future<void> stopVoicemail() async {
    _vmTimer?.cancel();
    _vmTimer = null;
    _winMp3?.stop();
    _linuxMp3Process?.kill();
    _linuxMp3Process = null;
    _playingVoicemailId = null;
    _vmPosition = Duration.zero;
    _vmDuration = Duration.zero;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await AndroidAudioIO.stopFile();
      } catch (_) {}
    }
    final temp = _vmTempFilePath;
    _vmTempFilePath = null;
    if (temp != null) {
      try {
        final f = File(temp);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    final io = _vmAudio;
    _vmAudio = null;
    if (io != null) {
      try {
        await io.stop();
      } catch (_) {}
    }
    notifyListeners();
  }

  static Int16List? _decodeWavTo8kPcm16(Uint8List bytes) {
    if (bytes.length < 44) return null;
    final riff = ascii.decode(bytes.sublist(0, 4), allowInvalid: true);
    final wave = ascii.decode(bytes.sublist(8, 12), allowInvalid: true);
    if (riff != 'RIFF' || wave != 'WAVE') return null;

    final bd = ByteData.sublistView(bytes);
    int audioFormat = 1;
    int channels = 1;
    int sampleRate = 8000;
    int bitsPerSample = 16;
    Uint8List? data;

    var pos = 12;
    while (pos + 8 <= bytes.length) {
      final chunkId = ascii.decode(bytes.sublist(pos, pos + 4), allowInvalid: true);
      final chunkSize = bd.getUint32(pos + 4, Endian.little);
      final payloadStart = pos + 8;
      if (payloadStart + chunkSize > bytes.length) break;
      if (chunkId == 'fmt ' && chunkSize >= 16) {
        audioFormat = bd.getUint16(payloadStart, Endian.little);
        channels = bd.getUint16(payloadStart + 2, Endian.little);
        sampleRate = bd.getUint32(payloadStart + 4, Endian.little);
        bitsPerSample = bd.getUint16(payloadStart + 14, Endian.little);
      } else if (chunkId == 'data') {
        data = Uint8List.sublistView(bytes, payloadStart, payloadStart + chunkSize);
        break;
      }
      pos = payloadStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
    }
    if (data == null || data.isEmpty || channels <= 0) return null;

    Int16List mono;
    if (audioFormat == 1 && bitsPerSample == 16) {
      final frameCount = data.length ~/ (2 * channels);
      mono = Int16List(frameCount);
      final dbd = ByteData.sublistView(data);
      for (var i = 0; i < frameCount; i++) {
        mono[i] = dbd.getInt16(i * 2 * channels, Endian.little);
      }
    } else if (audioFormat == 7 && bitsPerSample == 8) {
      // ITU-T G.711 u-law
      final frameCount = data.length ~/ channels;
      mono = Int16List(frameCount);
      for (var i = 0; i < frameCount; i++) {
        mono[i] = G711Mulaw.decodeSample(data[i * channels]);
      }
    } else {
      return null;
    }

    if (sampleRate == 8000 || sampleRate <= 0) return mono;
    final ratio = sampleRate / 8000.0;
    final outLen = (mono.length / ratio).floor();
    final out = Int16List(outLen);
    for (var i = 0; i < outLen; i++) {
      out[i] = mono[(i * ratio).floor().clamp(0, mono.length - 1)];
    }
    return out;
  }

  Future<void> markVoicemailRead(
    String id,
    bool isRead, {
    String folder = 'INBOX',
  }) async {
    final c = _client;
    if (c is OomaMobileClient) {
      await c.markVoicemailRead(id, isRead: isRead, folder: folder);
    } else {
      await c.markVoicemailRead(id, isRead: isRead);
    }
    _voicemails = await _client.getVoicemails();
    _teloStatus = await _client.getTeloStatus();
    notifyListeners();
  }

  Future<void> deleteVoicemail(String id, {String folder = 'INBOX'}) async {
    if (_playingVoicemailId == id) await stopVoicemail();
    final c = _client;
    if (c is OomaMobileClient) {
      await c.deleteVoicemail(id, folder: folder);
    } else {
      await c.deleteVoicemail(id);
    }
    _voicemails = await _client.getVoicemails();
    _teloStatus = await _client.getTeloStatus();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelSipReconnect();
    _vmTimer?.cancel();
    if (_vmAudio != null) unawaited(_vmAudio!.stop());
    _callTimer?.cancel();
    _callSub?.cancel();
    _sipLogSub?.cancel();
    unawaited(_toneGenerator.stop());
    if (_mcpServer != null) {
      unawaited(_mcpServer!.stop());
    }
    _callEngine.dispose();
    super.dispose();
  }
}
