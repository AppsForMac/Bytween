// Network check: why other devices cannot reach this one, and why this one
// cannot reach another. See docs/INSTALL.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/models.dart';
import '../core/peer_diagnostics.dart';
import '../core/sender.dart' show userError;
import '../core/windows_firewall.dart';
import 'theme.dart';

/// Plain-language explanation shown before each fix.
({String title, String body, String action}) describeFix(
  WindowsFix fix, {
  WindowsNetwork? network,
}) => switch (fix) {
  WindowsFix.allowApp => (
    title: 'Allow Datadash through the firewall?',
    body:
        'Windows will ask for administrator permission. Datadash then adds '
        'Windows Firewall rules that let devices on your private and work '
        'networks connect to this copy of Datadash: TCP for transfers, '
        'UDP $discoveryPort and 47438 for discovery. Public networks stay '
        'closed. Rules left by older copies of Datadash are removed.',
    action: 'Allow',
  ),
  WindowsFix.removeBlockRules => (
    title: 'Remove the block rule?',
    body:
        'Windows has a rule that blocks Datadash. It is usually created '
        'when someone clicks Cancel on the Windows Security prompt the first '
        'time Datadash runs. Datadash removes only the rules that block this '
        'copy of Datadash. Windows will ask for administrator permission.',
    action: 'Remove rule',
  ),
  WindowsFix.makePrivate => (
    title: 'Set ${network?.name ?? 'this network'} to Private?',
    body:
        'Windows treats Public networks as untrusted and blocks incoming '
        'connections on them. Choose Private only for a network you trust, '
        'such as your home Wi-Fi. Devices on it can then find this PC and '
        'reach what you share, including Datadash and printer sharing. '
        'Windows will ask for administrator permission.',
    action: 'Set to Private',
  ),
};

String reachLabel(WindowsReach reach) => switch (reach) {
  WindowsReach.allowed => 'Datadash is allowed',
  WindowsReach.firewallOff => 'Windows Firewall is off',
  WindowsReach.noAllowRule => 'No rule allows Datadash',
  WindowsReach.ruleDisabled => 'Datadash’s rule is turned off',
  WindowsReach.blockRule => 'A rule blocks Datadash',
  WindowsReach.managedBlockRule => 'Your organization blocks Datadash',
  WindowsReach.blockAllInbound => 'All incoming connections are blocked',
  WindowsReach.localRulesIgnored => 'Your organization ignores local rules',
};

/// Settings card that checks whether other devices can reach this one.
class NetworkCheckCard extends StatefulWidget {
  const NetworkCheckCard({
    super.key,
    required this.app,
    this.firewall,
    this.platform,
    this.readMac,
  });

  final AppState app;

  /// Tests pass a firewall with a fake process runner.
  final WindowsFirewall? firewall;

  /// Platform.operatingSystem override for tests.
  final String? platform;
  final Future<MacFirewallState?> Function()? readMac;

  @override
  State<NetworkCheckCard> createState() => _NetworkCheckCardState();
}

class _NetworkCheckCardState extends State<NetworkCheckCard> {
  late final WindowsFirewall _firewall = widget.firewall ?? WindowsFirewall();
  late String _platform = widget.platform ?? Platform.operatingSystem;
  Future<WindowsNetworkReport>? _windows;
  Future<MacFirewallState?>? _mac;
  bool _fixing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _platform = widget.platform ?? Platform.operatingSystem;
    if (_platform == 'windows') {
      _windows = _firewall.check();
    } else if (_platform == 'macos') {
      _mac = (widget.readMac ?? readMacFirewall)();
    }
  }

  Future<void> _fix(WindowsFix fix, {WindowsNetwork? network}) async {
    if (_fixing) return;
    final text = describeFix(fix, network: network);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(text.title),
        content: SizedBox(width: 420, child: Text(text.body)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(text.action),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    setState(() => _fixing = true);
    String message;
    try {
      await _firewall.apply(fix, network: network);
      message = switch (fix) {
        WindowsFix.allowApp => 'Datadash is allowed on private networks.',
        WindowsFix.removeBlockRules => 'The block rule was removed.',
        WindowsFix.makePrivate => '${network?.name} is now Private.',
      };
    } catch (error) {
      message = userError(error);
    }
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
    setState(() {
      _fixing = false;
      _load();
    });
  }

  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          'Network check',
          trailing: IconButton(
            tooltip: 'Check again',
            icon: const Icon(Icons.refresh),
            onPressed: _fixing ? null : () => setState(_load),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Checks whether other devices can reach Datadash on this device.',
          style: TextStyle(color: context.palette.muted),
        ),
        const SizedBox(height: 12),
        _listener(),
        ...switch (_platform) {
          'windows' => [_windowsBody()],
          'macos' => [_macBody()],
          'android' => const [
            _Line(
              'Android can stop Datadash in the background. For reliable '
              'receiving set Settings → Apps → Datadash → Battery to '
              'Unrestricted. VPN apps can block local connections: allow '
              'LAN access in the VPN app. Private DNS does not matter.',
            ),
          ],
          'ios' => const [
            _Line(
              'Keep Datadash open while receiving. If nothing is found, '
              'allow Settings → Privacy & Security → Local Network → '
              'Datadash.',
            ),
          ],
          _ => const [
            _Line(
              'If other devices cannot connect, allow TCP 47437 and UDP 5353 and 47438 '
              'from your local network in your firewall (ufw or firewalld).',
            ),
          ],
        },
      ],
    ),
  );

  Widget _listener() {
    final port = widget.app.receiver.port;
    return _Line(
      port == null
          ? 'Datadash is not listening. Turn on Receive.'
          : 'Datadash is listening on port $port.',
      ok: port == null ? null : true,
    );
  }

  Widget _macBody() => FutureBuilder<MacFirewallState?>(
    future: _mac,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const _Line('Checking the firewall…');
      }
      final state = snapshot.data;
      const fix =
          'System Settings → Network → Firewall → Options: turn off “Block '
          'all incoming connections” and set Datadash to “Allow incoming '
          'connections”.';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (state == null)
            const _Line(
              'Datadash could not read the macOS firewall. If others cannot '
              'connect: $fix',
            )
          else ...[
            _Line(
              state.enabled == true
                  ? 'The macOS firewall is on.'
                  : 'The macOS firewall is off.',
              ok: true,
            ),
            if (state.blockAll == true)
              const _Line(
                '“Block all incoming connections” is on, so no device can '
                'reach Datadash. $fix',
                ok: false,
              ),
            if (state.appBlocked == true)
              const _Line('The firewall blocks Datadash. $fix', ok: false),
          ],
          const _Line(
            'If this Mac finds no devices, allow System Settings → Privacy & '
            'Security → Local Network → Datadash.',
          ),
        ],
      );
    },
  );

  Widget _windowsBody() => FutureBuilder<WindowsNetworkReport>(
    future: _windows,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done || _fixing) {
        return const _Line('Checking Windows Firewall…');
      }
      final report = snapshot.data;
      if (report == null) {
        return _Line(
          snapshot.hasError
              ? userError(snapshot.error!)
              : 'Windows Firewall could not be checked.',
          ok: false,
        );
      }
      return _WindowsReport(
        report: report,
        listening: widget.app.receiver.port,
        onFix: _fix,
      );
    },
  );
}

class _WindowsReport extends StatelessWidget {
  const _WindowsReport({
    required this.report,
    required this.listening,
    required this.onFix,
  });

  final WindowsNetworkReport report;
  final int? listening;
  final Future<void> Function(WindowsFix fix, {WindowsNetwork? network}) onFix;

  @override
  Widget build(BuildContext context) {
    final fixes = report.fixes;
    final allow = report.allowRules;
    final enabled = allow.where((rule) => rule.enabled).toList();
    final blocks = report.blockRules;
    final listeners = report.listeners;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!report.rulesRead)
          const _Line(
            'Windows did not let Datadash read the firewall rules.',
            ok: null,
          )
        else if (enabled.isNotEmpty)
          _Line(
            'A firewall rule allows this copy of Datadash on '
            '${_profiles(enabled)} networks.',
            ok: true,
          )
        else if (allow.isNotEmpty)
          const _Line(
            'Datadash’s firewall rule exists but is turned off.',
            ok: false,
          )
        else
          const _Line(
            'No firewall rule allows this copy of Datadash. Updates or a new '
            'install location need a new rule.',
            ok: false,
          ),
        if (blocks.isNotEmpty)
          _Line(
            blocks.every((rule) => rule.managed)
                ? 'Your organization’s firewall policy blocks Datadash.'
                : 'A block rule stops Datadash on ${_profiles(blocks)} '
                      'networks. Windows creates it when someone clicks '
                      'Cancel on the Windows Security prompt.',
            ok: false,
          ),
        for (final profile in FirewallProfile.values)
          if (report.firewall[profile]?.allowInboundRules == false &&
              report.activeProfiles.contains(profile))
            _Line(
              'Windows Firewall blocks all incoming connections on '
              '${profileLabel(profile)} networks. Turn it off in Windows '
              'Security → Firewall & network protection → '
              '${profileLabel(profile)} network.',
              ok: false,
            ),
        if (report.networks.isEmpty)
          const _Line('Windows reports no connected network.', ok: null)
        else
          for (final network in report.networks)
            _Line(
              '${network.name} (${network.interfaceAlias}) is '
              '${network.category == null ? 'of unknown type' : profileLabel(network.category!)}'
              '${network.category == null ? '' : ' · ${reachLabel(report.reach(network.category!))}'}.',
              ok: network.category == null
                  ? null
                  : switch (report.reach(network.category!)) {
                      WindowsReach.allowed || WindowsReach.firewallOff => true,
                      _ => false,
                    },
            ),
        if (listening != null && listeners != null)
          _Line(
            report.listeningOnNetwork == true
                ? 'Windows confirms Datadash is listening for other devices.'
                : 'Windows does not list Datadash as listening. Turn Receive '
                      'off and on again.',
            ok: report.listeningOnNetwork == true,
          ),
        if (report.otherCopies.isNotEmpty)
          const _Line(
            'Rules for an older copy of Datadash were found. Allowing this '
            'copy cleans them up.',
          ),
        if (fixes.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (fixes.contains(WindowsFix.removeBlockRules))
                FilledButton.icon(
                  icon: const Icon(Icons.block),
                  label: const Text('Remove the block rule'),
                  onPressed: () => onFix(WindowsFix.removeBlockRules),
                ),
              if (fixes.contains(WindowsFix.allowApp))
                FilledButton.icon(
                  icon: const Icon(Icons.security_outlined),
                  label: const Text('Allow Datadash through the firewall'),
                  onPressed: () => onFix(WindowsFix.allowApp),
                ),
              if (fixes.contains(WindowsFix.makePrivate))
                for (final network in report.publicNetworks)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.home_outlined),
                    label: Text(
                      report.publicNetworks.length == 1
                          ? 'Set this network to Private'
                          : 'Set ${network.name} to Private',
                    ),
                    onPressed: () =>
                        onFix(WindowsFix.makePrivate, network: network),
                  ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Each fix asks for administrator permission.',
            style: TextStyle(color: context.palette.muted, fontSize: 12),
          ),
        ] else if (report.reachable)
          const _Line(
            'Other devices on this network can reach Datadash.',
            ok: true,
          ),
      ],
    );
  }

  static String _profiles(List<FirewallRule> rules) {
    if (rules.any((rule) => rule.profiles.isEmpty)) return 'all';
    final profiles = {for (final rule in rules) ...rule.profiles};
    return [
      for (final profile in FirewallProfile.values)
        if (profiles.contains(profile)) profileLabel(profile),
    ].join(' and ');
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text, {this.ok});

  final String text;

  /// True good, false problem, null information.
  final bool? ok;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          switch (ok) {
            true => Icons.check_circle_outline,
            false => Icons.error_outline,
            null => Icons.info_outline,
          },
          size: 18,
          color: switch (ok) {
            true => context.palette.teal,
            false => context.palette.bad,
            null => context.palette.muted,
          },
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// Opens the network check in a dialog (from the startup warning).
Future<void> showNetworkCheck(BuildContext context, AppState app) =>
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(child: NetworkCheckCard(app: app)),
        ),
      ),
    );

/// Startup self-check on Windows. Warns once per distinct problem, for
/// example after an update moved Datadash and its old rule no longer applies.
Future<void> runNetworkSelfCheck(
  BuildContext context,
  AppState app, {
  WindowsFirewall? firewall,
  Duration delay = const Duration(seconds: 4),
}) async {
  if (firewall == null && !Platform.isWindows) return;
  try {
    // Let the listener start first.
    await Future<void>.delayed(delay);
    final report = await (firewall ?? WindowsFirewall()).check();
    final file = File(p.join(app.journal.root.path, 'network-check.json'));
    if (!report.needsAttention) {
      if (await file.exists()) await file.delete();
      return;
    }
    final signature = report.signature;
    if (await file.exists()) {
      final previous = jsonDecode(await file.readAsString());
      if (previous is Map && previous['warned'] == signature) return;
    }
    await file.writeAsString(jsonEncode({'warned': signature}));
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 12),
        content: const Text(
          'Windows Firewall may stop other devices from reaching Datadash.',
        ),
        action: SnackBarAction(
          label: 'Fix',
          onPressed: () {
            if (context.mounted) unawaited(showNetworkCheck(context, app));
          },
        ),
      ),
    );
  } on Object {
    // The check is advisory; Settings → Network check shows details.
  }
}

/// Explains why [peer] cannot be reached, with steps for both devices.
Future<void> showUnreachableHelp(
  BuildContext context,
  AppState app,
  Peer peer, {
  Future<UnreachableDiagnosis> Function()? diagnose,
}) => showDialog<void>(
  context: context,
  builder: (context) =>
      _UnreachableHelp(run: diagnose ?? () => app.diagnoseUnreachable(peer)),
);

class _UnreachableHelp extends StatefulWidget {
  const _UnreachableHelp({required this.run});
  final Future<UnreachableDiagnosis> Function() run;

  @override
  State<_UnreachableHelp> createState() => _UnreachableHelpState();
}

class _UnreachableHelpState extends State<_UnreachableHelp> {
  late Future<UnreachableDiagnosis> _result = widget.run();

  @override
  Widget build(BuildContext context) => FutureBuilder<UnreachableDiagnosis>(
    future: _result,
    builder: (context, snapshot) {
      final done = snapshot.connectionState == ConnectionState.done;
      final diagnosis = done ? snapshot.data : null;
      return AlertDialog(
        title: Text(diagnosis?.title ?? 'Why can’t I connect?'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!done) ...[
                  const LinearProgressIndicator(
                    semanticsLabel: 'Checking the connection',
                  ),
                  const SizedBox(height: 12),
                  const Text('Checking the network and the device…'),
                ] else if (diagnosis == null)
                  const Text('The connection could not be checked. Try again.')
                else ...[
                  Text(diagnosis.explanation),
                  if (diagnosis.steps.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    for (final step in diagnosis.steps)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('•  '),
                            Expanded(child: Text(step)),
                          ],
                        ),
                      ),
                  ],
                  if (diagnosis.facts.isNotEmpty)
                    Theme(
                      data: Theme.of(context)
                          .copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('What Datadash checked'),
                        children: [
                          for (final fact in diagnosis.facts)
                            _Line(fact.label, ok: fact.ok),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: done
                ? () => setState(() {
                    _result = widget.run();
                  })
                : null,
            child: const Text('Check again'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      );
    },
  );
}

/// Small entry point for screens that show "unreachable".
class UnreachableHelpButton extends StatelessWidget {
  const UnreachableHelpButton({
    super.key,
    required this.app,
    required this.peer,
  });

  final AppState app;
  final Peer peer;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.help_outline),
    label: const Text('Why can’t I connect?'),
    onPressed: () => showUnreachableHelp(context, app, peer),
  );
}
