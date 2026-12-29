import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'audio_io.dart';
import 'srtp_session.dart';
import 'wav_recorder.dart';

/// ITU-T G.711 u-law (PCMU) codec for 8 kHz mono telephony audio.
abstract final class G711Mulaw {
  static const int _bias = 0x84;
  static const int _clip = 32635;

  static int encodeSample(int pcm) {
    var sample = pcm;
    var sign = 0;
    if (sample < 0) {
      sign = 0x80;
      sample = -sample;
    }
    if (sample > _clip) sample = _clip;
    sample += _bias;

    var exponent = 7;
    for (var mask = 0x4000; (sample & mask) == 0 && exponent > 0; mask >>= 1) {
      exponent--;
    }
    final mantissa = (sample >> (exponent + 3)) & 0x0F;
    return ~(sign | (exponent << 4) | mantissa) & 0xFF;
  }

  static int decodeSample(int mulawByte) {
    final u = ~mulawByte & 0xFF;
    final sign = u & 0x80;
    final exponent = (u >> 4) & 0x07;
    final mantissa = u & 0x0F;
    var sample = ((mantissa << 3) + _bias) << exponent;
    sample -= _bias;
    return sign != 0 ? -sample : sample;
  }

  static Uint8List encode(Int16List pcm) {
    final out = Uint8List(pcm.length);
    for (var i = 0; i < pcm.length; i++) {
      out[i] = encodeSample(pcm[i]);
    }
    return out;
  }

  static Int16List decode(Uint8List mulaw) {
    final out = Int16List(mulaw.length);
    for (var i = 0; i < mulaw.length; i++) {
      out[i] = decodeSample(mulaw[i]);
    }
    return out;
  }
}

/// Remote RTP media endpoint parsed from an SDP answer.
class SdpAudioEndpoint {
  const SdpAudioEndpoint(this.host, this.port);
  final String host;
  final int port;
}

/// Extracts `c=IN IP4 <host>` and `m=audio <port>` from an SDP payload.
SdpAudioEndpoint? parseSdpAudioEndpoint(String sdp) {
  String? host;
  int? port;
  for (final raw in sdp.split(RegExp(r'\r?\n'))) {
    final line = raw.trim();
    if (line.startsWith('c=IN IP4 ')) {
      final addr = line.substring(9).split('/').first.trim();
      if (addr.isNotEmpty) host = addr;
    } else if (line.startsWith('m=audio ')) {
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length >= 2) {
        port = int.tryParse(parts[1]);
      }
    }
  }
  if (host == null || port == null || port <= 0) return null;
  return SdpAudioEndpoint(host, port);
}

/// Pure-Dart UDP RTP session carrying G.711 PCMU (PT=0) audio frames.
class RtpSession {
  RtpSession({
    AudioIO? audioIO,
    this.onMediaTimeout,
    this.onRemotePcm,
  }) : _audioIO = audioIO;

  final AudioIO? _audioIO;
  final void Function()? onMediaTimeout;
  final void Function(Int16List pcmSamples)? onRemotePcm;
  final WavRecorder _recorder = WavRecorder();
  final _random = Random.secure();

  bool get isRecording => _recorder.isRecording;

  void startRecording(String filePath) => _recorder.start(filePath);

  Future<String?> stopRecording() => _recorder.stop();

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _sub;
  Timer? _watchdog;
  DateTime? _lastPacketAt;
  bool _receivedAnyPacket = false;
  InternetAddress? _remoteAddress;
  int? _remotePort;
  int _seq = 0;
  int _timestamp = 0;
  int _ssrc = 0;
  bool _muted = false;
  double _micGain = 1.0;
  double _speakerGain = 1.0;
  bool _mediaRunning = false;
  SrtpContext? _txSrtp;
  SrtpContext? _rxSrtp;

  int? get localPort => _socket?.port;
  bool get isMediaRunning => _mediaRunning;

  void configureSrtp({SrtpContext? tx, SrtpContext? rx}) {
    _txSrtp = tx;
    _rxSrtp = rx;
  }

  void setMicGain(double gain) => _micGain = gain.clamp(0.0, 2.0);
  void setSpeakerGain(double gain) => _speakerGain = gain.clamp(0.0, 2.0);

  static Int16List _applyGain(Int16List samples, double gain) {
    if ((gain - 1.0).abs() < 0.01) return samples;
    final out = Int16List(samples.length);
    for (var i = 0; i < samples.length; i++) {
      out[i] = (samples[i] * gain).round().clamp(-32768, 32767);
    }
    return out;
  }

  /// Binds an ephemeral local UDP port for RTP so SDP can advertise it.
  Future<int> bind() async {
    await close();
    _seq = _random.nextInt(0xFFFF);
    _timestamp = _random.nextInt(0xFFFFFFFF);
    _ssrc = _random.nextInt(0xFFFFFFFF);
    final sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    _socket = sock;
    _sub = sock.listen(_onSocketEvent);
    return sock.port;
  }

  /// Connects remote RTP endpoint and starts audio IO capture/playback.
  Future<void> startMedia(SdpAudioEndpoint remote) async {
    final sock = _socket;
    if (sock == null) return;
    _remoteAddress = InternetAddress.tryParse(remote.host) ??
        (await InternetAddress.lookup(remote.host)).first;
    _remotePort = remote.port;
    if (_mediaRunning) return;
    _mediaRunning = true;
    _receivedAnyPacket = false;
    _lastPacketAt = null;
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_mediaRunning || !_receivedAnyPacket || _lastPacketAt == null) return;
      if (DateTime.now().difference(_lastPacketAt!) > const Duration(seconds: 4)) {
        _watchdog?.cancel();
        _watchdog = null;
        onMediaTimeout?.call();
      }
    });

    final audio = _audioIO;
    if (audio != null) {
      audio.setMuted(_muted);
      await audio.start(_onMicSamples);
    }
  }

  void setMuted(bool muted) {
    _muted = muted;
    _audioIO?.setMuted(muted);
  }

  void _onMicSamples(Int16List pcm) {
    final sock = _socket;
    final addr = _remoteAddress;
    final port = _remotePort;
    if (!_mediaRunning || sock == null || addr == null || port == null) return;
    final scaled = _muted ? pcm : _applyGain(pcm, _micGain);
    if (!_muted) _recorder.addSamples(scaled);

    final payload = _muted
        ? Uint8List.fromList(List<int>.filled(pcm.length, 0xFF))
        : G711Mulaw.encode(scaled);
    final packet = Uint8List(12 + payload.length);
    final header = ByteData.sublistView(packet, 0, 12);
    header.setUint8(0, 0x80); // V=2, P=0, X=0, CC=0
    header.setUint8(1, 0x00); // M=0, PT=0 (PCMU)
    header.setUint16(2, _seq & 0xFFFF);
    header.setUint32(4, _timestamp & 0xFFFFFFFF);
    header.setUint32(8, _ssrc & 0xFFFFFFFF);
    packet.setRange(12, packet.length, payload);

    _seq = (_seq + 1) & 0xFFFF;
    _timestamp = (_timestamp + pcm.length) & 0xFFFFFFFF;
    final wire = _txSrtp != null ? _txSrtp!.protect(packet) : packet;
    sock.send(wire, addr, port);
  }

  void _onSocketEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final sock = _socket;
    if (sock == null) return;
    while (true) {
      final dg = sock.receive();
      if (dg == null) break;
      final data = _rxSrtp != null ? _rxSrtp!.unprotect(dg.data) : dg.data;
      if (data == null || data.length <= 12) continue;
      final cc = data[0] & 0x0F;
      final headerLen = 12 + (cc * 4);
      if (data.length <= headerLen) continue;
      final pt = data[1] & 0x7F;
      if (pt != 0) continue; // Only PCMU (PT=0) decoded here.
      final mulaw = Uint8List.sublistView(data, headerLen);
      _receivedAnyPacket = true;
      _lastPacketAt = DateTime.now();
      final pcm = _applyGain(G711Mulaw.decode(mulaw), _speakerGain);
      _recorder.addSamples(pcm);
      onRemotePcm?.call(pcm);
      _audioIO?.playSamples(pcm);
    }
  }

  Future<void> close() async {
    if (_recorder.isRecording) {
      await _recorder.stop();
    }
    _mediaRunning = false;
    _watchdog?.cancel();
    _watchdog = null;
    _receivedAnyPacket = false;
    _lastPacketAt = null;
    _remoteAddress = null;
    _remotePort = null;
    _txSrtp = null;
    _rxSrtp = null;
    await _audioIO?.stop();
    await _sub?.cancel();
    _sub = null;
    _socket?.close();
    _socket = null;
  }
}
