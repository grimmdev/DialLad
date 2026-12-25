enum OomaCallDirection { incoming, outgoing, missed }

class OomaCallLog {
  const OomaCallLog({
    required this.id,
    required this.line,
    required this.direction,
    required this.phoneNumber,
    required this.timestamp,
    required this.duration,
    this.contactName,
  });

  final String id;
  final String line;
  final OomaCallDirection direction;
  final String phoneNumber;
  final String? contactName;
  final DateTime timestamp;
  final Duration duration;
}
