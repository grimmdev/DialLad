import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ooma_client/ooma_client.dart';
import 'package:test/test.dart';

void main() {
  test('getCallLogs sends access_token query param and parses response', () async {
    late Uri capturedUri;
    final mockHttp = MockClient((req) async {
      capturedUri = req.url;
      return http.Response(
        jsonEncode({
          'call_logs': [
            {
              'local_number': '5550100001',
              'remote_number': '5550199999',
              'type': 'outgoing',
              'remote_name': '',
              'start_time': '2026-12-25T04:54:30',
              'duration': 5,
            },
            {
              'local_number': '5550100001',
              'remote_number': '5550188888',
              'type': 'missed',
              'remote_name': 'Clinic',
              'start_time': '2026-12-25T05:37:32',
              'duration': 0,
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final client = OomaMobileClient(
      httpClient: mockHttp,
      initialSession: const OomaSession(
        phoneNumber: '5550100001',
        displayName: 'Test',
        adapterName: 'test',
        sessionToken: 'fake-token-123',
      ),
    );

    final all = await client.getCallLogs();
    expect(capturedUri.path, '/v1/res/call_logs');
    expect(capturedUri.queryParameters['call_type'], 'mobile');
    expect(capturedUri.queryParameters['days'], '30');
    expect(capturedUri.queryParameters['access_token'], 'fake-token-123');
    expect(all.length, 2);
    // Sorted newest-first: missed call (05:37) comes before outgoing (04:54).
    expect(all.first.direction, OomaCallDirection.missed);
    expect(all.first.contactName, 'Clinic');
    expect(all.last.direction, OomaCallDirection.outgoing);
    expect(all.last.contactName, isNull);
    expect(all.last.duration, const Duration(seconds: 5));

    final missed = await client.getCallLogs(filter: OomaCallDirection.missed);
    expect(missed.length, 1);
    expect(missed.first.contactName, 'Clinic');
  });

  test('fetches profile, mobile prefs, blacklist, and voicemail folders', () async {
    final mockHttp = MockClient((req) async {
      expect(req.url.queryParameters['access_token'], 'fake-token-123');
      return switch (req.url.path) {
        '/v1/account/profile' => http.Response(
            jsonEncode({
              'status': 200,
              'profile': {'spn': '5550100001', 'service_level': 'premier'},
            }),
            200,
          ),
        '/v1/res/preferences/ooma_mobile' => http.Response(
            jsonEncode({
              'status': 200,
              'ooma_mobile': {'enabled': true, 'inbound_enabled': true},
            }),
            200,
          ),
        '/v1/res/preferences/blacklist' => http.Response(
            jsonEncode({
              'blacklist': {
                'status': 200,
                'settings': {},
                'entries': [],
              },
            }),
            200,
          ),
        '/v1/res/voicemail/folders' => http.Response(
            jsonEncode({
              'folders': [
                {'name': 'INBOX', 'messages': 0, 'new_messages': 0},
                {'name': 'Trash', 'messages': 0, 'new_messages': 0},
              ],
            }),
            200,
          ),
        '/v1/res/voicemail/messages/in_folder/INBOX' => http.Response(
            jsonEncode({'messages': []}),
            200,
          ),
        _ => http.Response('not found', 404),
      };
    });

    final client = OomaMobileClient(
      httpClient: mockHttp,
      initialSession: const OomaSession(
        phoneNumber: '5550100001',
        displayName: 'Test',
        adapterName: 'test',
        sessionToken: 'fake-token-123',
      ),
    );

    expect((await client.getProfile())['service_level'], 'premier');
    expect((await client.getMobilePreferences())['enabled'], isTrue);
    expect((await client.getBlacklist())['status'], 200);
    expect((await client.getVoicemailFolders()).length, 2);
    expect(await client.getVoicemails(), isEmpty);

    final sip = await client.getCallEngineConfig();
    expect(sip.protocol, 'sip');
    expect(sip.serverHost, 'sip.oomamobile.com');
    expect(sip.realm, 'oomamobile.com');
    expect(sip.stunServers, contains('stun.oomamobile.com'));
  });

  test('login via my.ooma.com extracts token cookie and fetches profile', () async {
    final mockHttp = MockClient((req) async {
      expect(req.headers['User-Agent'], contains('DialLad'));
      if (req.url.host == 'my.ooma.com' && req.method == 'GET') {
        return http.Response(
          '<form action="/login"><input type="hidden" name="authenticity_token" value="csrf-xyz" /></form>',
          200,
          headers: {
            'set-cookie': '_myooma2_session=sess1; Path=/; HttpOnly',
          },
        );
      }
      if (req.url.host == 'my.ooma.com' && req.method == 'POST') {
        expect(req.body, contains('authenticity_token=csrf-xyz'));
        expect(req.body, contains('username=5550100001'));
        expect(req.body, contains('password=fake-pw'));
        return http.Response(
          '',
          302,
          headers: {
            'set-cookie':
                'token=fake-api-token-64; path=/; expires=Wed, 23 Jun 2027 05:40:56 GMT; SameSite=Lax; secure',
          },
        );
      }
      if (req.url.host == 'apiv2-res.ooma.com' &&
          req.url.path == '/v1/account/profile') {
        expect(req.url.queryParameters['access_token'], 'fake-api-token-64');
        return http.Response(
          jsonEncode({
            'status': 200,
            'profile': {
              'spn': '5550100001',
              'first_name': 'Jane',
              'last_name': 'Doe',
              'status': 'LIVE',
              'service_level': 'premier',
            },
          }),
          200,
        );
      }
      return http.Response('unexpected', 404);
    });

    final client = OomaMobileClient(httpClient: mockHttp);
    final session = await client.login(
      phoneNumber: '5550100001',
      password: 'fake-pw',
    );
    expect(session.sessionToken, 'fake-api-token-64');
    expect(session.displayName, 'Jane Doe');
    expect(session.phoneNumber, '5550100001');
  });

  test('fetches call forwarding, privacy, voicemail prefs, hours, phone numbers, contacts', () async {
    final mockHttp = MockClient((req) async {
      return switch (req.url.path) {
        '/v1/res/preferences/call_forwarding' => http.Response(
            jsonEncode({'call_forwarding': [], 'hub_device': false}),
            200,
          ),
        '/v1/res/preferences/privacy' => http.Response(
            jsonEncode({'privacy': {'block_outgoing_caller_id': false}}),
            200,
          ),
        '/v1/res/preferences/voicemail' => http.Response(
            jsonEncode({'status': 200, 'voicemail': {'monitoring': true}}),
            200,
          ),
        '/v1/res/preferences/available_hours' => http.Response(
            jsonEncode({'status': 200, 'available_hours': {'inbound_blocked': false}}),
            200,
          ),
        '/v1/res/preferences/phone_numbers' => http.Response(
            jsonEncode({'phone_numbers': []}),
            200,
          ),
        '/v1/res/contacts/' => http.Response(
            jsonEncode({
              'contacts': [
                {
                  'id': 'c1',
                  'first_name': 'Alex',
                  'last_name': 'Rivera',
                  'phone_numbers': [
                    {'number': '5550101234', 'type': 'mobile'},
                  ],
                },
              ],
            }),
            200,
          ),
        _ => http.Response('unexpected ${req.url.path}', 404),
      };
    });

    final client = OomaMobileClient(
      httpClient: mockHttp,
      initialSession: const OomaSession(
        phoneNumber: '5550100001',
        displayName: 'Test',
        adapterName: 'test',
        sessionToken: 'fake-token-123',
      ),
    );

    expect((await client.getCallForwarding())['hub_device'], isFalse);
    expect((await client.getPrivacyPreferences())['block_outgoing_caller_id'], isFalse);
    expect((await client.getVoicemailPreferences())['monitoring'], isTrue);
    expect((await client.getAvailableHours())['inbound_blocked'], isFalse);
    expect((await client.getPhoneNumbers())['phone_numbers'], isEmpty);
    final contacts = await client.getContacts();
    expect(contacts.length, 1);
    expect(contacts.first.name, 'Alex Rivera');
    expect(contacts.first.phoneNumber, '5550101234');
  });
}
