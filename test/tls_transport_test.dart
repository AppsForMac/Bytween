import 'dart:async';
import 'dart:io';

import 'package:bytween/core/identity.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/core/tls_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const local = '127.0.0.1';
  late Identity identity;
  setUpAll(() => identity = Identity.generate());

  group('Linux TLS adapter', () {
    test('refuses changed identities before any HTTP request', () async {
      final server = await HttpServer.bindSecure(local, 0, identity.context);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) {
        requests++;
        unawaited(request.response.close());
      });
      final peer = Peer('Desktop', local, server.port, '0' * 64);
      final uri = Uri.https('$local:${server.port}', '/v1/offer');
      final task = await connectPinned(peer, uri);
      await expectLater(task.socket, throwsA(isA<HandshakeException>()));
      expect(requests, 0);
      for (final other in [
        uri.replace(scheme: 'http'),
        uri.replace(host: '127.0.0.2'),
        uri.replace(port: server.port + 1),
      ]) {
        await expectLater(
          connectPinned(peer, other),
          throwsA(isA<HandshakeException>()),
        );
      }
    });

    test(
      'rejects cleartext and still accepts a pinned Dart TLS connection',
      () async {
        final listener = SystemTlsServer(
          await ServerSocket.bind(local, 0),
          identity,
        );
        final server = HttpServer.listenOn(listener);
        addTearDown(() async {
          await server.close(force: true);
          await listener.close();
        });
        var count = 0;
        server.listen((request) async {
          count++;
          await request.drain<void>();
          request.response.write('ok');
          await request.response.close();
        });
        final plain = await Socket.connect(local, server.port);
        plain.write('GET / HTTP/1.1\r\nHost: localhost\r\n\r\n');
        await plain.flush();
        try {
          expect(
            await plain.isEmpty.timeout(const Duration(seconds: 6)),
            isTrue,
          );
        } on SocketException {
          // Connection reset is also a valid refusal.
        } finally {
          plain.destroy();
        }
        expect(count, 0);
        final client = await SecureSocket.connect(
          local,
          server.port,
          context: SecurityContext(withTrustedRoots: false),
          onBadCertificate: (cert) => digest(cert.der) == identity.pin,
        );
        client.write(
          'GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        );
        await client.flush();
        final data = await client
            .expand((bytes) => bytes)
            .toList()
            .timeout(const Duration(seconds: 5));
        client.destroy();
        expect(String.fromCharCodes(data), contains('200 OK'));
        expect(count, 1);
      },
    );
  }, skip: !hasSystemTls);
}
