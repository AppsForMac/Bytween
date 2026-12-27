import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:ffi/ffi.dart';

import 'native_transport.dart';

typedef _Verifier = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  Pointer<Uint8>,
  int,
);

// An older range library can still provide file workers without these symbols.
final offerSignatures = OfferSignatures.load(nativeTransport);

class OfferSignatures {
  OfferSignatures._(DynamicLibrary lib)
    : _sign = lib
          .lookupFunction<
            Int32 Function(Pointer<Utf8>, Pointer<Uint8>, Pointer<Uint8>),
            int Function(Pointer<Utf8>, Pointer<Uint8>, Pointer<Uint8>)
          >('BytweenSignOffer'),
      _verify = _lookup(lib, 'BytweenVerifyOffer'),
      _verifyCertificate = lib.providesSymbol('BytweenVerifyCertificateOffer')
          ? _lookup(lib, 'BytweenVerifyCertificateOffer')
          : null;

  static _Verifier _lookup(DynamicLibrary lib, String name) =>
      lib.lookupFunction<
        Int32 Function(
          Pointer<Uint8>,
          Int32,
          Pointer<Uint8>,
          Pointer<Uint8>,
          Int32,
        ),
        int Function(Pointer<Uint8>, int, Pointer<Uint8>, Pointer<Uint8>, int)
      >(name);

  static OfferSignatures? load(DynamicLibrary? lib) {
    if (lib == null) return null;
    try {
      return OfferSignatures._(lib);
    } on ArgumentError {
      return null;
    }
  }

  final int Function(Pointer<Utf8>, Pointer<Uint8>, Pointer<Uint8>) _sign;
  final _Verifier _verify;
  final _Verifier? _verifyCertificate;

  // DER encoding of a P-256 signature takes at most 72 bytes.
  static const _max = 72;

  String? sign(String key, Uint8List message) => using((arena) {
    final digest = arena<Uint8>(32);
    digest.asTypedList(32).setAll(0, crypto.sha256.convert(message).bytes);
    final output = arena<Uint8>(_max);
    final pem = key.toNativeUtf8(allocator: arena);
    try {
      final length = _sign(pem, digest, output);
      if (length < 1 || length > _max) return null;
      return base64.encode(output.asTypedList(length));
    } finally {
      final size = pem.length;
      pem.cast<Uint8>().asTypedList(size).fillRange(0, size, 0);
    }
  });

  bool? verify(Uint8List der, Uint8List message, String encoded) =>
      _check(_verify, der, message, encoded);

  bool? verifyCertificate(Uint8List der, Uint8List message, String encoded) {
    final verifier = _verifyCertificate;
    return verifier == null ? null : _check(verifier, der, message, encoded);
  }

  bool? _check(
    _Verifier verifier,
    Uint8List der,
    Uint8List message,
    String encoded,
  ) => using((arena) {
    final signature = base64.decode(encoded);
    if (signature.isEmpty ||
        signature.length > _max ||
        der.isEmpty ||
        der.length > 4096) {
      return false;
    }
    Pointer<Uint8> copy(List<int> bytes) {
      final buf = arena<Uint8>(bytes.length);
      buf.asTypedList(bytes.length).setAll(0, bytes);
      return buf;
    }

    final result = verifier(
      copy(der),
      der.length,
      copy(crypto.sha256.convert(message).bytes),
      copy(signature),
      signature.length,
    );
    return result == -1 ? null : result == 1;
  });
}
