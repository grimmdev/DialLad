import 'package:diallad_server/diallad_server.dart';
import 'package:ooma_client/ooma_client.dart';
import 'package:test/test.dart';

void main() {
  test('McpHandler gates calling and preference writes behind opt-in flags', () async {
    final safe = McpHandler(
      ooma: OomaMobileClient(),
      sip: SipCallEngine(),
      getCallState: () => CallState.idle,
    );
    final listRes = await safe.handleRequest({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/list',
    });
    final tools = (listRes['result'] as Map)['tools'] as List;
    final names = tools.map((t) => (t as Map)['name']).toList();
    expect(names, contains('get_status'));
    expect(names, contains('list_voicemails'));
    expect(names, isNot(contains('place_call')));
    expect(names, isNot(contains('update_preferences')));

    final denied = await safe.handleRequest({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/call',
      'params': {
        'name': 'place_call',
        'arguments': {'phone_number': '5550100001'},
      },
    });
    expect(denied['error'], isNotNull);

    final full = McpHandler(
      ooma: OomaMobileClient(),
      sip: SipCallEngine(),
      getCallState: () => CallState.ready,
      allowCalls: true,
      allowPrefsWrite: true,
    );
    final fullList = await full.handleRequest({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/list',
    });
    final fullNames = ((fullList['result'] as Map)['tools'] as List)
        .map((t) => (t as Map)['name'])
        .toList();
    expect(fullNames, contains('place_call'));
    expect(fullNames, contains('answer_call'));
    expect(fullNames, contains('update_preferences'));
    expect(fullNames, contains('get_voicemail_audio'));
  });

  test('McpHandler supports ping, initialize capabilities, and resources/list', () async {
    final mcp = McpHandler(
      ooma: OomaMobileClient(),
      sip: SipCallEngine(),
      getCallState: () => CallState.idle,
    );

    final init = await mcp.handleRequest({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
    });
    final caps = (init['result'] as Map)['capabilities'] as Map;
    expect(caps['tools'], isNotNull);
    expect(caps['resources'], isNotNull);

    final ping = await mcp.handleRequest({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'ping',
    });
    expect(ping['result'], isEmpty);

    final res = await mcp.handleRequest({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'resources/list',
    });
    final uris = ((res['result'] as Map)['resources'] as List)
        .map((r) => (r as Map)['uri'])
        .toList();
    expect(uris, contains('diallad://status'));
    expect(uris, contains('diallad://voicemails'));
  });
}
