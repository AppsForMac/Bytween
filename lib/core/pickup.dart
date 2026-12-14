import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'compact_qr.dart';
import 'identity.dart';
import 'models.dart';
import 'receiver.dart';

const pickupServiceType = '_fileflow-pickup._tcp';

/// A desktop invitation scanned by the device that will send. It contains no
/// desktop listening address because the desktop opens the TCP connection.
class PickupQr {
  PickupQr._(this.name, this.pin, this.token, this.expires);

  factory PickupQr.create(String name, Identity identity) => PickupQr._(
    name,
    identity.pin,
    secret(),
    // Whole seconds, so the compact QR carries the exact expiry.
    DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().add(PickupInvitation.lifetime).millisecondsSinceEpoch ~/
          1000 *
          1000,
    ),
  );

  static const prefix = 'fileflow:receive:1:';
  final String name;
  final String pin;
  final String token;
  final DateTime expires;

  String get discoveryKey => digestText('fileflow:receive:$token');
  ({String token, DateTime expires}) get proof =>
      (token: token, expires: expires);

  /// Compact v3 payload; [parse] still accepts the v1 JSON form.
  String get value =>
      compactPickupQr(name: name, pin: pin, token: token, expires: expires) ??
      legacyValue;

  /// Whether [value] is a receive QR in any supported format.
  static bool matches(String value) =>
      value.startsWith(prefix) || isCompactPickupQr(value);

  String get legacyValue =>
      '$prefix${base64Url.encode(utf8.encode(jsonEncode({'name': name, 'pin': pin, 'token': token, 'expires': expires.millisecondsSinceEpoch})))}';

  static PickupQr parse(String value, {DateTime? now}) {
    const invalid = FormatException('This is not a Datadash receive QR.');
    final dynamic result;
    if (isCompactPickupQr(value)) {
      final fields = parseCompactPickupQr(value);
      result = <String, dynamic>{
        'name': fields.name,
        'pin': fields.pin,
        'token': fields.token,
        'expires': fields.expires,
      };
    } else {
      if (!value.startsWith(prefix) || value.length > 768) throw invalid;
      try {
        result = jsonDecode(
          utf8.decode(base64Url.decode(value.substring(prefix.length))),
        );
      } on FormatException {
        throw invalid;
      }
    }
    if (result is! Map<String, dynamic> ||
        result['name'] is! String ||
        result['pin'] is! String ||
        result['token'] is! String ||
        result['expires'] is! int) {
      throw invalid;
    }
    final name = result['name'] as String;
    final pin = result['pin'] as String;
    final token = result['token'] as String;
    final expiry = result['expires'] as int;
    final current = now ?? DateTime.now();
    if (name.trim().isEmpty ||
        name.length > 80 ||
        !isPin(pin) ||
        !isId(token) ||
        expiry >
            current
                .add(PickupInvitation.lifetime + const Duration(seconds: 15))
                .millisecondsSinceEpoch) {
      throw invalid;
    }
    if (expiry <= current.millisecondsSinceEpoch) {
      throw const FormatException(
        'This receive QR expired. Show a new one on the computer.',
      );
    }
    return PickupQr._(
      name,
      pin,
      token,
      DateTime.fromMillisecondsSinceEpoch(expiry),
    );
  }
}

/// A one-time listening endpoint and the phone certificate's verification code.
class PickupCode {
  PickupCode._(this.host, this.port, this.pinPrefix);

  factory PickupCode.forPhone(
    String host,
    int port,
    String pin, {
    bool discovered = false,
  }) {
    if (!isLocal(host) || port < 1 || port > 65535 || !isPin(pin)) {
      throw const FormatException('No local address is available for sharing.');
    }
    return PickupCode._(host, port, discovered ? pin : pin.substring(0, 16));
  }

  final String host;
  final int port;
  final String pinPrefix;
  static const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  String get value {
    final address = InternetAddress(host).rawAddress;
    final hex = [
      'F1',
      for (final octet in address) octet.toRadixString(16).padLeft(2, '0'),
      port.toRadixString(16).padLeft(4, '0'),
      pinPrefix.substring(0, 16),
    ].join();
    var number = BigInt.parse(hex, radix: 16);
    final characters = List.filled(24, '');
    final mask = BigInt.from(31);
    for (var i = characters.length - 1; i >= 0; i--) {
      characters[i] = _alphabet[(number & mask).toInt()];
      number >>= 5;
    }
    return [
      for (var i = 0; i < characters.length; i += 4)
        characters.sublist(i, i + 4).join(),
    ].join(' ');
  }

  static PickupCode parse(String input) {
    const invalid = FormatException(
      'Enter the connection code shown on the phone.',
    );
    final text = input
        .toUpperCase()
        .replaceAll(RegExp(r'[\s-]'), '')
        .replaceAll('O', '0')
        .replaceAll(RegExp('[IL]'), '1');
    if (text.length != 24) throw invalid;
    var number = BigInt.zero;
    for (final character in text.split('')) {
      final digit = _alphabet.indexOf(character);
      if (digit < 0) throw invalid;
      number = (number << 5) | BigInt.from(digit);
    }
    final hex = number.toRadixString(16).padLeft(30, '0');
    if (!hex.startsWith('f1')) throw invalid;
    final host = [
      for (var i = 2; i < 10; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ].join('.');
    final port = int.parse(hex.substring(10, 14), radix: 16);
    if (!isLocal(host) || port == 0) throw invalid;
    return PickupCode._(host, port, hex.substring(14));
  }
}

class PickupInvitation {
  PickupInvitation._(this._listener, this.code, this.qr) {
    request = _next();
    request.ignore();
  }

  final ServerSocket _listener;
  final PickupCode code;
  final PickupQr? qr;
  late final Future<Peer> request;
  Socket? _pending;
  SecureSocket? _verifiedSocket;
  bool _closed = false;
  bool _used = false;
  static const lifetime = Duration(minutes: 2);

  static Future<PickupInvitation> open(
    String host,
    Identity identity, {
    PickupQr? qr,
  }) async {
    if (!isLocal(host)) {
      throw const TransferException(
        'Connect to Wi-Fi to make a connection code.',
      );
    }
    final listener = await ServerSocket.bind(host, 0);
    return PickupInvitation._(
      listener,
      PickupCode.forPhone(host, listener.port, identity.pin),
      qr,
    );
  }

  Future<Peer> _next() async {
    final deadline = qr?.expires ?? DateTime.now().add(lifetime);
    final incoming = StreamIterator(_listener);
    try {
      while (!_closed) {
        final timeLeft = deadline.difference(DateTime.now());
        if (timeLeft <= Duration.zero) {
          throw TimeoutException('The connection code expired.');
        }
        if (!await incoming.moveNext().timeout(timeLeft)) break;
        final socket = _pending = incoming.current;
        try {
          final peer = await _readPeer(socket);
          final ticket = qr;
          if (ticket != null) {
            if (peer.pin != ticket.pin ||
                !ticket.expires.isAfter(DateTime.now())) {
              throw const FormatException(
                'This computer does not match the QR.',
              );
            }
            _verifiedSocket = await _secure(socket, peer);
          }
          if (_closed) break;
          return peer;
        } on Exception {
          socket.destroy();
          _pending = null;
          if (qr == null) rethrow;
        }
      }
      throw const TransferException('The connection code closed.');
    } catch (_) {
      _pending?.destroy();
      _pending = null;
      _verifiedSocket?.destroy();
      _verifiedSocket = null;
      rethrow;
    } finally {
      await incoming.cancel();
      await _listener.close();
    }
  }

  Future<Peer> _readPeer(Socket socket) async {
    final host = socket.remoteAddress.address;
    if (!isLocal(host)) {
      throw const TransferException('Only local network devices can connect.');
    }
    final message = Completer<List<int>>();
    final bytes = BytesBuilder(copy: false);
    late StreamSubscription<Uint8List> frames;
    frames = socket.listen(
      (chunk) {
        if (bytes.length + chunk.length > 512) {
          frames.pause();
          message.completeError(
            const FormatException('Invalid connection request.'),
          );
          return;
        }
        bytes.add(chunk);
        if (chunk.contains(10)) {
          frames.pause();
          message.complete(bytes.takeBytes());
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!message.isCompleted) message.completeError(error, stack);
      },
      onDone: () {
        if (!message.isCompleted) {
          message.completeError(const SocketException('Connection closed'));
        }
      },
    );
    final frame = await message.future.timeout(const Duration(seconds: 6));
    final line = utf8.decode(frame);
    if (!line.endsWith('\n') || line.indexOf('\n') != line.length - 1) {
      throw const FormatException('Invalid connection request.');
    }
    final value = jsonDecode(line);
    if (value is! Map<String, dynamic> ||
        value['name'] is! String ||
        value['pin'] is! String) {
      throw const FormatException('Invalid connection request.');
    }
    return Peer.fromJson({
      'name': value['name'],
      'pin': value['pin'],
      'host': host,
      'port': defaultPort,
    });
  }

  Future<SecureSocket> accept(Peer peer) async {
    final socket = _pending;
    if (_closed || _used || socket == null || !identical(await request, peer)) {
      throw const TransferException(
        'The connection code expired. Make a new code.',
      );
    }
    _used = true;
    try {
      return _verifiedSocket ?? await _secure(socket, peer);
    } finally {
      _pending = null;
      _verifiedSocket = null;
    }
  }

  Future<SecureSocket> _secure(Socket socket, Peer peer) async {
    final handshake = SecureSocket.secure(
      socket,
      host: peer.host,
      context: SecurityContext(withTrustedRoots: false),
      onBadCertificate: (cert) => digest(cert.der) == peer.pin,
    );
    try {
      final secure = await handshake.timeout(const Duration(seconds: 12));
      if (_closed) {
        secure.destroy();
        throw const TransferException('The connection code closed.');
      }
      return secure;
    } catch (_) {
      socket.destroy();
      handshake.then<void>((connected) => connected.destroy()).ignore();
      rethrow;
    }
  }

  Future<void> close() async {
    _closed = true;
    _pending?.destroy();
    _pending = null;
    _verifiedSocket?.destroy();
    _verifiedSocket = null;
    await _listener.close();
  }
}

Future<SecureSocket> dialPickup(
  PickupCode code,
  Identity identity,
  String name,
) async {
  final Socket socket;
  try {
    socket = await Socket.connect(
      code.host,
      code.port,
      timeout: const Duration(seconds: 6),
    );
  } on SocketException {
    throw const TransferException(
      'Could not reach the phone. Open Datadash on both devices and use the same Wi-Fi. Guest Wi-Fi may keep devices apart.',
      503,
    );
  }
  try {
    socket.setOption(SocketOption.tcpNoDelay, true);
    socket.writeln(jsonEncode({'name': name, 'pin': identity.pin}));
    await socket.flush();
    final handshake = SecureSocket.secureServer(socket, identity.context);
    return await handshake.timeout(
      PickupInvitation.lifetime,
      onTimeout: () {
        handshake.then<void>((connected) => connected.destroy()).ignore();
        throw TimeoutException(
          'The phone did not approve before the code expired.',
        );
      },
    );
  } on TimeoutException {
    socket.destroy();
    throw const TransferException(
      'The phone did not approve the connection. Make a new code and try again.',
    );
  } catch (_) {
    socket.destroy();
    rethrow;
  }
}
