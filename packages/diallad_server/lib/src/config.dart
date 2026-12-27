import 'dart:io';

import 'security.dart';

/// Environment-driven configuration for `diallad_server`.
///
/// Defaults bind to `127.0.0.1` so public exposure should go through a TLS
/// reverse proxy (Caddy, Nginx, Traefik, or Cloudflare Tunnel).
class ServerConfig {
  ServerConfig({
    required this.host,
    required this.port,
    required this.adminUser,
    required this.adminPasswordHash,
    required this.jwtSecret,
    required this.encryptionKey,
    required this.dataDir,
    required this.apiKeyHashes,
    required this.allowedOrigins,
    this.tokenTtl = const Duration(hours: 12),
    this.oomaAccessToken,
    this.oomaPhoneNumber,
    this.webhookUrl,
    this.webhookSecret,
    this.tlsCertPath,
    this.tlsKeyPath,
    this.mcpAllowCalls = false,
    this.mcpAllowPrefsWrite = false,
    this.generatedSecret = false,
    this.generatedEncryptionKey = false,
    this.usedDefaultPassword = false,
  });

  final String host;
  final int port;
  final String adminUser;
  final String adminPasswordHash;
  final List<int> jwtSecret;
  final String encryptionKey;
  final String dataDir;
  final List<String> apiKeyHashes;
  final List<String> allowedOrigins;
  final Duration tokenTtl;
  final String? oomaAccessToken;
  final String? oomaPhoneNumber;
  final String? webhookUrl;
  final String? webhookSecret;
  final String? tlsCertPath;
  final String? tlsKeyPath;
  final bool mcpAllowCalls;
  final bool mcpAllowPrefsWrite;
  final bool generatedSecret;
  final bool generatedEncryptionKey;
  final bool usedDefaultPassword;

  bool get hasTls =>
      tlsCertPath != null &&
      tlsCertPath!.isNotEmpty &&
      tlsKeyPath != null &&
      tlsKeyPath!.isNotEmpty;

  static ServerConfig fromEnvironment([Map<String, String>? env]) {
    final e = env ?? Platform.environment;

    final rawUser = (e['DIALLAD_ADMIN_USER'] ?? '').trim();
    final adminUser = rawUser.isEmpty ? 'admin' : rawUser;
    final adminPass = e['DIALLAD_ADMIN_PASSWORD'] ?? '';
    final adminPassHashEnv = (e['DIALLAD_ADMIN_PASSWORD_HASH'] ?? '').trim();

    var usedDefaultPassword = false;
    final String passwordHash;
    if (adminPassHashEnv.isNotEmpty) {
      passwordHash = adminPassHashEnv;
    } else if (adminPass.isNotEmpty) {
      passwordHash = hashSecret(adminPass);
    } else {
      usedDefaultPassword = true;
      passwordHash = hashSecret('diallad');
    }

    final jwtSecretStr = e['DIALLAD_JWT_SECRET'] ?? '';
    final generated = jwtSecretStr.isEmpty;
    final jwtSecret = generated
        ? generateRandomBytes(32)
        : (jwtSecretStr.length >= 32
            ? jwtSecretStr.codeUnits
            : throw StateError(
                'DIALLAD_JWT_SECRET must be at least 32 characters.',
              ));

    final encKeyEnv = (e['DIALLAD_ENCRYPTION_KEY'] ?? '').trim();
    final generatedEnc = encKeyEnv.isEmpty;
    final encryptionKey = generatedEnc
        ? sha256Hex(String.fromCharCodes(generateRandomBytes(32)))
        : encKeyEnv;

    final rawDataDir = (e['DIALLAD_DATA_DIR'] ?? '').trim();
    final dataDir = rawDataDir.isEmpty ? 'data' : rawDataDir;

    final rawKeys = (e['DIALLAD_API_KEYS'] ?? '')
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    final apiKeyHashes = [
      for (final k in rawKeys) sha256Hex(k),
    ];

    final origins = (e['DIALLAD_CORS_ORIGINS'] ?? '')
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final host = (e['DIALLAD_HOST'] ?? '127.0.0.1').trim();
    final port = int.tryParse(e['DIALLAD_PORT'] ?? '8080') ?? 8080;
    final ttlHours = int.tryParse(e['DIALLAD_TOKEN_TTL_HOURS'] ?? '12') ?? 12;

    return ServerConfig(
      host: host.isEmpty ? '127.0.0.1' : host,
      port: port,
      adminUser: adminUser,
      adminPasswordHash: passwordHash,
      jwtSecret: jwtSecret,
      encryptionKey: encryptionKey,
      dataDir: dataDir,
      apiKeyHashes: apiKeyHashes,
      allowedOrigins: origins,
      tokenTtl: Duration(hours: ttlHours.clamp(1, 720)),
      oomaAccessToken: _nullIfEmpty(e['OOMA_ACCESS_TOKEN']),
      oomaPhoneNumber: _nullIfEmpty(e['OOMA_PHONE_NUMBER']),
      webhookUrl: _nullIfEmpty(e['DIALLAD_WEBHOOK_URL']),
      webhookSecret: _nullIfEmpty(e['DIALLAD_WEBHOOK_SECRET']),
      tlsCertPath: _nullIfEmpty(e['DIALLAD_TLS_CERT']),
      tlsKeyPath: _nullIfEmpty(e['DIALLAD_TLS_KEY']),
      mcpAllowCalls: (e['DIALLAD_MCP_ALLOW_CALLS'] ?? '').toLowerCase() == 'true',
      mcpAllowPrefsWrite:
          (e['DIALLAD_MCP_ALLOW_PREFS'] ?? '').toLowerCase() == 'true',
      generatedSecret: generated,
      generatedEncryptionKey: generatedEnc,
      usedDefaultPassword: usedDefaultPassword,
    );
  }

  static String? _nullIfEmpty(String? v) {
    final trimmed = v?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }
}
