import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'core/identity.dart';

bool get portable =>
    Platform.isWindows &&
    File(p.join(p.dirname(Platform.resolvedExecutable), 'portable.flag'))
        .existsSync();
Directory get portableRoot =>
    Directory(p.join(p.dirname(Platform.resolvedExecutable), 'BytweenData'));
File get _vault => File(p.join(portableRoot.path, 'device.bin'));

// Send only values to the worker. A closure in the widget can capture
// controllers and other UI objects that must stay on the main isolate.
Future<Identity> unlock(String password, bool create, String root) =>
    compute(_openVault, (password, create, root));

Future<Identity> _openVault((String, bool, String) request) async {
  final (password, create, root) = request;
  await Directory(root).create(recursive: true);
  final file = File(p.join(root, 'device.bin'));
  final random = Random.secure();
  final bytes = create
      ? List.generate(16, (_) => random.nextInt(256))
      : await file.readAsBytes();
  final key = await Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 600000,
    bits: 256,
  ).deriveKeyFromPassword(password: password, nonce: bytes.sublist(0, 16));
  final cipher = AesGcm.with256bits();
  if (!create) {
    final box = SecretBox.fromConcatenation(
      bytes.sublist(16),
      nonceLength: 12,
      macLength: 16,
    );
    final data = jsonDecode(
      utf8.decode(await cipher.decrypt(box, secretKey: key)),
    ) as List;
    return Identity(data[0] as String, data[1] as String);
  }
  final id = Identity.generate();
  final box = await cipher.encrypt(
    utf8.encode(jsonEncode([id.certificate, id.privateKey])),
    secretKey: key,
  );
  await file.create(exclusive: true);
  await file.writeAsBytes([...bytes, ...box.concatenation()], flush: true);
  return id;
}

class PortableUnlock extends StatefulWidget {
  const PortableUnlock(this.onReady, {super.key});
  final void Function(Identity) onReady;
  @override
  State<PortableUnlock> createState() => _UnlockState();
}

class _UnlockState extends State<PortableUnlock> {
  final password = TextEditingController();
  final confirm = TextEditingController();
  final create = !_vault.existsSync();
  bool busy = false;
  String? error;
  @override
  void dispose() {
    password.dispose();
    confirm.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    final pass = password.text;
    final first = create;
    if (first && (pass.length < 12 || confirm.text != pass)) {
      setState(
        () => error = 'Use at least 12 characters and match both entries.',
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final id = await unlock(pass, first, portableRoot.path);
      if (mounted) widget.onReady(id);
    } catch (failure) {
      if (mounted) {
        setState(() {
          busy = false;
          error = first
              ? 'Could not create a device key (${failure.runtimeType}). Extract the ZIP to a writable folder.'
              : 'Check your passphrase and access to BytweenData.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Bytween Portable', style: TextStyle(fontSize: 26)),
                const Text(
                  'Your passphrase protects the device key. Files and history remain readable. Keep the whole folder private.',
                ),
                TextField(
                  controller: password,
                  autofocus: true,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: create
                        ? 'Create a passphrase (12+ characters)'
                        : 'Passphrase',
                  ),
                  onSubmitted: create ? null : (_) => submit(),
                ),
                if (create)
                  TextField(
                    controller: confirm,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Confirm passphrase',
                    ),
                    onSubmitted: (_) => submit(),
                  ),
                if (error != null) Text(error!),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: busy ? null : submit,
                  child: Text(
                    busy
                        ? 'Please wait…'
                        : create
                        ? 'Create device identity'
                        : 'Unlock',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
