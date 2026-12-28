import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart' as crypto;

import 'models.dart';
import 'offer_signatures.dart';

class Identity {
  Identity(this.certificate, this.privateKey)
    : pin = certificatePin(certificate);

  static String certificatePin(String pem) =>
      digest(CryptoUtils.getBytesFromPEMString(pem));

  static Uint8List signedBytes(
    String receiverPin,
    Map<String, dynamic> offer,
  ) => utf8.encode(jsonEncode(['bytween-offer-v1', receiverPin, offer]));

  String sign(String receiverPin, Map<String, dynamic> offer) =>
      _signBytes(signedBytes(receiverPin, offer));

  /// Encode the file list once. Only JSON encoder output is interpolated,
  /// and exactly the same object bytes go into the signature and envelope.
  /// Older receivers reconstruct the signed array using [signedBytes].
  Uint8List encodeSignedOffer(String receiverPin, Map<String, dynamic> offer) {
    final body = jsonEncode(offer);
    final message = utf8.encode(
      '["bytween-offer-v1",${jsonEncode(receiverPin)},$body]',
    );
    final signature = _signBytes(message);
    return utf8.encode(
      '{"offer":$body,"certificate":${jsonEncode(certificate)},'
      '"signature":${jsonEncode(signature)}}',
    );
  }

  String _signBytes(Uint8List bytes) {
    return offerSignatures?.sign(privateKey, bytes) ??
        CryptoUtils.ecSignatureToBase64(
          CryptoUtils.ecSign(
            CryptoUtils.ecPrivateKeyFromPem(privateKey),
            bytes,
            algorithmName: 'SHA-256/ECDSA',
          ),
        );
  }

  /// Verified results by hash of (certificate, signature, signed bytes).
  /// ECDSA in pure Dart is slow; a repeated capability or request is free.
  static final _verified = <String, bool>{};
  static const _maxVerified = 512;

  /// Signature failures per remote address, for [verify]'s `from`.
  static final _failures = <String, List<DateTime>>{};
  static const verifyFailureLimit = 20;
  static const verifyFailureWindow = Duration(minutes: 1);

  /// Clock for the failure limit; tests may replace it.
  static DateTime Function() clock = DateTime.now;

  /// Checks [signature] over [offer] for [receiverPin]. Pass the caller's
  /// remote address as [from] to refuse, without any ECDSA work, addresses
  /// that sent [verifyFailureLimit] bad signatures in the last minute.
  static bool verify(
    String certificate,
    String signature,
    String receiverPin,
    Map<String, dynamic> offer, {
    String? from,
  }) {
    if (certificate.length > 4096 || signature.length > 256) return false;
    final Uint8List signed;
    try {
      signed = signedBytes(receiverPin, offer);
    } catch (_) {
      return false;
    }
    final keyBytes = BytesBuilder(copy: false)
      ..add(utf8.encode(certificate))
      ..addByte(0)
      ..add(utf8.encode(signature))
      ..addByte(0)
      ..add(signed);
    final key = crypto.sha256.convert(keyBytes.takeBytes()).toString();
    final cached = _verified.remove(key);
    if (cached != null) {
      _verified[key] = cached;
      if (!cached) _fail(from);
      return cached;
    }
    if (from != null) {
      final now = clock();
      final recent = _failures[from]
        ?..removeWhere((at) => now.difference(at) > verifyFailureWindow);
      if (recent != null && recent.length >= verifyFailureLimit) return false;
    }
    final ok = _verify(certificate, signature, signed, offer);
    if (_verified.length >= _maxVerified) {
      _verified.remove(_verified.keys.first);
    }
    _verified[key] = ok;
    if (!ok) _fail(from);
    return ok;
  }

  static void _fail(String? from) {
    if (from == null) return;
    if (_failures.length > 1024) _failures.clear();
    (_failures[from] ??= []).add(clock());
  }

  static bool _verify(
    String certificate,
    String signature,
    Uint8List signed,
    Map<String, dynamic> offer,
  ) {
    try {
      final der = CryptoUtils.getBytesFromPEMString(certificate);
      if (digest(der) != offer['pin']) return false;
      // Parse the same pinned bytes once in the native library when available.
      // A signature mismatch is final. Older libraries retain the Dart parser.
      final verified = offerSignatures?.verifyCertificate(
        der,
        signed,
        signature,
      );
      if (verified != null) return verified;
      final metadata = X509Utils.x509CertificateFromPem(certificate);
      final key = metadata.tbsCertificate!.subjectPublicKeyInfo;
      if (key.algorithm != '1.2.840.10045.2.1' ||
          key.parameter != '1.2.840.10045.3.1.7') {
        return false;
      }
      final hex = key.bytes!;
      final bytes = Uint8List.fromList([
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]);
      return offerSignatures?.verify(bytes, signed, signature) ??
          CryptoUtils.ecVerifyBase64(
            CryptoUtils.ecPublicKeyFromDerBytes(bytes),
            signed,
            signature,
            algorithm: 'SHA-256/ECDSA',
          );
    } catch (_) {
      return false;
    }
  }

  final String certificate;
  final String privateKey;
  final String pin;

  SecurityContext get context => SecurityContext(withTrustedRoots: false)
    ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
    ..useCertificateChainBytes(utf8.encode(certificate))
    ..usePrivateKeyBytes(utf8.encode(privateKey));

  static Identity generate() {
    final pair = CryptoUtils.generateEcKeyPair();
    final privateKey = pair.privateKey as ECPrivateKey;
    final csr = X509Utils.generateEccCsrPem(
      {'CN': 'Bytween device'},
      privateKey,
      pair.publicKey as ECPublicKey,
    );
    final random = Random.secure();
    final serial = List.generate(15, (_) => random.nextInt(10)).join();
    return Identity(
      X509Utils.generateSelfSignedCertificate(
        privateKey,
        csr,
        3650,
        serialNumber: '1$serial',
        notBefore: DateTime.now().subtract(const Duration(days: 1)),
      ),
      CryptoUtils.encodeEcPrivateKeyToPem(privateKey),
    );
  }
}
