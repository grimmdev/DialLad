/// Transport/signaling configuration discovered from `com.ooma.mobile2`.
class CallEngineConfig {
  const CallEngineConfig({
    required this.protocol,
    required this.serverHost,
    required this.serverPort,
    this.realm,
    this.username,
    this.password,
    this.passwordIsHa1 = false,
    this.transport = 'tls',
    this.stunServers = const [],
    this.dnsServers = const [],
  });

  /// e.g. 'sip', 'webrtc', 'mock', or custom protocol identifier once mapped.
  final String protocol;
  final String serverHost;
  final int serverPort;
  final String? realm;
  final String? username;
  final String? password;

  /// When true, [password] is already a pre-computed RFC 2617 Digest HA1 hash.
  final bool passwordIsHa1;
  final String transport;
  final List<String> stunServers;
  final List<String> dnsServers;
}
