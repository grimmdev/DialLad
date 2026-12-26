import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

const int _defaultIterations = 120000;
final _rng = Random.secure();

List<int> generateRandomBytes(int length) =>
    List<int>.generate(length, (_) => _rng.nextInt(256));

String sha256Hex(String input) =>
    sha256.convert(utf8.encode(input)).toString();

/// Constant-time string comparison to avoid timing side channels.
bool constantTimeEquals(String a, String b) {
  final ab = utf8.encode(a);
  final bb = utf8.encode(b);
  var diff = ab.length ^ bb.length;
  final maxLen = ab.length > bb.length ? ab.length : bb.length;
  for (var i = 0; i < maxLen; i++) {
    final av = i < ab.length ? ab[i] : 0;
    final bv = i < bb.length ? bb[i] : 0;
    diff |= av ^ bv;
  }
  return diff == 0;
}

/// Derives a salted PBKDF2-HMAC-SHA256 hash encoded as:
/// `pbkdf2_sha256$<iterations>$<salt_b64>$<hash_b64>`.
String hashSecret(String password, {int iterations = _defaultIterations}) {
  final salt = generateRandomBytes(16);
  final derived = _pbkdf2Sha256(utf8.encode(password), salt, iterations, 32);
  return 'pbkdf2_sha256\$$iterations\$${base64Url.encode(salt)}\$${base64Url.encode(derived)}';
}

bool verifySecret(String password, String encodedHash) {
  final parts = encodedHash.split('\$');
  if (parts.length != 4 || parts[0] != 'pbkdf2_sha256') {
    return false;
  }
  final iterations = int.tryParse(parts[1]);
  if (iterations == null || iterations < 1000) return false;
  try {
    final salt = base64Url.decode(parts[2]);
    final expected = base64Url.encode(base64Url.decode(parts[3]));
    final derived =
        _pbkdf2Sha256(utf8.encode(password), salt, iterations, 32);
    return constantTimeEquals(base64Url.encode(derived), expected);
  } catch (_) {
    return false;
  }
}

List<int> _pbkdf2Sha256(
  List<int> password,
  List<int> salt,
  int iterations,
  int dkLen,
) {
  final hmac = Hmac(sha256, password);
  const hLen = 32;
  final blocks = (dkLen / hLen).ceil();
  final out = <int>[];

  for (var block = 1; block <= blocks; block++) {
    final blockSalt = <int>[
      ...salt,
      (block >> 24) & 0xff,
      (block >> 16) & 0xff,
      (block >> 8) & 0xff,
      block & 0xff,
    ];
    var u = hmac.convert(blockSalt).bytes;
    final t = List<int>.from(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    out.addAll(t);
  }
  return out.sublist(0, dkLen);
}

String _b64UrlNoPad(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

List<int> _decodeB64UrlNoPad(String input) {
  final pad = (4 - input.length % 4) % 4;
  return base64Url.decode('$input${'=' * pad}');
}

/// Signs a compact HS256 JWT containing `sub`, `iat`, and `exp`.
String signJwt({
  required String subject,
  required List<int> secret,
  required Duration ttl,
  DateTime? now,
}) {
  final ts = (now ?? DateTime.now().toUtc()).millisecondsSinceEpoch ~/ 1000;
  final header = _b64UrlNoPad(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final payload = _b64UrlNoPad(utf8.encode(jsonEncode({
    'sub': subject,
    'iat': ts,
    'exp': ts + ttl.inSeconds,
  })));
  final signingInput = '$header.$payload';
  final sig = _b64UrlNoPad(
    Hmac(sha256, secret).convert(utf8.encode(signingInput)).bytes,
  );
  return '$signingInput.$sig';
}

/// Verifies an HS256 JWT and returns its claims map, or `null` if invalid/expired.
Map<String, dynamic>? verifyJwt(
  String token,
  List<int> secret, {
  DateTime? now,
}) {
  final parts = token.split('.');
  if (parts.length != 3) return null;
  final signingInput = '${parts[0]}.${parts[1]}';
  final expectedSig = _b64UrlNoPad(
    Hmac(sha256, secret).convert(utf8.encode(signingInput)).bytes,
  );
  if (!constantTimeEquals(parts[2], expectedSig)) return null;

  try {
    final claims =
        jsonDecode(utf8.decode(_decodeB64UrlNoPad(parts[1]))) as Map<String, dynamic>;
    final exp = (claims['exp'] as num?)?.toInt();
    final nowSec = (now ?? DateTime.now().toUtc()).millisecondsSinceEpoch ~/ 1000;
    if (exp == null || nowSec >= exp) return null;
    return claims;
  } catch (_) {
    return null;
  }
}

/// Computes `sha256=<hex>` HMAC signature for outbound webhooks.
String signWebhookPayload(String body, String secret) {
  final digest = Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(body));
  return 'sha256=$digest';
}

/// Sliding-window per-key rate limiter (used to protect `/api/auth/login`).
class RateLimiter {
  RateLimiter({
    this.maxAttempts = 8,
    this.window = const Duration(minutes: 1),
  });

  final int maxAttempts;
  final Duration window;
  final Map<String, List<DateTime>> _hits = {};

  bool allow(String key, {DateTime? now}) {
    final ts = now ?? DateTime.now().toUtc();
    final cutoff = ts.subtract(window);
    final list = (_hits[key] ??= <DateTime>[])
      ..removeWhere((t) => t.isBefore(cutoff));
    if (list.length >= maxAttempts) {
      return false;
    }
    list.add(ts);
    return true;
  }
}
