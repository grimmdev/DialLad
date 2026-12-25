import 'dart:async';

import 'models/call_engine_config.dart';

enum CallState {
  idle,
  registering,
  ready,
  dialing,
  ringing,
  incomingRinging,
  active,
  ended,
}

/// Abstract VoIP/SIP calling engine for DialLad desktop & mobile.
abstract interface class CallEngine {
  CallState get state;
  String? get activeNumber;
  Stream<CallState> get stateStream;

  Future<void> initialize(CallEngineConfig config);
  Future<void> placeCall(String phoneNumber);
  Future<void> answerCall();
  Future<void> declineCall();
  Future<void> hangUp();
  Future<void> sendDtmf(String digit);
  Future<void> setMuted(bool muted);
  Future<void> dispose();
}
