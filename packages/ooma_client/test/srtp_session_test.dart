import 'dart:typed_data';

import 'package:ooma_client/src/srtp_session.dart';
import 'package:test/test.dart';

Uint8List _hex(String s) {
  final clean = s.replaceAll(' ', '');
  return Uint8List.fromList([
    for (var i = 0; i < clean.length; i += 2)
      int.parse(clean.substring(i, i + 2), radix: 16),
  ]);
}

void main() {
  test('Aes128 matches FIPS-197 Appendix B test vector', () {
    final key = _hex('000102030405060708090a0b0c0d0e0f');
    final pt = _hex('00112233445566778899aabbccddeeff');
    final expected = _hex('69c4e0d86a7b0430d8cdb78070b4c55a');
    expect(Aes128(key).encryptBlock(pt), equals(expected));
  });

  test('SdesCryptoOffer parses and formats AES_CM_128_HMAC_SHA1_80', () {
    final generated = SdesCryptoOffer.generate(5);
    final sdp = 'm=audio 17250 RTP/SAVP 0 101\r\n${generated.toSdpLine()}\r\n';
    final parsed = SdesCryptoOffer.parse(sdp);
    expect(parsed, isNotNull);
    expect(parsed!.tag, equals(5));
    expect(parsed.suite, equals(srtpSuiteAesCm128HmacSha180));
    expect(parsed.masterKey, equals(generated.masterKey));
    expect(parsed.masterSalt, equals(generated.masterSalt));
  });

  test('SrtpContext round-trips RTP packet and rejects tampered packets', () {
    final offer = SdesCryptoOffer.generate(1);
    final tx = SrtpContext.fromOffer(offer);
    final rx = SrtpContext.fromOffer(offer);

    final rtp = Uint8List(12 + 160);
    rtp[0] = 0x80; // V=2
    rtp[1] = 0x00; // PT=0 (PCMU)
    final bd = ByteData.sublistView(rtp);
    bd.setUint16(2, 1234);
    bd.setUint32(4, 16000);
    bd.setUint32(8, 0x11223344);
    for (var i = 0; i < 160; i++) {
      rtp[12 + i] = i & 0xff;
    }

    final protected = tx.protect(rtp);
    expect(protected.length, equals(rtp.length + SrtpContext.authTagLength));
    expect(protected.sublist(12, 172), isNot(equals(rtp.sublist(12, 172))));

    final unprotected = rx.unprotect(protected);
    expect(unprotected, equals(rtp));

    final tampered = Uint8List.fromList(protected);
    tampered[20] ^= 0x01;
    expect(rx.unprotect(tampered), isNull);
  });
}
