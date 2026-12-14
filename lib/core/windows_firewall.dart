import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';
import 'receiver.dart';

enum WindowsReceiveChange {
  allowPrivate,
  makePrivate,
  allowPublic,
  blockPublic,
}

class WindowsReceiveNetwork {
  const WindowsReceiveNetwork({
    required this.name,
    required this.interfaceIndex,
    required this.interfaceAlias,
    required this.category,
    required this.publicAllowed,
  });

  final String name;
  final int interfaceIndex;
  final String interfaceAlias;
  final String category;
  final bool? publicAllowed;

  bool get isPublic => category == 'Public';
  bool get isPrivate => category == 'Private';
}

Future<WindowsReceiveNetwork?> readWindowsReceiveNetwork(String address) async {
  final result = await _runPowerShell('''
[Console]::OutputEncoding = [Text.UTF8Encoding]::new(\$false)
${_setup(address)}
if (\$null -eq \$connection) { exit 0 }
\$allowed = \$null
try {
  \$rules = Get-NetFirewallRule -PolicyStore PersistentStore -ErrorAction Stop
  \$allowed = [bool](\$rules | Where-Object { \$_.Name -eq \$publicRule -and \$_.Enabled -eq 'True' })
} catch {
  # Some systems restrict firewall policy reads to administrators.
}
ConvertTo-Json -Compress -InputObject @{
  name = \$connection.Name
  interfaceIndex = \$connection.InterfaceIndex
  interfaceAlias = \$connection.InterfaceAlias
  category = \$connection.NetworkCategory.ToString()
  publicAllowed = \$allowed
}
''');
  if (result.exitCode != 0) {
    throw const TransferException(
      'Could not read the Windows network profile.',
    );
  }
  final output = (result.stdout as String).trim();
  if (output.isEmpty) return null;
  final network = jsonDecode(output) as Map<String, dynamic>;
  return WindowsReceiveNetwork(
    name: network['name'] as String,
    interfaceIndex: network['interfaceIndex'] as int,
    interfaceAlias: network['interfaceAlias'] as String,
    category: network['category'] as String,
    publicAllowed: network['publicAllowed'] as bool?,
  );
}

Future<void> configureWindowsReceive(
  String address,
  WindowsReceiveNetwork network,
  WindowsReceiveChange change,
) async {
  final elevated = encodePowerShell('''
\$stage = 5
try {
${_setup(address, network: network, change: change)}
if (\$null -eq \$connection -or
    \$connection.InterfaceIndex -ne \$settings.interfaceIndex -or
    \$connection.InterfaceAlias -cne \$settings.interfaceAlias -or
    \$connection.Name -cne \$settings.name -or
    \$connection.NetworkCategory.ToString() -ne \$settings.category) { exit 2 }

\$stage = 6
if (\$settings.change -eq 'blockPublic') {
  if (Get-NetFirewallRule -Name \$publicRule -PolicyStore PersistentStore -ErrorAction SilentlyContinue) {
    Remove-NetFirewallRule -Name \$publicRule -PolicyStore PersistentStore
  }
  exit 0
}

\$options = @{
  Name = '${_ruleName('Private')}'
  DisplayName = 'Datadash (Private network)'
  Profile = 'Private'
  PolicyStore = 'PersistentStore'
  Enabled = 'True'
  Direction = 'Inbound'
  Action = 'Allow'
  Program = \$settings.executable
  Protocol = 'TCP'
  RemoteAddress = 'LocalSubnet'
  EdgeTraversalPolicy = 'Block'
}
if (\$settings.change -eq 'allowPublic') {
  if (\$connection.NetworkCategory -ne 'Public') { exit 2 }
  \$options.Name = \$publicRule
  \$options.DisplayName = 'Datadash (Public network)'
  \$options.Profile = 'Public'
  \$options.InterfaceAlias = \$connection.InterfaceAlias
} elseif (\$settings.change -eq 'makePrivate') {
  if (\$connection.NetworkCategory -ne 'Public') { exit 2 }
} elseif (\$connection.NetworkCategory -ne 'Private') { exit 2 }

if (Get-NetFirewallRule -Name \$options.Name -PolicyStore PersistentStore -ErrorAction SilentlyContinue) {
  Enable-NetFirewallRule -Name \$options.Name -PolicyStore PersistentStore
} else {
  New-NetFirewallRule @options | Out-Null
}

\$stage = 7
# Name and Enabled belong to different parameter sets in NetSecurity.
\$active = Get-NetFirewallRule -Name \$options.Name -PolicyStore ActiveStore -ErrorAction SilentlyContinue
if (\$null -eq \$active -or \$active.Enabled -ne 'True') { exit 3 }

if (\$settings.change -eq 'makePrivate') {
  \$stage = 8
  Set-NetConnectionProfile -InputObject \$connection -NetworkCategory Private
  if ((Get-NetConnectionProfile -InterfaceIndex \$connection.InterfaceIndex).NetworkCategory -ne 'Private') { exit 4 }
}
} catch {
  exit \$stage
}
exit 0
''');
  final result = await _runPowerShell(
    _elevationLauncher,
    environment: {'FILEFLOW_ELEVATED_COMMAND': elevated},
  );
  switch (result.exitCode) {
    case 0:
      return;
    case 2:
      throw const TransferException(
        'The Windows network changed. Refresh and try again.',
      );
    case 3:
      throw const TransferException(
        'Datadash’s rule is missing from active firewall policy. '
        'Check with your Windows administrator.',
      );
    case 4:
      throw const TransferException(
        'Windows kept the current network profile. Check your Windows settings.',
      );
    case 5:
      throw const TransferException(
        'Could not read the Windows network during setup. Refresh and try again.',
      );
    case 6:
      throw const TransferException(
        'Windows Firewall could not change the Datadash rule. Check Windows Firewall settings.',
      );
    case 7:
      throw const TransferException(
        'Datadash could not verify the rule in active Windows Firewall policy.',
      );
    case 8:
      throw const TransferException(
        'Windows could not switch this network to Private. Check your Windows network settings.',
      );
    case 9:
      throw const TransferException(
        'The Windows administrator prompt was cancelled.',
      );
    case 10:
      throw const TransferException(
        'Could not start Windows Firewall setup as administrator.',
      );
    default:
      throw TransferException(
        'Windows Firewall setup exited with code ${result.exitCode}.',
      );
  }
}

/// Starts the encoded command in FILEFLOW_ELEVATED_COMMAND with a UAC
/// prompt. Exit 9 means the user cancelled the prompt; 10 means Windows
/// could not start the elevated process.
const _elevationLauncher = r'''
$ErrorActionPreference = 'Stop'
$powershell = Join-Path $PSHOME 'powershell.exe'
try {
  $child = Start-Process -FilePath $powershell -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList @('-NoProfile','-NonInteractive','-EncodedCommand',$env:FILEFLOW_ELEVATED_COMMAND)
  exit $child.ExitCode
} catch {
  for ($cause = $_.Exception; $null -ne $cause; $cause = $cause.InnerException) {
    if ($cause -is [ComponentModel.Win32Exception] -and $cause.NativeErrorCode -eq 1223) { exit 9 }
  }
  exit 10
}
''';

String _ruleName(String profile) =>
    'GoodReco.Datadash.$profile.${digestText(Platform.resolvedExecutable.toLowerCase())}';

String _setup(
  String address, {
  WindowsReceiveNetwork? network,
  WindowsReceiveChange? change,
}) {
  final encoded = base64.encode(
    utf8.encode(
      jsonEncode({
        'address': address,
        'executable': Platform.resolvedExecutable,
        'interfaceIndex': network?.interfaceIndex,
        'interfaceAlias': network?.interfaceAlias,
        'name': network?.name,
        'category': network?.category,
        'change': change?.name,
      }),
    ),
  );
  return '''
\$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new(\$false)
\$settings = ConvertFrom-Json ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$encoded')))
\$ip = Get-NetIPAddress -AddressFamily IPv4 -IPAddress \$settings.address -ErrorAction SilentlyContinue | Select-Object -First 1
\$connection = \$null
if (\$null -ne \$ip) {
  \$connection = Get-NetConnectionProfile -InterfaceIndex \$ip.InterfaceIndex -ErrorAction SilentlyContinue | Select-Object -First 1
}
if (\$null -ne \$connection) {
  \$aliasKey = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(\$connection.InterfaceAlias.ToLowerInvariant())).TrimEnd('=').Replace('+','-').Replace('/','_')
  \$publicRule = '${_ruleName('Public')}.' + \$aliasKey
}
''';
}

Future<ProcessResult> _runPowerShell(
  String script, {
  Map<String, String>? environment,
  ProcessRunner run = runProcess,
  String? systemRoot,
}) async {
  final root = systemRoot ?? Platform.environment['SystemRoot'];
  if (root == null || (systemRoot == null && !Platform.isWindows)) {
    throw const TransferException('Windows Firewall setup is unavailable.');
  }
  return run(
    p.windows.join(
      root,
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    ),
    [
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-EncodedCommand',
      encodePowerShell(script),
    ],
    environment: environment,
  );
}

/// PowerShell's -EncodedCommand takes base64 of UTF-16LE text.
String encodePowerShell(String script) => base64.encode([
  for (final codeUnit in script.codeUnits) ...[codeUnit & 255, codeUnit >> 8],
]);

// ---------------------------------------------------------------------------
// Network check (v3 winreach). Reads Windows Firewall state for this exact
// executable, explains it, and applies one-click fixes behind a UAC prompt.
// Everything that touches Windows goes through a [ProcessRunner] so tests can
// feed recorded PowerShell and netsh output. See docs/INSTALL.md.
// ---------------------------------------------------------------------------

/// Runs a process. Tests pass a fake.
typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
});

const _lenientUtf8 = Utf8Codec(allowMalformed: true);

Future<ProcessResult> runProcess(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) => Process.run(
  executable,
  arguments,
  environment: environment,
  stdoutEncoding: _lenientUtf8,
  stderrEncoding: _lenientUtf8,
);

/// mDNS / DNS-SD. Windows answers discovery through its own DNS Client
/// service; Datadash's UDP rule covers the app's own sockets.
const discoveryPort = 5353;
const firewallRuleTcp = 'Datadash Open (TCP-In)';
const firewallRuleUdp = 'Datadash Open (UDP-In)';
const _executableName = r'\datadash_open.exe';

enum FirewallProfile { domain, private, public }

enum FirewallAction { allow, block, other }

String profileLabel(FirewallProfile profile) => switch (profile) {
  FirewallProfile.domain => 'Domain',
  FirewallProfile.private => 'Private',
  FirewallProfile.public => 'Public',
};

/// One inbound or outbound rule tied to a program path.
class FirewallRule {
  const FirewallRule({
    required this.name,
    required this.displayName,
    required this.enabled,
    required this.action,
    required this.inbound,
    required this.profiles,
    required this.program,
    this.protocol = 'Any',
    this.localPort = 'Any',
    this.managed = false,
  });

  final String name;
  final String displayName;
  final bool enabled;
  final FirewallAction action;
  final bool inbound;

  /// Empty means every profile.
  final Set<FirewallProfile> profiles;
  final String program;
  final String protocol;
  final String localPort;

  /// Set by Group Policy or MDM: the user cannot change it.
  final bool managed;

  bool appliesTo(FirewallProfile profile) =>
      profiles.isEmpty || profiles.contains(profile);

  /// Whether the rule matches Datadash's TCP listeners. A port-limited TCP
  /// rule still counts: it covers at least the receive port.
  bool get coversTcp =>
      const {'TCP', '6', 'ANY', ''}.contains(protocol.trim().toUpperCase());
}

class FirewallProfileState {
  const FirewallProfileState(
    this.profile, {
    this.enabled,
    this.defaultInbound,
    this.allowInboundRules,
    this.allowLocalRules,
  });

  final FirewallProfile profile;
  final bool? enabled;
  final FirewallAction? defaultInbound;

  /// False means "Block all incoming connections, including those in the
  /// list of allowed apps".
  final bool? allowInboundRules;

  /// False means Group Policy ignores locally created rules.
  final bool? allowLocalRules;
}

class WindowsNetwork {
  const WindowsNetwork({
    required this.name,
    required this.interfaceAlias,
    required this.interfaceIndex,
    required this.category,
  });

  final String name;
  final String interfaceAlias;
  final int interfaceIndex;

  /// Null when Windows reports a category Datadash does not know.
  final FirewallProfile? category;

  bool get isPublic => category == FirewallProfile.public;
  bool get isDomain => category == FirewallProfile.domain;
}

class FirewallListener {
  const FirewallListener(this.address, this.port);
  final String address;
  final int port;
}

enum WindowsReach {
  allowed,
  firewallOff,
  noAllowRule,
  ruleDisabled,
  blockRule,
  managedBlockRule,
  blockAllInbound,
  localRulesIgnored,
}

enum WindowsFix { allowApp, removeBlockRules, makePrivate }

class WindowsNetworkReport {
  const WindowsNetworkReport({
    required this.executable,
    required this.rules,
    this.otherCopies = const [],
    this.firewall = const {},
    this.networks = const [],
    this.listeners,
    this.rulesRead = true,
    this.source = 'powershell',
    this.errors = const [],
  });

  final String executable;

  /// Rules whose program is exactly [executable].
  final List<FirewallRule> rules;

  /// Rules for another datadash_open.exe, for example a copy from before an
  /// update moved the app.
  final List<FirewallRule> otherCopies;
  final Map<FirewallProfile, FirewallProfileState> firewall;
  final List<WindowsNetwork> networks;

  /// Null when the listener table could not be read.
  final List<FirewallListener>? listeners;
  final bool rulesRead;
  final String source;
  final List<String> errors;

  Iterable<FirewallRule> get _inboundTcp =>
      rules.where((rule) => rule.inbound && rule.coversTcp);

  List<FirewallRule> get allowRules => [
    for (final rule in _inboundTcp)
      if (rule.action == FirewallAction.allow) rule,
  ];

  List<FirewallRule> get blockRules => [
    for (final rule in _inboundTcp)
      if (rule.action == FirewallAction.block && rule.enabled) rule,
  ];

  /// Whether inbound TCP for Datadash gets through on networks of [profile].
  WindowsReach reach(FirewallProfile profile) {
    final state = firewall[profile];
    if (state?.enabled == false) return WindowsReach.firewallOff;
    if (state?.allowInboundRules == false) return WindowsReach.blockAllInbound;
    final blocks = blockRules.where((rule) => rule.appliesTo(profile));
    if (blocks.isNotEmpty) {
      return blocks.every((rule) => rule.managed)
          ? WindowsReach.managedBlockRule
          : WindowsReach.blockRule;
    }
    final allows = allowRules.where((rule) => rule.appliesTo(profile));
    final usable = state?.allowLocalRules == false
        ? allows.where((rule) => rule.managed)
        : allows;
    if (usable.any((rule) => rule.enabled)) return WindowsReach.allowed;
    if (state?.defaultInbound == FirewallAction.allow) {
      return WindowsReach.allowed;
    }
    if (allows.any((rule) => rule.enabled)) {
      return WindowsReach.localRulesIgnored;
    }
    if (allows.isNotEmpty) return WindowsReach.ruleDisabled;
    return WindowsReach.noAllowRule;
  }

  /// Profiles of the networks this PC is on, or Private when none is known.
  Set<FirewallProfile> get activeProfiles {
    final known = {for (final network in networks) ?network.category};
    return known.isEmpty ? {FirewallProfile.private} : known;
  }

  List<WindowsNetwork> get publicNetworks => [
    for (final network in networks)
      if (network.isPublic) network,
  ];

  bool get reachable => activeProfiles.every((profile) {
    final value = reach(profile);
    return value == WindowsReach.allowed || value == WindowsReach.firewallOff;
  });

  /// Fixes that would change something right now.
  Set<WindowsFix> get fixes {
    final result = <WindowsFix>{};
    if (!rulesRead) return {WindowsFix.allowApp};
    if (blockRules.any((rule) => !rule.managed)) {
      result.add(WindowsFix.removeBlockRules);
    }
    final trusted = [FirewallProfile.private, FirewallProfile.domain];
    if (trusted.any(
      (profile) => switch (reach(profile)) {
        WindowsReach.noAllowRule || WindowsReach.ruleDisabled => true,
        _ => false,
      },
    )) {
      result.add(WindowsFix.allowApp);
    }
    if (publicNetworks.isNotEmpty &&
        reach(FirewallProfile.public) != WindowsReach.allowed &&
        reach(FirewallProfile.public) != WindowsReach.firewallOff) {
      result.add(WindowsFix.makePrivate);
    }
    return result;
  }

  bool get needsAttention =>
      !reachable || (rulesRead && fixes.contains(WindowsFix.removeBlockRules));

  /// Listening addresses that other devices can reach.
  bool? get listeningOnNetwork => listeners?.any(
    (listener) =>
        !listener.address.startsWith('127.') && listener.address != '::1',
  );

  /// Problem signature used to warn only once per distinct problem.
  String get signature => [
    normalizeWindowsPath(executable),
    for (final profile in activeProfiles)
      '${profile.name}:${reach(profile).name}',
  ].join('|');

  /// Parses the JSON written by [WindowsFirewall.statusScript]. Tolerates a
  /// byte order mark, text before the JSON, single objects instead of arrays
  /// and enums serialized as numbers by Windows PowerShell 5.1.
  static WindowsNetworkReport parse(
    String output, {
    Map<String, String> environment = const {},
  }) {
    final start = output.indexOf('{');
    final end = output.lastIndexOf('}');
    if (start < 0 || end < start) {
      throw const FormatException('No network check output.');
    }
    final data = jsonDecode(output.substring(start, end + 1));
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Invalid network check output.');
    }
    final executable = '${data['executable'] ?? ''}';
    final target = normalizeWindowsPath(executable, environment);
    final errors = [for (final value in _list(data['errors'])) '$value'];
    final netsh = data['netsh'];
    final List<FirewallRule> all;
    var rulesRead = true;
    var source = 'powershell';
    if (netsh is String && netsh.trim().isNotEmpty) {
      all = parseNetshRules(netsh);
      source = 'netsh';
    } else {
      all = joinFirewallRules(
        rules: _list(data['rules']),
        filters: _list(data['filters']),
        ports: _list(data['ports']),
      );
      rulesRead = !errors.any((error) => error.startsWith('rules'));
    }
    if (source == 'netsh' && all.isEmpty) rulesRead = false;
    final mine = <FirewallRule>[];
    final others = <FirewallRule>[];
    for (final rule in all) {
      final program = normalizeWindowsPath(rule.program, environment);
      if (program == target) {
        mine.add(rule);
      } else if (program.endsWith(_executableName)) {
        others.add(rule);
      }
    }
    return WindowsNetworkReport(
      executable: executable,
      rules: mine,
      otherCopies: others,
      firewall: parseFirewallProfiles(_list(data['firewall'])),
      networks: parseConnectionProfiles(_list(data['networks'])),
      listeners: errors.any((error) => error.startsWith('listeners'))
          ? null
          : [
              for (final item in _list(data['listeners']))
                if (item case {
                  'LocalAddress': final Object address,
                  'LocalPort': final Object port,
                })
                  if (_int(port) case final port?)
                    FirewallListener('$address', port),
            ],
      rulesRead: rulesRead,
      source: source,
      errors: errors,
    );
  }
}

/// Lower-cases, expands %VARIABLES%, strips quotes and long-path prefixes
/// and normalizes slashes so that two spellings of one path compare equal.
String normalizeWindowsPath(
  String value, [
  Map<String, String> environment = const {},
]) {
  var path = value.trim();
  if (path.length >= 2 && path.startsWith('"') && path.endsWith('"')) {
    path = path.substring(1, path.length - 1).trim();
  }
  final variables = {
    for (final entry in environment.entries)
      entry.key.toLowerCase(): entry.value,
  };
  path = path.replaceAllMapped(
    RegExp('%([^%]+)%'),
    (match) => variables[match[1]!.toLowerCase()] ?? match[0]!,
  );
  path = path.replaceAll('/', r'\');
  // \\?\UNC\server\share is the long form of \\server\share.
  path = path
      .replaceFirst(RegExp(r'^\\[\\?]\?\\unc\\', caseSensitive: false), r'\\')
      .replaceFirst(RegExp(r'^\\[\\?]\?\\'), '');
  final unc = path.startsWith(r'\\');
  path = path.replaceAll(RegExp(r'\\{2,}'), r'\');
  return (unc ? '\\$path' : path).toLowerCase();
}

List<Object?> _list(Object? value) => switch (value) {
  null => const [],
  final List<Object?> list => list,
  _ => [value],
};

int? _int(Object? value) => switch (value) {
  final int number => number,
  final String text => int.tryParse(text.trim()),
  _ => null,
};

String _text(Object? value) => switch (value) {
  null => '',
  final List<Object?> list => list.join(', '),
  _ => '$value',
};

/// NetSecurity `Enabled` (True = 1, False = 2) or GpoBoolean
/// (False = 0, True = 1, NotConfigured = 2) as text, bool or number.
bool? _bool(Object? value, {bool ruleEnum = false}) => switch (value) {
  final bool flag => flag,
  final int number when ruleEnum =>
    number == 1
        ? true
        : number == 2
        ? false
        : null,
  final int number =>
    number == 1
        ? true
        : number == 0
        ? false
        : null,
  final String text => switch (text.trim().toLowerCase()) {
    'true' || 'yes' => true,
    'false' || 'no' => false,
    final other when _int(other) != null => _bool(
      _int(other),
      ruleEnum: ruleEnum,
    ),
    _ => null,
  },
  _ => null,
};

/// NetSecurity Action: NotConfigured = 0, Allow = 2, Block = 4.
FirewallAction _action(Object? value) {
  final text = _text(value).trim().toLowerCase();
  return switch (text) {
    'allow' || '2' => FirewallAction.allow,
    'block' || '4' => FirewallAction.block,
    _ => FirewallAction.other,
  };
}

/// NetSecurity Profile flags: Any = 0, Domain = 1, Private = 2, Public = 4.
/// Accepts "Domain, Private", "Any", numbers, or localized netsh words.
Set<FirewallProfile> _profiles(Object? value) {
  final number = value is int ? value : _int(_text(value));
  if (number != null) {
    if (number == 0 || number >= 0x7fffffff) return const {};
    return {
      if (number & 1 != 0) FirewallProfile.domain,
      if (number & 2 != 0) FirewallProfile.private,
      if (number & 4 != 0) FirewallProfile.public,
    };
  }
  final result = <FirewallProfile>{};
  for (final word in _text(value).toLowerCase().split(RegExp(r'[,;/、，]+'))) {
    final token = word.trim();
    if (token.isEmpty) continue;
    if (_anyWords.contains(token)) return const {};
    if (_domainWords.contains(token)) result.add(FirewallProfile.domain);
    if (_privateWords.contains(token)) result.add(FirewallProfile.private);
    if (_publicWords.contains(token)) result.add(FirewallProfile.public);
  }
  return result;
}

FirewallProfile? _category(Object? value) {
  final text = _text(value).trim().toLowerCase();
  return switch (text) {
    'public' || '0' => FirewallProfile.public,
    'private' || '1' => FirewallProfile.private,
    'domainauthenticated' || 'domain' || '2' => FirewallProfile.domain,
    _ => null,
  };
}

/// Joins Get-NetFirewallRule, Get-NetFirewallApplicationFilter and
/// Get-NetFirewallPortFilter objects by InstanceID.
List<FirewallRule> joinFirewallRules({
  required List<Object?> rules,
  required List<Object?> filters,
  List<Object?> ports = const [],
}) {
  String id(Map<String, dynamic> item) =>
      _text(item['InstanceID'] ?? item['Name']);
  final programs = {
    for (final filter in filters.whereType<Map<String, dynamic>>())
      id(filter): _text(filter['Program']),
  };
  final portFilters = {
    for (final port in ports.whereType<Map<String, dynamic>>()) id(port): port,
  };
  return [
    for (final rule in rules.whereType<Map<String, dynamic>>())
      if (programs[id(rule)] case final program?)
        FirewallRule(
          name: _text(rule['Name']),
          displayName: _text(rule['DisplayName']),
          enabled: _bool(rule['Enabled'], ruleEnum: true) ?? false,
          action: _action(rule['Action']),
          inbound: switch (_text(rule['Direction']).trim().toLowerCase()) {
            'outbound' || '2' => false,
            _ => true,
          },
          profiles: _profiles(rule['Profile']),
          program: program,
          protocol: switch (_text(portFilters[id(rule)]?['Protocol'])) {
            '' => 'Any',
            final value => value,
          },
          localPort: switch (_text(portFilters[id(rule)]?['LocalPort'])) {
            '' => 'Any',
            final value => value,
          },
          managed: switch (_text(rule['PolicyStoreSourceType'])
              .trim()
              .toLowerCase()) {
            // PolicyStoreType: GroupPolicy = 2, MDM = 6.
            'grouppolicy' || 'mdm' || '2' || '6' => true,
            _ => false,
          },
        ),
  ];
}

/// Get-NetFirewallProfile objects.
Map<FirewallProfile, FirewallProfileState> parseFirewallProfiles(
  List<Object?> items,
) => {
  for (final item in items.whereType<Map<String, dynamic>>())
    for (final profile in [?_profileName(item['Name'])])
      profile: FirewallProfileState(
        profile,
        enabled: _bool(item['Enabled']),
        defaultInbound: switch (_text(item['DefaultInboundAction'])) {
          '' || 'NotConfigured' || '0' => null,
          final value => _action(value),
        },
        allowInboundRules: _bool(item['AllowInboundRules']),
        allowLocalRules: _bool(item['AllowLocalFirewallRules']),
      ),
};

FirewallProfile? _profileName(Object? value) =>
    switch (_text(value).trim().toLowerCase()) {
      'domain' || '1' => FirewallProfile.domain,
      'private' || '2' => FirewallProfile.private,
      'public' || '4' => FirewallProfile.public,
      _ => null,
    };

/// Get-NetConnectionProfile objects.
List<WindowsNetwork> parseConnectionProfiles(List<Object?> items) => [
  for (final item in items.whereType<Map<String, dynamic>>())
    WindowsNetwork(
      name: _text(item['Name']).isEmpty
          ? 'Unidentified network'
          : _text(item['Name']),
      interfaceAlias: _text(item['InterfaceAlias']),
      interfaceIndex: _int(item['InterfaceIndex']) ?? -1,
      category: _category(item['NetworkCategory']),
    ),
];

// netsh prints localized labels and values. Datadash matches labels in the
// common display languages and falls back to the value shapes: the program
// is a path ending in .exe, Enabled is the first yes/no value, and Action is
// the last line of each rule.
final _outWords = _words(
  'out|aus|sortie|salida|uscita|saída|uit|wychodzący|исходящее|出|出站|輸出|送信|아웃바운드',
);

Set<String> _words(String list) => list.split('|').toSet();

final _labels = <String, Set<String>>{
  'name': _words(
    'rule name|regelname|nom de la règle|nombre de regla|nome regola|nome da regra|naam van regel|nazwa reguły|имя правила|规则名称|規則名稱|規則名|규칙 이름',
  ),
  'enabled': _words(
    'enabled|aktiviert|activé|activée|habilitado|habilitada|abilitato|abilitata|ingeschakeld|włączone|включено|включена|已启用|已啟用|有効|사용',
  ),
  'direction': _words(
    'direction|richtung|sens|dirección|direzione|direção|richting|kierunek|направление|方向|방향',
  ),
  'profiles': _words(
    'profiles|profile|profils|perfiles|profili|perfis|profielen|профили|配置文件|設定檔|プロファイル|프로필',
  ),
  'protocol': _words(
    'protocol|protokoll|protocole|protocolo|protocollo|protokół|протокол|协议|通訊協定|プロトコル|프로토콜',
  ),
  'localport': _words(
    'localport|lokaler port|port local|puerto local|porta locale|porta local|lokale poort|port lokalny|локальный порт|本地端口|本機連接埠|ローカル ポート|로컬 포트',
  ),
  'program': _words(
    'program|programm|programme|programa|programma|программа|程序|程式|プログラム|프로그램',
  ),
  'source': _words(
    'rule source|regelquelle|source de la règle|origen de la regla|origine regola|origem da regra|regelbron|źródło reguły|источник правила|规则源|規則來源|規則のソース|규칙 원본',
  ),
  'action': _words(
    'action|aktion|acción|azione|ação|actie|akcja|действие|操作|動作|작업',
  ),
};

final _yesWords = _words('yes|ja|oui|sí|si|sim|tak|да|是|はい|예');
final _noWords = _words('no|nein|non|não|nee|nie|нет|否|いいえ|아니요');
final _allowWords = _words(
  'allow|zulassen|autoriser|permitir|consenti|consentire|toestaan|zezwalaj|разрешить|允许|允許|許可|허용',
);
final _blockWords = _words(
  'block|blockieren|bloquer|bloquear|blocca|bloccare|blokkeren|blokuj|блокировать|阻止|封鎖|ブロック|차단',
);
final _anyWords = _words(
  'any|all|alle|beliebig|tout|tous|toutes|cualquiera|qualsiasi|qualquer|willekeurig|dowolny|любой|任何|任意|すべて|모두',
);
final _domainWords = _words(
  'domain|domäne|domaine|dominio|domínio|domein|domena|домен|域|網域|ドメイン|도메인',
);
final _privateWords = _words(
  'private|privat|privé|privado|privato|privé(e)|particulier|prywatny|prywatne|частный|частная|专用|私人|プライベート|개인',
);
final _publicWords = _words(
  'public|öffentlich|público|publico|pubblico|publiek|openbaar|publiczny|publiczne|общий|общедоступный|公用|パブリック|공용',
);

String? _labelKind(String label) {
  final key = label.trim().toLowerCase();
  for (final entry in _labels.entries) {
    if (entry.value.contains(key)) return entry.key;
  }
  return null;
}

/// Parses `netsh advfirewall firewall show rule name=all dir=in verbose`.
List<FirewallRule> parseNetshRules(String output) {
  final rules = <FirewallRule>[];
  var block = <(String, String)>[];
  void finish() {
    if (block.isEmpty) return;
    final fields = block;
    block = [];
    String? field(String kind) {
      for (final (label, value) in fields) {
        if (_labelKind(label) == kind) return value;
      }
      return null;
    }

    final program =
        field('program') ??
        fields
            .map((entry) => entry.$2)
            .where((value) => value.toLowerCase().contains('.exe'))
            .firstOrNull;
    if (program == null) return;
    final enabledText =
        field('enabled') ??
        fields
            .map((entry) => entry.$2)
            .firstWhere(
              (value) =>
                  _yesWords.contains(value.toLowerCase()) ||
                  _noWords.contains(value.toLowerCase()),
              orElse: () => '',
            );
    final actionText = (field('action') ?? fields.last.$2).toLowerCase();
    final directionText = (field('direction') ?? '').toLowerCase();
    final protocolText = (field('protocol') ?? 'Any').toUpperCase();
    final sourceText = (field('source') ?? '').toLowerCase();
    rules.add(
      FirewallRule(
        name: field('name') ?? fields.first.$2,
        displayName: field('name') ?? fields.first.$2,
        enabled: _yesWords.contains(enabledText.toLowerCase()),
        action: _allowWords.contains(actionText)
            ? FirewallAction.allow
            : _blockWords.contains(actionText)
            ? FirewallAction.block
            : FirewallAction.other,
        inbound: !_outWords.contains(directionText),
        profiles: _profiles(field('profiles') ?? ''),
        program: program,
        protocol: protocolText.contains('TCP')
            ? 'TCP'
            : protocolText.contains('UDP')
            ? 'UDP'
            : protocolText.contains('ICMP')
            ? 'ICMP'
            : 'Any',
        localPort: switch ((field('localport') ?? 'Any').trim()) {
          final ports when _anyWords.contains(ports.toLowerCase()) => 'Any',
          '' => 'Any',
          final ports => ports,
        },
        managed: sourceText.contains('group') || sourceText.contains('gruppe'),
      ),
    );
  }

  for (final raw in const LineSplitter().convert(output)) {
    final line = raw.replaceAll('\u00a0', ' ').trimRight();
    if (line.trim().isEmpty) {
      finish();
      continue;
    }
    if (RegExp(r'^-{3,}$').hasMatch(line.trim())) continue;
    final colon = line.indexOf(RegExp('[:：]'));
    if (colon <= 0) continue;
    final label = line.substring(0, colon).trim();
    final value = line.substring(colon + 1).trim();
    // "Rule Name:" starts a new block even without a blank line.
    if (_labelKind(label) == 'name' && block.isNotEmpty) finish();
    block.add((label, value));
  }
  finish();
  return rules;
}

/// Reads and fixes Windows Firewall for this copy of Datadash.
class WindowsFirewall {
  WindowsFirewall({
    ProcessRunner? run,
    String? executable,
    int? processId,
    this.systemRoot,
    Map<String, String>? environment,
  }) : run = run ?? runProcess,
       executable = executable ?? Platform.resolvedExecutable,
       processId = processId ?? pid,
       environment = environment ?? Platform.environment;

  final ProcessRunner run;
  final String executable;
  final int processId;
  final String? systemRoot;
  final Map<String, String> environment;

  String get _key =>
      digestText(normalizeWindowsPath(executable, environment))
          .substring(0, 16);

  String _settings([Map<String, Object?> extra = const {}]) => base64.encode(
    utf8.encode(
      jsonEncode({
        'executable': executable,
        'key': _key,
        'processId': processId,
        ...extra,
      }),
    ),
  );

  /// Non-elevated script that prints one JSON object.
  String statusScript() =>
      _statusScript.replaceAll('__SETTINGS__', _settings());

  /// Script that runs elevated for [fix].
  String fixScript(WindowsFix fix, {WindowsNetwork? network}) =>
      switch (fix) {
        WindowsFix.allowApp => _allowScript,
        WindowsFix.removeBlockRules => _removeBlockScript,
        WindowsFix.makePrivate => _makePrivateScript,
      }.replaceAll(
        '__SETTINGS__',
        _settings({'interfaceIndex': network?.interfaceIndex}),
      );

  Future<WindowsNetworkReport> check() async {
    final result = await _runPowerShell(
      statusScript(),
      run: run,
      systemRoot: systemRoot,
    );
    final output = '${result.stdout}';
    if (result.exitCode != 0 && !output.contains('{')) {
      throw const TransferException(
        'Could not read Windows Firewall settings. Try again.',
      );
    }
    try {
      return WindowsNetworkReport.parse(output, environment: environment);
    } on FormatException {
      throw const TransferException(
        'Windows returned firewall settings Datadash could not read.',
      );
    }
  }

  /// Applies [fix] in an elevated PowerShell. Windows shows a UAC prompt.
  Future<void> apply(WindowsFix fix, {WindowsNetwork? network}) async {
    if (fix == WindowsFix.makePrivate && network == null) {
      throw ArgumentError.notNull('network');
    }
    final result = await _runPowerShell(
      _elevationLauncher,
      run: run,
      systemRoot: systemRoot,
      environment: {
        'FILEFLOW_ELEVATED_COMMAND': encodePowerShell(
          fixScript(fix, network: network),
        ),
      },
    );
    final message = fixFailure(fix, result.exitCode);
    if (message != null) throw TransferException(message);
  }
}

/// Plain-language failure for an elevated fix's exit code, or null.
String? fixFailure(WindowsFix fix, int exitCode) => switch (exitCode) {
  0 => null,
  2 when fix == WindowsFix.makePrivate =>
    'Windows did not let Datadash change this network. Domain networks are '
        'managed by your organization; others may have changed. Refresh and '
        'try again.',
  3 when fix == WindowsFix.removeBlockRules =>
    'A block rule from your organization still applies. Ask your IT '
        'administrator to allow Datadash.',
  3 =>
    'The rule was added, but your organization’s firewall policy ignores '
        'it. Ask your IT administrator to allow Datadash.',
  4 =>
    'Windows kept the network as Public. Check Settings → Network & '
        'internet → your network → Network profile type.',
  5 => 'Datadash could not find that network anymore. Refresh and try again.',
  6 =>
    'Windows Firewall did not accept the change. If another security app '
        'manages the firewall, allow Datadash there.',
  7 => 'Datadash could not confirm the change. Refresh to check again.',
  8 =>
    'Windows could not switch this network to Private. Your organization '
        'may manage network settings.',
  9 => 'The administrator prompt was cancelled. Nothing was changed.',
  10 => 'Windows could not show the administrator prompt.',
  _ => 'The firewall change failed (code $exitCode).',
};

const _prelude = r'''
$ErrorActionPreference = 'Stop'
$s = ConvertFrom-Json ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__SETTINGS__')))
function Get-DdPath([string]$path) {
  if ([string]::IsNullOrWhiteSpace($path)) { return '' }
  $value = [Environment]::ExpandEnvironmentVariables($path.Trim().Trim('"')).Replace('/', '\')
  # Same rules as normalizeWindowsPath in Dart.
  $value = $value -replace '^\\[\\?]\?\\UNC\\', '\\' -replace '^\\[\\?]\?\\', ''
  $unc = $value.StartsWith('\\')
  $value = $value -replace '\\{2,}', '\'
  if ($unc) { $value = '\' + $value }
  return $value.ToLowerInvariant()
}
$target = Get-DdPath $s.executable
''';

const _statusScript =
    '[Console]::OutputEncoding = [Text.UTF8Encoding]::new(\$false)\n'
    '$_prelude'
    r'''
$out = [ordered]@{ executable = $s.executable; filters = @(); rules = @(); ports = @(); firewall = @(); networks = @(); listeners = @(); netsh = $null; errors = @() }
try {
  $filters = @(Get-NetFirewallApplicationFilter -PolicyStore ActiveStore | Where-Object {
    $program = Get-DdPath $_.Program
    $program -eq $target -or $program.EndsWith('\datadash_open.exe')
  })
  $out.filters = @($filters | ForEach-Object { [ordered]@{ InstanceID = $_.InstanceID; Program = $_.Program } })
  if ($filters.Count -gt 0) {
    $ids = @{}
    foreach ($filter in $filters) { $ids[$filter.InstanceID] = $true }
    $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore | Where-Object { $ids.ContainsKey($_.InstanceID) })
    $out.rules = @($rules | ForEach-Object { [ordered]@{ Name = $_.Name; InstanceID = $_.InstanceID; DisplayName = $_.DisplayName; Enabled = "$($_.Enabled)"; Action = "$($_.Action)"; Direction = "$($_.Direction)"; Profile = "$($_.Profile)"; PolicyStoreSourceType = "$($_.PolicyStoreSourceType)" } })
    $out.ports = @($rules | Get-NetFirewallPortFilter | ForEach-Object { [ordered]@{ InstanceID = $_.InstanceID; Protocol = "$($_.Protocol)"; LocalPort = "$($_.LocalPort)" } })
  }
} catch {
  $out.errors += 'rules: ' + $_.Exception.Message
  try {
    $netsh = Join-Path $env:SystemRoot 'System32\netsh.exe'
    $out.netsh = (& $netsh advfirewall firewall show rule name=all dir=in verbose) -join "`n"
  } catch {
    $out.errors += 'netsh: ' + $_.Exception.Message
  }
}
try {
  $out.firewall = @(Get-NetFirewallProfile -PolicyStore ActiveStore | ForEach-Object { [ordered]@{ Name = "$($_.Name)"; Enabled = "$($_.Enabled)"; DefaultInboundAction = "$($_.DefaultInboundAction)"; AllowInboundRules = "$($_.AllowInboundRules)"; AllowLocalFirewallRules = "$($_.AllowLocalFirewallRules)" } })
} catch {
  $out.errors += 'firewall: ' + $_.Exception.Message
}
try {
  $out.networks = @(Get-NetConnectionProfile | ForEach-Object { [ordered]@{ Name = $_.Name; InterfaceAlias = $_.InterfaceAlias; InterfaceIndex = $_.InterfaceIndex; NetworkCategory = "$($_.NetworkCategory)" } })
} catch {
  $out.errors += 'networks: ' + $_.Exception.Message
}
try {
  $out.listeners = @(Get-NetTCPConnection -State Listen -OwningProcess $s.processId -ErrorAction SilentlyContinue | ForEach-Object { [ordered]@{ LocalAddress = $_.LocalAddress; LocalPort = $_.LocalPort } })
} catch {
  $out.errors += 'listeners: ' + $_.Exception.Message
}
ConvertTo-Json -InputObject $out -Depth 5 -Compress
''';

// Exit codes match fixFailure.
const _allowScript =
    _prelude +
    r'''
$stage = 6
try {
  # Drop Datadash allow rules that point at another copy of the app.
  foreach ($filter in @(Get-NetFirewallApplicationFilter -PolicyStore PersistentStore)) {
    $program = Get-DdPath $filter.Program
    if ($program -ne $target -and $program.EndsWith('\datadash_open.exe')) {
      foreach ($rule in @($filter | Get-NetFirewallRule)) {
        if ("$($rule.Direction)" -eq 'Inbound' -and "$($rule.Action)" -eq 'Allow' -and $rule.DisplayName -like 'Datadash*') {
          Remove-NetFirewallRule -InputObject $rule
        }
      }
    }
  }
  foreach ($protocol in 'TCP', 'UDP') {
    $name = 'GoodReco.Datadash.' + $protocol + '.' + $s.key
    Remove-NetFirewallRule -Name $name -PolicyStore PersistentStore -ErrorAction SilentlyContinue
    $options = @{
      Name = $name
      DisplayName = 'Datadash (' + $protocol + '-In)'
      Description = 'Lets nearby devices send files to Datadash on private and work networks.'
      Group = 'Datadash'
      PolicyStore = 'PersistentStore'
      Enabled = 'True'
      Direction = 'Inbound'
      Action = 'Allow'
      Program = $s.executable
      Protocol = $protocol
      Profile = @('Domain', 'Private')
      EdgeTraversalPolicy = 'Block'
    }
    if ($protocol -eq 'UDP') { $options.LocalPort = '5353','47438' }
    New-NetFirewallRule @options | Out-Null
  }
  $stage = 7
  $active = Get-NetFirewallRule -Name ('GoodReco.Datadash.TCP.' + $s.key) -PolicyStore ActiveStore -ErrorAction SilentlyContinue
  if ($null -eq $active -or "$($active.Enabled)" -ne 'True') { exit 3 }
} catch {
  exit $stage
}
exit 0
''';

const _removeBlockScript =
    _prelude +
    r'''
$stage = 6
try {
  foreach ($filter in @(Get-NetFirewallApplicationFilter -PolicyStore PersistentStore)) {
    if ((Get-DdPath $filter.Program) -eq $target) {
      foreach ($rule in @($filter | Get-NetFirewallRule)) {
        if ("$($rule.Direction)" -eq 'Inbound' -and "$($rule.Action)" -eq 'Block') {
          Remove-NetFirewallRule -InputObject $rule
        }
      }
    }
  }
  $stage = 7
  foreach ($filter in @(Get-NetFirewallApplicationFilter -PolicyStore ActiveStore)) {
    if ((Get-DdPath $filter.Program) -eq $target) {
      foreach ($rule in @($filter | Get-NetFirewallRule)) {
        if ("$($rule.Direction)" -eq 'Inbound' -and "$($rule.Action)" -eq 'Block' -and "$($rule.Enabled)" -eq 'True') { exit 3 }
      }
    }
  }
} catch {
  exit $stage
}
exit 0
''';

const _makePrivateScript =
    _prelude +
    r'''
$stage = 5
try {
  $connection = Get-NetConnectionProfile -InterfaceIndex $s.interfaceIndex | Select-Object -First 1
  if ($null -eq $connection -or "$($connection.NetworkCategory)" -eq 'DomainAuthenticated') { exit 2 }
  $stage = 8
  Set-NetConnectionProfile -InterfaceIndex $s.interfaceIndex -NetworkCategory Private
  $after = Get-NetConnectionProfile -InterfaceIndex $s.interfaceIndex | Select-Object -First 1
  if ("$($after.NetworkCategory)" -ne 'Private') { exit 4 }
} catch {
  exit $stage
}
exit 0
''';

// ---------------------------------------------------------------------------
// macOS application firewall (read-only; changing it needs the user).
// ---------------------------------------------------------------------------

class MacFirewallState {
  const MacFirewallState({this.enabled, this.blockAll, this.appBlocked});

  final bool? enabled;

  /// "Block all incoming connections" is on.
  final bool? blockAll;

  /// Datadash is explicitly set to "Block incoming connections".
  final bool? appBlocked;
}

/// Parses socketfilterfw --getglobalstate, --getblockall and
/// --getappblocked output across macOS versions.
MacFirewallState parseMacFirewall({
  required String globalState,
  required String blockAll,
  String appBlocked = '',
}) {
  final state = RegExp(r'State\s*=\s*(\d)').firstMatch(globalState);
  final global = globalState.toLowerCase();
  final enabled = state != null
      ? state[1] != '0'
      : global.contains('enabled')
      ? true
      : global.contains('disabled')
      ? false
      : null;
  final block = blockAll.toLowerCase();
  final blocking =
      state?[1] == '2' ||
          (block.contains('block all') && block.contains('enabled')) ||
          block.contains('block all incoming connections enabled')
      ? true
      : block.contains('disabled')
      ? false
      : null;
  final app = appBlocked.toLowerCase();
  return MacFirewallState(
    enabled: enabled,
    blockAll: enabled == false ? false : blocking,
    appBlocked: app.contains('is blocked')
        ? true
        : app.contains('is permitted') || app.contains('not part of')
        ? false
        : null,
  );
}

/// Reads the macOS application firewall. Returns null when the sandbox or
/// the OS does not allow it.
Future<MacFirewallState?> readMacFirewall({
  ProcessRunner run = runProcess,
  String? executable,
}) async {
  const tool = '/usr/libexec/ApplicationFirewall/socketfilterfw';
  try {
    final global = await run(tool, ['--getglobalstate']);
    final block = await run(tool, ['--getblockall']);
    var bundle = executable ?? Platform.resolvedExecutable;
    final app = bundle.indexOf('.app/');
    if (app > 0) bundle = bundle.substring(0, app + 4);
    final blocked = await run(tool, ['--getappblocked', bundle]);
    if (global.exitCode != 0) return null;
    final state = parseMacFirewall(
      globalState: '${global.stdout}',
      blockAll: '${block.stdout}',
      appBlocked: '${blocked.stdout}',
    );
    return state.enabled == null ? null : state;
  } on Exception {
    return null;
  }
}
