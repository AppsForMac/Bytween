import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/offer_signatures.dart';

// Compare the two implementations on the actual signed offer representation.
// Only generated keys are used and no credentials are printed.
void main(List<String> args) {
  final id = Identity.generate();
  final peer = Identity.generate();
  final native = offerSignatures;
  if (args.contains('--native') && native == null) {
    throw StateError('Missing native offer implementation');
  }
  final key = CryptoUtils.ecPrivateKeyFromPem(id.privateKey);
  final info = X509Utils.x509CertificateFromPem(id.certificate)
      .tbsCertificate!
      .subjectPublicKeyInfo;
  final hex = info.bytes!;
  final der = Uint8List.fromList([
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
  final public = CryptoUtils.ecPublicKeyFromDerBytes(der);
  for (final files in [1, 128, 256]) {
    final results = [<int>[], <int>[]];
    for (var i = 0; i < 35; i++) {
      final body = {
        'pin': id.pin,
        'entries': List.generate(
          files,
          (n) => {'path': 'f$n.bin', 'bytes': 32768},
        ),
        'n': i,
      };
      if (i == 0 && native != null) {
        final message = Identity.signedBytes(peer.pin, body);
        const algorithm = 'SHA-256/ECDSA';
        final original = CryptoUtils.ecSignatureToBase64(
          CryptoUtils.ecSign(key, message, algorithmName: algorithm),
        );
        final fast = native.sign(id.privateKey, message);
        if (fast == null ||
            !CryptoUtils.ecVerifyBase64(
              public,
              message,
              fast,
              algorithm: algorithm,
            ) ||
            native.verify(der, message, original) != true ||
            native.verifyCertificate(
                  CryptoUtils.getBytesFromPEMString(id.certificate),
                  message,
                  original,
                ) !=
                true ||
            native.verifyCertificate(
                  CryptoUtils.getBytesFromPEMString(peer.certificate),
                  message,
                  original,
                ) !=
                false ||
            native.verify(der, Identity.signedBytes(id.pin, body), original) !=
                false) {
          throw StateError('Native and portable signatures differ');
        }
      }
      final timer = Stopwatch()..start();
      final sig = id.sign(peer.pin, body);
      final a = timer.elapsedMicroseconds;
      if (!Identity.verify(id.certificate, sig, peer.pin, body)) {
        throw StateError('Signature verification failed');
      }
      final b = timer.elapsedMicroseconds - a;
      if (i >= 5) {
        results[0].add(a);
        results[1].add(b);
      }
    }
    stdout.writeln(
      '$files files (median sign, verify microseconds) ${results.map((l) => (l..sort())[15]).toList()}',
    );
  }
}
