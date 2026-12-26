import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'security.dart';

/// Sends HMAC-SHA256-signed JSON webhooks for outward integrations
/// (Home Assistant, ntfy, Discord proxies, custom automation endpoints).
class WebhookDispatcher {
  WebhookDispatcher({this.url, this.secret});

  final String? url;
  final String? secret;

  bool get isEnabled => url != null && url!.isNotEmpty;

  Future<void> emit(String event, Map<String, dynamic> data) async {
    final target = url;
    if (target == null || target.isEmpty) return;

    final body = jsonEncode({
      'event': event,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'data': data,
    });

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client.postUrl(Uri.parse(target));
      req.headers.contentType = ContentType.json;
      req.headers.set('User-Agent', 'DialLad-Server/0.1');
      if (secret != null && secret!.isNotEmpty) {
        req.headers.set('X-DialLad-Signature', signWebhookPayload(body, secret!));
      }
      req.write(body);
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
    } catch (_) {
      // Outbound webhook errors must never crash call handling.
    } finally {
      client.close(force: true);
    }
  }
}
