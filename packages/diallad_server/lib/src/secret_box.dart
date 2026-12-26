import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'security.dart';

/// Authenticated symmetric encryption for server-side secrets at rest
/// (`v1:ctr-hmac:<iv_b64>:<ct_b64>:<mac_b64>`).
///
/// Uses SHA-256-CTR stream encryption + HMAC-SHA256 (Encrypt-then-MAC) with
/// separate derived subkeys from [passphrase] — zero native dependencies.
class SecretBox {
  SecretBox(String passphrase)
      : _encKey = sha256.convert(utf8.encode('diallad-enc:$passphrase')).bytes,
        _macKey = sha256.convert(utf8.encode('diallad-mac:$passphrase')).bytes;

  final List<int> _encKey;
  final List<int> _macKey;
  static final _rng = Random.secure();

  Uint8List _keystream(List<int> iv, int length) {
    final out = Uint8List(length);
    var offset = 0;
    var counter = 0;
    while (offset < length) {
      final blockInput = <int>[
        ..._encKey,
        ...iv,
        (counter >> 24) & 0xff,
        (counter >> 16) & 0xff,
        (counter >> 8) & 0xff,
        counter & 0xff,
      ];
      final digest = sha256.convert(blockInput).bytes;
      final take = min(digest.length, length - offset);
      out.setRange(offset, offset + take, digest);
      offset += take;
      counter++;
    }
    return out;
  }

  String encryptString(String plaintext) {
    final iv = List<int>.generate(16, (_) => _rng.nextInt(256));
    final pt = utf8.encode(plaintext);
    final ks = _keystream(iv, pt.length);
    final ct = Uint8List(pt.length);
    for (var i = 0; i < pt.length; i++) {
      ct[i] = pt[i] ^ ks[i];
    }
    final ivB64 = base64Url.encode(iv);
    final ctB64 = base64Url.encode(ct);
    final mac = Hmac(sha256, _macKey)
        .convert(utf8.encode('$ivB64.$ctB64'))
        .bytes;
    final macB64 = base64Url.encode(mac);
    return 'v1:ctr-hmac:$ivB64:$ctB64:$macB64';
  }

  String? decryptString(String envelope) {
    final parts = envelope.trim().split(':');
    if (parts.length != 5 || parts[0] != 'v1' || parts[1] != 'ctr-hmac') {
      return null;
    }
    final ivB64 = parts[2];
    final ctB64 = parts[3];
    final macB64 = parts[4];
    final expectedMac = base64Url.encode(
      Hmac(sha256, _macKey).convert(utf8.encode('$ivB64.$ctB64')).bytes,
    );
    if (!constantTimeEquals(macB64, expectedMac)) {
      return null;
    }
    try {
      final iv = base64Url.decode(ivB64);
      final ct = base64Url.decode(ctB64);
      final ks = _keystream(iv, ct.length);
      final pt = Uint8List(ct.length);
      for (var i = 0; i < ct.length; i++) {
        pt[i] = ct[i] ^ ks[i];
      }
      return utf8.decode(pt);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveJson(File file, Map<String, dynamic> data) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(encryptString(jsonEncode(data)));
  }

  Future<Map<String, dynamic>?> loadJson(File file) async {
    if (!await file.exists()) return null;
    try {
      final raw = await file.readAsString();
      final plain = decryptString(raw);
      if (plain == null) return null;
      final decoded = jsonDecode(plain);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
