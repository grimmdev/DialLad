import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'models/call_engine_config.dart';
import 'models/ooma_call_log.dart';
import 'models/ooma_contact.dart';
import 'models/ooma_session.dart';
import 'models/ooma_telo_status.dart';
import 'models/ooma_voicemail.dart';
import 'ooma_client.dart';

/// Optional configuration for the two-phase `ooauth` login flow.
///
/// The private signing algorithm/key is intentionally NOT hardcoded in this
/// open-source package. Provide custom callbacks to enable username/password
/// sign-in, or use [OomaMobileClient.loginWithToken] with an existing token.
class OomaSigningConfig {
  const OomaSigningConfig({
    required this.deviceId,
    required this.signRequestToken,
    required this.signSession,
    this.appId = 'iphone_app',
    this.versionId = '462377',
    this.expireInSeconds = 2592000,
  });

  final String deviceId;
  final String appId;
  final String versionId;
  final int expireInSeconds;
  final String Function(String timeUs, String deviceId, String appId, String versionId)
      signRequestToken;
  final String Function(String requestToken, String requestSecret, String username, String password)
      signSession;
}

/// Adapter for the official Ooma mobile app (`com.ooma.mobile2`) APIs.
///
/// Endpoints and JSON schemas are documented in `docs/API_SPEC.md`.
class OomaMobileClient implements OomaClient {
  OomaMobileClient({
    Uri? baseUri,
    Uri? portalUri,
    http.Client? httpClient,
    OomaSession? initialSession,
    this.signingConfig,
  })  : baseUri = baseUri ?? Uri.parse('https://apiv2-res.ooma.com'),
        portalUri = portalUri ?? Uri.parse('https://my.ooma.com'),
        _http = httpClient ?? http.Client(),
        _session = initialSession;

  static const _defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) DialLad/0.1';

  final Uri baseUri;
  final Uri portalUri;
  final http.Client _http;
  final OomaSigningConfig? signingConfig;
  OomaSession? _session;

  /// Discovered endpoints on `https://apiv2-res.ooma.com` (see `docs/API_SPEC.md`).
  static const Map<String, String> routes = {
    'config': '/config',
    'sessions': '/v1/sessions',
    'requestToken': '/v1/ooauth/request_token',
    'resetPassword': '/v1/login/reset_password',
    'accountProfile': '/v1/account/profile',
    'accountSecurity': '/v1/account/security',
    'callLogs': '/v1/res/call_logs',
    'voicemailFolders': '/v1/res/voicemail/folders',
    'voicemailMessages': '/v1/res/voicemail/messages',
    'voicemailInFolder': '/v1/res/voicemail/messages/in_folder',
    'contacts': '/v1/res/contacts/',
    'contactsAddOrMerge': '/v1/res/contacts/add_or_merge',
    'prefsAvailableHours': '/v1/res/preferences/available_hours',
    'prefsBlacklist': '/v1/res/preferences/blacklist',
    'prefsBlacklistEntries': '/v1/res/preferences/blacklist/entries',
    'prefsBlacklistSettings': '/v1/res/preferences/blacklist/settings',
    'prefsCallForwarding': '/v1/res/preferences/call_forwarding',
    'prefsOomaMobile': '/v1/res/preferences/ooma_mobile',
    'prefsPhoneNumbers': '/v1/res/preferences/phone_numbers',
    'prefsPrivacy': '/v1/res/preferences/privacy',
    'prefsVoicemail': '/v1/res/preferences/voicemail',
    'notificationRegister': '/v1/notification/register',
    'notificationSend': '/v1/notification/send',
    'cellularCall': '/v1/notification/proxy/cellular/call',
    'cellularPrefs': '/v1/notification/proxy/cellular/prefs',
    'cellularVerification': '/v1/notification/proxy/cellular/verification',
    'addonsOrderOptions': '/v1/addons/order/options',
  };

  @override
  String get adapterName => 'com.ooma.mobile2 Live API';

  @override
  OomaSession? get currentSession => _session;

  /// Authenticates using an existing live `access_token` and validates it
  /// against `GET /v1/account/profile`.
  Future<OomaSession> loginWithToken({
    required String accessToken,
    String? phoneNumberHint,
  }) async {
    final token = accessToken.trim();
    if (token.isEmpty) {
      throw ArgumentError.value(accessToken, 'accessToken', 'Cannot be empty');
    }
    _session = OomaSession(
      phoneNumber: phoneNumberHint ?? '',
      displayName: 'Ooma Account',
      adapterName: adapterName,
      sessionToken: token,
    );
    try {
      final profile = await getProfile();
      final spn = (profile['spn'] ?? phoneNumberHint ?? '').toString();
      final first = (profile['first_name'] ?? '').toString().trim();
      final last = (profile['last_name'] ?? '').toString().trim();
      final fullName = '$first $last'.trim();
      _session = OomaSession(
        phoneNumber: spn,
        displayName: fullName.isEmpty ? 'Ooma Household' : fullName,
        adapterName: adapterName,
        sessionToken: token,
        expiresAt: DateTime.now().add(const Duration(days: 30)),
      );
      return _session!;
    } catch (_) {
      _session = null;
      rethrow;
    }
  }

  @override
  Future<OomaSession> login({
    required String phoneNumber,
    required String password,
    bool rememberMe = true,
  }) async {
    final cfg = signingConfig;
    if (cfg != null) {
      return _loginViaOoauth(
        phoneNumber: phoneNumber,
        password: password,
        cfg: cfg,
      );
    }
    return _loginViaPortalCookie(
      phoneNumber: phoneNumber,
      password: password,
      rememberMe: rememberMe,
    );
  }

  /// Authenticates via `https://my.ooma.com/login` (Rails CSRF form) and uses
  /// the returned `token` cookie directly as the `apiv2-res.ooma.com` `access_token`.
  Future<OomaSession> _loginViaPortalCookie({
    required String phoneNumber,
    required String password,
    bool rememberMe = true,
  }) async {
    final loginUrl = portalUri.replace(path: '/login');
    final getRes = await _http.get(
      loginUrl,
      headers: const {'User-Agent': _defaultUserAgent},
    );
    if (getRes.statusCode < 200 || getRes.statusCode >= 300) {
      throw http.ClientException(
        'GET /login failed with HTTP ${getRes.statusCode}',
        loginUrl,
      );
    }

    final csrfMatch = RegExp(
      r'name="authenticity_token"\s+value="([^"]+)"',
    ).firstMatch(getRes.body);
    if (csrfMatch == null) {
      throw StateError('Could not find authenticity_token on my.ooma.com/login.');
    }
    final csrfToken = csrfMatch.group(1)!;
    final cookieMap = <String, String>{};
    _mergeSetCookieHeader(cookieMap, getRes.headers['set-cookie']);

    final normalizedPhone = phoneNumber.replaceAll(RegExp(r'\D'), '');
    final postReq = http.Request('POST', loginUrl)
      ..followRedirects = false
      ..headers.addAll({
        'User-Agent': _defaultUserAgent,
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Content-Type': 'application/x-www-form-urlencoded',
        'Origin': portalUri.origin,
        'Referer': loginUrl.toString(),
        if (cookieMap.isNotEmpty)
          'Cookie': cookieMap.entries.map((e) => '${e.key}=${e.value}').join('; '),
      })
      ..bodyFields = {
        'authenticity_token': csrfToken,
        'username': normalizedPhone.isEmpty ? phoneNumber.trim() : normalizedPhone,
        'password': password,
        if (rememberMe) 'remember_me': 'on',
      };

    final streamed = await _http.send(postReq);
    var res = await http.Response.fromStream(streamed);
    _mergeSetCookieHeader(cookieMap, res.headers['set-cookie']);

    // Follow up to 5 redirects manually so cookies (including `token`) set on
    // `/dashboard` or intermediate hops are preserved.
    var hops = 0;
    var lastLocation = res.headers['location'];
    while (!cookieMap.containsKey('token') &&
        (res.statusCode == 301 ||
            res.statusCode == 302 ||
            res.statusCode == 303 ||
            res.statusCode == 307 ||
            res.statusCode == 308) &&
        lastLocation != null &&
        hops < 5) {
      hops++;
      final nextUri = res.request?.url.resolve(lastLocation) ??
          portalUri.resolve(lastLocation);
      final hopReq = http.Request('GET', nextUri)
        ..followRedirects = false
        ..headers.addAll({
          'User-Agent': _defaultUserAgent,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Referer': loginUrl.toString(),
          if (cookieMap.isNotEmpty)
            'Cookie': cookieMap.entries.map((e) => '${e.key}=${e.value}').join('; '),
        });
      final hopStream = await _http.send(hopReq);
      res = await http.Response.fromStream(hopStream);
      _mergeSetCookieHeader(cookieMap, res.headers['set-cookie']);
      lastLocation = res.headers['location'];
    }

    final apiToken = cookieMap['token'];
    if (apiToken == null || apiToken.isEmpty) {
      final seenNames = cookieMap.keys.toList()..sort();
      throw StateError(
        'Login did not return an Ooma token cookie '
        '(HTTP ${res.statusCode}, location: ${lastLocation ?? 'none'}, '
        'cookies seen: $seenNames). Check your phone number and password.',
      );
    }

    return loginWithToken(
      accessToken: apiToken,
      phoneNumberHint: normalizedPhone.isEmpty ? phoneNumber.trim() : normalizedPhone,
    );
  }

  static void _mergeSetCookieHeader(
    Map<String, String> target,
    String? headerValue,
  ) {
    if (headerValue == null || headerValue.isEmpty) return;
    // Split multiple Set-Cookie values while ignoring commas inside Expires dates.
    final parts = headerValue.split(RegExp(r',(?=\s*[A-Za-z0-9_\-]+=)'));
    for (final part in parts) {
      final firstPair = part.split(';').first.trim();
      final eq = firstPair.indexOf('=');
      if (eq <= 0) continue;
      final name = firstPair.substring(0, eq).trim();
      final value = firstPair.substring(eq + 1).trim();
      target[name] = value;
    }
  }

  Future<OomaSession> _loginViaOoauth({
    required String phoneNumber,
    required String password,
    required OomaSigningConfig cfg,
  }) async {
    final timeUs = DateTime.now().microsecondsSinceEpoch.toString();
    final rtSig = cfg.signRequestToken(timeUs, cfg.deviceId, cfg.appId, cfg.versionId);
    final rtUri = baseUri.replace(
      path: routes['requestToken']!,
      queryParameters: {
        'time': timeUs,
        'hard_id': cfg.deviceId,
        'app_id': cfg.appId,
        'signature': rtSig,
        'version_id': cfg.versionId,
      },
    );
    final rtRes = await _http.get(
      rtUri,
      headers: const {'User-Agent': _defaultUserAgent, 'Accept': 'application/json'},
    );
    if (rtRes.statusCode < 200 || rtRes.statusCode >= 300) {
      throw http.ClientException(
        'GET ${rtUri.path} failed with HTTP ${rtRes.statusCode}',
        rtUri,
      );
    }
    final rtJson = jsonDecode(rtRes.body) as Map<String, dynamic>;
    final requestToken = rtJson['request_token'] as String;
    final requestSecret = rtJson['request_secret'] as String;

    final sessSig = cfg.signSession(requestToken, requestSecret, phoneNumber, password);
    final sessUri = baseUri.replace(
      path: routes['sessions']!,
      queryParameters: {
        'request_token': requestToken,
        'username': phoneNumber,
        'password': password,
        'expire_in': '${cfg.expireInSeconds}',
        'signature': sessSig,
      },
    );
    final sessRes = await _http.get(
      sessUri,
      headers: const {'User-Agent': _defaultUserAgent, 'Accept': 'application/json'},
    );
    if (sessRes.statusCode < 200 || sessRes.statusCode >= 300) {
      throw http.ClientException(
        'GET ${sessUri.path} failed with HTTP ${sessRes.statusCode}',
        sessUri,
      );
    }
    final sessJson = jsonDecode(sessRes.body) as Map<String, dynamic>;
    final accessToken = sessJson['access_token'] as String;
    final spn = (sessJson['spn'] ?? phoneNumber).toString();
    return loginWithToken(accessToken: accessToken, phoneNumberHint: spn);
  }

  @override
  Future<void> logout() async {
    _session = null;
  }

  @override
  Future<OomaTeloStatus> getTeloStatus() async {
    final results = await Future.wait([
      getProfile(),
      getVoicemailFolders(),
      getCallLogs(callType: 'mobile', days: 10),
    ]);
    final profile = results[0] as Map<String, dynamic>;
    final folders = results[1] as List<Map<String, dynamic>>;
    final logs = results[2] as List<OomaCallLog>;

    var unreadVm = 0;
    for (final f in folders) {
      if ((f['name'] as String? ?? '').toUpperCase() == 'INBOX') {
        unreadVm = (f['new_messages'] as num?)?.toInt() ?? 0;
      }
    }
    final missed = logs.where((c) => c.direction == OomaCallDirection.missed).length;
    final online = (profile['status'] as String? ?? '').toUpperCase() == 'LIVE';
    final tier = (profile['service_level'] as String? ?? 'residential').toString();

    return OomaTeloStatus(
      online: online,
      firmwareVersion: 'Service: $tier',
      prepaidBalanceCents: 0,
      estimatedSavingsCents: 0,
      unreadVoicemails: unreadVm,
      missedCalls: missed,
    );
  }

  Uri _buildUri(String path, [Map<String, String>? query]) {
    final token = _session?.sessionToken;
    final params = <String, String>{
      if (query != null) ...query,
      if (token != null && token.isNotEmpty) 'access_token': token,
    };
    return baseUri.replace(
      path: path,
      queryParameters: params.isEmpty ? null : params,
    );
  }

  void _requireToken() {
    if (_session?.sessionToken == null || _session!.sessionToken!.isEmpty) {
      throw StateError('OomaMobileClient requires an active access_token.');
    }
  }

  Future<Map<String, dynamic>> _getJson(
    String path, [
    Map<String, String>? query,
  ]) async {
    _requireToken();
    final uri = _buildUri(path, query);
    final res = await _http.get(
      uri,
      headers: const {
        'User-Agent': _defaultUserAgent,
        'Accept': 'application/json',
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw http.ClientException(
        'GET ${uri.path} failed with HTTP ${res.statusCode}',
        uri,
      );
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Fetches the authenticated user's profile (`GET /v1/account/profile`).
  Future<Map<String, dynamic>> getProfile() async {
    final decoded = await _getJson(routes['accountProfile']!);
    return (decoded['profile'] as Map<String, dynamic>? ?? const {});
  }

  /// Fetches mobile calling preferences (`GET /v1/res/preferences/ooma_mobile`).
  Future<Map<String, dynamic>> getMobilePreferences() async {
    final decoded = await _getJson(routes['prefsOomaMobile']!);
    return (decoded['ooma_mobile'] as Map<String, dynamic>? ?? const {});
  }

  /// Fetches blocklist settings & entries (`GET /v1/res/preferences/blacklist`).
  Future<Map<String, dynamic>> getBlacklist() async {
    final decoded = await _getJson(routes['prefsBlacklist']!);
    return (decoded['blacklist'] as Map<String, dynamic>? ?? const {});
  }

  Future<Map<String, dynamic>> _putJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    _requireToken();
    final uri = _buildUri(path);
    final res = await _http.put(
      uri,
      headers: const {
        'User-Agent': _defaultUserAgent,
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(body),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw http.ClientException(
        'PUT ${uri.path} failed with HTTP ${res.statusCode}',
        uri,
      );
    }
    if (res.body.trim().isEmpty) return const {};
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Fetches call forwarding preferences (`GET /v1/res/preferences/call_forwarding`).
  Future<Map<String, dynamic>> getCallForwarding() =>
      _getJson(routes['prefsCallForwarding']!);

  /// Updates call forwarding preferences (`PUT /v1/res/preferences/call_forwarding`).
  Future<Map<String, dynamic>> updateCallForwarding(
    Map<String, dynamic> payload,
  ) =>
      _putJson(routes['prefsCallForwarding']!, payload);

  /// Fetches privacy preferences (`GET /v1/res/preferences/privacy`).
  Future<Map<String, dynamic>> getPrivacyPreferences() async {
    final decoded = await _getJson(routes['prefsPrivacy']!);
    return (decoded['privacy'] as Map<String, dynamic>? ?? const {});
  }

  /// Updates mobile calling preferences (`PUT /v1/res/preferences/ooma_mobile`).
  Future<Map<String, dynamic>> updateMobilePreferences(
    Map<String, dynamic> mobilePrefs,
  ) =>
      _putJson(routes['prefsOomaMobile']!, {'ooma_mobile': mobilePrefs});

  /// Updates privacy preferences (`PUT /v1/res/preferences/privacy`).
  Future<Map<String, dynamic>> updatePrivacyPreferences(
    Map<String, dynamic> privacyPrefs,
  ) =>
      _putJson(routes['prefsPrivacy']!, {'privacy': privacyPrefs});

  /// Updates blacklist settings (`PUT /v1/res/preferences/blacklist/settings`).
  Future<Map<String, dynamic>> updateBlacklistSettings(
    Map<String, dynamic> settings,
  ) =>
      _putJson(routes['prefsBlacklistSettings']!, {'settings': settings});

  /// Fetches voicemail preferences (`GET /v1/res/preferences/voicemail`).
  Future<Map<String, dynamic>> getVoicemailPreferences() async {
    final decoded = await _getJson(routes['prefsVoicemail']!);
    return (decoded['voicemail'] as Map<String, dynamic>? ?? const {});
  }

  /// Updates voicemail preferences (`PUT /v1/res/preferences/voicemail`).
  Future<Map<String, dynamic>> updateVoicemailPreferences({
    required bool monitoring,
    required int pickupTime,
    required int minimumDuration,
  }) =>
      _putJson(routes['prefsVoicemail']!, {
        'voicemail': {
          'monitoring': monitoring,
          'pickup_time': pickupTime,
          'minimum_duration': minimumDuration,
        },
      });

  /// Fetches quiet/available hours (`GET /v1/res/preferences/available_hours`).
  Future<Map<String, dynamic>> getAvailableHours() async {
    final decoded = await _getJson(routes['prefsAvailableHours']!);
    return (decoded['available_hours'] as Map<String, dynamic>? ?? const {});
  }

  /// Fetches account phone numbers (`GET /v1/res/preferences/phone_numbers`).
  Future<Map<String, dynamic>> getPhoneNumbers() =>
      _getJson(routes['prefsPhoneNumbers']!);

  /// Fetches voicemail folder counts (`GET /v1/res/voicemail/folders`).
  Future<List<Map<String, dynamic>>> getVoicemailFolders() async {
    final decoded = await _getJson(routes['voicemailFolders']!);
    final raw = (decoded['folders'] as List<dynamic>? ?? const []);
    return raw.cast<Map<String, dynamic>>();
  }

  @override
  Future<List<OomaVoicemail>> getVoicemails({
    String folder = 'INBOX',
    int startIndex = 0,
    int count = 10,
  }) async {
    final normalizedFolder = folder == 'inbox' ? 'INBOX' : folder;
    final path = '${routes['voicemailInFolder']!}/$normalizedFolder';
    final decoded = await _getJson(path, {
      'start_index': '$startIndex',
      'count': '$count',
    });
    final raw = (decoded['messages'] as List<dynamic>? ?? const []);
    return [
      for (var i = 0; i < raw.length; i++)
        _parseVoicemail(raw[i] as Map<String, dynamic>, normalizedFolder, i),
    ];
  }

  OomaVoicemail _parseVoicemail(
    Map<String, dynamic> item,
    String folder,
    int index,
  ) {
    final id = (item['id'] ?? '$index').toString();
    final startStr = (item['start_time'] ?? item['timestamp'] ?? '').toString();
    return OomaVoicemail(
      id: id,
      fromNumber: (item['from'] ?? item['remote_number'] ?? '').toString(),
      fromName: item['from_name'] as String? ?? item['remote_name'] as String?,
      timestamp: DateTime.tryParse(startStr) ?? DateTime.fromMillisecondsSinceEpoch(0),
      duration: Duration(seconds: (item['duration'] as num?)?.toInt() ?? 0),
      transcript: item['transcript'] as String?,
      isRead: !(item['is_new'] as bool? ?? false),
      folder: folder,
    );
  }

  /// Fetches and merges both `mobile` and `home` call logs, newest-first.
  Future<List<OomaCallLog>> getAllCallLogs({
    OomaCallDirection? filter,
    int days = 30,
  }) async {
    final results = await Future.wait([
      getCallLogs(filter: filter, callType: 'mobile', days: days),
      getCallLogs(filter: filter, callType: 'home', days: days),
    ]);
    final merged = [...results[0], ...results[1]]
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return merged;
  }

  @override
  Future<List<OomaCallLog>> getCallLogs({
    OomaCallDirection? filter,
    String callType = 'mobile',
    int days = 30,
  }) async {
    final decoded = await _getJson(
      routes['callLogs']!,
      {'call_type': callType, 'days': '$days'},
    );
    final rawList = (decoded['call_logs'] as List<dynamic>? ?? const []);
    final logs = <OomaCallLog>[];
    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i] as Map<String, dynamic>;
      final typeStr = (item['type'] as String? ?? 'incoming').toLowerCase();
      final direction = switch (typeStr) {
        'outgoing' => OomaCallDirection.outgoing,
        'missed' => OomaCallDirection.missed,
        _ => OomaCallDirection.incoming,
      };
      if (filter != null && direction != filter) continue;

      final remoteName = (item['remote_name'] as String?)?.trim();
      final startTimeStr = item['start_time'] as String? ?? '';
      final hasOffset = startTimeStr.endsWith('Z') ||
          RegExp(r'[+-]\d{2}:\d{2}$').hasMatch(startTimeStr);
      final parsedTime = DateTime.tryParse(
            hasOffset || startTimeStr.isEmpty ? startTimeStr : '${startTimeStr}Z',
          ) ??
          DateTime.fromMillisecondsSinceEpoch(0);
      logs.add(
        OomaCallLog(
          id: '$callType-$i-$startTimeStr',
          line: callType == 'home' ? 'Home' : 'Mobile',
          direction: direction,
          phoneNumber: (item['remote_number'] as String?) ?? '',
          contactName: (remoteName == null || remoteName.isEmpty) ? null : remoteName,
          timestamp: parsedTime,
          duration: Duration(seconds: (item['duration'] as num?)?.toInt() ?? 0),
        ),
      );
    }
    logs.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return logs;
  }

  /// Downloads voicemail audio bytes (follows Ooma's two-step JSON redirect
  /// returning `{"success":true,"url":"https://.../vm_*.mp3"}`).
  Future<({Uint8List bytes, String contentType})> downloadVoicemailAudio(
    String id, {
    String folder = 'INBOX',
  }) async {
    _requireToken();
    final normalizedFolder = folder == 'inbox' ? 'INBOX' : folder;

    final decoded = await _getJson(
      '${routes['voicemailInFolder']!}/$normalizedFolder',
      {'start_index': '0', 'count': '20'},
    );
    final raw = (decoded['messages'] as List<dynamic>? ?? const []);
    String? firstPath;
    for (final item in raw) {
      if (item is Map<String, dynamic> && (item['id'] ?? '').toString() == id) {
        for (final k in const [
          'recording_url',
          'audio_url',
          'media_url',
          'file_url',
          'recording',
          'url',
          'href',
          'path',
        ]) {
          final v = item[k];
          if (v is String && v.trim().isNotEmpty) {
            firstPath = v.trim();
            break;
          }
        }
        break;
      }
    }

    if (firstPath == null || firstPath.isEmpty) {
      throw http.ClientException('Voicemail $id has no recording URL.');
    }

    final firstUri = firstPath.startsWith('http')
        ? Uri.parse(firstPath)
        : _buildUri(firstPath.startsWith('/') ? firstPath : '/$firstPath');
    final firstRes = await _http.get(
      firstUri,
      headers: const {
        'User-Agent': _defaultUserAgent,
        'Accept': 'application/json, audio/*, */*',
      },
    );
    if (firstRes.statusCode < 200 || firstRes.statusCode >= 300) {
      throw http.ClientException(
        'GET ${firstUri.path} failed with HTTP ${firstRes.statusCode}',
        firstUri,
      );
    }

    final firstCt = (firstRes.headers['content-type'] ?? '').toLowerCase();
    if (!firstCt.contains('json')) {
      return (
        bytes: firstRes.bodyBytes,
        contentType: firstCt.isEmpty ? 'audio/mpeg' : firstCt,
      );
    }

    final jsonBody = jsonDecode(firstRes.body);
    final audioUrl = (jsonBody is Map<String, dynamic>)
        ? (jsonBody['url'] as String?)?.trim()
        : null;
    if (audioUrl == null || audioUrl.isEmpty) {
      throw http.ClientException('Voicemail response missing audio URL.');
    }

    final audioRes = await _http.get(
      Uri.parse(audioUrl),
      headers: const {
        'User-Agent': _defaultUserAgent,
        'Accept': 'audio/mpeg, audio/*, */*',
      },
    );
    if (audioRes.statusCode < 200 || audioRes.statusCode >= 300) {
      throw http.ClientException(
        'GET voicemail MP3 failed with HTTP ${audioRes.statusCode}',
        Uri.parse(audioUrl),
      );
    }
    return (
      bytes: audioRes.bodyBytes,
      contentType: audioRes.headers['content-type'] ?? 'audio/mpeg',
    );
  }

  Future<Map<String, dynamic>> _deleteJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    _requireToken();
    final uri = _buildUri(path);
    final req = http.Request('DELETE', uri)
      ..headers.addAll(const {
        'User-Agent': _defaultUserAgent,
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      })
      ..body = jsonEncode(body);
    final streamed = await _http.send(req);
    final res = await http.Response.fromStream(streamed);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw http.ClientException(
        'DELETE ${uri.path} failed with HTTP ${res.statusCode}',
        uri,
      );
    }
    if (res.body.trim().isEmpty) return const {};
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  @override
  Future<void> markVoicemailRead(
    String id, {
    required bool isRead,
    String folder = 'INBOX',
  }) async {
    final normalizedFolder = folder == 'inbox' ? 'INBOX' : folder;
    await _putJson(routes['voicemailMessages']!, {
      'messages': [
        {'id': id, 'folder': normalizedFolder, 'is_new': !isRead},
      ],
    });
  }

  @override
  Future<void> deleteVoicemail(
    String id, {
    String folder = 'INBOX',
  }) async {
    final normalizedFolder = folder == 'inbox' ? 'INBOX' : folder;
    await _deleteJson(routes['voicemailMessages']!, {
      'messages': [
        {'id': id, 'folder': normalizedFolder},
      ],
    });
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    _requireToken();
    final uri = _buildUri(path);
    final res = await _http.post(
      uri,
      headers: const {
        'User-Agent': _defaultUserAgent,
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(body),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw http.ClientException(
        'POST ${uri.path} failed with HTTP ${res.statusCode}',
        uri,
      );
    }
    if (res.body.trim().isEmpty) return const {};
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Adds or merges a contact (`POST /v1/res/contacts/add_or_merge`).
  Future<Map<String, dynamic>> addContact({
    required String name,
    required String phoneNumber,
    String? label,
    String? email,
  }) {
    final parts = name.trim().split(RegExp(r'\s+'));
    final firstName = parts.isNotEmpty ? parts.first : name.trim();
    final lastName = parts.length > 1 ? parts.sublist(1).join(' ') : '';
    final digits = phoneNumber.replaceAll(RegExp(r'\D'), '');
    return _postJson(routes['contactsAddOrMerge']!, {
      'contact': {
        'first_name': firstName,
        'last_name': lastName,
        'name': name.trim(),
        'phone_numbers': [
          {
            'number': digits.isEmpty ? phoneNumber.trim() : digits,
            'type': (label == null || label.trim().isEmpty) ? 'home' : label.trim().toLowerCase(),
          },
        ],
        if (email != null && email.trim().isNotEmpty) 'emails': [email.trim()],
      },
    });
  }

  @override
  Future<List<OomaContact>> getContacts() async {
    final decoded = await _getJson(routes['contacts']!);
    final raw = (decoded['contacts'] as List<dynamic>? ?? const []);
    final out = <OomaContact>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i] as Map<String, dynamic>;
      final first = (item['first_name'] ?? '').toString().trim();
      final last = (item['last_name'] ?? '').toString().trim();
      final combined = '$first $last'.trim();
      final name = (item['name'] ?? item['display_name'] ?? combined)
          .toString()
          .trim();

      var phone = (item['phone_number'] ?? item['number'] ?? '').toString();
      String? label;
      final phones = item['phone_numbers'];
      if (phones is List && phones.isNotEmpty) {
        final p0 = phones.first;
        if (p0 is Map) {
          phone = (p0['number'] ?? p0['phone_number'] ?? phone).toString();
          label = p0['type']?.toString();
        } else {
          phone = p0.toString();
        }
      }

      String? email;
      final emails = item['emails'];
      if (emails is List && emails.isNotEmpty) {
        email = emails.first.toString();
      } else if (item['email'] != null) {
        email = item['email'].toString();
      }

      out.add(
        OomaContact(
          id: (item['id'] ?? '$i').toString(),
          name: name.isEmpty ? phone : name,
          phoneNumber: phone,
          label: label,
          email: email,
        ),
      );
    }
    return out;
  }

  @override
  Future<CallEngineConfig> getCallEngineConfig() async {
    return CallEngineConfig(
      protocol: 'sip',
      serverHost: 'sip.oomamobile.com',
      // Port 5061 on sip.oomamobile.com currently only accepts TLS 1.0, which
      // Dart BoringSSL rejects. Port 5060 (TCP) responds with SIP/2.0 200 OK.
      serverPort: 5060,
      realm: 'oomamobile.com',
      username: _session?.phoneNumber,
      transport: 'tcp',
      stunServers: const ['stun.oomamobile.com'],
      dnsServers: const ['ns1.ooma.com', 'ns2.ooma.com'],
    );
  }
}
