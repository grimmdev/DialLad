import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ooma_client/ooma_client.dart';

import 'android_audio_io.dart';
import 'local_mcp_server.dart';
import 'session_store.dart';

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
      unawaited(tryRestoreSession());
    }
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

  Future<void> markVoicemailRead(String id, bool isRead) async {
    await _client.markVoicemailRead(id, isRead: isRead);
    _voicemails = await _client.getVoicemails();
    _teloStatus = await _client.getTeloStatus();
    notifyListeners();
  }

  Future<void> deleteVoicemail(String id) async {
    await _client.deleteVoicemail(id);
    _voicemails = await _client.getVoicemails();
    _teloStatus = await _client.getTeloStatus();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelSipReconnect();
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
