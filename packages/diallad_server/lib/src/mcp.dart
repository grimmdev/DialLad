import 'dart:convert';

import 'package:ooma_client/ooma_client.dart';

/// Stateless JSON-RPC 2.0 handler implementing the Model Context Protocol (MCP)
/// over HTTP (`POST /mcp`).
///
/// Destructive/outbound capabilities are gated behind explicit user opt-in
/// flags (`allowCalls`, `allowPrefsWrite`) so users keep full control.
class McpHandler {
  McpHandler({
    required this.ooma,
    required this.sip,
    required this.getCallState,
    this.allowCalls = false,
    this.allowPrefsWrite = false,
  });

  final OomaMobileClient ooma;
  final SipCallEngine sip;
  final CallState Function() getCallState;
  final bool allowCalls;
  final bool allowPrefsWrite;

  static const String protocolVersion = '2024-11-05';

  List<Map<String, dynamic>> listTools() {
    return [
      _tool('get_status', 'Get Ooma account and live SIP connection status.'),
      _tool(
        'list_calls',
        'List recent Ooma call logs.',
        properties: {
          'days': {'type': 'integer', 'description': 'Lookback days (default 30).'},
          'type': {
            'type': 'string',
            'enum': ['all', 'mobile', 'home'],
            'description': 'Filter by line type.',
          },
        },
      ),
      _tool('list_voicemails', 'List voicemail messages and transcripts.'),
      _tool(
        'get_voicemail_audio',
        'Download a voicemail MP3 as base64 so an AI can listen or transcribe it.',
        properties: {
          'id': {'type': 'string'},
          'folder': {'type': 'string', 'description': 'Folder name (default INBOX).'},
        },
        required: ['id'],
      ),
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
      if (allowPrefsWrite)
        _tool(
          'update_preferences',
          'Update Ooma account preferences (requires DIALLAD_MCP_ALLOW_PREFS=true).',
          properties: {
            'section': {
              'type': 'string',
              'enum': ['forwarding', 'privacy', 'blacklist', 'voicemail'],
            },
            'payload': {'type': 'object'},
          },
          required: ['section', 'payload'],
        ),
      if (allowCalls) ...[
        _tool(
          'place_call',
          'Place an outbound VoIP call via Ooma (requires DIALLAD_MCP_ALLOW_CALLS=true).',
          properties: {
            'phone_number': {'type': 'string'},
          },
          required: ['phone_number'],
        ),
        _tool(
          'answer_call',
          'Answer the currently ringing incoming call.',
        ),
        _tool(
          'decline_call',
          'Decline the currently ringing incoming call.',
        ),
        _tool(
          'hang_up',
          'Hang up the active or dialing call.',
        ),
        _tool(
          'send_dtmf',
          'Send a DTMF digit on the active call.',
          properties: {
            'digit': {'type': 'string'},
          },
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
  }) {
    return {
      'name': name,
      'description': description,
      'inputSchema': {
        'type': 'object',
        'properties': properties,
        if (required.isNotEmpty) 'required': required,
      },
    };
  }

  List<Map<String, dynamic>> listResources() {
    return const [
      {
        'uri': 'diallad://status',
        'name': 'DialLad Status',
        'description': 'Current Ooma account and SIP connection status.',
        'mimeType': 'application/json',
      },
      {
        'uri': 'diallad://calls',
        'name': 'Recent Call Logs',
        'description': 'Merged mobile and home call history (last 30 days).',
        'mimeType': 'application/json',
      },
      {
        'uri': 'diallad://voicemails',
        'name': 'Voicemail Inbox',
        'description': 'Voicemail metadata and transcripts.',
        'mimeType': 'application/json',
      },
      {
        'uri': 'diallad://contacts',
        'name': 'Contacts',
        'description': 'Synced Ooma address book entries.',
        'mimeType': 'application/json',
      },
    ];
  }

  Future<Map<String, dynamic>> handleRequest(Map<String, dynamic> req) async {
    final id = req['id'];
    final method = req['method'] as String? ?? '';
    final params = (req['params'] as Map<String, dynamic>?) ?? const {};

    try {
      switch (method) {
        case 'initialize':
          return _ok(id, {
            'protocolVersion': protocolVersion,
            'serverInfo': {'name': 'diallad-server', 'version': '0.1.0'},
            'capabilities': {
              'tools': {'listChanged': false},
              'resources': {'listChanged': false},
            },
          });
        case 'ping':
          return _ok(id, const {});
        case 'notifications/initialized':
          return _ok(id, const {});
        case 'tools/list':
          return _ok(id, {'tools': listTools()});
        case 'resources/list':
          return _ok(id, {'resources': listResources()});
        case 'resources/read':
          final uri = params['uri'] as String? ?? '';
          final data = switch (uri) {
            'diallad://status' => await _callTool('get_status', const {}),
            'diallad://calls' => await _callTool('list_calls', const {}),
            'diallad://voicemails' => await _callTool('list_voicemails', const {}),
            'diallad://contacts' => await _callTool('list_contacts', const {}),
            _ => throw ArgumentError('Unknown resource URI: $uri'),
          };
          return _ok(id, {
            'contents': [
              {
                'uri': uri,
                'mimeType': 'application/json',
                'text': jsonEncode(data),
              },
            ],
          });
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
    switch (name) {
      case 'get_status':
        return {
          'ooma_connected': ooma.currentSession != null,
          'display_name': ooma.currentSession?.displayName,
          'phone_number': ooma.currentSession?.phoneNumber,
          'sip_state': getCallState().name,
          'active_number': sip.activeNumber,
          'caller_name': sip.activeCallerName,
          'mcp_allow_calls': allowCalls,
          'mcp_allow_prefs_write': allowPrefsWrite,
        };
      case 'list_calls':
        final days = (args['days'] as num?)?.toInt() ?? 30;
        final type = (args['type'] as String?) ?? 'all';
        final logs = type == 'all'
            ? await ooma.getAllCallLogs(days: days)
            : await ooma.getCallLogs(callType: type, days: days);
        return [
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
        ];
      case 'list_voicemails':
        final vms = await ooma.getVoicemails();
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
      case 'get_voicemail_audio':
        final vmId = (args['id'] as String? ?? '').trim();
        if (vmId.isEmpty) throw ArgumentError('id is required');
        final folder = (args['folder'] as String?) ?? 'INBOX';
        final audio = await ooma.downloadVoicemailAudio(vmId, folder: folder);
        return {
          'id': vmId,
          'content_type': audio.contentType,
          'size_bytes': audio.bytes.length,
          'base64': base64.encode(audio.bytes),
        };
      case 'list_contacts':
        final contacts = await ooma.getContacts();
        return [
          for (final c in contacts)
            {
              'id': c.id,
              'name': c.name,
              'phone_number': c.phoneNumber,
              'label': c.label,
              'email': c.email,
            },
        ];
      case 'add_contact':
        final contactName = (args['name'] as String? ?? '').trim();
        final phone = (args['phone_number'] as String? ?? '').trim();
        if (contactName.isEmpty || phone.isEmpty) {
          throw ArgumentError('name and phone_number are required');
        }
        await ooma.addContact(
          name: contactName,
          phoneNumber: phone,
          label: args['label'] as String?,
          email: args['email'] as String?,
        );
        return {'created': true};
      case 'get_preferences':
        return switch (args['section']) {
          'forwarding' => await ooma.getCallForwarding(),
          'privacy' => await ooma.getPrivacyPreferences(),
          'blacklist' => await ooma.getBlacklist(),
          'voicemail' => await ooma.getVoicemailPreferences(),
          _ => throw ArgumentError('Invalid section: ${args['section']}'),
        };
      case 'update_preferences':
        if (!allowPrefsWrite) {
          throw StateError('Disabled (set DIALLAD_MCP_ALLOW_PREFS=true)');
        }
        final payload = (args['payload'] as Map<String, dynamic>?) ?? const {};
        switch (args['section']) {
          case 'forwarding':
            await ooma.updateCallForwarding(payload);
          case 'privacy':
            await ooma.updatePrivacyPreferences(payload);
          case 'blacklist':
            await ooma.updateBlacklistSettings(payload);
          case 'voicemail':
            await ooma.updateVoicemailPreferences(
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
        if (!allowCalls) {
          throw StateError('Disabled (set DIALLAD_MCP_ALLOW_CALLS=true)');
        }
        final number = (args['phone_number'] as String? ?? '').trim();
        if (number.isEmpty) throw ArgumentError('phone_number is required');
        await sip.placeCall(number);
        return {'dialing': number};
      case 'answer_call':
        if (!allowCalls) {
          throw StateError('Disabled (set DIALLAD_MCP_ALLOW_CALLS=true)');
        }
        await sip.answerCall();
        return {'state': getCallState().name};
      case 'decline_call':
        if (!allowCalls) {
          throw StateError('Disabled (set DIALLAD_MCP_ALLOW_CALLS=true)');
        }
        await sip.declineCall();
        return {'state': getCallState().name};
      case 'hang_up':
        if (!allowCalls) {
          throw StateError('Disabled (set DIALLAD_MCP_ALLOW_CALLS=true)');
        }
        await sip.hangUp();
        return {'state': getCallState().name};
      case 'send_dtmf':
        if (!allowCalls) {
          throw StateError('Disabled (set DIALLAD_MCP_ALLOW_CALLS=true)');
        }
        final digit = (args['digit'] as String? ?? '').trim();
        if (digit.isEmpty) throw ArgumentError('digit is required');
        await sip.sendDtmf(digit);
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
