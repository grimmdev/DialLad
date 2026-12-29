import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'audio_io.dart';
import 'call_engine.dart';
import 'models/call_engine_config.dart';
import 'rtp_session.dart';
import 'srtp_session.dart';
import 'windows_audio_io.dart';

/// Pure-Dart RFC 3261 SIP signaling engine with UDP RTP (G.711 PCMU) media.
///
/// Handles real TCP/TLS signaling, `REGISTER`, RFC 2617 MD5 Digest auth
/// (`401`/`407`), `INVITE`, `ACK`, `BYE`, DTMF `INFO`, and two-way G.711 audio
/// on Windows via built-in `winmm.dll` (`AudioIO` is pluggable for Android,
/// macOS, and Linux).
class SipCallEngine implements CallEngine {
  SipCallEngine({
    SecureSocket Function(String host, int port)? socketFactory,
    AudioIO? audioIO,
  }) : _socketFactory = socketFactory {
    _rtp = RtpSession(
      audioIO: audioIO ?? createPlatformAudioIO(),
      onMediaTimeout: _onRtpTimeout,
      onRemotePcm: _handleRemotePcm,
    );
  }

  /// Optional listener invoked with decoded 8 kHz mono caller PCM frames.
  void Function(Int16List pcmSamples)? onRemotePcm;

  void _handleRemotePcm(Int16List pcm) {
    onRemotePcm?.call(pcm);
  }

  // Optional factory reserved for custom socket injection in tests.
  // ignore: unused_field
  final SecureSocket Function(String host, int port)? _socketFactory;
  late final RtpSession _rtp;

  void _onRtpTimeout() {
    if (_state != CallState.active && _state != CallState.ringing) return;
    _log('RTP stream ended (remote hangup timeout)');
    unawaited(_rtp.close());
    _clearCallState();
    _emit(CallState.ended);
    _emit(_socket != null ? CallState.ready : CallState.idle);
  }

  final _stateController = StreamController<CallState>.broadcast();
  final _logController = StreamController<String>.broadcast();
  final _random = Random.secure();

  CallEngineConfig? _config;
  Socket? _socket;
  StreamSubscription<List<int>>? _socketSub;
  Timer? _keepAliveTimer;
  bool _disposed = false;

  bool get _isTls => (_config?.transport ?? 'tcp').toLowerCase() == 'tls';
  String get _viaProto => _isTls ? 'TLS' : 'TCP';
  String get _transportParam => _isTls ? 'tls' : 'tcp';
  String _readBuffer = '';
  int _cseq = 1;
  String? _registerCallId;
  String? _registerFromTag;
  String? _publicHost;
  int? _publicPort;
  String? _activeCallId;
  String? _fromTag;
  String? _toTag;
  String? _activeNumber;
  String? _activeCallerName;
  String? _lastRegisterAuth;
  String? _lastInviteAuth;
  String? _lastInviteSdp;
  Map<String, String>? _incomingHeaders;
  List<String> _incomingVias = const [];
  String? _incomingSdp;
  String? _dialogRemoteTarget;
  List<String> _dialogRoutes = const [];
  String? _dialogLocalParty;
  String? _dialogRemoteParty;
  String? _lastInviteBranch;
  int _lastInviteSeq = 0;
  Completer<void>? _incomingAckCompleter;
  CallState _state = CallState.idle;
  bool _muted = false;

  @override
  CallState get state => _state;

  @override
  String? get activeNumber => _activeNumber;

  @override
  Stream<CallState> get stateStream => _stateController.stream;

  /// Diagnostic SIP signaling log stream (redacts passwords/secrets).
  Stream<String> get logStream => _logController.stream;

  /// Caller ID display name extracted from incoming SIP `From:` header.
  String? get activeCallerName => _activeCallerName;

  bool get isMuted => _muted;
  bool get isRecording => _rtp.isRecording;

  void setMicGain(double gain) => _rtp.setMicGain(gain);
  void setSpeakerGain(double gain) => _rtp.setSpeakerGain(gain);

  void startRecording(String filePath) {
    _rtp.startRecording(filePath);
    _log('Recording started -> $filePath');
  }

  Future<String?> stopRecording() async {
    final saved = await _rtp.stopRecording();
    if (saved != null) _log('Recording saved -> $saved');
    return saved;
  }

  void _emit(CallState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  void _log(String line) {
    if (!_logController.isClosed) {
      final now = DateTime.now();
      final ts = '${now.hour.toString().padLeft(2, '0')}:'
          '${now.minute.toString().padLeft(2, '0')}:'
          '${now.second.toString().padLeft(2, '0')}.'
          '${now.millisecond.toString().padLeft(3, '0')}';
      _logController.add('[$ts] $line');
    }
  }

  String _token(int bytes) {
    final data = List<int>.generate(bytes, (_) => _random.nextInt(256));
    return data.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String _localBranch() => 'z9hG4bK${_token(8)}';

  String _md5(String input) => md5.convert(utf8.encode(input)).toString();

  /// Computes an RFC 2617 MD5 Digest `Authorization` header value.
  static String buildDigestHeader({
    required String method,
    required String uri,
    required String username,
    required String password,
    required String challengeHeader,
    bool passwordIsHa1 = false,
  }) {
    String? param(String key) {
      final quoted = RegExp('$key="([^"]+)"').firstMatch(challengeHeader);
      if (quoted != null) return quoted.group(1);
      final bare = RegExp('$key=([^,\\s]+)').firstMatch(challengeHeader);
      return bare?.group(1);
    }

    final realm = param('realm') ?? '';
    final nonce = param('nonce') ?? '';
    final qop = param('qop');
    final opaque = param('opaque');

    String h(String s) => md5.convert(utf8.encode(s)).toString();
    final ha1 = passwordIsHa1 ? password : h('$username:$realm:$password');
    final ha2 = h('$method:$uri');

    final parts = <String>[
      'username="$username"',
      'realm="$realm"',
      'nonce="$nonce"',
      'uri="$uri"',
      'algorithm=MD5',
    ];

    if (qop != null && qop.contains('auth')) {
      const nc = '00000001';
      final cnonce = 'diallad01';
      final resp = h('$ha1:$nonce:$nc:$cnonce:auth:$ha2');
      parts
        ..add('qop=auth')
        ..add('nc=$nc')
        ..add('cnonce="$cnonce"')
        ..add('response="$resp"');
    } else {
      final resp = h('$ha1:$nonce:$ha2');
      parts.add('response="$resp"');
    }

    if (opaque != null) {
      parts.add('opaque="$opaque"');
    }

    return 'Digest ${parts.join(', ')}';
  }

  @override
  Future<void> initialize(CallEngineConfig config) async {
    await _closeSocket();
    _config = config;
    _emit(CallState.registering);
    final proto = config.transport.toUpperCase();
    _log('Connecting SIP $proto to ${config.serverHost}:${config.serverPort}...');

    final Socket socket = config.transport.toLowerCase() == 'tls'
        ? await SecureSocket.connect(
            config.serverHost,
            config.serverPort,
            timeout: const Duration(seconds: 10),
          )
        : await Socket.connect(
            config.serverHost,
            config.serverPort,
            timeout: const Duration(seconds: 10),
          );
    _socket = socket;
    _readBuffer = '';
    _socketSub = socket.listen(
      _onBytes,
      onError: (Object err) {
        _log('SIP socket error: $err');
        _stopKeepAlive();
        _emit(CallState.idle);
      },
      onDone: () {
        _log('SIP socket closed');
        _stopKeepAlive();
        if (_state != CallState.idle) _emit(CallState.idle);
      },
    );

    _startKeepAlive();
    await _sendRegister();
  }

  void _startKeepAlive() {
    _stopKeepAlive();
    _keepAliveTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      final sock = _socket;
      if (sock == null || _disposed) return;
      try {
        sock.write('\r\n\r\n');
      } catch (_) {}
    });
  }

  void _stopKeepAlive() {
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
  }

  void _onBytes(List<int> chunk) {
    _readBuffer += utf8.decode(chunk, allowMalformed: true);
    while (true) {
      // Strip RFC 5626 / Kamailio CRLF keepalive pings before the next message.
      _readBuffer = _readBuffer.replaceFirst(RegExp(r'^(\r?\n)+'), '');
      if (_readBuffer.isEmpty) break;
      final sep = _readBuffer.indexOf('\r\n\r\n');
      if (sep == -1) break;
      final headerBlock = _readBuffer.substring(0, sep);
      final lines = headerBlock.split('\r\n');
      var contentLength = 0;
      for (final line in lines.skip(1)) {
        final colon = line.indexOf(':');
        if (colon == -1) continue;
        final name = line.substring(0, colon).trim().toLowerCase();
        if (name == 'content-length' || name == 'l') {
          contentLength = int.tryParse(line.substring(colon + 1).trim()) ?? 0;
        }
      }
      final totalLen = sep + 4 + contentLength;
      if (_readBuffer.length < totalLen) break;
      final message = _readBuffer.substring(0, totalLen);
      _readBuffer = _readBuffer.substring(totalLen);
      _handleSipMessage(headerBlock, message.substring(sep + 4));
    }
  }

  String get _advertisedHost => _publicHost ?? _socket!.address.address;
  int get _advertisedPort => _publicPort ?? _socket!.port;

  void _captureNatAddress(List<String> viaHeaders) {
    if (viaHeaders.isEmpty) return;
    final via = viaHeaders.first;
    final rec = RegExp(r'received=([0-9.]+)').firstMatch(via)?.group(1);
    final rportStr = RegExp(r'rport=([0-9]+)').firstMatch(via)?.group(1);
    final rport = rportStr != null ? int.tryParse(rportStr) : null;
    if (rec != null && rec.isNotEmpty) _publicHost = rec;
    if (rport != null && rport > 0) _publicPort = rport;
  }

  void _handleSipMessage(String headerBlock, String body) {
    final lines = headerBlock.split('\r\n');
    if (lines.isEmpty) return;
    final startLine = lines.first;
    final headers = <String, String>{};
    // Collect all Record-Route and Via headers (order matters for RFC 3261 routing).
    final recordRoutes = <String>[];
    final viaHeaders = <String>[];
    for (final line in lines.skip(1)) {
      final colon = line.indexOf(':');
      if (colon == -1) continue;
      final k = line.substring(0, colon).trim().toLowerCase();
      final v = line.substring(colon + 1).trim();
      headers[k] = v;
      if (k == 'record-route') recordRoutes.add(v);
      if (k == 'via') viaHeaders.add(v);
    }

    _log('<- $startLine');

    // Handle incoming SIP requests from Kamailio (INVITE, BYE, CANCEL, ACK).
    if (!startLine.startsWith('SIP/2.0 ')) {
      final parts = startLine.split(' ');
      final reqMethod = (parts.isNotEmpty ? parts[0] : '').toUpperCase();
      final reqUri = parts.length > 1 ? parts[1] : '';
      if (reqMethod == 'INVITE') {
        _handleIncomingInvite(reqUri, headers, recordRoutes, viaHeaders, body);
      } else if (reqMethod == 'BYE' || reqMethod == 'CANCEL') {
        final reason = headers['reason'];
        if (reason != null && reason.isNotEmpty) {
          _log('   Reason: $reason');
        }
        _sendSimpleResponse(200, 'OK', headers, viaHeaders: viaHeaders);
        unawaited(_socket?.flush());
        unawaited(_rtp.close());
        _clearCallState();
        _emit(CallState.ended);
        _emit(CallState.ready);
      } else if (reqMethod == 'OPTIONS') {
        _sendSimpleResponse(200, 'OK', headers, viaHeaders: viaHeaders);
        unawaited(_socket?.flush());
      } else if (reqMethod == 'ACK') {
        final ackWaiter = _incomingAckCompleter;
        if (ackWaiter != null && !ackWaiter.isCompleted) {
          ackWaiter.complete();
        }
        return;
      }
      return;
    }

    final code = int.tryParse(startLine.split(' ')[1]) ?? 0;
    final cseq = headers['cseq'] ?? '';
    _captureNatAddress(viaHeaders);

    if (cseq.endsWith('REGISTER')) {
      if (code == 200) {
        if (_publicHost != null) {
          _log('NAT address: $_publicHost:$_publicPort');
        }
        _emit(CallState.ready);
      } else if ((code == 401 || code == 407) && _lastRegisterAuth == null) {
        final challenge =
            headers['www-authenticate'] ?? headers['proxy-authenticate'];
        if (challenge != null) {
          _sendRegister(challenge: challenge);
        } else {
          _emit(CallState.idle);
        }
      } else {
        _emit(CallState.idle);
      }
      return;
    }

    if (cseq.endsWith('INVITE')) {
      final toHdr = headers['to'] ?? '';
      final tagMatch = RegExp(r'tag=([^;\s]+)').firstMatch(toHdr);
      if (tagMatch != null) _toTag = tagMatch.group(1);

      if (code == 180 || code == 183) {
        _startRtpFromSdp(body);
        _emit(CallState.ringing);
      } else if (code == 200) {
        _captureOutboundDialog(headers, recordRoutes);
        _sendAck();
        _startRtpFromSdp(body);
        _emit(CallState.active);
      } else if ((code == 401 || code == 407) && _lastInviteAuth == null) {
        _sendAck();
        final challenge =
            headers['www-authenticate'] ?? headers['proxy-authenticate'];
        if (challenge != null && _activeNumber != null) {
          _sendInvite(
            _activeNumber!,
            challenge: challenge,
            isProxyAuth: code == 407,
          );
        } else {
          _activeCallId = null;
          _activeNumber = null;
          _emit(CallState.ready);
        }
      } else if (code >= 400) {
        _sendAck();
        _activeCallId = null;
        _activeNumber = null;
        _lastInviteAuth = null;
        _emit(CallState.ready);
      }
    }
  }

  static String? _extractUri(String? header) {
    if (header == null || header.isEmpty) return null;
    final angle = RegExp(r'<([^>]+)>').firstMatch(header);
    if (angle != null) return angle.group(1);
    return header.split(';').first.trim();
  }

  void _captureOutboundDialog(
    Map<String, String> headers,
    List<String> recordRoutes,
  ) {
    _dialogRemoteTarget = _extractUri(headers['contact']) ?? _dialogRemoteTarget;
    _dialogRoutes = recordRoutes.reversed.toList();
    _dialogLocalParty = headers['from'] ?? _dialogLocalParty;
    _dialogRemoteParty = headers['to'] ?? _dialogRemoteParty;
  }

  void _handleIncomingInvite(
    String requestUri,
    Map<String, String> headers,
    List<String> recordRoutes,
    List<String> viaHeaders,
    String body,
  ) {
    final fromHdr = headers['from'] ?? '';
    final userMatch = RegExp(r'sip:([^@>;]+)@').firstMatch(fromHdr);
    final caller = userMatch?.group(1) ?? 'Unknown';
    final nameMatch = RegExp(r'^"?([^"<]+?)"?\s*<sip:').firstMatch(fromHdr.trim());
    final displayName = nameMatch?.group(1)?.trim();

    final incomingCallId = headers['call-id'];
    // Ignore/acknowledge retransmitted INVITE for the same ringing call so we
    // never regenerate the To-tag while ringing (RFC 3261 dialog identity).
    if (_state == CallState.incomingRinging &&
        incomingCallId != null &&
        incomingCallId == _activeCallId &&
        _incomingHeaders != null) {
      _sendSimpleResponse(
        180,
        'Ringing',
        _incomingHeaders!,
        viaHeaders: viaHeaders,
      );
      unawaited(_socket?.flush());
      return;
    }

    _incomingHeaders = Map<String, String>.from(headers);
    _incomingVias = List<String>.from(viaHeaders);
    _incomingSdp = body;
    for (final sdpLine in body.split(RegExp(r'\r?\n'))) {
      final trimmed = sdpLine.trim();
      if (trimmed.startsWith('m=audio ') ||
          trimmed.startsWith('a=crypto') ||
          trimmed.startsWith('a=send') ||
          trimmed.startsWith('a=recv') ||
          trimmed.startsWith('a=inactive')) {
        _log('   SDP: $trimmed');
      }
    }
    _activeCallId = incomingCallId;
    _activeNumber = caller;
    _activeCallerName = (displayName == null || displayName.isEmpty || displayName == caller)
        ? null
        : displayName;
    _toTag = _token(6);

    final toHdr = headers['to'] ?? '';
    final taggedTo = toHdr.contains('tag=') ? toHdr : '$toHdr;tag=$_toTag';
    _incomingHeaders!['to'] = taggedTo;

    // For UAS (incoming call), local party is To and remote party is From.
    _dialogRemoteTarget = _extractUri(headers['contact']) ?? fromHdr;
    _dialogRoutes = List<String>.from(recordRoutes);
    _dialogLocalParty = taggedTo;
    _dialogRemoteParty = fromHdr;

    _sendSimpleResponse(180, 'Ringing', _incomingHeaders!, viaHeaders: _incomingVias);
    unawaited(_socket?.flush());
    _emit(CallState.incomingRinging);
  }

  void _sendSimpleResponse(
    int code,
    String reason,
    Map<String, String> reqHeaders, {
    List<String>? viaHeaders,
    String? sdpBody,
  }) {
    final sock = _socket;
    final cfg = _config;
    if (sock == null || cfg == null) return;
    final localHost = _advertisedHost;
    final localPort = _advertisedPort;
    final user = cfg.username ?? '';
    final body = sdpBody ?? '';
    final bodyBytes = utf8.encode(body).length;

    final msg = StringBuffer()..write('SIP/2.0 $code $reason\r\n');
    if (viaHeaders != null && viaHeaders.isNotEmpty) {
      for (final via in viaHeaders) {
        msg.write('Via: $via\r\n');
      }
    } else {
      msg.write('Via: ${reqHeaders['via'] ?? ''}\r\n');
    }
    msg
      ..write('From: ${reqHeaders['from'] ?? ''}\r\n')
      ..write('To: ${reqHeaders['to'] ?? ''}\r\n')
      ..write('Call-ID: ${reqHeaders['call-id'] ?? ''}\r\n')
      ..write('CSeq: ${reqHeaders['cseq'] ?? ''}\r\n');
    if (code == 200) {
      for (final rr in _dialogRoutes) {
        msg.write('Record-Route: $rr\r\n');
      }
    }
    if (code == 603) {
      msg.write('Reason: Q.850;cause=21;text="Call Rejected"\r\n');
    }
    msg
      ..write('Contact: <sip:$user@$localHost:$localPort;transport=$_transportParam>\r\n')
      ..write('Allow: INVITE, ACK, BYE, CANCEL, OPTIONS, INFO\r\n')
      ..write('User-Agent: DialLad/0.1\r\n');
    if (bodyBytes > 0) {
      msg.write('Content-Type: application/sdp\r\n');
    }
    msg
      ..write('Content-Length: $bodyBytes\r\n\r\n')
      ..write(body);
    _log('-> SIP/2.0 $code $reason');
    sock.write(msg.toString());
  }

  @override
  Future<void> answerCall() async {
    final headers = _incomingHeaders;
    final sock = _socket;
    _log('answerCall() tapped (state=$_state, hasHeaders=${headers != null}, hasSock=${sock != null})');
    if (_state != CallState.incomingRinging || headers == null || sock == null) {
      return;
    }
    try {
      final localHost = _advertisedHost;
      final rtpPort = _rtp.localPort ?? await _rtp.bind();
      _log('answerCall() RTP port=$rtpPort host=$localHost');
      final incomingSdp = _incomingSdp ?? '';
      final isSavp = RegExp(r'^m=audio\s+\d+\s+RTP/SAVP', multiLine: true)
          .hasMatch(incomingSdp);
      final remoteCrypto = isSavp ? SdesCryptoOffer.parse(incomingSdp) : null;
      final localCrypto =
          remoteCrypto != null ? SdesCryptoOffer.generate(remoteCrypto.tag) : null;
      if (remoteCrypto != null && localCrypto != null) {
        _rtp.configureSrtp(
          tx: SrtpContext.fromOffer(localCrypto),
          rx: SrtpContext.fromOffer(remoteCrypto),
        );
        _log('SRTP enabled (tag=${remoteCrypto.tag}, ${remoteCrypto.suite})');
      } else {
        _rtp.configureSrtp();
      }

      final sdpAnswer = [
        'v=0',
        'o=- ${DateTime.now().millisecondsSinceEpoch} 1 IN IP4 $localHost',
        's=DialLad',
        'c=IN IP4 $localHost',
        't=0 0',
        'm=audio $rtpPort ${localCrypto != null ? 'RTP/SAVP' : 'RTP/AVP'} 0 101',
        'a=rtpmap:0 PCMU/8000',
        'a=rtpmap:101 telephone-event/8000',
        if (localCrypto != null) localCrypto.toSdpLine(),
        'a=ptime:20',
        'a=sendrecv',
        '',
      ].join('\r\n');

      _sendSimpleResponse(200, 'OK', headers, viaHeaders: _incomingVias, sdpBody: sdpAnswer);
      await sock.flush().timeout(const Duration(seconds: 2));
      _log('answerCall() 200 OK flushed');
      if (_incomingSdp != null && _incomingSdp!.isNotEmpty) {
        _startRtpFromSdp(_incomingSdp!);
      }
      _emit(CallState.active);
    } catch (e) {
      _log('answerCall() error: $e');
    }
  }

  @override
  Future<void> declineCall() async {
    final headers = _incomingHeaders;
    final sock = _socket;
    final cfg = _config;
    final callId = _activeCallId;
    if (headers != null && sock != null && cfg != null && callId != null) {
      // Ooma's forking proxy ACKs 486/603 on this branch while keeping the
      // caller ringing. To actually terminate the caller's call immediately,
      // reply 200 OK (matching SRTP/SDP, without opening audio IO) and send BYE.
      final localHost = _advertisedHost;
      final rtpPort = _rtp.localPort ?? await _rtp.bind();
      final incomingSdp = _incomingSdp ?? '';
      final isSavp = RegExp(r'^m=audio\s+\d+\s+RTP/SAVP', multiLine: true)
          .hasMatch(incomingSdp);
      final remoteCrypto = isSavp ? SdesCryptoOffer.parse(incomingSdp) : null;
      final localCrypto =
          remoteCrypto != null ? SdesCryptoOffer.generate(remoteCrypto.tag) : null;
      final sdpAnswer = [
        'v=0',
        'o=- ${DateTime.now().millisecondsSinceEpoch} 1 IN IP4 $localHost',
        's=DialLad',
        'c=IN IP4 $localHost',
        't=0 0',
        'm=audio $rtpPort ${localCrypto != null ? 'RTP/SAVP' : 'RTP/AVP'} 0 101',
        'a=rtpmap:0 PCMU/8000',
        'a=rtpmap:101 telephone-event/8000',
        if (localCrypto != null) localCrypto.toSdpLine(),
        'a=ptime:20',
        'a=sendrecv',
        '',
      ].join('\r\n');

      _log('declineCall() force-rejecting (200 OK -> wait ACK -> BYE)');
      final ackWaiter = Completer<void>();
      _incomingAckCompleter = ackWaiter;
      _sendSimpleResponse(200, 'OK', headers, viaHeaders: _incomingVias, sdpBody: sdpAnswer);
      await sock.flush().timeout(const Duration(seconds: 2));
      try {
        await ackWaiter.future.timeout(const Duration(milliseconds: 800));
      } catch (_) {}
      _incomingAckCompleter = null;

      final user = cfg.username ?? '';
      final realm = cfg.realm ?? cfg.serverHost;
      final targetUri = _dialogRemoteTarget ?? 'sip:${_activeNumber ?? ''}@$realm';
      final fromHdr = _dialogLocalParty ?? '<sip:$user@$realm>;tag=$_toTag';
      final toHdr = _dialogRemoteParty ?? headers['from'] ?? '';
      final seq = _cseq++;
      final bye = StringBuffer()
        ..write('BYE $targetUri SIP/2.0\r\n')
        ..write('Via: SIP/2.0/$_viaProto ${sock.address.address}:${sock.port};branch=${_localBranch()};rport\r\n')
        ..write('Max-Forwards: 70\r\n');
      for (final route in _dialogRoutes) {
        bye.write('Route: $route\r\n');
      }
      bye
        ..write('From: $fromHdr\r\n')
        ..write('To: $toHdr\r\n')
        ..write('Call-ID: $callId\r\n')
        ..write('CSeq: $seq BYE\r\n')
        ..write('Content-Length: 0\r\n\r\n');
      _log('-> BYE $targetUri (CSeq $seq)');
      sock.write(bye.toString());
      await sock.flush().timeout(const Duration(seconds: 2));
    } else {
      _log('declineCall() ignored (hasHeaders=${headers != null}, hasSock=${sock != null})');
    }
    await _rtp.close();
    _clearCallState();
    _emit(CallState.ready);
  }

  void _clearCallState() {
    _activeCallId = null;
    _activeNumber = null;
    _activeCallerName = null;
    _toTag = null;
    _lastInviteAuth = null;
    _lastInviteSdp = null;
    _incomingHeaders = null;
    _incomingVias = const [];
    _incomingSdp = null;
    _dialogRemoteTarget = null;
    _dialogRoutes = const [];
    _dialogLocalParty = null;
    _dialogRemoteParty = null;
    _lastInviteBranch = null;
    _lastInviteSeq = 0;
    _muted = false;
  }

  void _startRtpFromSdp(String body) {
    final endpoint = parseSdpAudioEndpoint(body);
    if (endpoint == null) return;
    _log('RTP media -> ${endpoint.host}:${endpoint.port} (PCMU)');
    unawaited(_rtp.startMedia(endpoint));
  }

  Future<void> _sendRegister({String? challenge}) async {
    final cfg = _config;
    final sock = _socket;
    if (cfg == null || sock == null) return;
    final user = cfg.username ?? '';
    final realm = cfg.realm ?? cfg.serverHost;
    final uri = 'sip:$realm';
    final localHost = sock.address.address;
    final localPort = sock.port;
    final seq = _cseq++;

    String? authHeader;
    if (challenge != null && cfg.password != null) {
      // Reuse the same Call-ID and From tag on Digest retry per RFC 3261.
      authHeader = buildDigestHeader(
        method: 'REGISTER',
        uri: uri,
        username: user,
        password: cfg.password!,
        challengeHeader: challenge,
        passwordIsHa1: cfg.passwordIsHa1,
      );
      _lastRegisterAuth = authHeader;
    } else {
      _registerCallId = '${_token(12)}@$localHost';
      _registerFromTag = _token(6);
      _lastRegisterAuth = null;
    }

    final callId = _registerCallId ?? '${_token(12)}@$localHost';
    final tag = _registerFromTag ?? _token(6);
    final msg = StringBuffer()
      ..write('REGISTER $uri SIP/2.0\r\n')
      ..write('Via: SIP/2.0/$_viaProto $localHost:$localPort;branch=${_localBranch()};rport\r\n')
      ..write('Max-Forwards: 70\r\n')
      ..write('From: <sip:$user@$realm>;tag=$tag\r\n')
      ..write('To: <sip:$user@$realm>\r\n')
      ..write('Call-ID: $callId\r\n')
      ..write('CSeq: $seq REGISTER\r\n')
      ..write('Contact: <sip:$user@$_advertisedHost:$_advertisedPort;transport=$_transportParam>\r\n')
      ..write('Expires: 300\r\n')
      ..write('User-Agent: DialLad/0.1\r\n');
    if (authHeader != null) {
      msg.write('Authorization: $authHeader\r\n');
    }
    msg.write('Content-Length: 0\r\n\r\n');

    _log('-> REGISTER $uri (CSeq $seq)');
    sock.write(msg.toString());
    await sock.flush();
  }

  @override
  Future<void> placeCall(String phoneNumber) async {
    final digits = phoneNumber.replaceAll(RegExp(r'\D'), '');
    final normalized = digits.length == 10 ? '1$digits' : (digits.isEmpty ? phoneNumber.trim() : digits);
    _lastInviteAuth = null;
    _lastInviteSdp = null;
    await _sendInvite(normalized);
  }

  Future<void> _sendInvite(
    String phoneNumber, {
    String? challenge,
    bool isProxyAuth = false,
  }) async {
    final cfg = _config;
    final sock = _socket;
    if (cfg == null || sock == null) {
      throw StateError('SipCallEngine is not connected.');
    }

    final user = cfg.username ?? '';
    final realm = cfg.realm ?? cfg.serverHost;
    final targetUri = 'sip:$phoneNumber@$realm';
    final localHost = sock.address.address;
    final localPort = sock.port;
    final seq = _cseq++;

    String? authHeader;
    if (challenge != null && cfg.password != null) {
      authHeader = buildDigestHeader(
        method: 'INVITE',
        uri: targetUri,
        username: user,
        password: cfg.password!,
        challengeHeader: challenge,
        passwordIsHa1: cfg.passwordIsHa1,
      );
      _lastInviteAuth = authHeader;
    } else {
      _activeCallId = '${_token(12)}@$localHost';
      _fromTag = _token(6);
      _toTag = null;
      _activeNumber = phoneNumber;
    }

    final callId = _activeCallId!;
    final fromTag = _fromTag!;
    final rtpPort = _rtp.localPort ?? await _rtp.bind();

    // Advertise the real bound UDP RTP port with G.711 PCMU/PCMA.
    final sdp = _lastInviteSdp ??
        [
          'v=0',
          'o=- ${DateTime.now().millisecondsSinceEpoch} 1 IN IP4 $_advertisedHost',
          's=DialLad',
          'c=IN IP4 $_advertisedHost',
          't=0 0',
          'm=audio $rtpPort RTP/AVP 0 8 101',
          'a=rtpmap:0 PCMU/8000',
          'a=rtpmap:8 PCMA/8000',
          'a=rtpmap:101 telephone-event/8000',
          'a=ptime:20',
          'a=sendrecv',
          '',
        ].join('\r\n');
    _lastInviteSdp = sdp;

    final branch = _localBranch();
    _lastInviteBranch = branch;
    _lastInviteSeq = seq;
    final msg = StringBuffer()
      ..write('INVITE $targetUri SIP/2.0\r\n')
      ..write('Via: SIP/2.0/$_viaProto $localHost:$localPort;branch=$branch;rport\r\n')
      ..write('Max-Forwards: 70\r\n')
      ..write('From: <sip:$user@$realm>;tag=$fromTag\r\n')
      ..write('To: <$targetUri>\r\n')
      ..write('Call-ID: $callId\r\n')
      ..write('CSeq: $seq INVITE\r\n')
      ..write('Contact: <sip:$user@$_advertisedHost:$_advertisedPort;transport=$_transportParam>\r\n')
      ..write('User-Agent: DialLad/0.1\r\n');
    if (authHeader != null) {
      msg.write('${isProxyAuth ? 'Proxy-Authorization' : 'Authorization'}: $authHeader\r\n');
    }
    msg
      ..write('Content-Type: application/sdp\r\n')
      ..write('Content-Length: ${utf8.encode(sdp).length}\r\n\r\n')
      ..write(sdp);

    _emit(CallState.dialing);
    _log('-> INVITE $targetUri (CSeq $seq${authHeader != null ? ', auth' : ''})');
    sock.write(msg.toString());
    await sock.flush();
  }

  void _sendAck() {
    final cfg = _config;
    final sock = _socket;
    final callId = _activeCallId;
    final number = _activeNumber;
    if (cfg == null || sock == null || callId == null || number == null) return;
    final user = cfg.username ?? '';
    final realm = cfg.realm ?? cfg.serverHost;
    final targetUri = _dialogRemoteTarget ?? 'sip:$number@$realm';
    final fromHdr = _dialogLocalParty ?? '<sip:$user@$realm>;tag=$_fromTag';
    final toHdr = _dialogRemoteParty ??
        '<sip:$number@$realm>${_toTag != null ? ';tag=$_toTag' : ''}';
    final localHost = sock.address.address;
    final localPort = sock.port;

    final msg = StringBuffer()
      ..write('ACK $targetUri SIP/2.0\r\n')
      ..write('Via: SIP/2.0/$_viaProto $localHost:$localPort;branch=${_localBranch()}\r\n')
      ..write('Max-Forwards: 70\r\n');
    for (final route in _dialogRoutes) {
      msg.write('Route: $route\r\n');
    }
    msg
      ..write('From: $fromHdr\r\n')
      ..write('To: $toHdr\r\n')
      ..write('Call-ID: $callId\r\n')
      ..write('CSeq: ${_cseq - 1} ACK\r\n')
      ..write('Content-Length: 0\r\n\r\n');
    sock.write(msg.toString());
  }

  @override
  Future<void> hangUp() async {
    final cfg = _config;
    final sock = _socket;
    final callId = _activeCallId;
    final number = _activeNumber;
    if (cfg != null && sock != null && callId != null && number != null) {
      final user = cfg.username ?? '';
      final realm = cfg.realm ?? cfg.serverHost;
      final localHost = sock.address.address;
      final localPort = sock.port;

      if (_state == CallState.incomingRinging) {
        await declineCall();
        return;
      }

      if (_state == CallState.dialing || _state == CallState.ringing) {
        // RFC 3261: cancel an unanswered outbound INVITE using CANCEL (same branch & CSeq).
        final targetUri = 'sip:$number@$realm';
        final msg = StringBuffer()
          ..write('CANCEL $targetUri SIP/2.0\r\n')
          ..write('Via: SIP/2.0/$_viaProto $localHost:$localPort;branch=${_lastInviteBranch ?? _localBranch()};rport\r\n')
          ..write('Max-Forwards: 70\r\n')
          ..write('From: <sip:$user@$realm>;tag=$_fromTag\r\n')
          ..write('To: <$targetUri>\r\n')
          ..write('Call-ID: $callId\r\n')
          ..write('CSeq: $_lastInviteSeq CANCEL\r\n')
          ..write('Content-Length: 0\r\n\r\n');
        _log('-> CANCEL $targetUri (CSeq $_lastInviteSeq)');
        sock.write(msg.toString());
        await sock.flush();
      } else {
        // RFC 3261: send BYE to remote Contact with dialog Route headers and swapped From/To for UAS.
        final targetUri = _dialogRemoteTarget ?? 'sip:$number@$realm';
        final fromHdr = _dialogLocalParty ?? '<sip:$user@$realm>;tag=$_fromTag';
        final toHdr = _dialogRemoteParty ??
            '<sip:$number@$realm>${_toTag != null ? ';tag=$_toTag' : ''}';
        final seq = _cseq++;

        final msg = StringBuffer()
          ..write('BYE $targetUri SIP/2.0\r\n')
          ..write('Via: SIP/2.0/$_viaProto $localHost:$localPort;branch=${_localBranch()};rport\r\n')
          ..write('Max-Forwards: 70\r\n');
        for (final route in _dialogRoutes) {
          msg.write('Route: $route\r\n');
        }
        msg
          ..write('From: $fromHdr\r\n')
          ..write('To: $toHdr\r\n')
          ..write('Call-ID: $callId\r\n')
          ..write('CSeq: $seq BYE\r\n')
          ..write('Content-Length: 0\r\n\r\n');
        _log('-> BYE $targetUri (CSeq $seq)');
        sock.write(msg.toString());
        await sock.flush();
      }
    }

    await _rtp.close();
    _clearCallState();
    _emit(CallState.ended);
    if (_socket != null) {
      _emit(CallState.ready);
    } else {
      _emit(CallState.idle);
    }
  }

  @override
  Future<void> sendDtmf(String digit) async {
    final cfg = _config;
    final sock = _socket;
    final callId = _activeCallId;
    final number = _activeNumber;
    if (cfg == null || sock == null || callId == null || number == null) return;

    final user = cfg.username ?? '';
    final realm = cfg.realm ?? cfg.serverHost;
    final targetUri = 'sip:$number@$realm';
    final toTagPart = _toTag != null ? ';tag=$_toTag' : '';
    final body = 'Signal=$digit\r\nDuration=160\r\n';
    final localHost = sock.address.address;
    final localPort = sock.port;
    final seq = _cseq++;

    final msg = StringBuffer()
      ..write('INFO $targetUri SIP/2.0\r\n')
      ..write('Via: SIP/2.0/$_viaProto $localHost:$localPort;branch=${_localBranch()}\r\n')
      ..write('Max-Forwards: 70\r\n')
      ..write('From: <sip:$user@$realm>;tag=$_fromTag\r\n')
      ..write('To: <$targetUri>$toTagPart\r\n')
      ..write('Call-ID: $callId\r\n')
      ..write('CSeq: $seq INFO\r\n')
      ..write('Content-Type: application/dtmf-relay\r\n')
      ..write('Content-Length: ${utf8.encode(body).length}\r\n\r\n')
      ..write(body);
    _log('-> INFO DTMF $digit (CSeq $seq)');
    sock.write(msg.toString());
    await sock.flush();
  }

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    _rtp.setMuted(muted);
  }

  Future<void> _closeSocket() async {
    _stopKeepAlive();
    await _socketSub?.cancel();
    _socketSub = null;
    await _socket?.close();
    _socket = null;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _rtp.close();
    await _closeSocket();
    await _stateController.close();
    await _logController.close();
  }

  /// Helper exposed for unit tests.
  String debugHash(String input) => _md5(input);
}
