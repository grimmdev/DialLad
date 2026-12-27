import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// Current installed app version (keep in sync with `app/pubspec.yaml`).
const String currentAppVersion = '1.0.0';

const String githubReleasesLatestApi =
    'https://api.github.com/repos/grimmdev/DialLad/releases/latest';
const String githubReleasesPage =
    'https://github.com/grimmdev/DialLad/releases/latest';

class UpdateInfo {
  const UpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.releaseUrl,
    required this.downloadUrl,
    this.notes,
  });

  final String currentVersion;
  final String latestVersion;
  final String releaseUrl;
  final String downloadUrl;
  final String? notes;
}

/// Checks GitHub Releases for a newer version of DialLad on Windows, Linux,
/// and Android. Returns `null` when up to date, offline, or unsupported.
class UpdateChecker {
  static const _launcherChannel = MethodChannel('io.loperlabs.diallad/launcher');

  static String normalizeVersion(String raw) {
    final trimmed = raw.trim();
    final noPrefix =
        trimmed.startsWith('v') || trimmed.startsWith('V')
            ? trimmed.substring(1)
            : trimmed;
    return noPrefix.split('+').first.split('-').first.trim();
  }

  /// Returns negative if `a < b`, 0 if equal, positive if `a > b`.
  static int compareVersions(String a, String b) {
    final ap = normalizeVersion(a)
        .split('.')
        .map((s) => int.tryParse(s) ?? 0)
        .toList();
    final bp = normalizeVersion(b)
        .split('.')
        .map((s) => int.tryParse(s) ?? 0)
        .toList();
    final maxLen = ap.length > bp.length ? ap.length : bp.length;
    for (var i = 0; i < maxLen; i++) {
      final av = i < ap.length ? ap[i] : 0;
      final bv = i < bp.length ? bp[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }
    return 0;
  }

  static String _pickDownloadUrl(
    List<dynamic> assets,
    String fallbackReleaseUrl,
  ) {
    if (kIsWeb) return fallbackReleaseUrl;
    for (final raw in assets) {
      if (raw is! Map) continue;
      final name = (raw['name'] as String? ?? '').toLowerCase();
      final url = raw['browser_download_url'] as String?;
      if (url == null || url.isEmpty) continue;
      if (Platform.isAndroid && name.endsWith('.apk')) return url;
      if (Platform.isWindows && name.contains('windows') && name.endsWith('.zip')) {
        return url;
      }
      if (Platform.isLinux && name.contains('linux') && name.endsWith('.tar.gz')) {
        return url;
      }
    }
    return fallbackReleaseUrl;
  }

  static Future<UpdateInfo?> checkForUpdate({
    String currentVersion = currentAppVersion,
  }) async {
    if (kIsWeb || !(Platform.isWindows || Platform.isLinux || Platform.isAndroid)) {
      return null;
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(githubReleasesLatestApi));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'DialLad/$currentVersion');
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;

      final body = await utf8.decoder.bind(res).join();
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic>) return null;

      final tag = (data['tag_name'] as String? ?? '').trim();
      if (tag.isEmpty) return null;

      final latestNorm = normalizeVersion(tag);
      final currentNorm = normalizeVersion(currentVersion);
      if (compareVersions(currentNorm, latestNorm) >= 0) {
        return null;
      }

      final releaseUrl =
          (data['html_url'] as String?)?.trim().isNotEmpty == true
              ? (data['html_url'] as String).trim()
              : githubReleasesPage;
      final assets = (data['assets'] as List<dynamic>?) ?? const [];
      final downloadUrl = _pickDownloadUrl(assets, releaseUrl);
      final notes = (data['body'] as String?)?.trim();

      return UpdateInfo(
        currentVersion: currentNorm,
        latestVersion: latestNorm,
        releaseUrl: releaseUrl,
        downloadUrl: downloadUrl,
        notes: (notes != null && notes.isNotEmpty) ? notes : null,
      );
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Opens [url] in the system browser with zero extra plugins.
  static Future<bool> openUrl(String url) async {
    try {
      if (kIsWeb) return false;
      if (Platform.isAndroid) {
        final ok = await _launcherChannel.invokeMethod<bool>(
          'openUrl',
          {'url': url},
        );
        return ok == true;
      }
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url], runInShell: false);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}
