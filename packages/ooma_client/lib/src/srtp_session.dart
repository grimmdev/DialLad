import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const String srtpSuiteAesCm128HmacSha180 = 'AES_CM_128_HMAC_SHA1_80';

/// Parsed RFC 4568 SDES `a=crypto:` attribute for `AES_CM_128_HMAC_SHA1_80`.
class SdesCryptoOffer {
  const SdesCryptoOffer({
    required this.tag,
    required this.suite,
    required this.masterKey,
    required this.masterSalt,
  });

  final int tag;
  final String suite;
  final Uint8List masterKey; // 16 bytes
  final Uint8List masterSalt; // 14 bytes

  String get inlineBase64 {
    final combined = Uint8List(30);
    combined.setRange(0, 16, masterKey);
    combined.setRange(16, 30, masterSalt);
    return base64.encode(combined);
  }

  String toSdpLine() => 'a=crypto:$tag $suite inline:$inlineBase64';

  /// Parses the first `AES_CM_128_HMAC_SHA1_80` SDES line found in [sdp].
  static SdesCryptoOffer? parse(String sdp) {
    final regex = RegExp(
      r'^a=crypto:(\d+)\s+(AES_CM_128_HMAC_SHA1_80)\s+inline:([A-Za-z0-9+/=]+)',
      multiLine: true,
    );
    for (final line in sdp.split(RegExp(r'\r?\n'))) {
      final match = regex.firstMatch(line.trim());
      if (match == null) continue;
      final tag = int.tryParse(match.group(1)!);
      final suite = match.group(2)!;
      final b64 = match.group(3)!;
      if (tag == null) continue;
      try {
        final raw = base64.decode(b64);
        if (raw.length != 30) continue;
        return SdesCryptoOffer(
          tag: tag,
          suite: suite,
          masterKey: Uint8List.fromList(raw.sublist(0, 16)),
          masterSalt: Uint8List.fromList(raw.sublist(16, 30)),
        );
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// Generates a fresh cryptographically random answer matching [tag].
  static SdesCryptoOffer generate(int tag) {
    final rng = Random.secure();
    final key = Uint8List.fromList(List<int>.generate(16, (_) => rng.nextInt(256)));
    final salt = Uint8List.fromList(List<int>.generate(14, (_) => rng.nextInt(256)));
    return SdesCryptoOffer(
      tag: tag,
      suite: srtpSuiteAesCm128HmacSha180,
      masterKey: key,
      masterSalt: salt,
    );
  }
}

/// Pure-Dart FIPS-197 AES-128 block cipher (encrypt-only, for AES-CM / CTR).
class Aes128 {
  Aes128(Uint8List key) {
    if (key.length != 16) {
      throw ArgumentError('AES-128 requires a 16-byte key.');
    }
    _roundKeys = _expandKey(key);
  }

  late final Uint8List _roundKeys;

  static const List<int> _sbox = <int>[
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
  ];

  static const List<int> _rcon = <int>[
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36,
  ];

  static Uint8List _expandKey(Uint8List key) {
    final rk = Uint8List(176); // 11 * 16 bytes
    rk.setRange(0, 16, key);
    var offset = 16;
    var rconIdx = 1;
    while (offset < 176) {
      var t0 = rk[offset - 4];
      var t1 = rk[offset - 3];
      var t2 = rk[offset - 2];
      var t3 = rk[offset - 1];
      if (offset % 16 == 0) {
        final tmp = t0;
        t0 = _sbox[t1] ^ _rcon[rconIdx++];
        t1 = _sbox[t2];
        t2 = _sbox[t3];
        t3 = _sbox[tmp];
      }
      rk[offset] = rk[offset - 16] ^ t0;
      rk[offset + 1] = rk[offset - 15] ^ t1;
      rk[offset + 2] = rk[offset - 14] ^ t2;
      rk[offset + 3] = rk[offset - 13] ^ t3;
      offset += 4;
    }
    return rk;
  }

  static int _xtime(int x) => ((x << 1) ^ (((x >> 7) & 1) * 0x1b)) & 0xff;

  /// Encrypts a single 16-byte block and returns a new 16-byte ciphertext block.
  Uint8List encryptBlock(Uint8List input) {
    final s = Uint8List.fromList(input.sublist(0, 16));
    for (var i = 0; i < 16; i++) {
      s[i] ^= _roundKeys[i];
    }

    for (var round = 1; round <= 10; round++) {
      // SubBytes
      for (var i = 0; i < 16; i++) {
        s[i] = _sbox[s[i]];
      }
      // ShiftRows (column-major layout)
      var t = s[1]; s[1] = s[5]; s[5] = s[9]; s[9] = s[13]; s[13] = t;
      t = s[2]; s[2] = s[10]; s[10] = t;
      t = s[6]; s[6] = s[14]; s[14] = t;
      t = s[15]; s[15] = s[11]; s[11] = s[7]; s[7] = s[3]; s[3] = t;

      // MixColumns (skip on round 10)
      if (round < 10) {
        for (var c = 0; c < 16; c += 4) {
          final a0 = s[c], a1 = s[c + 1], a2 = s[c + 2], a3 = s[c + 3];
          final xorAll = a0 ^ a1 ^ a2 ^ a3;
          s[c] = a0 ^ xorAll ^ _xtime(a0 ^ a1);
          s[c + 1] = a1 ^ xorAll ^ _xtime(a1 ^ a2);
          s[c + 2] = a2 ^ xorAll ^ _xtime(a2 ^ a3);
          s[c + 3] = a3 ^ xorAll ^ _xtime(a3 ^ a0);
        }
      }

      // AddRoundKey
      final rkOff = round * 16;
      for (var i = 0; i < 16; i++) {
        s[i] ^= _roundKeys[rkOff + i];
      }
    }
    return s;
  }
}

/// RFC 3711 SRTP context for `AES_CM_128_HMAC_SHA1_80` (10-byte auth tag).
class SrtpContext {
  SrtpContext._(this._sessionEncKey, this._sessionAuthKey, this._sessionSalt)
      : _aes = Aes128(_sessionEncKey);

  factory SrtpContext.fromOffer(SdesCryptoOffer offer) {
    final masterAes = Aes128(offer.masterKey);
    final encKey = _deriveKey(masterAes, offer.masterSalt, 0x00, 16);
    final authKey = _deriveKey(masterAes, offer.masterSalt, 0x01, 20);
    final salt = _deriveKey(masterAes, offer.masterSalt, 0x02, 14);
    return SrtpContext._(encKey, authKey, salt);
  }

  static const int authTagLength = 10;

  final Uint8List _sessionEncKey;
  final Uint8List _sessionAuthKey;
  final Uint8List _sessionSalt;
  final Aes128 _aes;

  int _roc = 0;
  int? _highestSeq;

  /// RFC 3711 §4.3.1 KDF with key derivation rate = 0.
  static Uint8List _deriveKey(
    Aes128 masterAes,
    Uint8List masterSalt,
    int label,
    int outLen,
  ) {
    final out = Uint8List(outLen);
    final x = Uint8List(16);
    var pos = 0;
    var blockIdx = 0;
    while (pos < outLen) {
      x.fillRange(0, 16, 0);
      x.setRange(0, 14, masterSalt);
      x[7] ^= label;
      x[14] = (blockIdx >> 8) & 0xff;
      x[15] = blockIdx & 0xff;
      final ks = masterAes.encryptBlock(x);
      final take = min(16, outLen - pos);
      out.setRange(pos, pos + take, ks);
      pos += take;
      blockIdx++;
    }
    return out;
  }

  Uint8List _applyAesCm(Uint8List payload, int ssrc, int roc, int seq) {
    final iv = Uint8List(16);
    // k_s * 2^16 (bytes 0..13)
    iv.setRange(0, 14, _sessionSalt);
    // XOR SSRC at bytes 4..7
    iv[4] ^= (ssrc >> 24) & 0xff;
    iv[5] ^= (ssrc >> 16) & 0xff;
    iv[6] ^= (ssrc >> 8) & 0xff;
    iv[7] ^= ssrc & 0xff;
    // XOR packet index (roc << 16 | seq) * 2^16 at bytes 8..13
    iv[8] ^= (roc >> 24) & 0xff;
    iv[9] ^= (roc >> 16) & 0xff;
    iv[10] ^= (roc >> 8) & 0xff;
    iv[11] ^= roc & 0xff;
    iv[12] ^= (seq >> 8) & 0xff;
    iv[13] ^= seq & 0xff;

    final out = Uint8List(payload.length);
    var offset = 0;
    var counter = 0;
    while (offset < payload.length) {
      iv[14] = (counter >> 8) & 0xff;
      iv[15] = counter & 0xff;
      final ks = _aes.encryptBlock(iv);
      final take = min(16, payload.length - offset);
      for (var i = 0; i < take; i++) {
        out[offset + i] = payload[offset + i] ^ ks[i];
      }
      offset += take;
      counter++;
    }
    return out;
  }

  Uint8List _computeTag(Uint8List packetWithoutTag, int roc) {
    final input = Uint8List(packetWithoutTag.length + 4);
    input.setRange(0, packetWithoutTag.length, packetWithoutTag);
    final tail = packetWithoutTag.length;
    input[tail] = (roc >> 24) & 0xff;
    input[tail + 1] = (roc >> 16) & 0xff;
    input[tail + 2] = (roc >> 8) & 0xff;
    input[tail + 3] = roc & 0xff;
    final digest = Hmac(sha1, _sessionAuthKey).convert(input);
    return Uint8List.fromList(digest.bytes.sublist(0, authTagLength));
  }

  static int _rtpHeaderLength(Uint8List packet) {
    if (packet.length < 12) return -1;
    final cc = packet[0] & 0x0f;
    var len = 12 + (cc * 4);
    if ((packet[0] & 0x10) != 0) {
      if (packet.length < len + 4) return -1;
      final extWords = (packet[len + 2] << 8) | packet[len + 3];
      len += 4 + (extWords * 4);
    }
    return len <= packet.length ? len : -1;
  }

  int _estimateRoc(int seq) {
    final last = _highestSeq;
    if (last == null) return _roc;
    if (last < 32768) {
      if (seq - last > 32768) return _roc > 0 ? _roc - 1 : 0;
      return _roc;
    } else {
      if (last - 32768 > seq) return _roc + 1;
      return _roc;
    }
  }

  void _updateRoc(int seq, int v) {
    final last = _highestSeq;
    if (last == null) {
      _highestSeq = seq;
      return;
    }
    if (v == _roc && seq > last) {
      _highestSeq = seq;
    } else if (v > _roc) {
      _roc = v;
      _highestSeq = seq;
    }
  }

  /// Encrypts and authenticates an outbound RTP packet into an SRTP packet.
  Uint8List protect(Uint8List rtpPacket) {
    final hdrLen = _rtpHeaderLength(rtpPacket);
    if (hdrLen < 0) return rtpPacket;
    final bd = ByteData.sublistView(rtpPacket);
    final seq = bd.getUint16(2);
    final ssrc = bd.getUint32(8);
    final v = _estimateRoc(seq);
    final encryptedPayload = _applyAesCm(
      Uint8List.sublistView(rtpPacket, hdrLen),
      ssrc,
      v,
      seq,
    );
    final bodyLen = hdrLen + encryptedPayload.length;
    final withoutTag = Uint8List(bodyLen);
    withoutTag.setRange(0, hdrLen, rtpPacket);
    withoutTag.setRange(hdrLen, bodyLen, encryptedPayload);
    final tag = _computeTag(withoutTag, v);
    _updateRoc(seq, v);

    final out = Uint8List(bodyLen + authTagLength);
    out.setRange(0, bodyLen, withoutTag);
    out.setRange(bodyLen, out.length, tag);
    return out;
  }

  /// Verifies and decrypts an inbound SRTP packet. Returns `null` if invalid.
  Uint8List? unprotect(Uint8List srtpPacket) {
    if (srtpPacket.length <= 12 + authTagLength) return null;
    final bodyLen = srtpPacket.length - authTagLength;
    final withoutTag = Uint8List.sublistView(srtpPacket, 0, bodyLen);
    final hdrLen = _rtpHeaderLength(withoutTag);
    if (hdrLen < 0) return null;

    final bd = ByteData.sublistView(withoutTag);
    final seq = bd.getUint16(2);
    final ssrc = bd.getUint32(8);
    final v = _estimateRoc(seq);

    final expectedTag = _computeTag(withoutTag, v);
    var diff = 0;
    for (var i = 0; i < authTagLength; i++) {
      diff |= expectedTag[i] ^ srtpPacket[bodyLen + i];
    }
    if (diff != 0) return null;

    final decryptedPayload = _applyAesCm(
      Uint8List.sublistView(withoutTag, hdrLen),
      ssrc,
      v,
      seq,
    );
    _updateRoc(seq, v);

    final out = Uint8List(bodyLen);
    out.setRange(0, hdrLen, withoutTag);
    out.setRange(hdrLen, bodyLen, decryptedPayload);
    return out;
  }

  /// Exposed for unit tests.
  Uint8List get debugSessionEncKey => Uint8List.fromList(_sessionEncKey);
}
