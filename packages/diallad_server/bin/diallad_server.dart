import 'dart:io';

import 'package:diallad_server/diallad_server.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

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
