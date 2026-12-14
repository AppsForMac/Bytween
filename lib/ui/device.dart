import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/models.dart';
import '../core/peer_diagnostics.dart';
import '../core/sender.dart';
import 'theme.dart';
import 'transfers.dart';

class DevicePage extends StatefulWidget {
  const DevicePage({
    super.key,
    required this.app,
    required this.peer,
    required this.onBack,
    required this.onSend,
    required this.onTransfers,
    required this.onQr,
    required this.hasDraft,
    required this.confirm,
  });

  final AppState app;
  final Peer peer;
  final VoidCallback onBack;
  final ValueChanged<Peer> onSend;
  final ValueChanged<String> onTransfers;
  final Future<void> Function()? onQr;
  final bool hasDraft;
  final Confirm confirm;

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  AppState get app => widget.app;
  Peer get peer => app.nearbyDevice(widget.peer.pin) ?? widget.peer;
  bool get phone => Platform.isIOS || Platform.isAndroid;
  bool busy = false;
  late Future<PeerConnectionReport> connection = app.checkPeerConnection(peer);
  Future<PeerSpeedResult>? speed;

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(userError(error))));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void check() => setState(() {
    connection = app.checkPeerConnection(peer);
    speed = null;
  });

  @override
  Widget build(BuildContext context) {
    final recent = app.allJobs.where((job) => job.peer.pin == peer.pin).take(4);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: widget.onBack,
            icon: const Icon(Icons.arrow_back, size: 18),
            label: const Text('Devices'),
          ),
        ),
        PageTitle(peer.name, 'Saved device · ${peer.host}'),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: busy ? null : () => widget.onSend(peer),
              icon: const Icon(Icons.send_outlined, size: 18),
              label: const Text('Send'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _connectionCard(),
        const SizedBox(height: 16),
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SectionTitle(
                'Recent transfers',
                trailing: TextButton(
                  onPressed: recent.isEmpty
                      ? null
                      : () => widget.onTransfers(peer.pin),
                  child: const Text('View all'),
                ),
              ),
              if (recent.isEmpty)
                const Text('No transfers with this device yet.')
              else
                for (final job in recent)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      job.incoming ? Icons.download : Icons.north_east,
                    ),
                    title: Tooltip(
                      message: job.title,
                      waitDuration: const Duration(milliseconds: 400),
                      child: Text(
                        job.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    subtitle: Text(transferStatus(context, job.state).$1),
                    onTap: () => widget.onTransfers(peer.pin),
                  ),
            ],
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: busy
                ? null
                : () => run(() async {
                    if (!await widget.confirm(
                      'Remove ${peer.name}?',
                      'Remove this device from your saved devices?',
                      'Remove device',
                    )) {
                      return;
                    }
                    await app.removeSavedDevice(peer.pin);
                    if (mounted) widget.onBack();
                  }),
            child: const Text('Remove saved device'),
          ),
        ),
      ],
    );
  }

  Widget _connectionCard() => Surface(
    child: FutureBuilder(
      future: connection,
      builder: (context, snapshot) {
        final checking = snapshot.connectionState != ConnectionState.done;
        final report = checking ? null : snapshot.data;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionTitle(
              'Connection',
              trailing: IconButton(
                onPressed: checking || busy ? null : check,
                icon: const Icon(Icons.refresh),
                tooltip: 'Check connection again',
              ),
            ),
            if (checking)
              const LinearProgressIndicator(
                semanticsLabel: 'Checking connection',
              )
            else if (report case final result?) ...[
              const Text('This device can reach the other device.'),
              Text(switch (result.inbound) {
                true => '${peer.name} can reach this device.',
                false => '${peer.name} could not reach this device.',
                null => 'The return connection could not be checked.',
              }),
              if (result.inboundMessage case final hint?) Text(hint),
            ] else
              Text(userError(snapshot.error!)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (report != null)
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => run(() async {
                            final test = app.testPeerSpeed(peer);
                            setState(() => speed = test);
                            // The result below also handles a failed test.
                            await test.then<void>(
                              (_) {},
                              onError: (Object _) {},
                            );
                          }),
                    child: const Text('Test speed between devices'),
                  ),
                if (!app.listening && !checking)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => run(() async {
                            await app.receive(true);
                            if (mounted) check();
                          }),
                    child: const Text('Turn on Receive'),
                  ),
                if (!checking &&
                    (report == null || report.inbound != true) &&
                    widget.onQr != null &&
                    (!phone || widget.hasDraft))
                  TextButton.icon(
                    onPressed: busy ? null : () => run(widget.onQr!),
                    icon: const Icon(Icons.qr_code),
                    label: Text(phone ? 'Scan receive QR' : 'Show receive QR'),
                  ),
              ],
            ),
            if (speed case final test?)
              FutureBuilder(
                future: test,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const LinearProgressIndicator(
                      semanticsLabel: 'Measuring speed',
                    );
                  }
                  if (snapshot.hasError) {
                    return Text(userError(snapshot.error!));
                  }
                  final result = snapshot.requireData;
                  return Text(
                    'Connection estimate · Send ${readableSize(result.uploadBytesPerSecond.round())}/s · Receive ${readableSize(result.downloadBytesPerSecond.round())}/s',
                  );
                },
              ),
          ],
        );
      },
    ),
  );
}
