import 'dart:convert';
import 'dart:io';

import 'package:diallad_server/diallad_server.dart';
import 'package:ooma_client/ooma_client.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

Future<void> _runMcpStdio() async {
  final env = Platform.environment;
  final ooma = OomaMobileClient();
  final sip = SipCallEngine();
  var callState = CallState.idle;
  final sub = sip.stateStream.listen((s) => callState = s);

  final token = (env['OOMA_ACCESS_TOKEN'] ?? '').trim();
  if (token.isNotEmpty) {
    try {
      await ooma.loginWithToken(
        accessToken: token,
        phoneNumberHint: env['OOMA_PHONE_NUMBER'],
      );
    } catch (e) {
      stderr.writeln('WARN: Ooma login failed in stdio mode: $e');
    }
  }

  final mcp = McpHandler(
    ooma: ooma,
    sip: sip,
    getCallState: () => callState,
    allowCalls: (env['DIALLAD_MCP_ALLOW_CALLS'] ?? '').toLowerCase() == 'true',
    allowPrefsWrite:
        (env['DIALLAD_MCP_ALLOW_PREFS'] ?? '').toLowerCase() == 'true',
  );

  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic>) continue;
      // Per JSON-RPC 2.0, notifications have no `id` and expect no reply.
      if (!decoded.containsKey('id') || decoded['id'] == null) {
        await mcp.handleRequest(decoded);
        continue;
      }
      final reply = await mcp.handleRequest(decoded);
      stdout.writeln(jsonEncode(reply));
    } catch (e) {
      stdout.writeln(jsonEncode({
        'jsonrpc': '2.0',
        'id': null,
        'error': {'code': -32700, 'message': 'Parse error: $e'},
      }));
    }
  }

  await sub.cancel();
  await sip.dispose();
}

Future<void> main(List<String> args) async {
  // Optional helper: `dart run bin/diallad_server.dart hash-password <pass>`
  if (args.isNotEmpty && args.first == 'hash-password') {
    if (args.length < 2 || args[1].isEmpty) {
      stderr.writeln('Usage: diallad_server hash-password <password>');
      exitCode = 64;
      return;
    }
    stdout.writeln(hashSecret(args[1]));
    return;
  }

  // Optional MCP stdio transport for Glama and local MCP clients.
  if (args.contains('--mcp-stdio')) {
    await _runMcpStdio();
    return;
  }

  final config = ServerConfig.fromEnvironment();
  if (config.usedDefaultPassword) {
    stderr.writeln(
      'WARN: Using default admin credentials (admin / diallad). Set DIALLAD_ADMIN_PASSWORD or DIALLAD_ADMIN_PASSWORD_HASH before exposing to the internet.',
    );
  }
  if (config.generatedSecret) {
    stderr.writeln(
      'WARN: DIALLAD_JWT_SECRET not set; using ephemeral secret (tokens reset on restart).',
    );
  }
  if (config.generatedEncryptionKey) {
    stderr.writeln(
      'WARN: DIALLAD_ENCRYPTION_KEY not set; using ephemeral key (saved Ooma session will not persist across restarts).',
    );
  }

  final app = DialLadServer(config: config);
  await app.bootstrap();

  SecurityContext? tlsCtx;
  if (config.hasTls) {
    tlsCtx = SecurityContext()
      ..useCertificateChain(config.tlsCertPath!)
      ..usePrivateKey(config.tlsKeyPath!);
  }

  final httpServer = await shelf_io.serve(
    app.buildHandler(),
    config.host,
    config.port,
    securityContext: tlsCtx,
  );
  final scheme = config.hasTls ? 'https' : 'http';
  stdout.writeln(
    'DialLad Server listening on $scheme://${httpServer.address.host}:${httpServer.port}',
  );

  Future<void> shutdown() async {
    await httpServer.close(force: true);
    await app.dispose();
    exit(0);
  }

  ProcessSignal.sigint.watch().listen((_) => shutdown());
  if (!Platform.isWindows) {
    ProcessSignal.sigterm.watch().listen((_) => shutdown());
  }
}
