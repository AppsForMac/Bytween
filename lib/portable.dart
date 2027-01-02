import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute, listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'core/identity.dart';
import 'ui/theme.dart';

bool get portable =>
    Platform.isWindows &&
    File(p.join(p.dirname(Platform.resolvedExecutable), 'portable.flag'))
        .existsSync();
Directory get portableRoot =>
    Directory(p.join(p.dirname(Platform.resolvedExecutable), 'BytweenData'));
// Portable v1 vaults are salt + nonce + ciphertext + MAC. Keep the same
// format when locked. Off is an explicit, distinct opt-in to a readable key.
const _plain = 'Bytween-unlocked-v1\n';
const _challenge = 'Bytween app lock v1';
const _storage = FlutterSecureStorage(
  mOptions: MacOsOptions(usesDataProtectionKeychain: false),
);
const _lockKey = 'bytween-lock-v1';

Future<List<int>> _cipher((String, List<int>, bool) request) async {
  final (password, input, encrypt) = request;
  final random = Random.secure();
  final salt = encrypt
      ? List.generate(16, (_) => random.nextInt(256))
      : input.sublist(0, 16);
  final key = await Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: 600000,
    bits: 256,
  ).deriveKeyFromPassword(password: password, nonce: salt);
  final cipher = AesGcm.with256bits();
  if (encrypt) {
    final box = await cipher.encrypt(input, secretKey: key);
    return [...salt, ...box.concatenation()];
  }
  return cipher.decrypt(
    SecretBox.fromConcatenation(
      input.sublist(16),
      nonceLength: 12,
      macLength: 16,
    ),
    secretKey: key,
  );
}

Identity _identity(List<int> data) {
  final pair = jsonDecode(utf8.decode(data)) as List;
  return Identity(pair[0] as String, pair[1] as String);
}

class AppLock {
  AppLock([this.folder]);
  final Directory? folder;
  File get _file => File(p.join(folder!.path, 'device.bin'));
  final enabled = ValueNotifier(false);
  bool first = false;
  Identity? identity;
  bool _writing = false;
  String? _stored;
  List<int>? _original;
  Future<void> read() async {
    if (folder == null) {
      _stored = await _storage.read(key: _lockKey);
      first = _stored == null;
      enabled.value = !first && _stored != 'off';
      return;
    }
    await folder!.create(recursive: true);
    first = !await _file.exists();
    if (first) return;
    final bytes = await _file.readAsBytes();
    _original = bytes;
    if (bytes.length > _plain.length &&
        ascii.decode(bytes.sublist(0, _plain.length), allowInvalid: true) ==
            _plain) {
      identity = _identity(bytes.sublist(_plain.length));
      enabled.value = false;
    } else {
      enabled.value = true;
    }
  }

  Future<void> verify(String password) async {
    if (!enabled.value) throw StateError('Lock is off');
    if (folder != null) {
      final data = await compute(_cipher, (
        password,
        await _file.readAsBytes(),
        false,
      ));
      final id = _identity(data);
      if (identity != null && id.pin != identity!.pin) {
        throw StateError('Device changed');
      }
      identity = id;
    } else {
      final clear = await compute(_cipher, (
        password,
        base64Decode(_stored!),
        false,
      ));
      if (utf8.decode(clear) != _challenge) throw const FormatException();
    }
  }

  Future<void> change(String? password, {String? current}) async {
    if (_writing) throw StateError('Busy');
    _writing = true;
    try {
      if (enabled.value) await verify(current!);
      if (password != null && password.trim().length < 12) {
        throw const FormatException();
      }
      if (folder == null) {
        final value = password == null
            ? 'off'
            : base64Encode(
                await compute(_cipher, (
                  password,
                  utf8.encode(_challenge),
                  true,
                )),
              );
        await _storage.write(key: _lockKey, value: value);
        _stored = value;
      } else {
        final Identity id =
            identity ??
            await compute<int, Identity>((_) => Identity.generate(), 0);
        final data = utf8.encode(jsonEncode([id.certificate, id.privateKey]));
        final bytes = password == null
            ? [...ascii.encode(_plain), ...data]
            : await compute(_cipher, (password, data, true));
        // Never truncate a working vault when the disk is full.
        final guard = await File('${_file.path}.guard')
            .open(mode: FileMode.append);
        try {
          await guard.lock();
          if (first
              ? await _file.exists()
              : !listEquals(_original, await _file.readAsBytes())) {
            throw StateError('Vault changed');
          }
          final temp = File('${_file.path}.new');
          try {
            await temp.writeAsBytes(bytes, flush: true);
            await temp.rename(_file.path);
            _original = bytes;
          } finally {
            if (await temp.exists()) await temp.delete();
          }
        } finally {
          await guard.close();
        }
        identity = id;
      }
      first = false;
      enabled.value = password != null;
    } finally {
      _writing = false;
    }
  }
}

Future<Identity> unlock(String password, bool create, String root) async {
  final lock = AppLock(Directory(root));
  await lock.read();
  if (create != lock.first) throw StateError('Unexpected vault state');
  if (create) {
    await lock.change(password);
  } else {
    await lock.verify(password);
  }
  return lock.identity!;
}

final appLock = AppLock(portable ? portableRoot : null);

class LaunchGate extends StatefulWidget {
  const LaunchGate({super.key, required this.open, required this.shortcuts});
  final Widget Function(Identity?) open;
  final Map<ShortcutActivator, Intent>? shortcuts;
  @override
  State<LaunchGate> createState() => _LaunchGateState();
}

class _LaunchGateState extends State<LaunchGate> {
  late Future<void> read = appLock.read();
  bool ready = false;
  @override
  Widget build(BuildContext context) {
    if (ready) return widget.open(appLock.identity);
    return MaterialApp(
      shortcuts: widget.shortcuts,
      title: 'Bytween',
      debugShowCheckedModeBanner: false,
      theme: bytweenTheme(brightness: Brightness.light),
      darkTheme: bytweenTheme(),
      home: Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: FutureBuilder(
              future: read,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return FilledButton(
                    onPressed: () => setState(() => read = appLock.read()),
                    child: const Text('Cannot read app lock. Retry'),
                  );
                }
                if (snapshot.connectionState != ConnectionState.done) {
                  return const BrandMark(size: 72);
                }
                if (!appLock.first && !appLock.enabled.value) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) setState(() => ready = true);
                  });
                  return const BrandMark(size: 72);
                }
                return LockForm(
                  lock: appLock,
                  startup: true,
                  done: () => setState(() => ready = true),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class LockForm extends StatefulWidget {
  const LockForm({
    super.key,
    required this.lock,
    required this.startup,
    required this.done,
  });
  final AppLock lock;
  final bool startup;
  final VoidCallback done;
  @override
  State<LockForm> createState() => _LockFormState();
}

class _LockFormState extends State<LockForm> {
  final pass = TextEditingController(), repeat = TextEditingController();
  bool busy = false;
  late final locked = widget.lock.enabled.value;
  late bool choice = widget.startup && !locked;
  String? error;
  @override
  void dispose() {
    pass.dispose();
    repeat.dispose();
    super.dispose();
  }

  Future<void> submit({bool skip = false}) async {
    if (busy) return;
    final password = pass.text;
    if (!locked &&
        !skip &&
        (password.trim().length < 12 || password != repeat.text)) {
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
      if (locked && widget.startup) {
        await widget.lock.verify(password);
      } else {
        await widget.lock.change(
          skip || locked ? null : password,
          current: password,
        );
      }
      if (mounted) widget.done();
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = locked
              ? 'Check your passphrase and storage access.'
              : 'Cannot save your choice. Check storage access.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 420,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.startup) ...[
          const BrandMark(size: 56),
          const SizedBox(height: 20),
        ],
        Text(
          choice
              ? 'Use app lock?'
              : locked
              ? (widget.startup ? 'Unlock Bytween' : 'Turn off app lock')
              : 'Set up app lock',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 10),
        Text(
          choice
              ? 'Ask for a passphrase when Bytween starts. You can change this in Settings.'
              : locked
              ? 'Enter your current passphrase.'
              : 'Use a passphrase you can remember. There is no reset link.',
        ),
        if (widget.lock.folder != null)
          const Text(
            'With lock off, anyone with your portable folder can use your device key. Files and history stay readable either way.',
          ),
        if (!choice) ...[
          TextField(
            controller: pass,
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: locked ? 'Passphrase' : 'Passphrase (12+ characters)',
            ),
            onSubmitted: locked ? (_) => submit() : null,
          ),
          if (!locked)
            TextField(
              controller: repeat,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Confirm passphrase',
              ),
              onSubmitted: (_) => submit(),
            ),
        ],
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            if (choice) ...[
              FilledButton(
                autofocus: true,
                onPressed: busy ? null : () => submit(skip: true),
                child: const Text('No, open directly'),
              ),
              OutlinedButton(
                onPressed: busy ? null : () => setState(() => choice = false),
                child: const Text('Yes, set up lock'),
              ),
            ] else ...[
              FilledButton(
                onPressed: busy ? null : () => submit(),
                child: Text(
                  busy
                      ? 'Please wait…'
                      : locked
                      ? (widget.startup ? 'Unlock' : 'Turn off')
                      : 'Enable app lock',
                ),
              ),
              if (!widget.startup || !locked)
                TextButton(
                  onPressed: busy
                      ? null
                      : () {
                          if (!widget.startup) {
                            Navigator.pop(context);
                          } else {
                            pass.clear();
                            repeat.clear();
                            setState(() {
                              choice = true;
                              error = null;
                            });
                          }
                        },
                  child: const Text('Cancel'),
                ),
            ],
          ],
        ),
      ],
    ),
  );
}

class LockTile extends StatelessWidget {
  const LockTile({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: appLock.enabled,
    builder: (context, on, _) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('App lock'),
      subtitle: Text(
        on
            ? 'Ask for a passphrase at startup.'
            : 'Open directly without a passphrase.',
      ),
      value: on,
      onChanged: (_) => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          scrollable: true,
          content: LockForm(
            lock: appLock,
            startup: false,
            done: () => Navigator.pop(context),
          ),
        ),
      ),
    ),
  );
}
