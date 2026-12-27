import 'dart:async';
import 'dart:typed_data';

import 'package:ooma_client/ooma_client.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Bridges 8 kHz mono 16-bit PCM (`pcm_s16le`) bidirectionally between
/// `SipCallEngine`'s `RtpSession` and connected `/api/sip/audio` WebSocket clients.
class WebSocketAudioIO implements AudioIO {
  final Set<WebSocketChannel> _clients = {};
  void Function(Int16List pcmSamples)? _onMic;
  bool _running = false;
  bool _muted = false;

  int get clientCount => _clients.length;

  void attach(WebSocketChannel ws) {
    _clients.add(ws);
  }

  void detach(WebSocketChannel ws) {
    _clients.remove(ws);
  }

  /// Forwards an inbound binary PCM frame (`pcm_s16le`) from an AI client
  /// into the active SIP call's outbound RTP/SRTP stream.
  void pushInboundPcm(dynamic message) {
    if (!_running || _muted || _onMic == null) return;
    Uint8List? bytes;
    if (message is Uint8List) {
      bytes = message;
    } else if (message is List<int>) {
      bytes = Uint8List.fromList(message);
    }
    if (bytes == null || bytes.length < 2) return;
    final aligned = Uint8List.fromList(
      bytes.length.isEven ? bytes : bytes.sublist(0, bytes.length - 1),
    );
    _onMic?.call(aligned.buffer.asInt16List());
  }

  @override
  Future<void> start(
    void Function(Int16List pcmSamples) onMicSamples, {
    bool captureMic = true,
  }) async {
    _onMic = captureMic ? onMicSamples : null;
    _running = true;
  }

  @override
  void playSamples(Int16List pcmSamples) {
    if (!_running || _clients.isEmpty || pcmSamples.isEmpty) return;
    final frame = Uint8List.fromList(
      pcmSamples.buffer.asUint8List(
        pcmSamples.offsetInBytes,
        pcmSamples.length * 2,
      ),
    );
    for (final ws in List<WebSocketChannel>.from(_clients)) {
      try {
        ws.sink.add(frame);
      } catch (_) {
        _clients.remove(ws);
      }
    }
  }

  @override
  void setMuted(bool muted) {
    _muted = muted;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _onMic = null;
  }

  Future<void> dispose() async {
    await stop();
    for (final ws in List<WebSocketChannel>.from(_clients)) {
      try {
        await ws.sink.close();
      } catch (_) {}
    }
    _clients.clear();
  }
}
