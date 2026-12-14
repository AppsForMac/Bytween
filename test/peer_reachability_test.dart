import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bytween/core/models.dart';
import 'package:bytween/core/peer_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

const _wifi = [LocalInterface('en0', '192.168.1.20')];

ReachabilityEvidence _evidence({
  String local = 'macos',
  String? peer = 'windows',
  List<LocalInterface> interfaces = _wifi,
  Map<String, PortState> transfer = const {'192.168.1.30': PortState.timeout},
  bool listed = false,
  bool? discovery = false,
  bool? alive = false,
  int nearby = 1,
}) => ReachabilityEvidence(
  peerName: 'Office PC',
  port: 47437,
  localPlatform: local,
  peerPlatform: peer,
  interfaces: interfaces,
  transfer: transfer,
  listed: listed,
  discoveryAnswered: discovery,
  alive: alive,
  nearbyCount: nearby,
);

List<int> _name(List<String> labels) => [
  for (final label in labels) ...[label.length, ...utf8.encode(label)],
  0,
];

List<int> _record(List<int> name, int type, List<int> data) => [
  ...name,
  0, type, 0, 1, // type, class IN
  0, 0, 0, 120, // TTL
  data.length >> 8, data.length & 255,
  ...data,
];

List<int> _txt(Map<String, String> values) => [
  for (final MapEntry(:key, :value) in values.entries) ...[
    utf8.encode('$key=$value').length,
    ...utf8.encode('$key=$value'),
  ],
];

/// A DNS-SD response with one PTR answer and TXT records for two devices.
List<int> _response(int id) {
  final service = _name(['_bytween', '_tcp', 'local']);
  final instance = [3, ...utf8.encode('Box'), 0xc0, 12];
  return [
    id >> 8, id & 255, 0x84, 0, // response, authoritative
    0, 0, 0, 1, 0, 0, 0, 2,
    ..._record(service, 12, instance),
    ..._record([0xc0, 12], 16, _txt({'v': '3', 'pin': 'other', 'os': 'linux'})),
    ..._record([0xc0, 12], 16, _txt({'v': '3', 'pin': 'abc', 'os': 'windows'})),
  ];
}

void main() {
  group('classifyConnectError', () {
    SocketException error(int code, [String message = '']) =>
        SocketException('Connection failed', osError: OSError(message, code));

    test('error codes across platforms', () {
      for (final code in [61, 111, 10061]) {
        expect(classifyConnectError(error(code)), PortState.refused);
      }
      for (final code in [65, 113, 51, 101, 10065, 10051]) {
        expect(classifyConnectError(error(code)), PortState.noRoute);
      }
      for (final code in [60, 110, 10060]) {
        expect(classifyConnectError(error(code)), PortState.timeout);
      }
      for (final code in [1, 13, 10013]) {
        expect(classifyConnectError(error(code)), PortState.blockedLocally);
      }
      expect(classifyConnectError(TimeoutException('x')), PortState.timeout);
      expect(classifyConnectError(StateError('x')), PortState.error);
    });

    test('falls back to the message', () {
      expect(
        classifyConnectError(error(9999, 'Connection refused')),
        PortState.refused,
      );
      expect(
        classifyConnectError(error(9999, 'Network is unreachable')),
        PortState.noRoute,
      );
      expect(classifyConnectError(error(9999, 'odd')), PortState.error);
    });
  });

  group('discovery query', () {
    test('builds a PTR query for the Bytween service', () {
      final query = buildDiscoveryQuery(0x1234);
      expect(query.sublist(0, 6), [0x12, 0x34, 0, 0, 0, 1]);
      expect(query[12], '_bytween'.length);
      expect(utf8.decode(query.sublist(13, 13 + query[12])), '_bytween');
      expect(query.sublist(query.length - 4), [0, 12, 0, 1]);
    });

    test('reads TXT records of the requested device', () {
      final answer = parseDiscoveryResponse(_response(7), id: 7, pin: 'abc')!;
      expect(answer.pin, 'abc');
      expect(answer.os, 'windows');
      expect(parseDiscoveryResponse(_response(7), id: 7)!.os, 'linux');
    });

    test('other answers still prove the device is there', () {
      final answer = parseDiscoveryResponse(_response(7), id: 7, pin: 'zzz')!;
      expect(answer.os, isNull);
    });

    test('ignores queries, wrong ids and junk', () {
      expect(parseDiscoveryResponse(buildDiscoveryQuery(7), id: 7), isNull);
      expect(parseDiscoveryResponse(_response(7), id: 8), isNull);
      expect(parseDiscoveryResponse([1, 2, 3]), isNull);
      final truncated = _response(7).sublist(0, 40);
      expect(parseDiscoveryResponse(truncated, id: 7), isNotNull);
    });
  });

  test('VPN interface names', () {
    for (final name in [
      'utun3',
      'tun0',
      'wg0',
      'ppp0',
      'ipsec0',
      'Tailscale',
      'NordLynx',
      'ProtonVPN',
      'Cisco AnyConnect Secure Mobility Client',
      'OpenVPN TAP-Windows6',
      'Mullvad',
    ]) {
      expect(isVpnInterface(name), isTrue, reason: name);
    }
    for (final name in ['en0', 'wlan0', 'Wi-Fi', 'Ethernet', 'eth0', 'WLAN']) {
      expect(isVpnInterface(name), isFalse, reason: name);
    }
  });

  test('subnet match', () {
    expect(subnetMatch('192.168.1.9', ['192.168.1.20']), SubnetMatch.same);
    expect(subnetMatch('10.0.5.9', ['10.0.4.2']), SubnetMatch.nearby);
    expect(subnetMatch('192.168.2.9', ['192.168.1.2']), SubnetMatch.different);
    expect(subnetMatch('172.20.1.1', ['192.168.1.2']), SubnetMatch.different);
    expect(subnetMatch('fe80::1', ['192.168.1.2']), SubnetMatch.different);
  });

  group('explainUnreachable', () {
    test('Windows firewall: device answers discovery, port times out', () {
      final result = explainUnreachable(_evidence(discovery: true));
      expect(result.cause, UnreachableCause.firewall);
      expect(
        result.explanation,
        'Windows Firewall on Office PC is probably blocking Bytween. On that '
        'PC open Bytween → Settings → Network check → Fix.',
      );
      expect(
        result.facts.map((fact) => fact.label),
        contains('Bytween port 47437 on 192.168.1.30: no answer'),
      );
    });

    test('firewall when other ports answer or the device is listed', () {
      expect(
        explainUnreachable(_evidence(alive: true)).cause,
        UnreachableCause.firewall,
      );
      expect(
        explainUnreachable(_evidence(listed: true)).cause,
        UnreachableCause.firewall,
      );
    });

    test('firewall text per platform', () {
      final mac = explainUnreachable(_evidence(peer: 'macos', alive: true));
      expect(
        '${mac.explanation} ${mac.steps.join(' ')}',
        contains('Block all incoming'),
      );
      final android = explainUnreachable(
        _evidence(peer: 'android', alive: true),
      );
      expect(android.steps.join(' '), contains('Unrestricted'));
      final unknown = explainUnreachable(_evidence(peer: null, alive: true));
      expect(unknown.steps.join(' '), contains('Network check'));
    });

    test('refused: Bytween is not running there', () {
      final result = explainUnreachable(
        _evidence(
          peer: 'android',
          transfer: {'192.168.1.30': PortState.refused},
        ),
      );
      expect(result.cause, UnreachableCause.appNotRunning);
      expect(result.steps.join(' '), contains('Unrestricted'));
    });

    test('Mac without Local Network permission', () {
      final result = explainUnreachable(
        _evidence(transfer: {'192.168.1.30': PortState.noRoute}),
      );
      expect(result.cause, UnreachableCause.localNetworkPermission);
      expect(result.steps.join(' '), contains('Local Network'));
    });

    test('VPN on this device', () {
      final result = explainUnreachable(
        _evidence(
          local: 'android',
          interfaces: const [
            LocalInterface('wlan0', '192.168.1.20'),
            LocalInterface('tun0', '10.8.0.2'),
          ],
        ),
      );
      expect(result.cause, UnreachableCause.vpn);
      expect(result.steps.join(' '), contains('Private DNS does not matter'));
      final blocked = explainUnreachable(
        _evidence(
          local: 'android',
          transfer: {'192.168.1.30': PortState.blockedLocally},
        ),
      );
      expect(blocked.cause, UnreachableCause.vpn);
    });

    test('different network', () {
      final result = explainUnreachable(
        _evidence(transfer: {'10.1.2.3': PortState.timeout}),
      );
      expect(result.cause, UnreachableCause.differentNetwork);
    });

    test('guest Wi-Fi isolation when nothing else is found', () {
      final result = explainUnreachable(_evidence(nearby: 0));
      expect(result.cause, UnreachableCause.isolation);
      expect(result.explanation, contains('Guest Wi-Fi'));
    });

    test('offline otherwise', () {
      expect(
        explainUnreachable(_evidence(nearby: 3)).cause,
        UnreachableCause.offline,
      );
    });

    test('no network and reachable', () {
      expect(
        explainUnreachable(_evidence(interfaces: const [])).cause,
        UnreachableCause.noLocalNetwork,
      );
      expect(
        explainUnreachable(
          _evidence(transfer: {'192.168.1.30': PortState.open}),
        ).cause,
        UnreachableCause.reachable,
      );
    });
  });

  group('diagnosePeerReachability', () {
    const peer = Peer('Office PC', '192.168.1.30', 47437, 'abc');

    test(
      'limits checks to advertised transfer endpoints and discovery',
      () async {
        final probed = <String>[];
        final result = await diagnosePeerReachability(
          peer: peer,
          endpoints: const [Peer('Office PC', '10.0.0.30', 47437, 'abc')],
          localPlatform: 'linux',
          interfaces: _wifi,
          listed: true,
          nearbyCount: 2,
          probe: (host, port, timeout) async {
            probed.add('$host:$port');
            return port == 445 ? PortState.open : PortState.timeout;
          },
          discovery: (host, timeout) async =>
              const DiscoveryAnswer(os: 'windows', pin: 'abc'),
        );
        expect(probed, containsAll(['192.168.1.30:47437', '10.0.0.30:47437']));
        expect(probed, hasLength(2));
        expect(result.cause, UnreachableCause.firewall);
        expect(result.explanation, contains('Windows Firewall on Office PC'));
      },
    );

    test('silent device on guest Wi-Fi', () async {
      final result = await diagnosePeerReachability(
        peer: peer,
        localPlatform: 'android',
        interfaces: _wifi,
        probe: (_, _, _) async => PortState.timeout,
        discovery: (_, _) async => null,
      );
      expect(result.cause, UnreachableCause.isolation);
    });

    test('real sockets: closed local port is refused', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      expect(
        await probePort('127.0.0.1', port, const Duration(seconds: 2)),
        PortState.refused,
      );
    });
  });
}
