// Use the operating system's OpenSSL 3 on Linux. Keep the same HTTPS wire
// format, certificate, pin and HTTP parser. All other hosts use SecureSocket.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Handle;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'identity.dart';
import 'models.dart';
import 'openssl.dart';

OpenSsl? _load() {
  if (!Platform.isLinux || const bool.fromEnvironment('BYTWEEN_DART_TLS')) {
    return null;
  }
  try {
    return OpenSsl(DynamicLibrary.open('libssl.so.3'));
  } on ArgumentError {
    return null;
  }
}

final _library = _load();
bool get hasSystemTls => _library != null;

void _require(bool condition) {
  if (!condition) throw const HandshakeException('TLS operation failed');
}

// Shared scratch space is used only within synchronous calls on this isolate.
// No native-backed view survives a call or travels through a Dart stream.
const _capacity = 256 * 1024;

// One allocation per isolate, freed when its backing view is collected.
class _Buffer {
  final pointer = calloc<Uint8>(_capacity);
  late final bytes = pointer.asTypedList(
    _capacity,
    finalizer: calloc.nativeFree,
  );
}

final _buffer = _Buffer();
Pointer<Uint8> get _scratch => _buffer.pointer;

class _Engine {
  _Engine(this.api, Identity? identity) {
    api.errClearError();
    final ctx = api.sslCtxNew(api.tlsMethod());
    _require(ctx != nullptr);
    try {
      // SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, SSL_OP_NO_RENEGOTIATION.
      _require(api.sslCtxCtrl(ctx, 123, 0x0303, nullptr) == 1);
      api.sslCtxSetOptions(ctx, 1 << 30);
      if (identity != null) {
        _install(ctx, identity.certificate, false);
        _install(ctx, identity.privateKey, true);
        _require(api.sslCtxCheckPrivateKey(ctx) == 1);
      }
      ssl = api.sslNew(ctx);
      _require(ssl != nullptr);
    } finally {
      api.sslCtxFree(ctx);
    }
    input = api.bioNew(api.bioSMem());
    output = api.bioNew(api.bioSMem());
    if (input == nullptr || output == nullptr) {
      api.bioFree(input);
      api.bioFree(output);
      dispose();
      throw const HandshakeException('TLS allocation failed');
    }
    api.sslSetBio(ssl, input, output);
    if (identity == null) {
      api.sslSetConnectState(ssl);
    } else {
      api.sslSetAcceptState(ssl);
    }
  }

  final OpenSsl api;
  late Handle ssl, input, output;
  bool closed = false;

  void _install(Handle ctx, String pem, bool key) {
    final bio = api.bioNew(api.bioSMem());
    _require(bio != nullptr);
    try {
      final data = ascii.encode(pem);
      _require(data.length <= _capacity);
      final bytes = Uint8List.sublistView(_buffer.bytes, 0, data.length);
      bytes.setAll(0, data);
      final n = api.bioWrite(bio, _scratch.cast(), data.length);
      bytes.fillRange(0, data.length, 0);
      _require(n == data.length);
      final value = (key ? api.pemReadBioPrivatekey : api.pemReadBioX509)(
        bio,
        nullptr,
        nullptr,
        nullptr,
      );
      _require(value != nullptr);
      try {
        _require(
          (key ? api.sslCtxUsePrivatekey : api.sslCtxUseCertificate)(
                ctx,
                value,
              ) ==
              1,
        );
      } finally {
        (key ? api.evpPkeyFree : api.x509Free)(value);
      }
    } finally {
      api.bioFree(bio);
    }
  }

  void dispose() {
    if (ssl != nullptr) api.sslFree(ssl);
    ssl = nullptr;
  }

  void feed(Uint8List bytes) {
    _require(ssl != nullptr);
    for (var i = 0; i < bytes.length; i += _capacity) {
      final n = (bytes.length - i).clamp(0, _capacity);
      _buffer.bytes.setRange(0, n, bytes, i);
      _require(api.bioWrite(input, _scratch.cast(), n) == n);
    }
  }

  bool handshake(String? pin) {
    api.errClearError();
    final result = api.sslDoHandshake(ssl);
    if (result != 1) {
      _require(api.sslGetError(ssl, result) == 2); // SSL_ERROR_WANT_READ
      return false;
    }
    // Pin the entire peer DER before releasing the socket to HttpClient.
    if (pin != null) {
      final cert = api.sslGet0PeerCertificate(ssl);
      _require(cert != nullptr);
      final n = api.i2dX509(cert, nullptr);
      _require(n > 0 && n <= _capacity);
      final out = calloc<Pointer<Uint8>>();
      try {
        out.value = _scratch;
        _require(api.i2dX509(cert, out.cast()) == n);
        if (digest(_scratch.asTypedList(n)) != pin) {
          throw const HandshakeException('Peer certificate changed');
        }
      } finally {
        calloc.free(out);
      }
    }
    return true;
  }

  Uint8List? read() {
    var total = 0;
    while (total <= _capacity - 16384) {
      api.errClearError();
      final n = api.sslRead(ssl, (_scratch + total).cast(), _capacity - total);
      if (n <= 0) {
        final error = api.sslGetError(ssl, n);
        if (error == 6) closed = true; // SSL_ERROR_ZERO_RETURN
        _require(closed || error == 2);
        break;
      }
      total += n;
    }
    return total == 0 ? null : Uint8List.fromList(_scratch.asTypedList(total));
  }

  void encrypt(List<int> bytes, int i, int n) {
    _require(ssl != nullptr && !closed);
    _buffer.bytes.setRange(0, n, bytes, i);
    api.errClearError();
    _require(api.sslWrite(ssl, _scratch.cast(), n) == n);
  }

  Uint8List? drain() {
    _require(ssl != nullptr);
    if (api.bioCtrl(output, 10, 0, nullptr) == 0) {
      return null; // BIO_CTRL_PENDING
    }
    final n = api.bioRead(output, _scratch.cast(), _capacity);
    _require(n > 0);
    return Uint8List.fromList(_scratch.asTypedList(n));
  }
}

class _TlsSocket extends Stream<Uint8List> implements Socket {
  _TlsSocket(this.raw, this.engine, this.pin) {
    incoming.onPause = () => source.pause();
    incoming.onResume = () => source.resume();
    incoming.onCancel = destroy;
    source = raw.listen(_receive, onError: _fail, onDone: destroy);
    raw.done.ignore();
    timer = Timer(
      const Duration(seconds: 5),
      () => _fail(const HandshakeException('TLS timed out')),
    );
    scheduleMicrotask(() => _receive(Uint8List(0)));
  }

  final Socket raw;
  final _Engine engine;
  final String? pin;
  final ready = Completer<Socket>();
  final incoming = StreamController<Uint8List>();
  late final StreamSubscription<Uint8List> source;
  late final Timer timer;
  bool stopped = false;
  bool writing = false;

  void _receive(Uint8List data) {
    if (stopped) return;
    try {
      engine.feed(data);
      if (!ready.isCompleted) {
        final finished = engine.handshake(pin);
        _drain();
        if (!finished) return;
        timer.cancel();
        source.pause();
        incoming.onListen = () => source.resume();
        ready.complete(this);
      }
      while (true) {
        final block = engine.read();
        if (block == null) break;
        incoming.add(block);
        if (engine.closed) break;
      }
      if (!writing) _drain();
      if (engine.closed) destroy();
    } catch (e) {
      _fail(e);
    }
  }

  void _drain() {
    while (true) {
      final data = engine.drain();
      if (data == null) break;
      raw.add(data);
    }
  }

  void _fail(Object error) {
    if (stopped) return;
    if (ready.isCompleted) {
      incoming.addError(error);
    } else {
      ready.completeError(error);
    }
    destroy();
  }

  @override
  void destroy() {
    if (stopped) return;
    stopped = true;
    timer.cancel();
    if (!ready.isCompleted) {
      ready.completeError(const HandshakeException('TLS connection closed'));
    }
    unawaited(source.cancel());
    raw.destroy();
    engine.dispose();
    unawaited(incoming.close());
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => incoming.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  Iterable<Uint8List> _encode(List<int> data) sync* {
    // HttpServer may finalize a chunked response after its peer vanished.
    // Do not re-enter a disposed engine, including after a suspended yield.
    for (var i = 0; i < data.length && !stopped; i += _capacity) {
      engine.encrypt(data, i, (data.length - i).clamp(0, _capacity));
      while (!stopped) {
        final bytes = engine.drain();
        if (bytes == null) break;
        yield bytes;
      }
    }
  }

  @override
  void add(List<int> data) => _encode(data).forEach(raw.add);
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    writing = true;
    try {
      await raw.addStream(stream.expand(_encode));
    } finally {
      writing = false;
      if (!stopped) _drain();
    }
  }

  @override
  Future<void> close() async {
    if (stopped) return;
    try {
      engine.api.sslShutdown(engine.ssl);
      _drain();
      await raw.close();
    } finally {
      destroy();
    }
  }

  @override
  Future<void> flush() => raw.flush();
  @override
  Future get done => raw.done;
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      raw.addError(error, stackTrace);
  @override
  Encoding encoding = utf8;
  @override
  void write(Object? object) => add(encoding.encode('$object'));
  @override
  void writeln([Object? object = '']) => write('$object\n');
  @override
  void writeAll(Iterable objects, [String separator = '']) =>
      write(objects.join(separator));
  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));
  @override
  int get port => raw.port;
  @override
  int get remotePort => raw.remotePort;
  @override
  InternetAddress get address => raw.address;
  @override
  InternetAddress get remoteAddress => raw.remoteAddress;
  @override
  bool setOption(SocketOption option, bool enabled) =>
      raw.setOption(option, enabled);
  @override
  void setRawOption(RawSocketOption option) => raw.setRawOption(option);
  @override
  Uint8List getRawOption(RawSocketOption option) => raw.getRawOption(option);
}

Future<Socket> _wrap(Socket raw, {Identity? identity, String? pin}) async {
  try {
    _require((identity != null) != (pin != null));
    // Small approval and checkpoint messages should not wait for a delayed ACK.
    raw.setOption(SocketOption.tcpNoDelay, true);
    return await _TlsSocket(
      raw,
      _Engine(_library!, identity),
      pin,
    ).ready.future;
  } catch (_) {
    raw.destroy();
    rethrow;
  }
}

Future<ConnectionTask<Socket>> connectPinned(Peer peer, Uri uri) async {
  _require(
    uri.scheme == 'https' &&
        uri.host == peer.host &&
        uri.port == peer.port &&
        isPin(peer.pin),
  );
  final task = await Socket.startConnect(peer.host, peer.port);
  Socket? active;
  var cancelled = false;
  final socket = task.socket.then((raw) {
    if (cancelled) {
      raw.destroy();
      throw const SocketException('Connection cancelled');
    }
    active = raw;
    return _wrap(raw, pin: peer.pin);
  });
  return ConnectionTask.fromSocket(socket, () {
    cancelled = true;
    task.cancel();
    active?.destroy();
  });
}

class SystemTlsServer extends Stream<Socket> implements ServerSocket {
  SystemTlsServer(this.raw, this.identity) {
    subscription = raw.listen(_accept, onError: accepted.addError);
  }
  final ServerSocket raw;
  final Identity identity;
  late final StreamSubscription<Socket> subscription;
  final accepted = StreamController<Socket>();
  final pending = <Socket>{};
  @override
  int get port => raw.port;
  @override
  InternetAddress get address => raw.address;
  Future<void> _accept(Socket socket) async {
    if (accepted.isClosed || pending.length >= 32) {
      socket.destroy();
      return;
    }
    pending.add(socket);
    try {
      if (!isLocal(socket.remoteAddress.address)) {
        socket.destroy();
        return;
      }
      final tls = await _wrap(socket, identity: identity);
      if (accepted.isClosed || !pending.contains(socket)) {
        tls.destroy();
      } else {
        accepted.add(tls);
      }
    } on IOException {
      socket.destroy();
    } finally {
      pending.remove(socket);
    }
  }

  @override
  Future<ServerSocket> close() async {
    await subscription.cancel();
    for (final socket in pending) {
      socket.destroy();
    }
    pending.clear();
    await raw.close();
    await accepted.close();
    return this;
  }

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => accepted.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}
