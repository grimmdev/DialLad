import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ooma_client/ooma_client.dart';
import 'package:ooma_client/src/srtp_session.dart';
import 'package:test/test.dart';

void main() {
  test('buildDigestHeader produces RFC 2617 MD5 response with qop=auth', () {
    final header = SipCallEngine.buildDigestHeader(
      method: 'REGISTER',
      uri: 'sip:oomamobile.com',
      username: '5550100001',
      password: 'secret',
      challengeHeader: 'Digest realm="oomamobile.com", nonce="abc123", qop="auth"',
    );
    expect(header, startsWith('Digest '));
    expect(header, contains('username="5550100001"'));
    expect(header, contains('realm="oomamobile.com"'));
    expect(header, contains('nonce="abc123"'));
    expect(header, contains('qop=auth'));
    expect(header, contains('response="'));
  });

  test('incoming INVITE retransmission keeps To-tag and answerCall sends valid 200 OK', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final received = <String>[];
    final registerDone = Completer<void>();
    final twoHundredReceived = Completer<String>();
    Socket? peer;

    var buf = '';
    server.listen((sock) {
      peer = sock;
      sock.listen((chunk) {
        buf += utf8.decode(chunk, allowMalformed: true);
        while (true) {
          buf = buf.replaceFirst(RegExp(r'^(\r?\n)+'), '');
          final sep = buf.indexOf('\r\n\r\n');
          if (sep == -1) break;
          final hdr = buf.substring(0, sep);
          var cl = 0;
          for (final l in hdr.split('\r\n').skip(1)) {
            if (l.toLowerCase().startsWith('content-length:')) {
              cl = int.tryParse(l.split(':').last.trim()) ?? 0;
            }
          }
          final total = sep + 4 + cl;
          if (buf.length < total) break;
          final msg = buf.substring(0, total);
          buf = buf.substring(total);
          received.add(msg);

          if (msg.startsWith('REGISTER ')) {
            final callId = RegExp(r'Call-ID: ([^\r\n]+)').firstMatch(msg)!.group(1)!;
            final from = RegExp(r'From: ([^\r\n]+)').firstMatch(msg)!.group(1)!;
            final to = RegExp(r'To: ([^\r\n]+)').firstMatch(msg)!.group(1)!;
            final cseq = RegExp(r'CSeq: ([^\r\n]+)').firstMatch(msg)!.group(1)!;
            final via = RegExp(r'Via: ([^\r\n]+)').firstMatch(msg)!.group(1)!;
            sock.write(
              'SIP/2.0 200 OK\r\n'
              'Via: $via;received=127.0.0.1;rport=55555\r\n'
              'From: $from\r\n'
              'To: $to;tag=srv1\r\n'
              'Call-ID: $callId\r\n'
              'CSeq: $cseq\r\n'
              'Content-Length: 0\r\n\r\n',
            );
            if (!registerDone.isCompleted) registerDone.complete();
          } else if (msg.startsWith('SIP/2.0 200 OK')) {
            if (!twoHundredReceived.isCompleted) twoHundredReceived.complete(msg);
          }
        }
      });
    });

    final engine = SipCallEngine();
    final states = <CallState>[];
    final sub = engine.stateStream.listen(states.add);

    await engine.initialize(CallEngineConfig(
      protocol: 'sip',
      serverHost: '127.0.0.1',
      serverPort: server.port,
      transport: 'tcp',
      username: '15550100001',
      password: 'ha1',
      realm: 'oomamobile.com',
      passwordIsHa1: true,
    ));
    await registerDone.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final remoteCrypto = SdesCryptoOffer.generate(5);
    final sdp = [
      'v=0',
      'o=- 1 1 IN IP4 127.0.0.1',
      's=call',
      'c=IN IP4 127.0.0.1',
      't=0 0',
      'm=audio 40000 RTP/SAVP 0 101',
      'a=rtpmap:0 PCMU/8000',
      'a=rtpmap:101 telephone-event/8000',
      remoteCrypto.toSdpLine(),
      '',
    ].join('\r\n');
    final invite = 'INVITE sip:15550100001@127.0.0.1:55555;transport=tcp SIP/2.0\r\n'
        'Via: SIP/2.0/TCP 198.51.100.1:5060;branch=z9hG4bK-outer\r\n'
        'Via: SIP/2.0/UDP 198.51.100.2:5060;branch=z9hG4bK-inner\r\n'
        'Record-Route: <sip:198.51.100.1:5060;transport=tcp;lr>\r\n'
        'From: "Test Caller" <sip:15550109999@oomamobile.com>;tag=from1\r\n'
        'To: <sip:15550100001@oomamobile.com>\r\n'
        'Call-ID: inc-call-1@198.51.100.1\r\n'
        'CSeq: 101 INVITE\r\n'
        'Contact: <sip:15550109999@198.51.100.1:5060;transport=tcp>\r\n'
        'Content-Type: application/sdp\r\n'
        'Content-Length: ${utf8.encode(sdp).length}\r\n\r\n'
        '$sdp';

    peer!.write(invite);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    peer!.write(invite); // retransmission while ringing
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(engine.state, CallState.incomingRinging);
    await engine.answerCall();
    final ok = await twoHundredReceived.future.timeout(const Duration(seconds: 5));

    final ringings = received.where((m) => m.startsWith('SIP/2.0 180 Ringing')).toList();
    expect(ringings.length, 2);
    final tag1 = RegExp(r'To:[^\r\n]*tag=([^;\r\n]+)').firstMatch(ringings[0])!.group(1)!;
    final tag2 = RegExp(r'To:[^\r\n]*tag=([^;\r\n]+)').firstMatch(ringings[1])!.group(1)!;
    final tagOk = RegExp(r'To:[^\r\n]*tag=([^;\r\n]+)').firstMatch(ok)!.group(1)!;
    expect(tag1, equals(tag2));
    expect(tagOk, equals(tag1));

    expect(ok, contains('Via: SIP/2.0/TCP 198.51.100.1:5060;branch=z9hG4bK-outer'));
    expect(ok, contains('Via: SIP/2.0/UDP 198.51.100.2:5060;branch=z9hG4bK-inner'));
    expect(ok, contains('Record-Route: <sip:198.51.100.1:5060;transport=tcp;lr>'));
    expect(ok, contains('Allow: INVITE, ACK, BYE, CANCEL, OPTIONS, INFO'));
    expect(ok, contains('Content-Type: application/sdp'));
    expect(ok, contains('RTP/SAVP 0 101'));
    expect(ok, contains('a=crypto:5 AES_CM_128_HMAC_SHA1_80 inline:'));
    expect(ok, contains('m=audio '));

    await sub.cancel();
    await engine.dispose();
    await server.close();
  });
}
