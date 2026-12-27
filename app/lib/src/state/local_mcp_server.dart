import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ooma_client/ooma_client.dart';

/// Lightweight localhost-only JSON-RPC 2.0 MCP server for desktop (Windows/Linux).
///
/// Binds strictly to `127.0.0.1` and requires a user-controlled API key via
/// `X-API-Key` or `Authorization: Bearer <key>`. Zero extra dependencies.
class LocalMcpServer {
  LocalMcpServer({
    required this.client,
    required this.callEngine,
    required this.getCallState,
  });

  final OomaClient client;
  final CallEngine callEngine;
  final CallState Function() getCallState;

  static const String protocolVersion = '2024-11-05';

  HttpServer? _server;
  int _port = 8765;
  String _apiKey = '';
  bool _allowCalls = false;
  bool _allowPrefsWrite = false;
  String? _lastError;

  bool get isRunning => _server != null;
  int get port => _port;
  String get endpointUrl => 'http://127.0.0.1:$_port/mcp';
  String get apiKey => _apiKey;
  bool get allowCalls => _allowCalls;
  bool get allowPrefsWrite => _allowPrefsWrite;
  String? get lastError => _lastError;

  static String generateApiKey() {
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  void configure({
    required int port,
    required String apiKey,
    required bool allowCalls,
    required bool allowPrefsWrite,
  }) {
    _port = port.clamp(1024, 65535);
    _apiKey = apiKey;
    _allowCalls = allowCalls;
    _allowPrefsWrite = allowPrefsWrite;
  }

  Future<bool> start() async {
    await stop();
    if (_apiKey.isEmpty) _apiKey = generateApiKey();
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, _port);
      _server = server;
      _lastError = null;
      unawaited(_serve(server));
      return true;
    } catch (e) {
      _lastError = e.toString();
      return false;
    }
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    if (s != null) {
      await s.close(force: true);
    }
  }

  Future<void> _serve(HttpServer server) async {
    await for (final req in server) {
      try {
        req.response.headers
          ..set('content-type', 'application/json; charset=utf-8')
          ..set('x-content-type-options', 'nosniff')
          ..set('cache-control', 'no-store');

        if (req.method != 'POST' || req.uri.path != '/mcp') {
          req.response
            ..statusCode = HttpStatus.notFound
            ..write(jsonEncode({'error': 'Not found'}));
          await req.response.close();
          continue;
        }

        if (!_isAuthorized(req)) {
          req.response
            ..statusCode = HttpStatus.unauthorized
            ..write(jsonEncode({'error': 'Unauthorized'}));
          await req.response.close();
          continue;
        }

        final raw = await utf8.decoder.bind(req).join();
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          req.response
            ..statusCode = HttpStatus.badRequest
            ..write(jsonEncode({'error': 'Invalid JSON-RPC request'}));
          await req.response.close();
          continue;
        }

        final reply = await _handleRpc(decoded);
        req.response
          ..statusCode = HttpStatus.ok
          ..write(jsonEncode(reply));
        await req.response.close();
      } catch (e) {
        try {
          req.response
            ..statusCode = HttpStatus.internalServerError
            ..write(jsonEncode({'error': e.toString()}));
          await req.response.close();
        } catch (_) {}
      }
    }
  }

  bool _isAuthorized(HttpRequest req) {
    if (_apiKey.isEmpty) return false;
    final headerKey = req.headers.value('x-api-key');
    if (headerKey != null && _constEquals(headerKey.trim(), _apiKey)) {
      return true;
    }
    final auth = req.headers.value('authorization');
    if (auth != null && auth.startsWith('Bearer ')) {
      final token = auth.substring(7).trim();
      return _constEquals(token, _apiKey);
    }
    return false;
  }

  static bool _constEquals(String a, String b) {
    final ab = utf8.encode(a);
    final bb = utf8.encode(b);
    var diff = ab.length ^ bb.length;
    final maxLen = ab.length > bb.length ? ab.length : bb.length;
    for (var i = 0; i < maxLen; i++) {
      final av = i < ab.length ? ab[i] : 0;
      final bv = i < bb.length ? bb[i] : 0;
      diff |= av ^ bv;
    }
    return diff == 0;
  }

  List<Map<String, dynamic>> _listTools() {
    return [
      _tool('get_status', 'Get Ooma account and live SIP status.'),
      _tool(
        'list_calls',
        'List recent Ooma call logs.',
        properties: {
          'days': {'type': 'integer'},
          'type': {'type': 'string', 'enum': ['all', 'mobile', 'home']},
        },
      ),
      _tool('list_voicemails', 'List voicemail messages and transcripts.'),
      _tool('list_contacts', 'List Ooma contacts.'),
      _tool(
        'add_contact',
        'Add a new contact to Ooma.',
        properties: {
          'name': {'type': 'string'},
          'phone_number': {'type': 'string'},
          'label': {'type': 'string'},
          'email': {'type': 'string'},
        },
        required: ['name', 'phone_number'],
      ),
      _tool(
        'get_preferences',
        'Read Ooma account preferences.',
        properties: {
          'section': {
            'type': 'string',
            'enum': ['forwarding', 'privacy', 'blacklist', 'voicemail'],
          },
        },
        required: ['section'],
      ),
      if (_allowPrefsWrite)
        _tool(
          'update_preferences',
          'Update Ooma account preferences.',
          properties: {
            'section': {
              'type': 'string',
              'enum': ['forwarding', 'privacy', 'blacklist', 'voicemail'],
            },
            'payload': {'type': 'object'},
          },
          required: ['section', 'payload'],
        ),
      if (_allowCalls) ...[
        _tool(
          'place_call',
          'Place an outbound VoIP call via Ooma.',
          properties: {'phone_number': {'type': 'string'}},
          required: ['phone_number'],
        ),
        _tool('answer_call', 'Answer the ringing incoming call.'),
        _tool('decline_call', 'Decline the ringing incoming call.'),
        _tool('hang_up', 'Hang up the active or dialing call.'),
        _tool(
          'send_dtmf',
          'Send a DTMF digit on the active call.',
          properties: {'digit': {'type': 'string'}},
          required: ['digit'],
        ),
      ],
    ];
  }

  Map<String, dynamic> _tool(
    String name,
    String description, {
    Map<String, dynamic> properties = const {},
    List<String> required = const [],
  }) =>
      {
        'name': name,
        'description': description,
        'inputSchema': {
          'type': 'object',
          'properties': properties,
          if (required.isNotEmpty) 'required': required,
        },
      };

  Future<Map<String, dynamic>> _handleRpc(Map<String, dynamic> req) async {
    final id = req['id'];
    final method = req['method'] as String? ?? '';
    final params = (req['params'] as Map<String, dynamic>?) ?? const {};
    try {
      switch (method) {
        case 'initialize':
          return _ok(id, {
            'protocolVersion': protocolVersion,
            'serverInfo': {'name': 'diallad-desktop', 'version': '1.0.0'},
            'capabilities': {'tools': {}},
          });
        case 'notifications/initialized':
          return _ok(id, const {});
        case 'tools/list':
          return _ok(id, {'tools': _listTools()});
        case 'tools/call':
          final name = params['name'] as String? ?? '';
          final args = (params['arguments'] as Map<String, dynamic>?) ?? const {};
          final result = await _callTool(name, args);
          return _ok(id, {
            'content': [
              {'type': 'text', 'text': jsonEncode(result)},
            ],
          });
        default:
          return _err(id, -32601, 'Method not found: $method');
      }
    } catch (e) {
      return _err(id, -32000, e.toString());
    }
  }

  Future<Object> _callTool(String name, Map<String, dynamic> args) async {
    final c = client;
    switch (name) {
      case 'get_status':
        return {
          'ooma_connected': c.currentSession != null,
          'display_name': c.currentSession?.displayName,
          'phone_number': c.currentSession?.phoneNumber,
          'sip_state': getCallState().name,
          'active_number': callEngine.activeNumber,
          'mcp_allow_calls': _allowCalls,
          'mcp_allow_prefs_write': _allowPrefsWrite,
        };
      case 'list_calls':
        final days = (args['days'] as num?)?.toInt() ?? 30;
        final type = (args['type'] as String?) ?? 'all';
        final logs = (c is OomaMobileClient)
            ? (type == 'all'
                ? await c.getAllCallLogs(days: days)
                : await c.getCallLogs(callType: type, days: days))
            : await c.getCallLogs();
        return [
          for (final l in logs)
            {
              'id': l.id,
              'phone_number': l.phoneNumber,
              'contact_name': l.contactName,
              'direction': l.direction.name,
              'timestamp': l.timestamp.toUtc().toIso8601String(),
              'duration_seconds': l.duration.inSeconds,
              'line': l.line,
            },
        ];
      case 'list_voicemails':
        final vms = await c.getVoicemails();
        return [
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
        ];
      case 'list_contacts':
        final contacts = await c.getContacts();
        return [
          for (final item in contacts)
            {
              'id': item.id,
              'name': item.name,
              'phone_number': item.phoneNumber,
              'label': item.label,
              'email': item.email,
            },
        ];
      case 'add_contact':
        if (c is! OomaMobileClient) {
          throw UnsupportedError('add_contact requires live Ooma client');
        }
        final contactName = (args['name'] as String? ?? '').trim();
        final phone = (args['phone_number'] as String? ?? '').trim();
        if (contactName.isEmpty || phone.isEmpty) {
          throw ArgumentError('name and phone_number are required');
        }
        await c.addContact(
          name: contactName,
          phoneNumber: phone,
          label: args['label'] as String?,
          email: args['email'] as String?,
        );
        return {'created': true};
      case 'get_preferences':
        if (c is! OomaMobileClient) {
          throw UnsupportedError('get_preferences requires live Ooma client');
        }
        return switch (args['section']) {
          'forwarding' => await c.getCallForwarding(),
          'privacy' => await c.getPrivacyPreferences(),
          'blacklist' => await c.getBlacklist(),
          'voicemail' => await c.getVoicemailPreferences(),
          _ => throw ArgumentError('Invalid section: ${args['section']}'),
        };
      case 'update_preferences':
        if (!_allowPrefsWrite) throw StateError('Preference writes disabled');
        if (c is! OomaMobileClient) {
          throw UnsupportedError('update_preferences requires live Ooma client');
        }
        final payload = (args['payload'] as Map<String, dynamic>?) ?? const {};
        switch (args['section']) {
          case 'forwarding':
            await c.updateCallForwarding(payload);
          case 'privacy':
            await c.updatePrivacyPreferences(payload);
          case 'blacklist':
            await c.updateBlacklistSettings(payload);
          case 'voicemail':
            await c.updateVoicemailPreferences(
              monitoring: payload['monitoring'] == true,
              pickupTime: (payload['pickup_time'] as num?)?.toInt() ?? 24,
              minimumDuration:
                  (payload['minimum_duration'] as num?)?.toInt() ?? 3,
            );
          default:
            throw ArgumentError('Invalid section: ${args['section']}');
        }
        return {'updated': true};
      case 'place_call':
        if (!_allowCalls) throw StateError('Call tools disabled');
        final number = (args['phone_number'] as String? ?? '').trim();
        if (number.isEmpty) throw ArgumentError('phone_number is required');
        await callEngine.placeCall(number);
        return {'dialing': number};
      case 'answer_call':
        if (!_allowCalls) throw StateError('Call tools disabled');
        await callEngine.answerCall();
        return {'state': getCallState().name};
      case 'decline_call':
        if (!_allowCalls) throw StateError('Call tools disabled');
        await callEngine.declineCall();
        return {'state': getCallState().name};
      case 'hang_up':
        if (!_allowCalls) throw StateError('Call tools disabled');
        await callEngine.hangUp();
        return {'state': getCallState().name};
      case 'send_dtmf':
        if (!_allowCalls) throw StateError('Call tools disabled');
        final digit = (args['digit'] as String? ?? '').trim();
        if (digit.isEmpty) throw ArgumentError('digit is required');
        await callEngine.sendDtmf(digit);
        return {'sent': digit};
      default:
        throw ArgumentError('Unknown tool: $name');
    }
  }

  Map<String, dynamic> _ok(Object? id, Object result) => {
        'jsonrpc': '2.0',
        'id': id,
        'result': result,
      };

  Map<String, dynamic> _err(Object? id, int code, String message) => {
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': code, 'message': message},
      };
}
