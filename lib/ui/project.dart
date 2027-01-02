import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/updates.dart';
import '../portable.dart';
import 'theme.dart';

Future<void> _external(String target) async {
  if (Platform.isAndroid || Platform.isIOS) {
    if (await platformFiles.invokeMethod<bool>('openProject', target) != true) {
      throw const FormatException();
    }
  } else {
    final proc = await Process.run(
      Platform.isMacOS
          ? '/usr/bin/open'
          : Platform.isWindows
          ? 'explorer.exe'
          : 'xdg-open',
      [target],
    );
    if (proc.exitCode != 0 && !Platform.isWindows) {
      throw const FormatException();
    }
  }
}

class ProjectPage extends StatefulWidget {
  const ProjectPage({super.key});
  @override
  State<ProjectPage> createState() => _ProjectPageState();
}

class _ProjectPageState extends State<ProjectPage> {
  late final counts = projectData('/updates/community.json');
  Future<void> visit(String link) async {
    try {
      await _external(link);
    } catch (_) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Open this link in a browser'),
          content: SelectableText(link),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: link));
                Navigator.pop(context);
              },
              child: const Text('Copy link'),
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('About Bytween')),
    body: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 44),
          children: [
            const Row(
              children: [
                BrandMark(size: 58),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Bytween',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 26,
                        ),
                      ),
                      Text('Version $appVersion  ·  MIT license'),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Surface(
              child: FutureBuilder(
                future: counts,
                builder: (context, snapshot) {
                  final data = snapshot.data;
                  final live =
                      data?['stars'] is int &&
                      data?['downloads'] is int &&
                      data?['date'] is String;
                  Widget metric(String name, int number) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        number.toString(),
                        style: TextStyle(
                          color: context.palette.accent,
                          fontSize: 32,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(name),
                    ],
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 44,
                        runSpacing: 8,
                        children: [
                          metric(
                            'GitHub stars',
                            live ? data!['stars'] as int : 131,
                          ),
                          metric(
                            'Package downloads',
                            live ? data!['downloads'] as int : 1427,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'GitHub · ${live ? data!['date'] : '2027-01-02 (release snapshot)'}. Downloads include repeat downloads across releases.',
                        style: TextStyle(color: context.palette.muted),
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 24),
            const SectionTitle('Why I built Bytween'),
            const SizedBox(height: 8),
            const Text(
              'I’m Samay, the developer behind Bytween. I wanted sending a folder from a phone to a computer to be as simple as picking the other device. And when a connection drops near the end of a large transfer, I want to pick up where it stopped.',
            ),
            const SizedBox(height: 14),
            const Text(
              'I built Bytween for people who mix devices. Android phones and TVs, Macs, Windows PCs and Linux desktops share one Send screen. The project is open source, so you can follow changes, check the transfer code and report problems on GitHub.',
            ),
            const SizedBox(height: 24),
            const SectionTitle('From Send to saved'),
            const SizedBox(height: 8),
            const Text(
              '1. Join the same local network. Add files or a folder, then choose a nearby or saved device. Use a QR code or compare device codes to verify a new connection.',
            ),
            const SizedBox(height: 12),
            const Text(
              '2. The receiver approves the request. You can allow a saved, verified device to send encrypted files automatically in Settings. Turn that permission off at any time.',
            ),
            const SizedBox(height: 12),
            const Text(
              '3. Files travel directly between devices over an encrypted connection. Bytween checks the other device’s identity and saves progress locally so interrupted transfers can resume. No file relay or account is needed.',
            ),
            const SizedBox(height: 12),
            const Text(
              '4. Follow progress in Transfers. Settings shows the destination. On Android, automatic export keeps an extra inbox copy. App lock controls startup access. It does not encrypt received files.',
            ),
            const SizedBox(height: 24),
            Surface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SectionTitle('Support Bytween'),
                  const SizedBox(height: 8),
                  const Text(
                    'If Bytween saved you a second trip through a large folder, you can buy me a coffee, star the project or tell me what went wrong. Every feature here is free.',
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        autofocus: true,
                        onPressed: () => visit(coffee),
                        icon: const Icon(Icons.coffee_outlined),
                        label: const Text('Buy me a coffee'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => visit(repository),
                        icon: const Icon(Icons.star_outline),
                        label: const Text('View on GitHub'),
                      ),
                      TextButton(
                        onPressed: () => showLicensePage(
                          context: context,
                          applicationName: 'Bytween',
                          applicationVersion: appVersion,
                        ),
                        child: const Text('Licenses'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> startupUpdate(BuildContext context, AppState app) async {
  if (!app.startupUpdates || updatePackage == null) return;
  try {
    final release = await checkRelease();
    if (!context.mounted ||
        release == null ||
        app.hasActiveTransfer ||
        !app.startupUpdates) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Bytween ${release.version} is available'),
        action: SnackBarAction(
          label: 'Review',
          onPressed: () {
            if (context.mounted) showUpdate(context, app, release);
          },
        ),
      ),
    );
  } catch (_) {
    /* An offline start should be silent. */
  }
}

Future<void> showUpdate(
  BuildContext context,
  AppState app, [
  Package? release,
]) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => UpdateDialog(app, release),
);

class UpdateDialog extends StatefulWidget {
  const UpdateDialog(this.app, this.release, {super.key});
  final AppState app;
  final Package? release;
  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  Package? package;
  File? file;
  double? fraction;
  bool busy = false;
  String status = 'Checking bytween.app…';
  @override
  void initState() {
    super.initState();
    unawaited(check());
  }

  Future<void> check() async {
    try {
      final result = widget.release ?? await checkRelease();
      if (!mounted) return;
      setState(() {
        package = result;
        status = result == null
            ? 'You’re up to date.'
            : '${result.name} · ${(result.size / 1048576).toStringAsFixed(1)} MiB\n\nDownload from GitHub and verify before opening the installer.';
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => status = 'Could not verify an update. Check your connection and try again.',
        );
      }
    }
  }

  bool get active =>
      widget.app.hasActiveTransfer ||
      widget.app.transferRecords.any((j) => j.copyStatus == 'Saving a copy…');
  Future<void> next() async {
    if (busy || package == null) return;
    if (active) {
      setState(
        () => status =
            'Finish or pause transfers and wait for exports to finish first.',
      );
      return;
    }
    setState(() => busy = true);
    try {
      if (file == null) {
        status = 'Downloading and checking the package…';
        file = await package!.download((v) {
          if (mounted && (fraction == null || v - fraction! > .01)) {
            setState(() => fraction = v);
          }
        });
        status =
            'Verified. ${portable
                ? 'Close Bytween when asked. Your portable data stays in place.'
                : Platform.isMacOS
                ? 'Open the disk image, quit Bytween and drag the app to Applications.'
                : Platform.isWindows
                ? 'Close Bytween when Setup asks, then select Retry.'
                : Platform.isLinux
                ? 'Debian opens the system installer. Portable installs keep a backup next to the app. Restart after installing.'
                : 'Confirm installation in Android. If asked, allow updates from Bytween and return here.'}';
        return;
      }
      await package!.validate(file!);
      if (!mounted) return;
      if (active) {
        status = 'Wait for the transfer to finish before installing.';
        return;
      }
      if (Platform.isAndroid) {
        if (await platformFiles.invokeMethod<bool>(
              'installUpdate',
              file!.path,
            ) !=
            true) {
          status = 'Allow installation from Bytween, return and choose Install again.';
          return;
        }
      } else if (portable) {
        await Process.start(
          file!.path,
          [],
          environment: {
            'BYTWEEN_PORTABLE_DIR': p.dirname(Platform.resolvedExecutable),
          },
          mode: ProcessStartMode.detached,
        );
      } else if (Platform.isLinux && !file!.path.endsWith('.deb')) {
        try {
          final backup = await installLinuxPortable(package!, file!);
          status =
              'Installed. Close and reopen Bytween. Previous copy saved at $backup';
          package = null;
          return;
        } on FileSystemException {
          status =
              'This folder cannot be updated in place. The verified package is in ${file!.parent.path}.';
          await _external(file!.parent.path);
          return;
        } on FormatException {
          status =
              'Custom layout. Use the verified package in ${file!.parent.path} to update manually.';
          await _external(file!.parent.path);
          return;
        }
      } else {
        await _external(file!.path);
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      status = file == null
          ? 'Download failed or did not match the signed release. Try again.'
          : 'Could not start the installer. Check system permissions or download manually from bytween.app.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          fraction = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      title: Text(
        package == null
            ? 'Bytween $appVersion'
            : 'Update to ${package!.version}',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(status),
          if (busy) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: fraction),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (package != null)
          FilledButton(
            onPressed: busy ? null : next,
            child: Text(
              file == null
                  ? 'Download'
                  : Platform.isMacOS
                  ? 'Open disk image'
                  : 'Install',
            ),
          ),
      ],
    ),
  );
}
