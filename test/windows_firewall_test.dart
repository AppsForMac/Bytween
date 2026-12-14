import 'dart:convert';
import 'dart:io';

import 'package:fileflow/core/receiver.dart' show TransferException;
import 'package:fileflow/core/windows_firewall.dart';
import 'package:flutter_test/flutter_test.dart';

const _exe = r'C:\Program Files\Datadash\datadash_open.exe';

/// Builds status-script output like Windows PowerShell 5.1 prints it.
String _status({
  List<Map<String, Object?>> filters = const [],
  List<Map<String, Object?>> rules = const [],
  List<Map<String, Object?>> ports = const [],
  List<Map<String, Object?>>? firewall,
  List<Map<String, Object?>>? networks,
  Object? listeners = const [],
  String? netsh,
  List<String> errors = const [],
}) => jsonEncode({
  'executable': _exe,
  'filters': filters,
  'rules': rules,
  'ports': ports,
  'firewall':
      firewall ??
      [
        for (final name in ['Domain', 'Private', 'Public'])
          {
            'Name': name,
            'Enabled': 'True',
            'DefaultInboundAction': 'NotConfigured',
            'AllowInboundRules': 'NotConfigured',
            'AllowLocalFirewallRules': 'NotConfigured',
          },
      ],
  'networks':
      networks ??
      [
        {
          'Name': 'Home',
          'InterfaceAlias': 'Wi-Fi',
          'InterfaceIndex': 12,
          'NetworkCategory': 'Private',
        },
      ],
  'listeners': listeners,
  'netsh': netsh,
  'errors': errors,
});

Map<String, Object?> _filter(String id, String program) => {
  'InstanceID': id,
  'Program': program,
};

Map<String, Object?> _rule(
  String id, {
  Object enabled = 'True',
  Object action = 'Allow',
  Object direction = 'Inbound',
  Object profile = 'Domain, Private',
  String source = 'Local',
  String? display,
}) => {
  'Name': id,
  'InstanceID': id,
  'DisplayName': display ?? id,
  'Enabled': enabled,
  'Action': action,
  'Direction': direction,
  'Profile': profile,
  'PolicyStoreSourceType': source,
};

Map<String, Object?> _port(String id, String protocol, [String port = 'Any']) =>
    {'InstanceID': id, 'Protocol': protocol, 'LocalPort': port};

WindowsNetworkReport _allowed({String category = 'Private'}) =>
    WindowsNetworkReport.parse(
      _status(
        filters: [_filter('a', _exe), _filter('b', _exe)],
        rules: [_rule('a'), _rule('b')],
        ports: [_port('a', 'TCP'), _port('b', 'UDP', '5353')],
        networks: [
          {
            'Name': 'Home',
            'InterfaceAlias': 'Wi-Fi',
            'InterfaceIndex': 12,
            'NetworkCategory': category,
          },
        ],
      ),
    );

ProcessResult _result(int exitCode, [String stdout = '']) =>
    ProcessResult(1, exitCode, stdout, '');

String _decodePowerShell(String encoded) {
  final bytes = base64.decode(encoded);
  return String.fromCharCodes([
    for (var i = 0; i < bytes.length; i += 2) bytes[i] | bytes[i + 1] << 8,
  ]);
}

/// Checks that braces, brackets and parentheses balance outside strings and
/// comments, and that every string is closed. Catches most edits that would
/// stop PowerShell from parsing the script.
void _expectBalancedPowerShell(String script) {
  final stack = <String>[];
  const pairs = {')': '(', ']': '[', '}': '{'};
  String? quote;
  for (var i = 0; i < script.length; i++) {
    final c = script[i];
    if (quote != null) {
      if (quote == '"' && c == '`') {
        i++;
      } else if (c == quote) {
        if (i + 1 < script.length && script[i + 1] == quote) {
          i++;
        } else {
          quote = null;
        }
      }
      continue;
    }
    if (c == '#') {
      while (i < script.length && script[i] != '\n') {
        i++;
      }
    } else if (c == "'" || c == '"') {
      quote = c;
    } else if ('([{'.contains(c)) {
      stack.add(c);
    } else if (pairs.containsKey(c)) {
      expect(stack, isNotEmpty, reason: 'Unopened $c at $i');
      expect(stack.removeLast(), pairs[c], reason: 'Mismatched $c at $i');
    }
  }
  expect(quote, isNull, reason: 'Unclosed string');
  expect(stack, isEmpty, reason: 'Unclosed ${stack.join()}');
}

const _netshEnglish = '''
\r
Rule Name:                            Datadash Open (TCP-In)\r
----------------------------------------------------------------------\r
Enabled:                              Yes\r
Direction:                            In\r
Profiles:                             Domain,Private\r
Grouping:                             Datadash\r
LocalIP:                              Any\r
RemoteIP:                             Any\r
Protocol:                             TCP\r
LocalPort:                            Any\r
RemotePort:                           Any\r
Edge traversal:                       No\r
Program:                              C:\\Program Files\\Datadash\\datadash_open.exe\r
InterfaceTypes:                       Any\r
Security:                             NotRequired\r
Rule source:                          Local Setting\r
Action:                               Allow\r
\r
Rule Name:                            datadash_open.exe\r
----------------------------------------------------------------------\r
Enabled:                              Yes\r
Direction:                            In\r
Profiles:                             Public\r
Grouping:                             \r
Protocol:                             TCP\r
LocalPort:                            Any\r
Program:                              C:\\Program Files\\Datadash\\datadash_open.exe\r
Rule source:                          Local Setting\r
Action:                               Block\r
\r
Rule Name:                            Remote Desktop\r
----------------------------------------------------------------------\r
Enabled:                              No\r
Direction:                            In\r
Profiles:                             Domain,Private,Public\r
Protocol:                             TCP\r
LocalPort:                            3389\r
Action:                               Allow\r
Ok.\r
''';

const _netshGerman = '''
Regelname:                            Datadash Open (TCP-In)
----------------------------------------------------------------------
Aktiviert:                            Ja
Richtung:                             Ein
Profile:                              Domäne,Privat
Gruppierung:                          Datadash
Protokoll:                            TCP
Lokaler Port:                         Beliebig
Programm:                             %ProgramFiles%\\Datadash\\datadash_open.exe
Regelquelle:                          Lokale Einstellung
Aktion:                               Zulassen
Regelname:                            TCP Query User{6A8F}C:\\Users\\Ana\\AppData\\Local\\Programs\\Relluvio\\datadash_open.exe
----------------------------------------------------------------------
Aktiviert:                            Ja
Richtung:                             Ein
Profile:                              Öffentlich
Protokoll:                            TCP
Programm:                             C:\\Users\\Ana\\AppData\\Local\\Programs\\Relluvio\\datadash_open.exe
Aktion:                               Blockieren
''';

// Labels Datadash does not know: it falls back to value shapes.
const _netshUnknownLanguage = '''
Kural Adı:                            Datadash
Etkin:                                Yes
Program:                              C:\\Program Files\\Datadash\\datadash_open.exe
Eylem:                                Block
''';

const _netshJapanese = '''
規則名：                              Datadash Open (TCP-In)
----------------------------------------------------------------------
有効：                                はい
方向：                                入力
プロファイル：                        ドメイン,プライベート
プロトコル：                          TCP
プログラム：                          C:\\Program Files\\Datadash\\datadash_open.exe
操作：                                許可
''';

void main() {
  group('normalizeWindowsPath', () {
    test('compares spellings of one path', () {
      final env = {'ProgramFiles': r'C:\Program Files'};
      final expected = r'c:\program files\datadash\datadash_open.exe';
      for (final path in [
        _exe,
        '"$_exe"',
        r'%programfiles%\Datadash\datadash_open.exe',
        r'C:/Program Files/Datadash/datadash_open.exe',
        r'\\?\C:\Program Files\Datadash\datadash_open.exe',
        r'C:\Program Files\\Datadash\datadash_open.exe',
      ]) {
        expect(normalizeWindowsPath(path, env), expected, reason: path);
      }
    });

    test('keeps UNC paths and unknown variables', () {
      expect(
        normalizeWindowsPath(r'\\server\share\datadash_open.exe'),
        r'\\server\share\datadash_open.exe',
      );
      expect(normalizeWindowsPath(r'%NOPE%\a.exe'), r'%nope%\a.exe');
    });

    test('long UNC form matches the short one', () {
      for (final path in [
        r'\\?\UNC\Server\Share\datadash_open.exe',
        r'\\?\unc\server\share\datadash_open.exe',
        r'\??\UNC\server\share\datadash_open.exe',
      ]) {
        expect(
          normalizeWindowsPath(path),
          r'\\server\share\datadash_open.exe',
          reason: path,
        );
      }
    });
  });

  group('WindowsNetworkReport.parse', () {
    test('rule present and enabled on a private network', () {
      final report = _allowed();
      expect(report.rules, hasLength(2));
      expect(report.allowRules, hasLength(1));
      expect(report.allowRules.single.protocol, 'TCP');
      expect(report.reach(FirewallProfile.private), WindowsReach.allowed);
      expect(report.reach(FirewallProfile.public), WindowsReach.noAllowRule);
      expect(report.reachable, isTrue);
      expect(report.fixes, isEmpty);
      expect(report.needsAttention, isFalse);
    });

    test('Windows PowerShell 5.1 numbers, BOM and warning text', () {
      final json = _status(
        filters: [_filter('a', _exe)],
        rules: [_rule('a', enabled: 1, action: 2, direction: 1, profile: 2)],
        firewall: [
          {
            'Name': 'Private',
            'Enabled': 1,
            'DefaultInboundAction': 0,
            'AllowInboundRules': 2,
            'AllowLocalFirewallRules': 2,
          },
        ],
        networks: [
          {
            'Name': 'Home',
            'InterfaceAlias': 'Ethernet',
            'InterfaceIndex': '7',
            'NetworkCategory': 1,
          },
        ],
      );
      final report = WindowsNetworkReport.parse(
        '\ufeffWARNING: module loaded slowly\r\n$json\r\n',
      );
      final rule = report.rules.single;
      expect(rule.enabled, isTrue);
      expect(rule.action, FirewallAction.allow);
      expect(rule.inbound, isTrue);
      expect(rule.profiles, {FirewallProfile.private});
      expect(rule.protocol, 'Any');
      expect(report.networks.single.category, FirewallProfile.private);
      expect(report.networks.single.interfaceIndex, 7);
      expect(report.firewall[FirewallProfile.private]!.enabled, isTrue);
      expect(
        report.firewall[FirewallProfile.private]!.allowInboundRules,
        isNull,
      );
      expect(report.reach(FirewallProfile.private), WindowsReach.allowed);
    });

    test('single objects instead of arrays', () {
      final data = jsonDecode(_status()) as Map<String, dynamic>;
      data['filters'] = _filter('a', _exe);
      data['rules'] = _rule('a');
      data['networks'] = (data['networks'] as List).single;
      data['listeners'] = {'LocalAddress': '0.0.0.0', 'LocalPort': 47437};
      final report = WindowsNetworkReport.parse(jsonEncode(data));
      expect(report.rules, hasLength(1));
      expect(report.networks, hasLength(1));
      expect(report.listeners!.single.port, 47437);
      expect(report.listeningOnNetwork, isTrue);
    });

    test('no rule: offers allow, keeps Public closed', () {
      final report = WindowsNetworkReport.parse(_status());
      expect(report.reach(FirewallProfile.private), WindowsReach.noAllowRule);
      expect(report.fixes, {WindowsFix.allowApp});
      expect(report.needsAttention, isTrue);
    });

    test('Cancel on the Defender prompt leaves a block rule', () {
      final report = WindowsNetworkReport.parse(
        _status(
          filters: [_filter('a', _exe), _filter('q', _exe)],
          rules: [
            _rule('a'),
            _rule(
              'q',
              action: 'Block',
              profile: 'Private',
              display: 'datadash_open.exe',
            ),
          ],
          ports: [_port('a', 'TCP'), _port('q', 'TCP')],
        ),
      );
      expect(report.blockRules, hasLength(1));
      expect(report.reach(FirewallProfile.private), WindowsReach.blockRule);
      expect(report.reach(FirewallProfile.domain), WindowsReach.allowed);
      expect(report.fixes, {WindowsFix.removeBlockRules});
      expect(report.needsAttention, isTrue);
    });

    test('disabled and UDP-only block rules do not block TCP', () {
      final report = WindowsNetworkReport.parse(
        _status(
          filters: [_filter('a', _exe), _filter('b', _exe), _filter('c', _exe)],
          rules: [
            _rule('a'),
            _rule('b', action: 'Block', enabled: 'False'),
            _rule('c', action: 'Block'),
          ],
          ports: [_port('a', 'TCP'), _port('c', 'UDP')],
        ),
      );
      expect(report.blockRules, isEmpty);
      expect(report.reachable, isTrue);
    });

    test('group policy block rule cannot be removed', () {
      final report = WindowsNetworkReport.parse(
        _status(
          filters: [_filter('g', _exe)],
          rules: [_rule('g', action: 'Block', source: 'GroupPolicy')],
        ),
      );
      expect(
        report.reach(FirewallProfile.private),
        WindowsReach.managedBlockRule,
      );
      expect(report.fixes.contains(WindowsFix.removeBlockRules), isFalse);
    });

    test('MDM rules from PowerShell 5.1 numbers are managed', () {
      final report = WindowsNetworkReport.parse(
        _status(
          filters: [_filter('m', _exe), _filter('h', _exe)],
          rules: [
            _rule('m', action: 4, source: '6'),
            _rule('h', action: 4, source: '5'),
          ],
          ports: [_port('m', 'TCP'), _port('h', 'TCP')],
        ),
      );
      expect(report.rules.firstWhere((r) => r.name == 'm').managed, isTrue);
      // 5 is Hardcoded, not MDM.
      expect(report.rules.firstWhere((r) => r.name == 'h').managed, isFalse);
    });

    test('rule is turned off', () {
      final report = WindowsNetworkReport.parse(
        _status(
          filters: [_filter('a', _exe)],
          rules: [_rule('a', enabled: 'False')],
        ),
      );
      expect(report.reach(FirewallProfile.private), WindowsReach.ruleDisabled);
      expect(report.fixes, {WindowsFix.allowApp});
    });

    test('Public network offers Set to Private', () {
      final report = _allowed(category: 'Public');
      expect(report.reach(FirewallProfile.public), WindowsReach.noAllowRule);
      expect(report.publicNetworks.single.name, 'Home');
      expect(report.fixes, {WindowsFix.makePrivate});
      expect(report.reachable, isFalse);
    });

    test('Block all incoming and policy that ignores local rules', () {
      final blockAll = WindowsNetworkReport.parse(
        _status(
          filters: [_filter('a', _exe)],
          rules: [_rule('a')],
          firewall: [
            {
              'Name': 'Private',
              'Enabled': 'True',
              'AllowInboundRules': 'False',
            },
          ],
        ),
      );
      expect(
        blockAll.reach(FirewallProfile.private),
        WindowsReach.blockAllInbound,
      );
      expect(blockAll.fixes, isEmpty);
      expect(blockAll.needsAttention, isTrue);

      final ignored = WindowsNetworkReport.parse(
        _status(
          filters: [_filter('a', _exe)],
          rules: [_rule('a')],
          firewall: [
            {
              'Name': 'Private',
              'Enabled': 'True',
              'AllowLocalFirewallRules': 'False',
            },
          ],
        ),
      );
      expect(
        ignored.reach(FirewallProfile.private),
        WindowsReach.localRulesIgnored,
      );
    });

    test('firewall off is reachable', () {
      final report = WindowsNetworkReport.parse(
        _status(
          firewall: [
            {'Name': 'Private', 'Enabled': 'False'},
          ],
        ),
      );
      expect(report.reach(FirewallProfile.private), WindowsReach.firewallOff);
      expect(report.reachable, isTrue);
    });

    test('rules for an older copy do not count for this one', () {
      const old = r'%LOCALAPPDATA%\Programs\Relluvio\datadash_open.exe';
      final report = WindowsNetworkReport.parse(
        _status(filters: [_filter('o', old)], rules: [_rule('o')]),
        environment: {'LOCALAPPDATA': r'C:\Users\Ana\AppData\Local'},
      );
      expect(report.rules, isEmpty);
      expect(report.otherCopies, hasLength(1));
      expect(report.fixes, {WindowsFix.allowApp});
    });

    test('listeners: loopback only, unreadable', () {
      final local = WindowsNetworkReport.parse(
        _status(
          listeners: [
            {'LocalAddress': '127.0.0.1', 'LocalPort': 47437},
          ],
        ),
      );
      expect(local.listeningOnNetwork, isFalse);
      final unknown = WindowsNetworkReport.parse(
        _status(errors: ['listeners: Access denied']),
      );
      expect(unknown.listeners, isNull);
      expect(unknown.listeningOnNetwork, isNull);
    });

    test('rules unreadable without netsh', () {
      final report = WindowsNetworkReport.parse(
        _status(errors: ['rules: Access is denied']),
      );
      expect(report.rulesRead, isFalse);
      expect(report.fixes, {WindowsFix.allowApp});
    });

    test('netsh fallback', () {
      final report = WindowsNetworkReport.parse(
        _status(errors: ['rules: CIM failed'], netsh: _netshEnglish),
      );
      expect(report.source, 'netsh');
      expect(report.rules, hasLength(2));
      expect(report.reach(FirewallProfile.private), WindowsReach.allowed);
      expect(report.reach(FirewallProfile.public), WindowsReach.blockRule);
    });

    test('rejects output without JSON', () {
      expect(
        () => WindowsNetworkReport.parse('Access is denied.'),
        throwsFormatException,
      );
    });

    test('signature changes when the exe moves', () {
      final a = WindowsNetworkReport.parse(_status());
      final moved = jsonDecode(_status()) as Map<String, dynamic>;
      moved['executable'] = r'D:\Apps\Datadash\datadash_open.exe';
      final b = WindowsNetworkReport.parse(jsonEncode(moved));
      expect(a.signature, isNot(b.signature));
      expect(a.signature, WindowsNetworkReport.parse(_status()).signature);
    });
  });

  group('parseConnectionProfiles and parseFirewallProfiles', () {
    test('names, numbers and domain networks', () {
      final networks = parseConnectionProfiles([
        {
          'Name': '',
          'InterfaceAlias': 'Ethernet 2',
          'InterfaceIndex': 4,
          'NetworkCategory': 0,
        },
        {
          'Name': 'corp.example',
          'InterfaceAlias': 'Ethernet',
          'InterfaceIndex': 5,
          'NetworkCategory': 'DomainAuthenticated',
        },
        {
          'Name': 'Café Wi-Fi 2',
          'InterfaceAlias': 'WLAN',
          'InterfaceIndex': 9,
          'NetworkCategory': 'Public',
        },
      ]);
      expect(networks[0].name, 'Unidentified network');
      expect(networks[0].isPublic, isTrue);
      expect(networks[1].isDomain, isTrue);
      expect(networks[2].name, 'Café Wi-Fi 2');
    });

    test('profile states', () {
      final profiles = parseFirewallProfiles([
        {
          'Name': 'Public',
          'Enabled': 'True',
          'DefaultInboundAction': 'Block',
          'AllowInboundRules': 'True',
          'AllowLocalFirewallRules': 'False',
        },
        {'Name': 4, 'Enabled': 0},
        {'Name': 'Unknown'},
      ]);
      expect(profiles.keys, [FirewallProfile.public]);
      expect(profiles[FirewallProfile.public]!.enabled, isFalse);
    });
  });

  group('parseNetshRules', () {
    test('English with CRLF and trailing Ok.', () {
      final rules = parseNetshRules(_netshEnglish);
      expect(rules, hasLength(2), reason: 'Remote Desktop has no program');
      expect(rules[0].displayName, 'Datadash Open (TCP-In)');
      expect(rules[0].enabled, isTrue);
      expect(rules[0].profiles, {
        FirewallProfile.domain,
        FirewallProfile.private,
      });
      expect(rules[0].action, FirewallAction.allow);
      expect(rules[1].action, FirewallAction.block);
      expect(rules[1].profiles, {FirewallProfile.public});
    });

    test('German without blank lines between rules', () {
      final rules = parseNetshRules(_netshGerman);
      expect(rules, hasLength(2));
      expect(rules[0].enabled, isTrue);
      expect(rules[0].profiles, {
        FirewallProfile.domain,
        FirewallProfile.private,
      });
      expect(rules[0].localPort, 'Any');
      expect(rules[0].action, FirewallAction.allow);
      expect(
        normalizeWindowsPath(rules[0].program, {
          'ProgramFiles': r'C:\Program Files',
        }),
        normalizeWindowsPath(_exe),
      );
      expect(rules[1].action, FirewallAction.block);
      expect(rules[1].profiles, {FirewallProfile.public});
      expect(rules[1].name, contains('Query User'));
    });

    test('Japanese full-width colons', () {
      final rule = parseNetshRules(_netshJapanese).single;
      expect(rule.enabled, isTrue);
      expect(rule.action, FirewallAction.allow);
      expect(rule.protocol, 'TCP');
      expect(rule.profiles, {FirewallProfile.domain, FirewallProfile.private});
    });

    test('unknown language falls back to value shapes', () {
      final rule = parseNetshRules(_netshUnknownLanguage).single;
      expect(rule.program, _exe);
      expect(rule.enabled, isTrue);
      expect(rule.action, FirewallAction.block);
      expect(rule.profiles, isEmpty, reason: 'unknown profiles mean any');
    });

    test('empty output', () {
      expect(parseNetshRules(''), isEmpty);
      expect(
        parseNetshRules('No rules match the specified criteria.'),
        isEmpty,
      );
    });
  });

  group('WindowsFirewall with a fake runner', () {
    test('check runs the status script and parses it', () async {
      final calls = <(String, List<String>)>[];
      final firewall = WindowsFirewall(
        executable: _exe,
        processId: 42,
        systemRoot: r'C:\Windows',
        environment: const {},
        run: (executable, arguments, {environment}) async {
          calls.add((executable, arguments));
          return _result(
            0,
            _status(filters: [_filter('a', _exe)], rules: [_rule('a')]),
          );
        },
      );
      final report = await firewall.check();
      expect(report.rules, hasLength(1));
      final (executable, arguments) = calls.single;
      expect(executable, endsWith(r'\powershell.exe'));
      expect(arguments, contains('-EncodedCommand'));
      final script = _decodePowerShell(arguments.last);
      expect(script, contains('Get-NetFirewallApplicationFilter'));
      expect(script, isNot(contains('__SETTINGS__')));
      final settings = RegExp(r"FromBase64String\('([^']+)'\)")
          .firstMatch(script)![1]!;
      final decoded = jsonDecode(utf8.decode(base64.decode(settings))) as Map;
      expect(decoded['executable'], _exe);
      expect(decoded['processId'], 42);
    });

    test('check reports unreadable output plainly', () async {
      final firewall = WindowsFirewall(
        executable: _exe,
        systemRoot: r'C:\Windows',
        run: (_, _, {environment}) async => _result(1, 'Access denied'),
      );
      await expectLater(firewall.check(), throwsA(isA<TransferException>()));
    });

    test('apply elevates with the fix script in the environment', () async {
      Map<String, String>? passed;
      final firewall = WindowsFirewall(
        executable: _exe,
        systemRoot: r'C:\Windows',
        environment: const {},
        run: (_, arguments, {environment}) async {
          passed = environment;
          final launcher = _decodePowerShell(arguments.last);
          expect(launcher, contains('-Verb RunAs'));
          return _result(0);
        },
      );
      await firewall.apply(
        WindowsFix.makePrivate,
        network: const WindowsNetwork(
          name: 'Home',
          interfaceAlias: 'Wi-Fi',
          interfaceIndex: 12,
          category: FirewallProfile.public,
        ),
      );
      final script = _decodePowerShell(passed!['FILEFLOW_ELEVATED_COMMAND']!);
      expect(script, contains('Set-NetConnectionProfile'));
      final settings = RegExp(r"FromBase64String\('([^']+)'\)")
          .firstMatch(script)![1]!;
      expect(
        (jsonDecode(utf8.decode(base64.decode(settings)))
            as Map)['interfaceIndex'],
        12,
      );
    });

    test('apply explains cancelled prompts and policy', () async {
      for (final (code, text) in [
        (9, 'cancelled'),
        (3, 'organization'),
        (6, 'another security app'),
      ]) {
        final firewall = WindowsFirewall(
          executable: _exe,
          systemRoot: r'C:\Windows',
          run: (_, _, {environment}) async => _result(code),
        );
        await expectLater(
          firewall.apply(WindowsFix.allowApp),
          throwsA(
            isA<TransferException>().having(
              (error) => error.message,
              'message',
              contains(text),
            ),
          ),
        );
      }
    });

    test('Set to Private needs a network', () {
      final firewall = WindowsFirewall(executable: _exe, systemRoot: 'C:');
      expect(() => firewall.apply(WindowsFix.makePrivate), throwsArgumentError);
    });

    test('fixFailure covers every exit code', () {
      expect(fixFailure(WindowsFix.allowApp, 0), isNull);
      for (final fix in WindowsFix.values) {
        for (var code = 2; code <= 11; code++) {
          expect(fixFailure(fix, code), isNotEmpty);
        }
      }
    });
  });

  group('PowerShell scripts', () {
    final firewall = WindowsFirewall(
      executable: r"C:\Users\O'Neil\Datadash\datadash_open.exe",
      environment: const {},
    );
    const network = WindowsNetwork(
      name: 'Home',
      interfaceAlias: 'Wi-Fi',
      interfaceIndex: 3,
      category: FirewallProfile.public,
    );
    final scripts = {
      'status': firewall.statusScript(),
      for (final fix in WindowsFix.values)
        fix.name: firewall.fixScript(fix, network: network),
    };

    test('balance and fit on a command line', () {
      for (final MapEntry(:key, :value) in scripts.entries) {
        expect(value, isNot(contains('__SETTINGS__')), reason: key);
        _expectBalancedPowerShell(value);
        // CreateProcess limits a command line to 32767 characters.
        expect(encodePowerShell(value).length, lessThan(30000), reason: key);
      }
    });

    test('paths travel as base64 so quotes cannot break scripts', () {
      for (final script in scripts.values) {
        expect(script, isNot(contains("O'Neil")));
      }
    });

    test('allow rules: private and domain only, UDP 5353', () {
      final script = scripts['allowApp']!;
      expect(script, contains("Profile = @('Domain', 'Private')"));
      expect(script, isNot(contains('Public')));
      expect(script, contains("LocalPort = '5353'"));
      expect(script, contains('New-NetFirewallRule'));
    });

    test('remove block only touches Block rules for this exe', () {
      final script = scripts['removeBlockRules']!;
      expect(script, contains("-eq 'Block'"));
      expect(script, contains(r'-eq $target'));
    });

    test('scripts normalize long-path prefixes like Dart does', () {
      for (final script in scripts.values) {
        expect(script, contains(r"-replace '^\\[\\?]\?\\UNC\\', '\\'"));
        expect(script, contains(r"-replace '\\{2,}', '\'"));
      }
    });

    test('encodePowerShell is UTF-16LE base64', () {
      const text = 'Write-Output "Datadash → ✓"';
      expect(_decodePowerShell(encodePowerShell(text)), text);
    });
  });

  group('NSIS installer script', () {
    final nsi = File('tool/fileflow-windows.nsi').readAsStringSync();
    final lines = const LineSplitter()
        .convert(nsi)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty && !line.startsWith(';'))
        .toList();

    int count(RegExp pattern) => lines.where(pattern.hasMatch).length;

    test('blocks balance', () {
      for (final (open, close) in [
        (r'^Section\b', r'^SectionEnd\b'),
        (r'^Function\b', r'^FunctionEnd\b'),
        (r'^!macro\b', r'^!macroend\b'),
        (r'^!ifdef\b', r'^!endif\b'),
      ]) {
        expect(count(RegExp(open)), count(RegExp(close)), reason: open);
      }
    });

    test('quotes balance on every line', () {
      for (final line in lines) {
        // Outer single quotes may wrap double quotes (nsExec, ExecWait).
        final outer = line.contains("'")
            ? line.split("'").length.isOdd
            : line.split('"').length.isOdd;
        expect(outer, isTrue, reason: line);
      }
    });

    test('elevated per-machine install with firewall rules', () {
      expect(nsi, contains('RequestExecutionLevel admin'));
      expect(nsi, contains(r'InstallDir "$PROGRAMFILES64\Datadash Open"'));
      expect(nsi, contains('profile=private,domain protocol=TCP'));
      expect(nsi, contains('protocol=UDP localport=5353'));
      expect(
        nsi,
        contains('Section /o "Allow nearby app transfers on Public Wi-Fi'),
      );
      final public = nsi
          .split('\n')
          .where((line) => line.contains('profile=public'))
          .toList();
      expect(public, hasLength(2));
      expect(public, everyElement(contains('remoteip=localsubnet')));
      expect(public.first, contains('protocol=TCP localport=47437 '));
      expect(public.last, contains('protocol=UDP localport=5353,47438 '));
      expect(nsi, contains('"$firewallRuleTcp"'));
      expect(nsi, contains('"$firewallRuleUdp"'));
    });

    test('finish page starts the app without administrator rights', () {
      expect(nsi, isNot(matches(RegExp(r'MUI_FINISHPAGE_RUN\s+"'))));
      expect(nsi, contains('!define MUI_FINISHPAGE_RUN_FUNCTION LaunchAsUser'));
      final launch = nsi.substring(nsi.indexOf('Function LaunchAsUser'));
      expect(launch, contains(r'$WINDIR\explorer.exe'));
    });

    test(
      'setup and uninstall use the 64-bit registry and wait for the app',
      () {
        for (final name in ['Function .onInit', 'Function un.onInit']) {
          final body = nsi.substring(
            nsi.indexOf(name),
            nsi.indexOf('FunctionEnd', nsi.indexOf(name)),
          );
          expect(body, contains('SetRegView 64'), reason: name);
          expect(body, contains('!insertmacro RequireAppClosed'), reason: name);
        }
      },
    );

    test('uninstall removes the rules', () {
      final uninstall = nsi.substring(nsi.indexOf('Section "Uninstall"'));
      expect(uninstall, contains(r'!insertmacro DeleteFirewallRules'));
      expect(uninstall, contains(r'DeleteRegKey HKLM'));
    });

    test('leaves other installations alone', () {
      expect(nsi, isNot(contains(r'ReadRegStr $2 HKCU')));
      expect(nsi, isNot(contains(r'_?=$2')));
      expect(nsi, contains(r'Uninstall\DatadashOpen'));
    });

    test('every macro used is defined', () {
      final defined = {
        for (final line in lines)
          if (RegExp(r'^!macro\s+(\S+)').firstMatch(line) case final match?)
            match[1]!,
      };
      final used = {
        for (final line in lines)
          if (RegExp(r'^!insertmacro\s+(\S+)').firstMatch(line)
              case final match?)
            if (!match[1]!.startsWith('MUI_')) match[1]!,
      };
      expect(defined, containsAll(used));
      expect(used, containsAll(defined), reason: 'unused macros');
    });
  });

  group('macOS firewall', () {
    test('parses socketfilterfw output', () {
      final off = parseMacFirewall(
        globalState: 'Firewall is disabled. (State = 0)',
        blockAll: 'Firewall has block all state set to disabled.',
      );
      expect(off.enabled, isFalse);
      expect(off.blockAll, isFalse);

      final blockAll = parseMacFirewall(
        globalState:
            'Firewall is blocking all non-essential incoming '
            'connections. (State = 2)',
        blockAll: 'Block all ENABLED!',
      );
      expect(blockAll.enabled, isTrue);
      expect(blockAll.blockAll, isTrue);

      final app = parseMacFirewall(
        globalState: 'Firewall is enabled. (State = 1)',
        blockAll: 'Firewall has block all state set to disabled.',
        appBlocked: 'The application /Applications/Datadash.app is blocked',
      );
      expect(app.enabled, isTrue);
      expect(app.blockAll, isFalse);
      expect(app.appBlocked, isTrue);

      expect(
        parseMacFirewall(
          globalState: 'Firewall is enabled. (State = 1)',
          blockAll: '',
          appBlocked:
              'Incoming connection to /Applications/Datadash.app '
              'is permitted.',
        ).appBlocked,
        isFalse,
      );
    });

    test('readMacFirewall uses the app bundle and tolerates failure', () async {
      final asked = <List<String>>[];
      final state = await readMacFirewall(
        executable: '/Applications/Datadash.app/Contents/MacOS/Datadash',
        run: (_, arguments, {environment}) async {
          asked.add(arguments);
          return _result(0, switch (arguments.first) {
            '--getglobalstate' => 'Firewall is enabled. (State = 1)',
            '--getblockall' => 'Firewall has block all state set to enabled.',
            _ => 'The application is permitted',
          });
        },
      );
      expect(state!.blockAll, isTrue);
      expect(asked.last.last, '/Applications/Datadash.app');

      final denied = await readMacFirewall(
        executable: '/x',
        run: (_, _, {environment}) async =>
            throw const ProcessException('socketfilterfw', []),
      );
      expect(denied, isNull);
    });
  });
}
