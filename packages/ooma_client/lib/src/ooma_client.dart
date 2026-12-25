import 'models/call_engine_config.dart';
import 'models/ooma_call_log.dart';
import 'models/ooma_contact.dart';
import 'models/ooma_session.dart';
import 'models/ooma_telo_status.dart';
import 'models/ooma_voicemail.dart';

/// Abstract contract for interacting with Ooma Telo / Home services.
///
/// Implementations:
/// - [OomaMobileClient] for live `my.ooma.com` + `apiv2-res.ooma.com` access
/// - [MockOomaClient] for unit tests
abstract interface class OomaClient {
  String get adapterName;
  OomaSession? get currentSession;

  Future<OomaSession> login({
    required String phoneNumber,
    required String password,
    bool rememberMe = true,
  });

  Future<void> logout();

  Future<OomaTeloStatus> getTeloStatus();

  Future<List<OomaCallLog>> getCallLogs({OomaCallDirection? filter});

  Future<List<OomaVoicemail>> getVoicemails({String folder = 'inbox'});

  Future<void> markVoicemailRead(String id, {required bool isRead});

  Future<void> deleteVoicemail(String id);

  Future<List<OomaContact>> getContacts();

  Future<CallEngineConfig> getCallEngineConfig();
}
