import 'package:ooma_client/ooma_client.dart';
import 'package:test/test.dart';

void main() {
  group('MockOomaClient', () {
    late MockOomaClient client;

    setUp(() {
      client = MockOomaClient();
    });

    test('login sets active session and logout clears it', () async {
      expect(client.currentSession, isNull);
      final session = await client.login(
        phoneNumber: '(555) 010-9999',
        password: 'demo',
      );
      expect(session.phoneNumber, '(555) 010-9999');
      expect(client.currentSession, isNotNull);

      await client.logout();
      expect(client.currentSession, isNull);
    });

    test('filters call logs by direction', () async {
      final all = await client.getCallLogs();
      final missed = await client.getCallLogs(filter: OomaCallDirection.missed);
      expect(all.length, greaterThan(missed.length));
      expect(missed.every((c) => c.direction == OomaCallDirection.missed), isTrue);
    });

    test('marks voicemail read and moves deleted item to trash', () async {
      final inbox = await client.getVoicemails(folder: 'inbox');
      final first = inbox.first;
      expect(first.isRead, isFalse);

      await client.markVoicemailRead(first.id, isRead: true);
      final updated = await client.getVoicemails(folder: 'inbox');
      expect(updated.firstWhere((v) => v.id == first.id).isRead, isTrue);

      await client.deleteVoicemail(first.id);
      final trash = await client.getVoicemails(folder: 'trash');
      expect(trash.any((v) => v.id == first.id), isTrue);
    });
  });

  group('MockCallEngine', () {
    test('transitions through register -> active -> ready', () async {
      final engine = MockCallEngine();
      final states = <CallState>[];
      final sub = engine.stateStream.listen(states.add);

      await engine.initialize(
        const CallEngineConfig(
          protocol: 'mock',
          serverHost: 'mock.local',
          serverPort: 5061,
        ),
      );
      await engine.placeCall('(555) 014-8821');
      expect(engine.state, CallState.active);
      expect(engine.activeNumber, '(555) 014-8821');

      await engine.hangUp();
      expect(engine.state, CallState.ready);
      expect(engine.activeNumber, isNull);

      await sub.cancel();
      await engine.dispose();
    });
  });
}
