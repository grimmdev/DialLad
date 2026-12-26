import 'package:diallad_server/diallad_server.dart';
import 'package:test/test.dart';

void main() {
  test('hashSecret and verifySecret round-trip and reject wrong passwords', () {
    final hash = hashSecret('s3cure-pass', iterations: 1000);
    expect(hash, startsWith('pbkdf2_sha256\$1000\$'));
    expect(verifySecret('s3cure-pass', hash), isTrue);
    expect(verifySecret('wrong-pass', hash), isFalse);
  });

  test('signJwt and verifyJwt validate expiry and tampering', () {
    final secret = generateRandomBytes(32);
    final now = DateTime.utc(2026, 12, 26, 12, 0, 0);
    final token = signJwt(
      subject: 'admin',
      secret: secret,
      ttl: const Duration(minutes: 5),
      now: now,
    );
    final claims = verifyJwt(token, secret, now: now.add(const Duration(minutes: 1)));
    expect(claims, isNotNull);
    expect(claims!['sub'], equals('admin'));

    // Expired
    expect(
      verifyJwt(token, secret, now: now.add(const Duration(minutes: 6))),
      isNull,
    );
    // Tampered
    expect(verifyJwt('${token}x', secret, now: now), isNull);
  });

  test('RateLimiter enforces sliding window limit', () {
    final limiter = RateLimiter(maxAttempts: 2, window: const Duration(seconds: 60));
    final t0 = DateTime.utc(2026, 12, 26, 12, 0, 0);
    expect(limiter.allow('ip1', now: t0), isTrue);
    expect(limiter.allow('ip1', now: t0.add(const Duration(seconds: 10))), isTrue);
    expect(limiter.allow('ip1', now: t0.add(const Duration(seconds: 20))), isFalse);
    expect(limiter.allow('ip1', now: t0.add(const Duration(seconds: 65))), isTrue);
  });

  test('signWebhookPayload produces sha256= HMAC prefix', () {
    final sig = signWebhookPayload('{"event":"incoming_call"}', 'wh-secret');
    expect(sig, startsWith('sha256='));
    expect(sig.length, equals(7 + 64));
  });

  test('SecretBox encrypts/decrypts and rejects tampering or wrong key', () {
    final box = SecretBox('my-encryption-key');
    final enc = box.encryptString('{"access_token":"tok123"}');
    expect(enc, startsWith('v1:ctr-hmac:'));
    expect(enc, isNot(contains('tok123')));
    expect(box.decryptString(enc), equals('{"access_token":"tok123"}'));
    expect(SecretBox('wrong-key').decryptString(enc), isNull);
    expect(box.decryptString('${enc}x'), isNull);
  });

  test('ServerConfig applies safe defaults for admin user/password', () {
    final cfg = ServerConfig.fromEnvironment(const {});
    expect(cfg.adminUser, equals('admin'));
    expect(cfg.usedDefaultPassword, isTrue);
    expect(cfg.generatedEncryptionKey, isTrue);
    expect(cfg.generatedSecret, isTrue);
    expect(verifySecret('diallad', cfg.adminPasswordHash), isTrue);
  });
}
