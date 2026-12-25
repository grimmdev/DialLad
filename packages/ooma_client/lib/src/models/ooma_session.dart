/// Represents an authenticated session with Ooma Telo / Home.
class OomaSession {
  const OomaSession({
    required this.phoneNumber,
    required this.displayName,
    required this.adapterName,
    this.sessionToken,
    this.refreshToken,
    this.csrfToken,
    this.expiresAt,
  });

  final String phoneNumber;
  final String displayName;
  final String adapterName;
  final String? sessionToken;
  final String? refreshToken;
  final String? csrfToken;
  final DateTime? expiresAt;

  bool get isExpired =>
      expiresAt != null && DateTime.now().isAfter(expiresAt!);
}
