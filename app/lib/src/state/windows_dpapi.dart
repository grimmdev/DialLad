import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _CryptProtectNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Void> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptProtectDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Void> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptUnprotectNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Void>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptUnprotectDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Void>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);
typedef _CallocNative = Pointer<Void> Function(Size num, Size size);
typedef _CallocDart = Pointer<Void> Function(int num, int size);
typedef _FreeNative = Void Function(Pointer<Void> ptr);
typedef _FreeDart = void Function(Pointer<Void> ptr);

/// Windows DPAPI encryption (`crypt32.dll`) bound to the current OS user.
class WindowsDpapi {
  WindowsDpapi() {
    _crypt32 = DynamicLibrary.open('crypt32.dll');
    _kernel32 = DynamicLibrary.open('kernel32.dll');
    _crt = DynamicLibrary.open('ucrtbase.dll');

    _protect = _crypt32.lookupFunction<_CryptProtectNative, _CryptProtectDart>(
      'CryptProtectData',
    );
    _unprotect = _crypt32
        .lookupFunction<_CryptUnprotectNative, _CryptUnprotectDart>(
      'CryptUnprotectData',
    );
    _localFree =
        _kernel32.lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');
    _calloc = _crt.lookupFunction<_CallocNative, _CallocDart>('calloc');
    _free = _crt.lookupFunction<_FreeNative, _FreeDart>('free');
  }

  late final DynamicLibrary _crypt32;
  late final DynamicLibrary _kernel32;
  late final DynamicLibrary _crt;
  late final _CryptProtectDart _protect;
  late final _CryptUnprotectDart _unprotect;
  late final _LocalFreeDart _localFree;
  late final _CallocDart _calloc;
  late final _FreeDart _free;

  static const int _uiForbidden = 0x1;

  String protectString(String plainText) {
    final inputBytes = Uint8List.fromList(utf8.encode(plainText));
    final inBuf = _calloc(1, inputBytes.length).cast<Uint8>();
    inBuf.asTypedList(inputBytes.length).setAll(0, inputBytes);
    final inBlob = _calloc(1, sizeOf<_DataBlob>()).cast<_DataBlob>();
    final outBlob = _calloc(1, sizeOf<_DataBlob>()).cast<_DataBlob>();
    inBlob.ref
      ..cbData = inputBytes.length
      ..pbData = inBuf;
    try {
      final ok = _protect(inBlob, nullptr, nullptr, nullptr, nullptr, _uiForbidden, outBlob);
      if (ok == 0) {
        throw StateError('DPAPI CryptProtectData failed.');
      }
      final outBytes = Uint8List.fromList(
        outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
      );
      _localFree(outBlob.ref.pbData.cast());
      return 'v1:dpapi:${base64Encode(outBytes)}';
    } finally {
      _free(inBuf.cast());
      _free(inBlob.cast());
      _free(outBlob.cast());
    }
  }

  String unprotectString(String encoded) {
    if (!encoded.startsWith('v1:dpapi:')) {
      throw const FormatException('Unsupported DPAPI payload format.');
    }
    final cipherBytes = base64Decode(encoded.substring('v1:dpapi:'.length));
    final inBuf = _calloc(1, cipherBytes.length).cast<Uint8>();
    inBuf.asTypedList(cipherBytes.length).setAll(0, cipherBytes);
    final inBlob = _calloc(1, sizeOf<_DataBlob>()).cast<_DataBlob>();
    final outBlob = _calloc(1, sizeOf<_DataBlob>()).cast<_DataBlob>();
    inBlob.ref
      ..cbData = cipherBytes.length
      ..pbData = inBuf;
    try {
      final ok = _unprotect(inBlob, nullptr, nullptr, nullptr, nullptr, _uiForbidden, outBlob);
      if (ok == 0) {
        throw StateError('DPAPI CryptUnprotectData failed.');
      }
      final outBytes = Uint8List.fromList(
        outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
      );
      _localFree(outBlob.ref.pbData.cast());
      return utf8.decode(outBytes);
    } finally {
      _free(inBuf.cast());
      _free(inBlob.cast());
      _free(outBlob.cast());
    }
  }
}
