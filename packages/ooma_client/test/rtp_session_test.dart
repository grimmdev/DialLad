import 'dart:typed_data';

import 'package:ooma_client/ooma_client.dart';
import 'package:test/test.dart';

void main() {
  test('G711Mulaw round-trips silence and speech-level samples accurately', () {
    final input = Int16List.fromList([0, 500, -500, 4000, -4000, 16000, -16000]);
    final encoded = G711Mulaw.encode(input);
    final decoded = G711Mulaw.decode(encoded);
    expect(encoded.length, input.length);
    for (var i = 0; i < input.length; i++) {
      // ITU-T G.711 is lossy companding; tolerance scales with amplitude.
      expect((decoded[i] - input[i]).abs(), lessThan(500));
    }
  });

  test('parseSdpAudioEndpoint extracts IPv4 host and RTP port', () {
    const sdp = '''
v=0\r
o=- 123 1 IN IP4 203.0.113.10\r
s=ooma\r
c=IN IP4 203.0.113.10\r
t=0 0\r
m=audio 18422 RTP/AVP 0 101\r
a=rtpmap:0 PCMU/8000\r
''';
    final ep = parseSdpAudioEndpoint(sdp);
    expect(ep, isNotNull);
    expect(ep!.host, '203.0.113.10');
    expect(ep.port, 18422);
  });
}
