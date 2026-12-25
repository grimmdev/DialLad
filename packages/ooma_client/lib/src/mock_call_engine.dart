import 'dart:async';

import 'call_engine.dart';
import 'models/call_engine_config.dart';

/// Simulated call engine used until `com.ooma.mobile2` VoIP protocol is mapped.
class MockCallEngine implements CallEngine {
  final _controller = StreamController<CallState>.broadcast();
  CallState _state = CallState.idle;
  String? _activeNumber;
  bool _muted = false;

  bool get isMuted => _muted;

  @override
  CallState get state => _state;

  @override
  String? get activeNumber => _activeNumber;

  @override
  Stream<CallState> get stateStream => _controller.stream;

  void _emit(CallState next) {
    _state = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  @override
  Future<void> initialize(CallEngineConfig config) async {
    _emit(CallState.registering);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    _emit(CallState.ready);
  }

  @override
  Future<void> placeCall(String phoneNumber) async {
    _activeNumber = phoneNumber;
    _emit(CallState.dialing);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    _emit(CallState.ringing);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (_state == CallState.ringing) {
      _emit(CallState.active);
    }
  }

  @override
  Future<void> answerCall() async {
    if (_state == CallState.incomingRinging) {
      _emit(CallState.active);
    }
  }

  @override
  Future<void> declineCall() async {
    _activeNumber = null;
    _emit(CallState.ready);
  }

  @override
  Future<void> hangUp() async {
    _activeNumber = null;
    _muted = false;
    _emit(CallState.ended);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    _emit(CallState.ready);
  }

  @override
  Future<void> sendDtmf(String digit) async {}

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}
