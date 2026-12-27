import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'audio_io.dart';
import 'linux_audio_io.dart';

const int _waveFormatPcm = 1;
const int _waveMapper = 0xFFFFFFFF;
const int _whdrDone = 0x00000001;
const int _whdrPrepared = 0x00000002;
const int _sampleRate = 8000;
const int _frameSamples = 160; // 20 ms at 8 kHz
const int _frameBytes = _frameSamples * 2; // 16-bit mono = 320 bytes
const int _inBufferCount = 6;
const int _outBufferCount = 10;

final class _WaveFormatEx extends Struct {
  @Uint16()
  external int wFormatTag;
  @Uint16()
  external int nChannels;
  @Uint32()
  external int nSamplesPerSec;
  @Uint32()
  external int nAvgBytesPerSec;
  @Uint16()
  external int nBlockAlign;
  @Uint16()
  external int wBitsPerSample;
  @Uint16()
  external int cbSize;
}

final class _WaveHdr extends Struct {
  external Pointer<Uint8> lpData;
  @Uint32()
  external int dwBufferLength;
  @Uint32()
  external int dwBytesRecorded;
  @IntPtr()
  external int dwUser;
  @Uint32()
  external int dwFlags;
  @Uint32()
  external int dwLoops;
  external Pointer<_WaveHdr> lpNext;
  @IntPtr()
  external int reserved;
}

typedef _WaveOpenNative = Uint32 Function(
  Pointer<IntPtr> phwi,
  Uint32 uDeviceID,
  Pointer<_WaveFormatEx> pwfx,
  IntPtr dwCallback,
  IntPtr dwInstance,
  Uint32 fdwOpen,
);
typedef _WaveOpenDart = int Function(
  Pointer<IntPtr> phwi,
  int uDeviceID,
  Pointer<_WaveFormatEx> pwfx,
  int dwCallback,
  int dwInstance,
  int fdwOpen,
);

typedef _WaveHandleNative = Uint32 Function(IntPtr hwi);
typedef _WaveHandleDart = int Function(int hwi);

typedef _WaveHdrNative = Uint32 Function(
  IntPtr hwi,
  Pointer<_WaveHdr> pwh,
  Uint32 cbwh,
);
typedef _WaveHdrDart = int Function(
  int hwi,
  Pointer<_WaveHdr> pwh,
  int cbwh,
);

typedef _CallocNative = Pointer<Void> Function(Size num, Size size);
typedef _CallocDart = Pointer<Void> Function(int num, int size);
typedef _FreeNative = Void Function(Pointer<Void> ptr);
typedef _FreeDart = void Function(Pointer<Void> ptr);

/// Native Windows desktop audio IO using built-in `winmm.dll` (no extra DLLs).
///
/// Uses polled `WHDR_DONE` buffers on a 10ms Dart timer (avoids cross-thread
/// FFI callbacks) for safe, low-latency 8 kHz mono 16-bit PCM mic & speaker IO.
class WindowsAudioIO implements AudioIO {
  WindowsAudioIO() {
    _crt = DynamicLibrary.open('ucrtbase.dll');
    _calloc = _crt.lookupFunction<_CallocNative, _CallocDart>('calloc');
    _free = _crt.lookupFunction<_FreeNative, _FreeDart>('free');

    _winmm = DynamicLibrary.open('winmm.dll');
    _waveInOpen = _winmm.lookupFunction<_WaveOpenNative, _WaveOpenDart>('waveInOpen');
    _waveInClose = _winmm.lookupFunction<_WaveHandleNative, _WaveHandleDart>('waveInClose');
    _waveInStart = _winmm.lookupFunction<_WaveHandleNative, _WaveHandleDart>('waveInStart');
    _waveInStop = _winmm.lookupFunction<_WaveHandleNative, _WaveHandleDart>('waveInStop');
    _waveInReset = _winmm.lookupFunction<_WaveHandleNative, _WaveHandleDart>('waveInReset');
    _waveInPrepare = _winmm.lookupFunction<_WaveHdrNative, _WaveHdrDart>('waveInPrepareHeader');
    _waveInUnprepare = _winmm.lookupFunction<_WaveHdrNative, _WaveHdrDart>('waveInUnprepareHeader');
    _waveInAddBuffer = _winmm.lookupFunction<_WaveHdrNative, _WaveHdrDart>('waveInAddBuffer');

    _waveOutOpen = _winmm.lookupFunction<_WaveOpenNative, _WaveOpenDart>('waveOutOpen');
    _waveOutClose = _winmm.lookupFunction<_WaveHandleNative, _WaveHandleDart>('waveOutClose');
    _waveOutReset = _winmm.lookupFunction<_WaveHandleNative, _WaveHandleDart>('waveOutReset');
    _waveOutPrepare = _winmm.lookupFunction<_WaveHdrNative, _WaveHdrDart>('waveOutPrepareHeader');
    _waveOutUnprepare = _winmm.lookupFunction<_WaveHdrNative, _WaveHdrDart>('waveOutUnprepareHeader');
    _waveOutWrite = _winmm.lookupFunction<_WaveHdrNative, _WaveHdrDart>('waveOutWrite');
  }

  late final DynamicLibrary _crt;
  late final _CallocDart _calloc;
  late final _FreeDart _free;

  late final DynamicLibrary _winmm;
  late final _WaveOpenDart _waveInOpen;
  late final _WaveHandleDart _waveInClose;
  late final _WaveHandleDart _waveInStart;
  late final _WaveHandleDart _waveInStop;
  late final _WaveHandleDart _waveInReset;
  late final _WaveHdrDart _waveInPrepare;
  late final _WaveHdrDart _waveInUnprepare;
  late final _WaveHdrDart _waveInAddBuffer;

  late final _WaveOpenDart _waveOutOpen;
  late final _WaveHandleDart _waveOutClose;
  late final _WaveHandleDart _waveOutReset;
  late final _WaveHdrDart _waveOutPrepare;
  late final _WaveHdrDart _waveOutUnprepare;
  late final _WaveHdrDart _waveOutWrite;

  int _hWaveIn = 0;
  int _hWaveOut = 0;
  final List<Pointer<_WaveHdr>> _inHdrs = [];
  final List<Pointer<_WaveHdr>> _outHdrs = [];
  final List<bool> _outBusy = [];
  Timer? _pollTimer;
  void Function(Int16List)? _onMic;
  bool _muted = false;
  bool _running = false;

  Pointer<T> _alloc<T extends NativeType>(int byteCount) =>
      _calloc(1, byteCount).cast<T>();

  @override
  Future<void> start(
    void Function(Int16List pcmSamples) onMicSamples, {
    bool captureMic = true,
  }) async {
    await stop();
    _onMic = onMicSamples;

    final fmt = _alloc<_WaveFormatEx>(sizeOf<_WaveFormatEx>());
    fmt.ref
      ..wFormatTag = _waveFormatPcm
      ..nChannels = 1
      ..nSamplesPerSec = _sampleRate
      ..wBitsPerSample = 16
      ..nBlockAlign = 2
      ..nAvgBytesPerSec = _sampleRate * 2
      ..cbSize = 0;

    final handlePtr = _alloc<IntPtr>(sizeOf<IntPtr>());
    try {
      if (captureMic) {
        final inErr = _waveInOpen(handlePtr, _waveMapper, fmt, 0, 0, 0);
        if (inErr == 0) {
          _hWaveIn = handlePtr.value;
          for (var i = 0; i < _inBufferCount; i++) {
            final hdr = _alloc<_WaveHdr>(sizeOf<_WaveHdr>());
            final data = _alloc<Uint8>(_frameBytes);
            hdr.ref
              ..lpData = data
              ..dwBufferLength = _frameBytes;
            _waveInPrepare(_hWaveIn, hdr, sizeOf<_WaveHdr>());
            _waveInAddBuffer(_hWaveIn, hdr, sizeOf<_WaveHdr>());
            _inHdrs.add(hdr);
          }
          _waveInStart(_hWaveIn);
        }
      }

      handlePtr.value = 0;
      final outErr = _waveOutOpen(handlePtr, _waveMapper, fmt, 0, 0, 0);
      if (outErr == 0) {
        _hWaveOut = handlePtr.value;
        for (var i = 0; i < _outBufferCount; i++) {
          final hdr = _alloc<_WaveHdr>(sizeOf<_WaveHdr>());
          final data = _alloc<Uint8>(_frameBytes * 2);
          hdr.ref
            ..lpData = data
            ..dwBufferLength = _frameBytes;
          _outHdrs.add(hdr);
          _outBusy.add(false);
        }
      }
    } finally {
      _free(handlePtr.cast());
      _free(fmt.cast());
    }

    _running = true;
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 10),
      (_) => _pollBuffers(),
    );
  }

  void _pollBuffers() {
    if (!_running) return;
    if (_hWaveIn != 0) {
      for (final hdr in _inHdrs) {
        if ((hdr.ref.dwFlags & _whdrDone) != 0) {
          final recorded = hdr.ref.dwBytesRecorded;
          if (recorded >= 2 && !_muted) {
            final bytes = hdr.ref.lpData.asTypedList(recorded);
            final copy = Uint8List.fromList(bytes);
            _onMic?.call(copy.buffer.asInt16List());
          }
          hdr.ref
            ..dwBytesRecorded = 0
            ..dwFlags = hdr.ref.dwFlags & ~_whdrDone;
          _waveInAddBuffer(_hWaveIn, hdr, sizeOf<_WaveHdr>());
        }
      }
    }

    if (_hWaveOut != 0) {
      for (var i = 0; i < _outHdrs.length; i++) {
        final hdr = _outHdrs[i];
        if (_outBusy[i] && (hdr.ref.dwFlags & _whdrDone) != 0) {
          _waveOutUnprepare(_hWaveOut, hdr, sizeOf<_WaveHdr>());
          _outBusy[i] = false;
        }
      }
    }
  }

  @override
  void playSamples(Int16List pcmSamples) {
    if (!_running || _hWaveOut == 0 || pcmSamples.isEmpty) return;
    var slot = -1;
    for (var i = 0; i < _outBusy.length; i++) {
      if (!_outBusy[i]) {
        slot = i;
        break;
      }
    }
    if (slot == -1) return; // Drop frame if speaker ring is full.

    final hdr = _outHdrs[slot];
    final byteLen = pcmSamples.length * 2;
    if (byteLen > _frameBytes * 2) return;
    final src = pcmSamples.buffer.asUint8List(
      pcmSamples.offsetInBytes,
      byteLen,
    );
    hdr.ref.lpData.asTypedList(byteLen).setAll(0, src);
    hdr.ref
      ..dwBufferLength = byteLen
      ..dwFlags = hdr.ref.dwFlags & ~(_whdrDone | _whdrPrepared);
    _waveOutPrepare(_hWaveOut, hdr, sizeOf<_WaveHdr>());
    _outBusy[slot] = true;
    _waveOutWrite(_hWaveOut, hdr, sizeOf<_WaveHdr>());
  }

  @override
  void setMuted(bool muted) {
    _muted = muted;
  }

  @override
  Future<void> stop() async {
    _running = false;
    _pollTimer?.cancel();
    _pollTimer = null;
    _onMic = null;

    if (_hWaveIn != 0) {
      _waveInStop(_hWaveIn);
      _waveInReset(_hWaveIn);
      for (final hdr in _inHdrs) {
        _waveInUnprepare(_hWaveIn, hdr, sizeOf<_WaveHdr>());
        _free(hdr.ref.lpData.cast());
        _free(hdr.cast());
      }
      _inHdrs.clear();
      _waveInClose(_hWaveIn);
      _hWaveIn = 0;
    }

    if (_hWaveOut != 0) {
      _waveOutReset(_hWaveOut);
      for (var i = 0; i < _outHdrs.length; i++) {
        final hdr = _outHdrs[i];
        if (_outBusy[i]) {
          _waveOutUnprepare(_hWaveOut, hdr, sizeOf<_WaveHdr>());
        }
        _free(hdr.ref.lpData.cast());
        _free(hdr.cast());
      }
      _outHdrs.clear();
      _outBusy.clear();
      _waveOutClose(_hWaveOut);
      _hWaveOut = 0;
    }
  }
}

/// Returns the native [AudioIO] implementation for the current platform, or null.
AudioIO? createPlatformAudioIO() {
  if (Platform.isWindows) {
    return WindowsAudioIO();
  }
  if (Platform.isLinux) {
    return LinuxAudioIO();
  }
  return null;
}
