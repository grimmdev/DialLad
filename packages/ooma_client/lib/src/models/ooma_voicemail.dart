class OomaVoicemail {
  const OomaVoicemail({
    required this.id,
    required this.fromNumber,
    required this.timestamp,
    required this.duration,
    this.fromName,
    this.transcript,
    this.audioUrl,
    this.isRead = false,
    this.folder = 'inbox',
  });

  final String id;
  final String fromNumber;
  final String? fromName;
  final DateTime timestamp;
  final Duration duration;
  final String? transcript;
  final Uri? audioUrl;
  final bool isRead;
  final String folder;

  OomaVoicemail copyWith({
    bool? isRead,
    String? folder,
  }) {
    return OomaVoicemail(
      id: id,
      fromNumber: fromNumber,
      fromName: fromName,
      timestamp: timestamp,
      duration: duration,
      transcript: transcript,
      audioUrl: audioUrl,
      isRead: isRead ?? this.isRead,
      folder: folder ?? this.folder,
    );
  }
}
