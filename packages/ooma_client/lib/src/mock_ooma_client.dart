import 'models/call_engine_config.dart';
import 'models/ooma_call_log.dart';
import 'models/ooma_contact.dart';
import 'models/ooma_session.dart';
import 'models/ooma_telo_status.dart';
import 'models/ooma_voicemail.dart';
import 'ooma_client.dart';

/// In-memory mock client so DialLad runs cleanly before live endpoints are wired.
class MockOomaClient implements OomaClient {
  OomaSession? _session;
  final List<OomaVoicemail> _voicemails = _seedVoicemails();
  final List<OomaCallLog> _callLogs = _seedCallLogs();
  final List<OomaContact> _contacts = _seedContacts();

  @override
  String get adapterName => 'Demo / Mock Adapter';

  @override
  OomaSession? get currentSession => _session;

  @override
  Future<OomaSession> login({
    required String phoneNumber,
    required String password,
    bool rememberMe = true,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final normalized = phoneNumber.trim().isEmpty ? '(555) 010-1234' : phoneNumber.trim();
    _session = OomaSession(
      phoneNumber: normalized,
      displayName: 'Demo Household',
      adapterName: adapterName,
      sessionToken: 'mock-session-token',
      expiresAt: DateTime.now().add(const Duration(days: 7)),
    );
    return _session!;
  }

  @override
  Future<void> logout() async {
    _session = null;
  }

  @override
  Future<OomaTeloStatus> getTeloStatus() async {
    return OomaTeloStatus(
      online: true,
      firmwareVersion: 'Telo Mock 1.0',
      prepaidBalanceCents: 1450,
      estimatedSavingsCents: 42800,
      unreadVoicemails:
          _voicemails.where((v) => v.folder == 'inbox' && !v.isRead).length,
      missedCalls:
          _callLogs.where((c) => c.direction == OomaCallDirection.missed).length,
    );
  }

  @override
  Future<List<OomaCallLog>> getCallLogs({OomaCallDirection? filter}) async {
    if (filter == null) return List.unmodifiable(_callLogs);
    return List.unmodifiable(_callLogs.where((c) => c.direction == filter));
  }

  @override
  Future<List<OomaVoicemail>> getVoicemails({String folder = 'inbox'}) async {
    return List.unmodifiable(_voicemails.where((v) => v.folder == folder));
  }

  @override
  Future<void> markVoicemailRead(String id, {required bool isRead}) async {
    final idx = _voicemails.indexWhere((v) => v.id == id);
    if (idx != -1) {
      _voicemails[idx] = _voicemails[idx].copyWith(isRead: isRead);
    }
  }

  @override
  Future<void> deleteVoicemail(String id) async {
    final idx = _voicemails.indexWhere((v) => v.id == id);
    if (idx != -1) {
      _voicemails[idx] = _voicemails[idx].copyWith(folder: 'trash');
    }
  }

  @override
  Future<List<OomaContact>> getContacts() async => List.unmodifiable(_contacts);

  @override
  Future<CallEngineConfig> getCallEngineConfig() async {
    return const CallEngineConfig(
      protocol: 'mock',
      serverHost: 'mock.diallad.local',
      serverPort: 5061,
      transport: 'tls',
    );
  }

  static List<OomaCallLog> _seedCallLogs() {
    final now = DateTime.now();
    return [
      OomaCallLog(
        id: 'cl-1',
        line: 'Home',
        direction: OomaCallDirection.incoming,
        phoneNumber: '(555) 014-8821',
        contactName: 'Alex Rivera',
        timestamp: now.subtract(const Duration(minutes: 28)),
        duration: const Duration(minutes: 4, seconds: 12),
      ),
      OomaCallLog(
        id: 'cl-2',
        line: 'Home',
        direction: OomaCallDirection.missed,
        phoneNumber: '(555) 019-3304',
        contactName: 'Dental Office',
        timestamp: now.subtract(const Duration(hours: 2, minutes: 15)),
        duration: Duration.zero,
      ),
      OomaCallLog(
        id: 'cl-3',
        line: 'Home',
        direction: OomaCallDirection.outgoing,
        phoneNumber: '(555) 011-2200',
        contactName: 'Sam Chen',
        timestamp: now.subtract(const Duration(hours: 5)),
        duration: const Duration(minutes: 11, seconds: 4),
      ),
      OomaCallLog(
        id: 'cl-4',
        line: 'Home',
        direction: OomaCallDirection.incoming,
        phoneNumber: '(555) 017-6670',
        timestamp: now.subtract(const Duration(days: 1, hours: 3)),
        duration: const Duration(seconds: 47),
      ),
    ];
  }

  static List<OomaVoicemail> _seedVoicemails() {
    final now = DateTime.now();
    return [
      OomaVoicemail(
        id: 'vm-1',
        fromNumber: '(555) 019-3304',
        fromName: 'Dental Office',
        timestamp: now.subtract(const Duration(hours: 2, minutes: 14)),
        duration: const Duration(seconds: 34),
        transcript:
            'Hi, this is a reminder about your appointment tomorrow at 10:30 AM. Call us back if you need to reschedule.',
        isRead: false,
      ),
      OomaVoicemail(
        id: 'vm-2',
        fromNumber: '(555) 014-8821',
        fromName: 'Alex Rivera',
        timestamp: now.subtract(const Duration(days: 1, hours: 6)),
        duration: const Duration(seconds: 19),
        transcript:
            'Hey, just checking if you are still free for dinner on Friday. Give me a ring when you get a chance.',
        isRead: true,
      ),
    ];
  }

  static List<OomaContact> _seedContacts() => const [
        OomaContact(
          id: 'ct-1',
          name: 'Alex Rivera',
          phoneNumber: '(555) 014-8821',
          label: 'Mobile',
          email: 'alex@example.com',
        ),
        OomaContact(
          id: 'ct-2',
          name: 'Sam Chen',
          phoneNumber: '(555) 011-2200',
          label: 'Home',
        ),
        OomaContact(
          id: 'ct-3',
          name: 'Dental Office',
          phoneNumber: '(555) 019-3304',
          label: 'Work',
        ),
      ];
}
