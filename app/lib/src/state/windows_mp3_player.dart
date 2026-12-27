import 'dart:ffi';
import 'dart:io';

typedef _MciSendStringWNative = Uint32 Function(
  Pointer<Uint16> command,
  Pointer<Uint16> returnString,
  Uint32 returnLength,
  IntPtr hwndCallback,
);
typedef _MciSendStringWDart = int Function(
  Pointer<Uint16> command,
  Pointer<Uint16> returnString,
  int returnLength,
  int hwndCallback,
);

typedef _CallocNative = Pointer<Void> Function(Size num, Size size);
typedef _CallocDart = Pointer<Void> Function(int num, int size);
typedef _FreeNative = Void Function(Pointer<Void> ptr);
typedef _FreeDart = void Function(Pointer<Void> ptr);

/// Zero-dependency Windows MP3 player using built-in `winmm.dll` (`mciSendStringW`).
class WindowsMp3Player {
  WindowsMp3Player() {
    if (!Platform.isWindows) return;
    final crt = DynamicLibrary.open('ucrtbase.dll');
    _calloc = crt.lookupFunction<_CallocNative, _CallocDart>('calloc');
    _free = crt.lookupFunction<_FreeNative, _FreeDart>('free');
    final winmm = DynamicLibrary.open('winmm.dll');
    _mci = winmm.lookupFunction<_MciSendStringWNative, _MciSendStringWDart>(
      'mciSendStringW',
    );
  }

  static const String _alias = 'diallad_vm';

  _CallocDart? _calloc;
  _FreeDart? _free;
  _MciSendStringWDart? _mci;
  bool _opened = false;

  Pointer<Uint16> _toUtf16(String s) {
    final units = s.codeUnits;
    final ptr = _calloc!(units.length + 1, 2).cast<Uint16>();
    for (var i = 0; i < units.length; i++) {
      ptr[i] = units[i];
    }
    ptr[units.length] = 0;
    return ptr;
  }

  ({int code, String reply}) _send(String cmd) {
    final mci = _mci;
    final free = _free;
    final calloc = _calloc;
    if (mci == null || free == null || calloc == null) {
      return (code: -1, reply: '');
    }
    final cmdPtr = _toUtf16(cmd);
    final retPtr = calloc(128, 2).cast<Uint16>();
    try {
      final code = mci(cmdPtr, retPtr, 128, 0);
      final units = <int>[];
      for (var i = 0; i < 127; i++) {
        final c = retPtr[i];
        if (c == 0) break;
        units.add(c);
      }
      return (code: code, reply: String.fromCharCodes(units));
    } finally {
      free(cmdPtr.cast());
      free(retPtr.cast());
    }
  }

  /// Opens and plays [filePath]. Returns `null` on success, or an error string.
  String? play(String filePath) {
    stop();
    final open = _send('open "$filePath" type mpegvideo alias $_alias');
    if (open.code != 0) {
      return 'MCI open failed (code ${open.code})';
    }
    _opened = true;
    _send('set $_alias time format milliseconds');
    final start = _send('play $_alias from 0');
    if (start.code != 0) {
      stop();
      return 'MCI play failed (code ${start.code})';
    }
    return null;
  }

  int get positionMs {
    if (!_opened) return 0;
    final res = _send('status $_alias position');
    return res.code == 0 ? (int.tryParse(res.reply.trim()) ?? 0) : 0;
  }

  int get lengthMs {
    if (!_opened) return 0;
    final res = _send('status $_alias length');
    return res.code == 0 ? (int.tryParse(res.reply.trim()) ?? 0) : 0;
  }

  void seekToMs(int ms) {
    if (!_opened) return;
    _send('play $_alias from ${ms < 0 ? 0 : ms}');
  }

  /// Returns `true` while MCI reports mode `playing`.
  bool get isPlaying {
    if (!_opened) return false;
    final res = _send('status $_alias mode');
    return res.code == 0 && res.reply.trim().toLowerCase() == 'playing';
  }

  void stop() {
    if (!_opened) return;
    _send('stop $_alias');
    _send('close $_alias');
    _opened = false;
  }
}
