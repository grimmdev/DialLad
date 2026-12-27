import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ooma_client/ooma_client.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'config.dart';
import 'mcp.dart';
import 'secret_box.dart';
import 'security.dart';
import 'webhooks.dart';
import 'ws_audio_io.dart';

/// Secure REST + WebSocket gateway wrapping `OomaMobileClient` & `SipCallEngine`.
class DialLadServer {
  DialLadServer({
    required this.config,
    OomaMobileClient? oomaClient,
    SipCallEngine? callEngine,
    WebhookDispatcher? webhooks,
  })  : _ooma = oomaClient ?? OomaMobileClient(),
        _wsAudio = WebSocketAudioIO(),
        _secretBox = SecretBox(config.encryptionKey),
        _stateFile = File('${config.dataDir}${Platform.pathSeparator}state.enc'),
        _webhooks = webhooks ??
            WebhookDispatcher(
              url: config.webhookUrl,
              secret: config.webhookSecret,
            ) {
    _sip = callEngine ?? SipCallEngine(audioIO: _wsAudio);
    _mcp = McpHandler(
      ooma: _ooma,
      sip: _sip,
      getCallState: () => _callState,
      allowCalls: config.mcpAllowCalls,
      allowPrefsWrite: config.mcpAllowPrefsWrite,
    );
    _callSub = _sip.stateStream.listen(_onSipState);
  }

  final ServerConfig config;
  final OomaMobileClient _ooma;
  final WebSocketAudioIO _wsAudio;
  late final SipCallEngine _sip;
  final SecretBox _secretBox;
  final File _stateFile;
  final WebhookDispatcher _webhooks;
  late final McpHandler _mcp;
  final RateLimiter _loginLimiter = RateLimiter(maxAttempts: 8);
  final Set<WebSocketChannel> _wsClients = {};
  final DateTime _startedAt = DateTime.now().toUtc();

  StreamSubscription<CallState>? _callSub;
  Timer? _sipReconnectTimer;
  int _sipReconnectAttempts = 0;
  bool _sipConnecting = false;
  bool _disposed = false;

  CallState _callState = CallState.idle;
  OomaTeloStatus? _lastStatus;

  Future<void> bootstrap() async {
    String? token = config.oomaAccessToken;
    String? phone = config.oomaPhoneNumber;
    if (token == null || token.isEmpty) {
      final saved = await _secretBox.loadJson(_stateFile);
      token = saved?['access_token'] as String?;
      phone = saved?['phone_number'] as String?;
    }
    if (token != null && token.isNotEmpty) {
      await _ooma.loginWithToken(
        accessToken: token,
        phoneNumberHint: phone,
      );
      _lastStatus = await _ooma.getTeloStatus();
      unawaited(connectSip());
    }
  }

  void _onSipState(CallState next) {
    _callState = next;
    final payload = {
      'state': next.name,
      'activeNumber': _sip.activeNumber,
      'callerName': _sip.activeCallerName,
    };
    if (next == CallState.ready) {
      _sipReconnectAttempts = 0;
      _cancelSipReconnect();
    } else if (next == CallState.registering) {
      _cancelSipReconnect();
    } else if (next == CallState.incomingRinging) {
      _broadcast('incoming_call', payload);
      unawaited(_webhooks.emit('incoming_call', payload));
    } else if (next == CallState.active) {
      unawaited(_webhooks.emit('call_answered', payload));
    } else if (next == CallState.ended) {
      unawaited(_webhooks.emit('call_ended', payload));
    } else if (next == CallState.idle &&
        _ooma.currentSession != null &&
        !_disposed) {
      _scheduleSipReconnect();
    }
    _broadcast('sip_state', payload);
    unawaited(_webhooks.emit('sip_state_changed', payload));
  }

  void _cancelSipReconnect() {
    _sipReconnectTimer?.cancel();
    _sipReconnectTimer = null;
  }

  void _scheduleSipReconnect() {
    if (_disposed || _ooma.currentSession == null || _sipConnecting) return;
    if (_sipReconnectTimer != null) return;
    const delays = [3, 6, 12, 20, 30];
    final secs = delays[_sipReconnectAttempts.clamp(0, delays.length - 1)];
    _sipReconnectAttempts++;
    _sipReconnectTimer = Timer(Duration(seconds: secs), () {
      _sipReconnectTimer = null;
      if (!_disposed &&
          _ooma.currentSession != null &&
          _callState == CallState.idle) {
        unawaited(connectSip());
      }
    });
  }

  Future<void> connectSip() async {
    if (_disposed || _ooma.currentSession == null || _sipConnecting) return;
    _cancelSipReconnect();
    _sipConnecting = true;
    try {
      final baseCfg = await _ooma.getCallEngineConfig();
      final rawPhone =
          (baseCfg.username ?? _ooma.currentSession?.phoneNumber ?? '')
              .replaceAll(RegExp(r'\D'), '');
      final sipUser = rawPhone.length == 10 ? '1$rawPhone' : rawPhone;
      final prefs = await _ooma.getMobilePreferences();
      final ha1 = prefs['hash_a'] as String?;
      if (ha1 == null || ha1.isEmpty) {
        return;
      }
      await _sip.initialize(
        CallEngineConfig(
          protocol: baseCfg.protocol,
          serverHost: baseCfg.serverHost,
          serverPort: baseCfg.serverPort,
          realm: baseCfg.realm,
          username: sipUser,
          password: ha1,
          passwordIsHa1: true,
          transport: baseCfg.transport,
          stunServers: baseCfg.stunServers,
          dnsServers: baseCfg.dnsServers,
        ),
      );
    } catch (_) {
      _scheduleSipReconnect();
    } finally {
      _sipConnecting = false;
    }
  }

  void _broadcast(String event, Map<String, dynamic> data) {
    final frame = jsonEncode({
      'event': event,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'data': data,
    });
    for (final ws in List<WebSocketChannel>.from(_wsClients)) {
      try {
        ws.sink.add(frame);
      } catch (_) {
        _wsClients.remove(ws);
      }
    }
  }

  Response _json(Object body, {int status = 200}) => Response(
        status,
        body: jsonEncode(body),
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );

  Future<Map<String, dynamic>> _readJson(Request req) async {
    final raw = await req.readAsString();
    if (raw.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
  }

  String? _authenticate(Request req) {
    final apiKey = req.headers['x-api-key'];
    if (apiKey != null && apiKey.isNotEmpty) {
      final hash = sha256Hex(apiKey);
      for (final allowed in config.apiKeyHashes) {
        if (constantTimeEquals(hash, allowed)) return 'api_key';
      }
    }

    final auth = req.headers['authorization'];
    if (auth != null && auth.startsWith('Bearer ')) {
      final token = auth.substring(7).trim();
      final claims = verifyJwt(token, config.jwtSecret);
      if (claims != null) return claims['sub']?.toString() ?? 'user';
    }

    // Allow WebSocket clients to pass `?token=` when headers aren't available.
    if (req.url.path == 'api/events' || req.url.path == 'api/sip/audio') {
      final qToken = req.url.queryParameters['token'];
      if (qToken != null && qToken.isNotEmpty) {
        final claims = verifyJwt(qToken, config.jwtSecret);
        if (claims != null) return claims['sub']?.toString() ?? 'user';
      }
    }
    return null;
  }

  Middleware _securityHeadersMiddleware() {
    return (Handler inner) {
      return (Request req) async {
        final origin = req.headers['origin'];
        final originAllowed = origin != null &&
            config.allowedOrigins.contains(origin);

        if (req.method == 'OPTIONS') {
          return Response.ok(
            '',
            headers: {
              if (originAllowed) 'access-control-allow-origin': origin,
              if (originAllowed)
                'access-control-allow-headers':
                    'authorization,content-type,x-api-key',
              if (originAllowed)
                'access-control-allow-methods': 'GET,POST,PUT,DELETE,OPTIONS',
              'vary': 'Origin',
            },
          );
        }

        final res = await inner(req);
        return res.change(
          headers: {
            'x-content-type-options': 'nosniff',
            'x-frame-options': 'DENY',
            'referrer-policy': 'no-referrer',
            'cache-control': 'no-store',
            if (originAllowed) 'access-control-allow-origin': origin,
            if (originAllowed) 'vary': 'Origin',
          },
        );
      };
    };
  }

  Handler buildHandler() {
    final router = Router();

    router.get('/health', (Request req) => _json({'status': 'ok'}));

    router.post('/api/auth/login', (Request req) async {
      final clientKey =
          req.headers['x-forwarded-for']?.split(',').first.trim() ??
              req.headers['host'] ??
              'default';
      if (!_loginLimiter.allow(clientKey)) {
        return _json({'error': 'Too many login attempts'}, status: 429);
      }

      final body = await _readJson(req);
      final user = (body['username'] as String? ?? '').trim();
      final pass = body['password'] as String? ?? '';
      final userOk = constantTimeEquals(user, config.adminUser);
      final passOk = verifySecret(pass, config.adminPasswordHash);
      if (!userOk || !passOk) {
        return _json({'error': 'Invalid credentials'}, status: 401);
      }

      final token = signJwt(
        subject: config.adminUser,
        secret: config.jwtSecret,
        ttl: config.tokenTtl,
      );
      return _json({
        'token': token,
        'token_type': 'Bearer',
        'expires_in': config.tokenTtl.inSeconds,
      });
    });

    router.get('/api/auth/me', (Request req) {
      final principal = req.context['principal'];
      return _json({'principal': principal});
    });

    router.get('/api/status', (Request req) async {
      if (_ooma.currentSession != null) {
        try {
          _lastStatus = await _ooma.getTeloStatus();
        } catch (_) {}
      }
      return _json({
        'uptime_seconds':
            DateTime.now().toUtc().difference(_startedAt).inSeconds,
        'ooma_connected': _ooma.currentSession != null,
        'display_name': _ooma.currentSession?.displayName,
        'phone_number': _ooma.currentSession?.phoneNumber,
        'sip_state': _callState.name,
        'active_number': _sip.activeNumber,
        'caller_name': _sip.activeCallerName,
        'webhook_enabled': _webhooks.isEnabled,
        'telo': _lastStatus == null
            ? null
            : {
                'online': _lastStatus!.online,
                'unread_voicemails': _lastStatus!.unreadVoicemails,
                'missed_calls': _lastStatus!.missedCalls,
              },
      });
    });

    router.post('/api/ooma/connect', (Request req) async {
      final body = await _readJson(req);
      final token = (body['access_token'] as String?)?.trim() ?? '';
      final phone = (body['phone_number'] as String?)?.trim();
      final password = body['password'] as String?;

      if (token.isNotEmpty) {
        await _ooma.loginWithToken(accessToken: token, phoneNumberHint: phone);
      } else if (phone != null &&
          phone.isNotEmpty &&
          password != null &&
          password.isNotEmpty) {
        await _ooma.login(phoneNumber: phone, password: password);
      } else {
        return _json(
          {'error': 'Provide access_token or phone_number + password'},
          status: 400,
        );
      }
      final session = _ooma.currentSession;
      if (session?.sessionToken != null && session!.sessionToken!.isNotEmpty) {
        await _secretBox.saveJson(_stateFile, {
          'access_token': session.sessionToken,
          'phone_number': session.phoneNumber,
        });
      }
      _lastStatus = await _ooma.getTeloStatus();
      unawaited(connectSip());
      return _json({
        'connected': true,
        'display_name': session?.displayName,
        'phone_number': session?.phoneNumber,
      });
    });

    router.get('/api/calls', (Request req) async {
      final days = int.tryParse(req.url.queryParameters['days'] ?? '30') ?? 30;
      final type = req.url.queryParameters['type'] ?? 'all';
      final logs = type == 'all'
          ? await _ooma.getAllCallLogs(days: days)
          : await _ooma.getCallLogs(callType: type, days: days);
      return _json({
        'calls': [
          for (final c in logs)
            {
              'id': c.id,
              'phone_number': c.phoneNumber,
              'contact_name': c.contactName,
              'direction': c.direction.name,
              'timestamp': c.timestamp.toUtc().toIso8601String(),
              'duration_seconds': c.duration.inSeconds,
              'line': c.line,
            },
        ],
      });
    });

    router.get('/api/voicemails', (Request req) async {
      final vms = await _ooma.getVoicemails();
      return _json({
        'voicemails': [
          for (final v in vms)
            {
              'id': v.id,
              'from_number': v.fromNumber,
              'from_name': v.fromName,
              'timestamp': v.timestamp.toUtc().toIso8601String(),
              'duration_seconds': v.duration.inSeconds,
              'transcript': v.transcript,
              'is_read': v.isRead,
              'folder': v.folder,
            },
        ],
      });
    });

    router.get('/api/voicemails/<id>/recording', (Request req, String id) async {
      final folder = req.url.queryParameters['folder'] ?? 'INBOX';
      final audio = await _ooma.downloadVoicemailAudio(id, folder: folder);
      return Response.ok(
        audio.bytes,
        headers: {'content-type': audio.contentType},
      );
    });

    router.get('/api/contacts', (Request req) async {
      final contacts = await _ooma.getContacts();
      return _json({
        'contacts': [
          for (final c in contacts)
            {
              'id': c.id,
              'name': c.name,
              'phone_number': c.phoneNumber,
              'label': c.label,
              'email': c.email,
            },
        ],
      });
    });

    router.post('/api/contacts', (Request req) async {
      final body = await _readJson(req);
      final name = (body['name'] as String? ?? '').trim();
      final phone = (body['phone_number'] as String? ?? '').trim();
      if (name.isEmpty || phone.isEmpty) {
        return _json({'error': 'name and phone_number are required'}, status: 400);
      }
      await _ooma.addContact(
        name: name,
        phoneNumber: phone,
        label: body['label'] as String?,
        email: body['email'] as String?,
      );
      return _json({'created': true}, status: 201);
    });

    router.get('/api/preferences/forwarding', (Request req) async =>
        _json(await _ooma.getCallForwarding()));
    router.put('/api/preferences/forwarding', (Request req) async {
      await _ooma.updateCallForwarding(await _readJson(req));
      return _json({'updated': true});
    });

    router.get('/api/preferences/privacy', (Request req) async =>
        _json(await _ooma.getPrivacyPreferences()));
    router.put('/api/preferences/privacy', (Request req) async {
      await _ooma.updatePrivacyPreferences(await _readJson(req));
      return _json({'updated': true});
    });

    router.get('/api/preferences/blacklist', (Request req) async =>
        _json(await _ooma.getBlacklist()));
    router.put('/api/preferences/blacklist', (Request req) async {
      await _ooma.updateBlacklistSettings(await _readJson(req));
      return _json({'updated': true});
    });

    router.get('/api/preferences/voicemail', (Request req) async =>
        _json(await _ooma.getVoicemailPreferences()));
    router.put('/api/preferences/voicemail', (Request req) async {
      final body = await _readJson(req);
      await _ooma.updateVoicemailPreferences(
        monitoring: body['monitoring'] == true,
        pickupTime: (body['pickup_time'] as num?)?.toInt() ?? 24,
        minimumDuration: (body['minimum_duration'] as num?)?.toInt() ?? 3,
      );
      return _json({'updated': true});
    });

    router.post('/api/sip/call', (Request req) async {
      final body = await _readJson(req);
      final number = (body['phone_number'] as String? ?? '').trim();
      if (number.isEmpty) {
        return _json({'error': 'phone_number is required'}, status: 400);
      }
      await _sip.placeCall(number);
      return _json({'dialing': number});
    });

    router.post('/api/sip/answer', (Request req) async {
      await _sip.answerCall();
      return _json({'state': _callState.name});
    });

    router.post('/api/sip/decline', (Request req) async {
      await _sip.declineCall();
      return _json({'state': _callState.name});
    });

    router.post('/api/sip/hangup', (Request req) async {
      await _sip.hangUp();
      return _json({'state': _callState.name});
    });

    router.post('/api/sip/dtmf', (Request req) async {
      final body = await _readJson(req);
      final digit = (body['digit'] as String? ?? '').trim();
      if (digit.isEmpty) {
        return _json({'error': 'digit is required'}, status: 400);
      }
      await _sip.sendDtmf(digit);
      return _json({'sent': digit});
    });

    router.post('/mcp', (Request req) async {
      final body = await _readJson(req);
      final res = await _mcp.handleRequest(body);
      return _json(res);
    });

    router.get(
      '/api/events',
      webSocketHandler((WebSocketChannel ws, String? _) {
        _wsClients.add(ws);
        ws.sink.add(jsonEncode({
          'event': 'hello',
          'data': {'sip_state': _callState.name},
        }));
        ws.stream.listen(
          null,
          onDone: () => _wsClients.remove(ws),
          onError: (_) => _wsClients.remove(ws),
        );
      }),
    );

    router.get(
      '/api/sip/audio',
      webSocketHandler((WebSocketChannel ws, String? _) {
        _wsAudio.attach(ws);
        ws.sink.add(jsonEncode({
          'event': 'audio_ready',
          'format': 'pcm_s16le',
          'sample_rate': 8000,
          'channels': 1,
          'sip_state': _callState.name,
        }));
        ws.stream.listen(
          _wsAudio.pushInboundPcm,
          onDone: () => _wsAudio.detach(ws),
          onError: (_) => _wsAudio.detach(ws),
        );
      }),
    );

    Middleware authMiddleware() {
      return (Handler inner) {
        return (Request req) async {
          final path = req.url.path;
          if (path == 'health' || path == 'api/auth/login') {
            return inner(req);
          }
          final principal = _authenticate(req);
          if (principal == null) {
            return _json({'error': 'Unauthorized'}, status: 401);
          }
          return inner(req.change(context: {'principal': principal}));
        };
      };
    }

    return const Pipeline()
        .addMiddleware(_securityHeadersMiddleware())
        .addMiddleware(authMiddleware())
        .addHandler(router.call);
  }

  Future<void> dispose() async {
    _disposed = true;
    _cancelSipReconnect();
    await _callSub?.cancel();
    for (final ws in List<WebSocketChannel>.from(_wsClients)) {
      await ws.sink.close();
    }
    _wsClients.clear();
    await _wsAudio.dispose();
    await _sip.dispose();
  }
}
