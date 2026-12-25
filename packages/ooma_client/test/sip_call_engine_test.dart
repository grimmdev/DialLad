import 'package:ooma_client/ooma_client.dart';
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
}
