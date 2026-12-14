import 'package:material_ui/material_ui.dart';

import '../core/sender.dart';
import '../core/windows_firewall.dart';
import 'theme.dart';

class WindowsReceive extends StatefulWidget {
  const WindowsReceive({super.key, required this.address});

  final String? address;

  @override
  State<WindowsReceive> createState() => _WindowsReceiveState();
}

class _WindowsReceiveState extends State<WindowsReceive> {
  Future<WindowsReceiveNetwork?>? _status;
  bool _changing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant WindowsReceive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.address != widget.address) _load();
  }

  void _load() {
    final address = widget.address;
    _status = address == null ? null : readWindowsReceiveNetwork(address);
  }

  Future<void> _change(
    WindowsReceiveNetwork network,
    WindowsReceiveChange change,
  ) async {
    final address = widget.address;
    if (_changing || address == null) return;
    setState(() => _changing = true);
    try {
      final confirmation = switch (change) {
        WindowsReceiveChange.makePrivate => (
          'Make ${network.name} Private?',
          'Use this for a network you trust. Windows may make other sharing '
              'services visible on this network.',
          'Switch to Private',
        ),
        WindowsReceiveChange.allowPublic => (
          'Allow Datadash on Public networks?',
          'This allows nearby devices to connect to Datadash on '
              '${network.interfaceAlias} when receiving is on. The permission '
              'also applies on other Public networks you join with this '
              'adapter until you turn it off here.',
          'Allow Public access',
        ),
        _ => null,
      };
      if (confirmation != null) {
        final (title, body, label) = confirmation;
        final accepted = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(body),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(label),
              ),
            ],
          ),
        );
        if (accepted != true || !mounted || address != widget.address) return;
      }
      await configureWindowsReceive(address, network, change);
      if (!mounted) return;
      final message = switch (change) {
        WindowsReceiveChange.allowPrivate =>
          'Datadash’s Private firewall rule is enabled.',
        WindowsReceiveChange.makePrivate =>
          '${network.name} is Private. Datadash’s firewall rule is enabled.',
        WindowsReceiveChange.allowPublic =>
          'Datadash’s Public firewall rule is enabled on ${network.interfaceAlias}.',
        WindowsReceiveChange.blockPublic =>
          'Datadash’s Public firewall rule was removed from ${network.interfaceAlias}.',
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(userError(error))));
    } finally {
      if (mounted) {
        setState(() {
          _changing = false;
          _load();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Surface(
    child: FutureBuilder<WindowsReceiveNetwork?>(
      future: _status,
      builder: (context, snapshot) {
        final network = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        final description = switch (snapshot.connectionState) {
          ConnectionState.none =>
            'Turn on Receive to check your Windows network.',
          ConnectionState.waiting => 'Checking your Windows network…',
          _ when snapshot.hasError =>
            'Could not read the Windows network profile. Try refreshing.',
          _ when network == null =>
            'Select your Wi-Fi or Ethernet address under Manual pairing.',
          _ when network.isPublic && network.publicAllowed == true =>
            'Datadash’s Public firewall rule is enabled on this adapter.',
          _ when network.isPublic => 'Allow Datadash through the firewall, or switch a trusted network to Private.',
          _ when network.isPrivate =>
            'Allow nearby devices to connect to Datadash on Private networks.',
          _ => 'Your organization manages the firewall for this network.',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(child: SectionTitle('Windows Firewall')),
                if (_status != null)
                  IconButton(
                    tooltip: 'Refresh Windows network',
                    icon: const Icon(Icons.refresh),
                    onPressed:
                        _changing ||
                            snapshot.connectionState == ConnectionState.waiting
                        ? null
                        : () => setState(_load),
                  ),
              ],
            ),
            if (network != null)
              Text(
                '${network.name} · ${network.category == 'DomainAuthenticated' ? 'Domain' : network.category}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            const SizedBox(height: 4),
            Text(description, style: TextStyle(color: context.palette.muted)),
            if (network != null) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (network.isPrivate)
                    _button(
                      network,
                      WindowsReceiveChange.allowPrivate,
                      'Allow on private networks',
                      Icons.security_outlined,
                    ),
                  if (network.isPublic && network.publicAllowed != true)
                    _button(
                      network,
                      WindowsReceiveChange.allowPublic,
                      'Allow on public networks',
                      Icons.security_outlined,
                    ),
                  if (network.isPublic)
                    _button(
                      network,
                      WindowsReceiveChange.makePrivate,
                      'Switch to Private',
                      Icons.home_outlined,
                    ),
                  if (network.publicAllowed != false)
                    _button(
                      network,
                      WindowsReceiveChange.blockPublic,
                      'Turn off Public access',
                      Icons.lock_outline,
                    ),
                ],
              ),
            ],
          ],
        );
      },
    ),
  );

  Widget _button(
    WindowsReceiveNetwork network,
    WindowsReceiveChange change,
    String label,
    IconData icon,
  ) => OutlinedButton.icon(
    icon: Icon(icon),
    label: Text(label),
    onPressed: _changing ? null : () => _change(network, change),
  );
}
