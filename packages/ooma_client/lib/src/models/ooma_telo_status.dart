class OomaTeloStatus {
  const OomaTeloStatus({
    required this.online,
    required this.firmwareVersion,
    required this.prepaidBalanceCents,
    required this.estimatedSavingsCents,
    required this.unreadVoicemails,
    required this.missedCalls,
  });

  final bool online;
  final String firmwareVersion;
  final int prepaidBalanceCents;
  final int estimatedSavingsCents;
  final int unreadVoicemails;
  final int missedCalls;

  String get formattedPrepaidBalance =>
      '\$${(prepaidBalanceCents / 100).toStringAsFixed(2)}';

  String get formattedEstimatedSavings =>
      '\$${(estimatedSavingsCents / 100).toStringAsFixed(2)}';
}
