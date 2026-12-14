import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'identity.dart';
import 'models.dart';
import 'receiver.dart' show TransferException;
import 'sender.dart' show probePeer;

const _prefix = '/v1/diagnostics/';
const _authorization = 'x-fileflow-diagnostic-proof';
const _uploadTime = 'x-fileflow-upload-microseconds';
const _proofLifetime = Duration(seconds: 30);
const _checkTimeout = Duration(seconds: 14);
const _speedTimeout = Duration(seconds: 35);
const _sampleBytes = 4 * 1024 * 1024;
final _sampleBlock = Uint8List(64 * 1024);

class PeerConnectionReport {
  const PeerConnectionReport(
    this.endpoint, {
    this.inbound,
    this.inboundMessage,
  });

  final Peer endpoint;
  final bool? inbound;
  final String? inboundMessage;
}

class PeerSpeedResult {
  const PeerSpeedResult(this.uploadBytesPerSecond, this.downloadBytesPerSecond);

  final double uploadBytesPerSecond;
  final double downloadBytesPerSecond;
}

class PeerDiagnostics {
  PeerDiagnostics(this.identity);

  final Identity identity;

  Future<PeerConnectionReport> check(Peer endpoint, int? localPort) async {
    if (localPort == null) {
      return PeerConnectionReport(
        endpoint,
        inboundMessage: 'Turn on Receive here to test the return connection.',
      );
    }
    final client = _client(endpoint);
    try {
      final request = await _request(
        client,
        endpoint,
        'check',
        port: localPort,
      );
      request.contentLength = 0;
      final response = await request.close().timeout(_checkTimeout);
      _verify(response, endpoint);
      _status(response);
      if (response.contentLength != 2 && response.contentLength != 3) {
        throw const FormatException('Invalid connection report.');
      }
      final result = await response
          .transform(const AsciiDecoder())
          .join()
          .timeout(_checkTimeout);
      return switch (result) {
        'yes' => PeerConnectionReport(endpoint, inbound: true),
        'no' => PeerConnectionReport(endpoint, inbound: false),
        _ => throw const FormatException('Invalid connection report.'),
      };
    } on TransferException catch (error) {
      if (error.status == 404) {
        return PeerConnectionReport(
          endpoint,
          inboundMessage:
              'Update Datadash on ${endpoint.name} to check both directions.',
        );
      }
      return PeerConnectionReport(endpoint, inboundMessage: error.message);
    } on Exception {
      return PeerConnectionReport(
        endpoint,
        inboundMessage: 'The return connection could not be tested. Try again.',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<PeerSpeedResult> speed(Peer endpoint) async {
    final client = _client(endpoint);
    try {
      final request = await _request(client, endpoint, 'speed');
      request.contentLength = _sampleBytes;
      await request.addStream(_sample()).timeout(_speedTimeout);
      final response = await request.close().timeout(_speedTimeout);
      final download = Stopwatch()..start();
      _verify(response, endpoint);
      _status(response);
      final uploadMicros = int.tryParse(
        response.headers.value(_uploadTime) ?? '',
      );
      if (uploadMicros == null ||
          uploadMicros < 1 ||
          response.contentLength != _sampleBytes) {
        throw const TransferException(
          'The device returned an invalid speed sample.',
        );
      }
      await _receiveSample(response).timeout(_speedTimeout);
      return PeerSpeedResult(
        _sampleBytes * 1000000 / uploadMicros,
        _sampleBytes * 1000000 / max(1, download.elapsedMicroseconds),
      );
    } on TransferException catch (error) {
      if (error.status != 404) rethrow;
      throw TransferException(
        'Update Datadash on ${endpoint.name} to test speed.',
        404,
      );
    } on TimeoutException {
      throw const TransferException(
        'The speed test timed out. Check Wi-Fi and try again.',
        408,
      );
    } finally {
      client.close(force: true);
    }
  }

  HttpClient _client(Peer peer) =>
      HttpClient(context: SecurityContext(withTrustedRoots: false))
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 5)
        ..autoUncompress = false
        ..badCertificateCallback = (cert, host, port) =>
            host == peer.host &&
            port == peer.port &&
            digest(cert.der) == peer.pin;

  Future<HttpClientRequest> _request(
    HttpClient client,
    Peer peer,
    String mode, {
    int? port,
  }) async {
    if (!isLocal(peer.host) ||
        peer.port < 1 ||
        peer.port > 65535 ||
        !isPin(peer.pin)) {
      throw const TransferException(
        'Enter a local receiver address with a verified device identity.',
      );
    }
    final proof = <String, dynamic>{
      'purpose': 'fileflow-peer-diagnostic-v1',
      'mode': mode,
      'pin': identity.pin,
      'nonce': secret(),
      'time': DateTime.now().millisecondsSinceEpoch,
      'port': port,
    };
    final request = await client
        .postUrl(
          Uri(
            scheme: 'https',
            host: peer.host,
            port: peer.port,
            path: '$_prefix$mode',
          ),
        )
        .timeout(const Duration(seconds: 5));
    request.followRedirects = false;
    request.headers.set(
      _authorization,
      base64Url.encode(
        utf8.encode(
          jsonEncode({
            'proof': proof,
            'certificate': identity.certificate,
            'signature': identity.sign(peer.pin, proof),
          }),
        ),
      ),
    );
    return request;
  }

  void _verify(HttpClientResponse response, Peer peer) {
    if (response.certificate == null ||
        digest(response.certificate!.der) != peer.pin) {
      throw const TransferException(
        'Device identity changed. Verify it again.',
        403,
      );
    }
  }

  void _status(HttpClientResponse response) {
    final status = response.statusCode;
    if (status == HttpStatus.ok) return;
    final message = switch (status) {
      HttpStatus.forbidden =>
        'Verify this device on the other device, then try again.',
      HttpStatus.tooManyRequests =>
        'The other device is already testing a connection. Try again shortly.',
      _ => 'The other device could not run the connection test.',
    };
    throw TransferException(message, status);
  }
}

class PeerDiagnosticsServer {
  PeerDiagnosticsServer(this.identity, this.allowed);

  final Identity identity;
  final bool Function(String) allowed;
  final _nonces = <String, DateTime>{};
  bool _testing = false;

  bool handles(String path) => path.startsWith(_prefix);

  Future<void> respond(HttpRequest request, String sourceHost) async {
    final mode = request.uri.path.substring(_prefix.length);
    if (request.method != 'POST' || (mode != 'check' && mode != 'speed')) {
      throw const TransferException('Unknown request.', 404);
    }
    final proof = _authenticate(request, mode);
    if (_testing) {
      throw const TransferException('Diagnostic already running.', 429);
    }
    _testing = true;
    try {
      if (mode == 'check') {
        var reachable = false;
        try {
          // Only dial the request's own source address and verify its identity.
          await probePeer(
            sourceHost,
            proof.port!,
            pin: proof.pin,
          ).timeout(const Duration(seconds: 11));
          reachable = true;
        } on Exception {
          // A refused or unverifiable callback is not a successful return path.
        }
        final result = reachable ? 'yes' : 'no';
        request.response.contentLength = result.length;
        request.response.write(result);
      } else {
        if (request.contentLength != _sampleBytes) {
          throw const TransferException('Invalid speed sample size.');
        }
        final upload = Stopwatch()..start();
        await _receiveSample(request).timeout(_speedTimeout);
        final response = request.response;
        response.headers.set(
          _uploadTime,
          '${max(1, upload.elapsedMicroseconds)}',
        );
        response.headers.contentType = ContentType.binary;
        response.contentLength = _sampleBytes;
        try {
          await response.addStream(_sample()).timeout(_speedTimeout);
        } on Exception {
          // Once streaming starts, the client detects an incomplete sample.
        }
      }
    } finally {
      _testing = false;
    }
  }

  ({String pin, int? port}) _authenticate(HttpRequest request, String mode) {
    final encoded = request.headers.value(_authorization);
    if (encoded == null || encoded.length > 8192) {
      throw const TransferException('Diagnostic proof required.', 403);
    }
    final envelope = jsonDecode(
      utf8.decode(base64Url.decode(encoded)),
    ) as Map<String, dynamic>;
    final proof = envelope['proof'] as Map<String, dynamic>;
    final pin = proof['pin'] as String;
    final nonce = proof['nonce'] as String;
    final port = proof['port'] as int?;
    final now = DateTime.now();
    final timestamp = proof['time'] as int;
    if (proof['purpose'] != 'fileflow-peer-diagnostic-v1' ||
        proof['mode'] != mode ||
        !isPin(pin) ||
        !isId(nonce) ||
        !allowed(pin) ||
        (now.millisecondsSinceEpoch - timestamp).abs() >
            _proofLifetime.inMilliseconds ||
        (mode == 'check' &&
            (port == null ||
                port < 1 ||
                port > 65535 ||
                request.contentLength != 0)) ||
        (mode == 'speed' && port != null) ||
        !Identity.verify(
          envelope['certificate'] as String,
          envelope['signature'] as String,
          identity.pin,
          proof,
        )) {
      throw const TransferException(
        'The diagnostic device could not be verified.',
        403,
      );
    }
    _nonces.removeWhere((_, expires) => !expires.isAfter(now));
    if (_nonces.containsKey(nonce)) {
      throw const TransferException('Diagnostic proof was already used.', 403);
    }
    if (_nonces.length >= 32) {
      throw const TransferException('Too many recent diagnostics.', 429);
    }
    _nonces[nonce] = DateTime.fromMillisecondsSinceEpoch(timestamp)
        .add(_proofLifetime);
    return (pin: pin, port: port);
  }
}

Stream<Uint8List> _sample() async* {
  for (
    var remaining = _sampleBytes;
    remaining > 0;
    remaining -= _sampleBlock.length
  ) {
    yield _sampleBlock;
  }
}

Future<void> _receiveSample(Stream<List<int>> stream) async {
  var bytes = 0;
  await for (final block in stream.timeout(_speedTimeout)) {
    bytes += block.length;
    if (bytes > _sampleBytes) break;
  }
  if (bytes != _sampleBytes) {
    throw const TransferException(
      'The speed sample was incomplete. Try again.',
    );
  }
}

// ---------------------------------------------------------------------------
// Unreachable diagnosis (v3 winreach). When a device does not answer, work
// out why from what this device can observe: refused vs silent ports, the
// discovery port, subnets, VPN adapters and whether anything else answers.
// The probes are injectable; [explainUnreachable] is pure.
// ---------------------------------------------------------------------------

const _mdnsPort = 5353;

enum PortState {
  open,

  /// The device sent a reset: it is reachable but nothing listens there.
  refused,

  /// No answer at all: a firewall drops it, or the device is gone.
  timeout,

  /// This device has no route: Local Network permission, VPN, wrong subnet.
  noRoute,

  /// This device's OS refused to send (permission or VPN lockdown).
  blockedLocally,
  error,
}

const _refusedCodes = {61, 111, 10061};
const _noRouteCodes = {51, 65, 101, 113, 10051, 10065};
const _timeoutCodes = {60, 110, 10060};
const _deniedCodes = {1, 13, 10013};

/// Maps a connect error to a [PortState]. errno values differ between
/// Linux/Android, Apple platforms and Winsock, so all are listed.
PortState classifyConnectError(Object error) {
  if (error is TimeoutException) return PortState.timeout;
  if (error is! SocketException) return PortState.error;
  final code = error.osError?.errorCode;
  if (_refusedCodes.contains(code)) return PortState.refused;
  if (_noRouteCodes.contains(code)) return PortState.noRoute;
  if (_timeoutCodes.contains(code)) return PortState.timeout;
  if (_deniedCodes.contains(code)) return PortState.blockedLocally;
  final message = '${error.message} ${error.osError?.message ?? ''}'
      .toLowerCase();
  if (message.contains('timed out')) return PortState.timeout;
  if (message.contains('refused')) return PortState.refused;
  if (message.contains('no route') || message.contains('unreachable')) {
    return PortState.noRoute;
  }
  if (message.contains('not permitted') || message.contains('denied')) {
    return PortState.blockedLocally;
  }
  return PortState.error;
}

typedef PortProbe = Future<PortState> Function(
  String host,
  int port,
  Duration timeout,
);

Future<PortState> probePort(String host, int port, Duration timeout) async {
  try {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.destroy();
    return PortState.open;
  } on Object catch (error) {
    return classifyConnectError(error);
  }
}

/// A Datadash discovery record that answered a unicast DNS-SD query.
class DiscoveryAnswer {
  const DiscoveryAnswer({this.os, this.pin});
  final String? os;
  final String? pin;
}

typedef DiscoveryProbe = Future<DiscoveryAnswer?> Function(
  String host,
  Duration timeout,
);

/// A legacy unicast DNS-SD query (RFC 6762 §6.7) for Datadash services.
Uint8List buildDiscoveryQuery(int id, [String name = '$serviceType.local']) {
  final bytes = BytesBuilder()
    ..add([id >> 8 & 255, id & 255, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
  for (final label in name.split('.')) {
    final encoded = utf8.encode(label);
    bytes
      ..addByte(encoded.length)
      ..add(encoded);
  }
  bytes.add([0, 0, 12, 0, 1]); // root, PTR, IN
  return bytes.toBytes();
}

/// Reads TXT records from a DNS response. Returns null when [packet] is not
/// a response to [id]. A response without Datadash TXT data still counts:
/// the device answered on the discovery port.
DiscoveryAnswer? parseDiscoveryResponse(
  List<int> packet, {
  int? id,
  String? pin,
}) {
  if (packet.length < 12 || packet[2] & 0x80 == 0) return null;
  if (id != null && (packet[0] << 8 | packet[1]) != id) return null;
  int count(int offset) => packet[offset] << 8 | packet[offset + 1];
  var offset = 12;
  int? skipName(int at) {
    while (at < packet.length) {
      final length = packet[at];
      if (length == 0) return at + 1;
      if (length & 0xc0 == 0xc0) return at + 2;
      at += length + 1;
    }
    return null;
  }

  for (var i = 0; i < count(4); i++) {
    final end = skipName(offset);
    if (end == null) return const DiscoveryAnswer();
    offset = end + 4;
  }
  final records = count(6) + count(8) + count(10);
  final found = <Map<String, String>>[];
  for (var i = 0; i < records; i++) {
    final end = skipName(offset);
    if (end == null || end + 10 > packet.length) break;
    final type = count(end);
    final length = count(end + 8);
    final data = end + 10;
    if (data + length > packet.length) break;
    if (type == 16) {
      final values = <String, String>{};
      var at = data;
      while (at < data + length) {
        final size = packet[at];
        final stop = at + 1 + size;
        if (stop > data + length) break;
        final entry = utf8.decode(
          packet.sublist(at + 1, stop),
          allowMalformed: true,
        );
        final equals = entry.indexOf('=');
        if (equals > 0) {
          values[entry.substring(0, equals).toLowerCase()] = entry.substring(
            equals + 1,
          );
        }
        at = stop;
      }
      if (values.containsKey('pin')) found.add(values);
    }
    offset = data + length;
  }
  final match =
      found.where((values) => values['pin'] == pin).firstOrNull ??
      (pin == null ? found.firstOrNull : null);
  return DiscoveryAnswer(
    os: switch (match?['os']) {
      final os? when os.isNotEmpty => os,
      _ => null,
    },
    pin: match?['pin'],
  );
}

/// Sends a unicast DNS-SD query to [host]:5353 and waits for its answer.
Future<DiscoveryAnswer?> queryDiscovery(
  String host,
  Duration timeout, {
  String? pin,
}) async {
  RawDatagramSocket? socket;
  try {
    final target = InternetAddress(host);
    socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final id = Random().nextInt(0xffff);
    final answer = Completer<DiscoveryAnswer?>();
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final datagram = socket?.receive();
      if (datagram == null || datagram.address != target) return;
      final parsed = parseDiscoveryResponse(datagram.data, id: id, pin: pin);
      if (parsed != null && !answer.isCompleted) answer.complete(parsed);
    });
    socket.send(buildDiscoveryQuery(id), target, _mdnsPort);
    return await answer.future.timeout(timeout, onTimeout: () => null);
  } on Object {
    return null;
  } finally {
    socket?.close();
  }
}

class LocalInterface {
  const LocalInterface(this.name, this.address);
  final String name;
  final String address;
}

final _vpnName = RegExp(
  r'^(utun|tun|tap|ppp|ipsec|wg|zt|gpd|cscotun)\d*|vpn|wireguard|tailscale|'
  r'openvpn|nordlynx|proton|anyconnect|cisco|forti|globalprotect|pangp|'
  r'zerotier|hamachi|mullvad|surfshark|wintun|tap-windows',
  caseSensitive: false,
);

bool isVpnInterface(String name) => _vpnName.hasMatch(name);

enum SubnetMatch { same, nearby, different }

/// Datadash cannot read netmasks portably, so it compares /24 (same) and,
/// for 10.x, 172.16-31.x and link-local, /16 (nearby).
SubnetMatch subnetMatch(String host, Iterable<String> locals) {
  final peer = InternetAddress.tryParse(host)?.rawAddress;
  if (peer == null || peer.length != 4) return SubnetMatch.different;
  var result = SubnetMatch.different;
  for (final local in locals) {
    final own = InternetAddress.tryParse(local)?.rawAddress;
    if (own == null || own.length != 4) continue;
    if (own[0] == peer[0] && own[1] == peer[1]) {
      if (own[2] == peer[2]) return SubnetMatch.same;
      if (peer[0] != 192) result = SubnetMatch.nearby;
    }
  }
  return result;
}

/// What this device observed about a device that did not answer.
class ReachabilityEvidence {
  const ReachabilityEvidence({
    required this.peerName,
    required this.port,
    required this.localPlatform,
    required this.interfaces,
    required this.transfer,
    this.peerPlatform,
    this.listed = false,
    this.discoveryAnswered,
    this.alive,
    this.nearbyCount = 0,
  });

  final String peerName;
  final int port;

  /// Platform.operatingSystem values: windows, macos, linux, android, ios.
  final String localPlatform;
  final String? peerPlatform;
  final List<LocalInterface> interfaces;

  /// Datadash's port on each known address of the device.
  final Map<String, PortState> transfer;

  /// The device is in the nearby list (multicast discovery saw it).
  final bool listed;

  /// It answered a direct query on UDP 5353. Null when not tested.
  final bool? discoveryAnswered;

  /// Another port on the device answered (open or refused).
  final bool? alive;
  final int nearbyCount;
}

enum UnreachableCause {
  reachable,
  noLocalNetwork,
  localNetworkPermission,
  appNotRunning,
  firewall,
  vpn,
  differentNetwork,
  isolation,
  offline,
}

class DiagnosisFact {
  const DiagnosisFact(this.label, [this.ok]);
  final String label;

  /// True good, false bad, null neutral.
  final bool? ok;
}

class UnreachableDiagnosis {
  const UnreachableDiagnosis({
    required this.cause,
    required this.title,
    required this.explanation,
    this.steps = const [],
    this.facts = const [],
  });

  final UnreachableCause cause;
  final String title;
  final String explanation;
  final List<String> steps;
  final List<DiagnosisFact> facts;
}

String _windowsFix(String name) =>
    'Windows Firewall on $name is probably blocking Datadash. On that PC '
    'open Datadash → Settings → Network check → Fix.';

String _macFix(String name) =>
    'On $name open System Settings → Network → Firewall → Options. Turn off '
    '“Block all incoming connections” and set Datadash to “Allow incoming '
    'connections”.';

const _androidBattery =
    'Android may stop Datadash in the background. Open Datadash on that '
    'device and keep it open, and set Settings → Apps → Datadash → Battery '
    'to Unrestricted.';

const _privateDns =
    'Private DNS does not matter here: Datadash connects by IP address.';

String _state(PortState state) => switch (state) {
  PortState.open => 'answers',
  PortState.refused => 'refused (nothing listening)',
  PortState.timeout => 'no answer',
  PortState.noRoute => 'no route from this device',
  PortState.blockedLocally => 'blocked by this device',
  PortState.error => 'failed',
};

/// Turns [evidence] into a plain explanation with next steps.
UnreachableDiagnosis explainUnreachable(ReachabilityEvidence evidence) {
  final name = evidence.peerName;
  final local = evidence.localPlatform;
  final peerOs = evidence.peerPlatform;
  final states = evidence.transfer.values.toSet();
  final hosts = evidence.transfer.keys.toList();
  final addresses = [for (final item in evidence.interfaces) item.address];
  final vpns = [
    for (final item in evidence.interfaces)
      if (isVpnInterface(item.name)) item.name,
  ];
  final subnet = hosts.isEmpty
      ? SubnetMatch.different
      : hosts
            .map((host) => subnetMatch(host, addresses))
            .reduce((a, b) => a.index < b.index ? a : b);
  final apple = local == 'macos' || local == 'ios';
  final facts = <DiagnosisFact>[
    if (evidence.interfaces.isEmpty)
      const DiagnosisFact('This device has no local network address', false)
    else
      DiagnosisFact(
        'This device: ${evidence.interfaces.map((item) => '${item.address} (${item.name})').join(', ')}',
        true,
      ),
    if (hosts.isNotEmpty)
      DiagnosisFact(switch (subnet) {
        SubnetMatch.same => 'Same network as ${hosts.join(', ')}',
        SubnetMatch.nearby => '${hosts.join(', ')} may be on another subnet',
        SubnetMatch.different =>
          '${hosts.join(', ')} is on a different network',
      }, subnet == SubnetMatch.same ? true : false),
    if (vpns.isNotEmpty)
      DiagnosisFact('VPN on this device: ${vpns.join(', ')}', false),
    DiagnosisFact(
      evidence.discoveryAnswered == true
          ? '$name answers on discovery (UDP $_mdnsPort)'
          : evidence.listed
          ? '$name is listed nearby'
          : '$name did not answer discovery',
      evidence.discoveryAnswered == true || evidence.listed ? true : null,
    ),
    for (final entry in evidence.transfer.entries)
      DiagnosisFact(
        'Datadash port ${evidence.port} on ${entry.key}: ${_state(entry.value)}',
        entry.value == PortState.open,
      ),
    if (evidence.alive != null)
      DiagnosisFact(
        evidence.alive!
            ? 'Other ports on $name answer'
            : 'Nothing else on $name answers',
        evidence.alive,
      ),
  ];
  UnreachableDiagnosis result(
    UnreachableCause cause,
    String title,
    String explanation, [
    List<String> steps = const [],
  ]) => UnreachableDiagnosis(
    cause: cause,
    title: title,
    explanation: explanation,
    steps: steps,
    facts: facts,
  );

  if (evidence.interfaces.isEmpty) {
    return result(
      UnreachableCause.noLocalNetwork,
      'This device is not on a local network',
      'Datadash found no Wi-Fi or Ethernet address here. Join the same '
          'Wi-Fi as $name, or connect Ethernet.',
      [
        if (apple)
          'If Wi-Fi is on, allow Local Network access for Datadash in '
              'Settings → Privacy & Security → Local Network.',
      ],
    );
  }
  if (states.contains(PortState.open)) {
    return result(
      UnreachableCause.reachable,
      '$name answers now',
      'Datadash on $name accepted a connection just now. Try again. If it '
          'fails again, pair again with a fresh QR from $name.',
    );
  }
  final permission =
      states.contains(PortState.blockedLocally) ||
      (apple &&
          states.contains(PortState.noRoute) &&
          subnet != SubnetMatch.different);
  if (permission && apple) {
    return result(
      UnreachableCause.localNetworkPermission,
      'This ${local == 'ios' ? 'device' : 'Mac'} blocks Datadash from the local network',
      '${local == 'ios' ? 'iOS' : 'macOS'} stops apps from reaching nearby '
          'devices until you allow Local Network access.',
      [
        local == 'ios'
            ? 'Open Settings → Privacy & Security → Local Network and turn on Datadash.'
            : 'Open System Settings → Privacy & Security → Local Network and turn on Datadash, then quit and reopen Datadash.',
        if (vpns.isNotEmpty) 'Also check the VPN: ${vpns.join(', ')}.',
      ],
    );
  }
  if (states.contains(PortState.blockedLocally)) {
    return result(
      UnreachableCause.vpn,
      'This device blocks the connection',
      'The system refused to open a connection to $name. This usually means '
          'a VPN with “block connections without VPN” or a security app.',
      [
        'Pause the VPN or allow local network (LAN) access in its settings.',
        if (local == 'android') _privateDns,
      ],
    );
  }
  if (states.contains(PortState.refused)) {
    return result(
      UnreachableCause.appNotRunning,
      'Datadash is not receiving on $name',
      '$name is on the network but nothing is listening on Datadash’s port. '
          'Datadash is closed there, Receive is off, or it restarted on '
          'another port.',
      [
        'Open Datadash on $name and turn on Receive.',
        if (peerOs == 'android' || peerOs == null) _androidBattery,
        if (peerOs == 'ios') 'iPhone and iPad pause Datadash in the background. Keep it open on screen.',
        'Refresh the nearby list so this device learns the current port.',
      ],
    );
  }
  final answering =
      evidence.discoveryAnswered == true ||
      evidence.alive == true ||
      (evidence.listed && subnet != SubnetMatch.different);
  if (answering) {
    final (title, explanation, steps) = switch (peerOs) {
      'windows' => (
        'Windows Firewall is probably blocking Datadash',
        _windowsFix(name),
        <String>[
          'Fix adds an “allow” rule for Datadash on private networks, removes '
              'a block rule left by a cancelled Windows Security prompt, and '
              'can set the network to Private.',
          'Without Datadash: Windows Security → Firewall & network protection '
              '→ Allow an app through firewall → tick Datadash for Private.',
        ],
      ),
      'macos' => (
        'The Mac’s firewall is probably blocking Datadash',
        'The macOS firewall on $name drops incoming connections to Datadash.',
        <String>[_macFix(name)],
      ),
      'linux' => (
        'A firewall on $name is probably blocking Datadash',
        '$name answers on the network but drops connections to Datadash’s '
            'port ${evidence.port}.',
        <String>[
          'Allow TCP ${evidence.port} and UDP $_mdnsPort from your local '
              'network in ufw or firewalld, for example: sudo ufw allow '
              '${evidence.port}/tcp',
        ],
      ),
      'android' => (
        'Datadash on $name is not answering',
        '$name is on the network, but Datadash there does not answer. '
            'Android does not firewall apps, so Datadash was probably stopped '
            'in the background or a VPN app on $name drops local connections.',
        <String>[
          _androidBattery,
          'If $name uses a VPN, allow local network (LAN) access in the VPN '
              'app or pause it.',
        ],
      ),
      'ios' => (
        'Datadash on $name is paused',
        'iPhone and iPad pause Datadash in the background.',
        <String>['Open Datadash on $name and keep it on screen.'],
      ),
      _ => (
        'A firewall on $name is probably blocking Datadash',
        '$name answers on the network but not on Datadash’s port '
            '${evidence.port}, which is what a firewall does.',
        <String>[
          'If $name is a Windows PC: ${_windowsFix(name)}',
          'If it is a Mac: ${_macFix(name)}',
          'If it is an Android device: $_androidBattery',
        ],
      ),
    };
    return result(UnreachableCause.firewall, title, explanation, steps);
  }
  if (vpns.isNotEmpty) {
    return result(
      UnreachableCause.vpn,
      'A VPN on this device may be in the way',
      '${vpns.join(', ')} is on. Many VPNs send local traffic into the '
          'tunnel, so $name cannot be reached.',
      [
        'Pause the VPN, or turn on “Allow LAN” / “local network access” in '
            'the VPN app.',
        if (local == 'android') _privateDns,
      ],
    );
  }
  if (subnet == SubnetMatch.different) {
    return result(
      UnreachableCause.differentNetwork,
      '$name is on a different network',
      'The address saved for $name (${hosts.join(', ')}) is not on this '
          'device’s network. The two devices are probably on different Wi-Fi '
          'networks, or one is on mobile data.',
      [
        'Join the same Wi-Fi on both devices, then refresh the nearby list.',
        'If $name changed networks, pair again with its QR code.',
        if (local == 'android') _privateDns,
      ],
    );
  }
  if (evidence.nearbyCount == 0) {
    return result(
      UnreachableCause.isolation,
      'This network may keep devices apart',
      'Nothing on this network answers, not even discovery. Guest Wi-Fi and '
          'many public or office networks isolate devices from each other.',
      [
        'Use your main Wi-Fi instead of a guest network, or turn on a '
            'phone’s hotspot and join it from both devices.',
        'On your own router, turn off “AP isolation” or “client isolation”.',
        'Also check that $name is awake and Datadash is open on it.',
      ],
    );
  }
  return result(
    UnreachableCause.offline,
    '$name is not answering',
    '$name does not answer at all. It is probably asleep, off, or on '
        'another network.',
    [
      'Wake $name, open Datadash and turn on Receive.',
      if (peerOs == 'android') _androidBattery,
      if (peerOs == 'windows' || peerOs == null) _windowsFix(name),
    ],
  );
}

/// Probes [peer] and explains why it does not answer.
Future<UnreachableDiagnosis> diagnosePeerReachability({
  required Peer peer,
  List<Peer> endpoints = const [],
  String? peerPlatform,
  bool listed = false,
  int nearbyCount = 0,
  String? localPlatform,
  List<LocalInterface>? interfaces,
  PortProbe probe = probePort,
  DiscoveryProbe? discovery,
  Duration timeout = const Duration(seconds: 3),
}) async {
  final locals =
      interfaces ??
      [
        for (final adapter in await NetworkInterface.list(
          type: InternetAddressType.IPv4,
        ))
          for (final address in adapter.addresses)
            if (!address.isLoopback)
              LocalInterface(adapter.name, address.address),
      ];
  final targets = <(String, int)>{
    (peer.host, peer.port),
    for (final endpoint in endpoints) (endpoint.host, endpoint.port),
  }.take(4).toList();
  final query =
      discovery ??
      (String host, Duration wait) => queryDiscovery(host, wait, pin: peer.pin);
  final transferFuture = Future.wait([
    for (final (host, port) in targets) probe(host, port, timeout),
  ]);
  final discoveryFuture = query(peer.host, timeout);
  final transfer = await transferFuture;
  final answer = await discoveryFuture;
  return explainUnreachable(
    ReachabilityEvidence(
      peerName: peer.name,
      port: peer.port,
      localPlatform: localPlatform ?? Platform.operatingSystem,
      peerPlatform: peerPlatform ?? answer?.os,
      interfaces: locals,
      transfer: {
        for (var i = 0; i < targets.length; i++)
          targets.length == 1 || targets.every((t) => t.$2 == targets[0].$2)
                  ? targets[i].$1
                  : '${targets[i].$1}:${targets[i].$2}':
              transfer[i],
      },
      listed: listed,
      discoveryAnswered: answer != null,
      alive: transfer.any(
        (state) => state == PortState.open || state == PortState.refused,
      ),
      nearbyCount: nearbyCount,
    ),
  );
}
