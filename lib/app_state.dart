import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart'; // v3 speed

import 'core/identity.dart';
import 'portable.dart';
import 'core/file_staging.dart';

import 'dart:isolate';

import 'ui/collection.dart';
import 'core/journal.dart';
import 'core/lan_beacon.dart';
import 'core/linux_discovery.dart';
import 'core/models.dart';
import 'core/peer_diagnostics.dart';
import 'core/pickup.dart';
import 'core/receiver.dart';
import 'core/sender.dart';

const platformFiles = MethodChannel('io.github.appsformac.bytween/files');
const _reconnectDelays = [5, 10, 20, 40, 80];

class AppState extends ChangeNotifier {
  AppState(this.journal, this.identity, this.jobs, this.name, this.allowPlain) {
    receiver = Receiver(
      identity: identity,
      journal: journal,
      jobs: jobs,
      deviceName: () => name,
      allowPlain: () => allowPlain,
      diagnosticPeerAllowed: verified.contains,
      onUpdate: () {
        if (!_disposed) notifyListeners();
      },
      onProgress: _reportProgress,
      onOffer: _shellOffer,
      prepareCopy: _prepareCopy,
    );
    sender = Sender(
      journal,
      () => name,
      identity,
      () {
        if (_disposed) return;
        notifyListeners();
      },
      openSource: _openSource,
      onProgress: _reportProgress,
    );
    receiver.onInvitePaired = (peer) {
      if (isDeviceSaved(peer.pin)) return;
      unawaited(saveVerifiedDevice(peer).catchError((Object _) {}));
    };
  }

  final Journal journal;
  final Identity identity;
  final List<Job> jobs;
  late final Receiver receiver;
  late final Sender sender;

  // Byte counts do not change the peer list, offer queue or job ordering.
  // Keep them off the general notification path, including the OS wake lock.
  final transferProgress = ValueNotifier<int>(0);
  void _reportProgress() {
    if (!_disposed) transferProgress.value++;
  }

  Map<String, bool> _nearbyReceivers = {};
  String name;
  bool allowPlain;
  final collection = ValueNotifier<Collection>(Collection.initial);
  Future<void> setCollection(Collection choice) async {
    collection.value = choice;
    await _saveSettings();
    notifyListeners();
  }

  final appearance = ValueNotifier<String>('system');
  Future<void> setAppearance(String mode) async {
    if (!const {'system', 'light', 'dark'}.contains(mode)) return;
    appearance.value = mode;
    await _saveSettings();
    notifyListeners();
  }

  bool startupUpdates = false;

  Future<void> setStartupUpdates(bool enabled) async {
    final previous = startupUpdates;
    startupUpdates = enabled;
    try {
      await _saveSettings();
    } catch (_) {
      startupUpdates = previous;
      rethrow;
    }
    notifyListeners();
  }

  bool desktopDockEnabled = false;
  ReceiveOffer? offer;
  String? discoveryNotice;
  nsd.Discovery? _discovery;
  nsd.Registration? _advertisement;
  LinuxDiscovery? _linuxDiscovery;
  StreamSubscription<void>? _linuxUpdates;
  DBusClient? _linuxRegistration;
  late final _beacon = LanBeacon(identity.pin, _updatePeers);
  bool _discovering = false;
  bool _changingReceiver = false;
  bool _drainingQueue = false;
  bool _disposed = false;
  bool _reconnecting = false;
  Timer? _reconnectTimer;
  DateTime? _reconnectAt;
  final _reconnectAttempts = <String, int>{};
  List<Peer> nearby = [];
  Map<String, List<Peer>> _nearbyEndpoints = {};
  List<String> addresses = [];
  Map<String, String> addressInterfaces = {};
  int addressIndex = 0;
  ({String value, DateTime expires})? qr;
  Timer? _qrTimer;
  Future<void> _settingsWrite = Future<void>.value();
  final verified = <String>{};
  final _automatic = <String>{};
  String? _androidTarget;
  String? _androidLabel;
  String? get androidLabel => _androidLabel;
  bool get hasCustomFolder =>
      journal.selectedFolder != null || _androidTarget != null;

  bool autoAccepts(String pin) =>
      verified.contains(pin) && isDeviceSaved(pin) && _automatic.contains(pin);

  Future<void> setAutoAccept(String pin, bool enabled) async {
    if (enabled) {
      if (!verified.contains(pin) ||
          !isDeviceSaved(pin) ||
          pin == identity.pin) {
        throw const TransferException('Save and verify this device first.');
      }
      _automatic.add(pin);
    } else {
      _automatic.remove(pin);
    }
    try {
      await _saveSettings();
    } catch (_) {
      _automatic.remove(pin);
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> setSaveFolder(String? path) async {
    final previous = journal.selectedFolder;
    Directory? selected;
    if (path != null) {
      if (!p.isAbsolute(path) || !await Directory(path).exists()) {
        throw const TransferException('Choose an existing folder.');
      }
      selected = Directory(await Directory(path).resolveSymbolicLinks());
      final probe = await selected.createTemp('.bytween-check-');
      await probe.delete();
      if (p.equals(selected.path, journal.defaultFolder.path)) selected = null;
    }
    journal.selectedFolder = selected;
    try {
      await _saveSettings();
    } catch (_) {
      journal.selectedFolder = previous;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> setAndroidFolder(String? target, String? label) async {
    final previous = _androidTarget;
    final previousLabel = _androidLabel;
    _androidTarget = target;
    _androidLabel = label;
    try {
      await _saveSettings();
    } catch (_) {
      _androidTarget = previous;
      _androidLabel = previousLabel;
      rethrow;
    }
    notifyListeners();
    if (previous != target && previous != null && previous != 'downloads') {
      try {
        await platformFiles.invokeMethod<void>('releaseSaveFolder', {
          'uri': previous,
          'documents': journal.documents.path,
        });
      } on PlatformException {
        // Android may already have revoked access.
      }
    }
  }

  Future<void> Function()? _prepareCopy(Job job) {
    final target = _androidTarget;
    final label = _androidLabel;
    if (target == null || label == null) return null;
    job.copyStatus = 'Saving a copy…';
    return () async {
      try {
        final saved = await platformFiles.invokeMethod<String>('saveReceived', {
          'source': journal.destination(job).path,
          'uri': target,
        });
        if (saved == null) throw const FileSystemException();
        job.copyStatus =
            'Copy saved in ${target == 'downloads' ? saved : label}';
      } catch (_) {
        job.copyStatus =
            'Could not copy to $label. Files are in the inbox. Use Export files to retry.';
      }
      if (!_disposed) notifyListeners();
      try {
        await journal.write(job);
      } on FileSystemException {
        // The original transfer was already committed to the private inbox.
      }
    };
  }

  final _savedDevices = <String, Peer>{};

  List<Peer> get savedDevices =>
      _savedDevices.values.toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  Peer? nearbyDevice(String pin) => _nearbyEndpoints[pin]?.firstOrNull;

  Future<Peer> connect(
    Peer peer, {
    required bool useDiscoveredAddresses,
  }) async {
    if (!useDiscoveredAddresses) {
      return noteVerified(await recheckPeer(peer));
    }
    return noteVerified(
      await probeNearbyPeer(peer, [
        ?_savedDevices[peer.pin],
        ...?_nearbyEndpoints[peer.pin],
      ]),
    );
  }

  Future<PeerConnectionReport> checkPeerConnection(Peer peer) async {
    final endpoint = await connect(peer, useDiscoveredAddresses: true);
    if (!verified.contains(endpoint.pin)) {
      return PeerConnectionReport(
        endpoint,
        inboundMessage: 'Verify this device to test the return connection.',
      );
    }
    return PeerDiagnostics(identity).check(endpoint, receiver.port);
  }

  Future<PeerSpeedResult> testPeerSpeed(Peer peer) async {
    if (!verified.contains(peer.pin)) {
      throw const TransferException(
        'Verify the device before testing speed.',
        403,
      );
    }
    final endpoint = await connect(peer, useDiscoveredAddresses: true);
    return PeerDiagnostics(identity).speed(endpoint);
  }

  bool isDeviceSaved(String pin) => _savedDevices.containsKey(pin);

  bool get listening => receiver.port != null && receiver.acceptTransfers;
  bool get supportsNativeImport => Platform.isAndroid || Platform.isIOS;
  bool get hasActiveTransfer =>
      jobs.any(sender.isRunning) ||
      receiver.jobs.values.any((job) => job.state == JobState.receiving);

  Future<void> pauseActiveTransfers() async {
    for (final job
        in jobs
            .where((job) => sender.isRunning(job) || isReconnecting(job))
            .toList()) {
      await pauseSend(job);
    }
    for (final job
        in receiver.jobs.values
            .where((job) => job.state == JobState.receiving)
            .toList()) {
      if (job.state == JobState.receiving) await receiver.setPaused(job, true);
    }
  }

  String get verificationCode =>
      Peer(name, '127.0.0.1', defaultPort, identity.pin).code;
  String? get address => addresses.isEmpty ? null : addresses[addressIndex];
  Peer? get local => address == null || !listening
      ? null
      : Peer(name, address!, receiver.port!, identity.pin);
  Iterable<Job> get _transfers =>
      jobs.where((job) => !job.incoming).followedBy(receiver.jobs.values);

  static int _newestFirst(Job a, Job b) => b.created.compareTo(a.created);

  /// Live, unsorted source for the Transfers page, including incoming jobs.
  Iterable<Job> get transferRecords => _transfers;

  Iterable<Job> get allJobs => _transfers.toList()..sort(_newestFirst);

  // Progress and navigation refresh repeatedly. Only sort the jobs the dock
  // displays. A paused/interrupted job must still be reachable from the dock.
  List<Job> get dockJobs =>
      _transfers.where((job) => !job.state.terminal).toList()
        ..sort(_newestFirst);

  // A broken preferences file must not block access to the inbox. Keep the
  // original bytes before replacing it, and never regenerate device identity.
  static Future<Map<String, dynamic>> _readPreferences(File file) async {
    if (!await file.exists()) return {};
    final bytes = await file.readAsBytes();
    try {
      final data = jsonDecode(utf8.decode(bytes));
      if (data is Map<String, dynamic>) return data;
    } on FormatException {
      // Truncated JSON and invalid UTF-8 both need the same recovery.
    }
    final backup = File('${file.path}.damaged-${secret(9)}');
    await backup.create(exclusive: true);
    await backup.writeAsBytes(bytes, flush: true);
    final safe = <String, dynamic>{'receive': false};
    await saveJson(file, safe);
    return safe;
  }

  static Future<AppState> load({Identity? portableIdentity}) async {
    final isPortable = portable;
    if (isPortable && portableIdentity == null) {
      throw StateError("Unlock portable identity first");
    }
    final support = isPortable
        ? portableRoot
        : Platform.isWindows
        ? await getApplicationCacheDirectory()
        : await getApplicationSupportDirectory();
    // Keep the established storage directory when upgrading installed copies.
    final root = isPortable
        ? support
        : Directory(p.join(support.path, 'Bytween'));
    final documents = Platform.isIOS
        ? await getApplicationDocumentsDirectory()
        : root;
    final received = Directory(p.join(documents.path, 'Received'));
    final journal = Journal(root, received);
    const storage = FlutterSecureStorage(
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    );
    const identityKey = 'bytween-identity-v1';
    // Preserve portable unlock and mobile backup ordering.
    final parallelRead =
        portableIdentity == null &&
        (Platform.isWindows || Platform.isMacOS || Platform.isLinux);
    String? existing;
    if (parallelRead) {
      existing = await journal.initializeWith<String?>(
        () => storage.read(key: identityKey),
      );
    } else {
      await journal.initialize();
    }
    if (Platform.isIOS) {
      await platformFiles.invokeMethod<void>('excludeFromBackup', [
        root.path,
        received.path,
      ]);
    }
    final Identity identity;
    if (portableIdentity != null) {
      identity = portableIdentity;
    } else {
      final saved = parallelRead
          ? existing
          : await storage.read(key: identityKey);
      if (saved == null) {
        identity = await compute((_) => Identity.generate(), 0);
        await storage.write(
          key: identityKey,
          value: jsonEncode({
            'cert': identity.certificate,
            'key': identity.privateKey,
          }),
        );
      } else {
        final data = jsonDecode(saved) as Map<String, dynamic>;
        identity = Identity(data['cert'] as String, data['key'] as String);
      }
    }
    final prefs = File(p.join(root.path, 'settings.json'));
    final config = await _readPreferences(prefs);
    final name = config['name'];
    late final host = Platform.localHostname.split('.').first.trim();
    final state = AppState(
      journal,
      identity,
      await journal.read(
        // All platforms now stage clipboard drafts in the imports directory.
        cleanDrafts: true,
        cleanDocuments: !Platform.isAndroid
            ? null
            : (retained) async {
                try {
                  await platformFiles.invokeMethod<void>(
                    'cleanDocumentDrafts',
                    {'root': journal.documents.path, 'keep': retained.toList()},
                  );
                } on PlatformException {
                  // A locked draft can be retried on the next launch.
                }
              },
      ),
      name is String && name.trim().isNotEmpty && name.length <= 80
          ? name
          : (host.isEmpty ? 'Bytween device' : host.charactersSafe(60)),
      false,
    );
    state.startupUpdates = config['startupUpdates'] == true;
    final verified = config['verified'];
    if (verified is List) {
      state.verified.addAll(verified.whereType<String>().where(isPin));
    }
    // Previous releases wrote true even when the user never chose the dock.
    state.desktopDockEnabled = config['experimentalDockEnabled'] == true;
    if (config['appearance'] case 'light' || 'dark') {
      state.appearance.value = config['appearance'] as String;
    }
    if (config['collection'] case final String key) {
      state.collection.value = Collection.read(key);
    }
    state._readShellSettings(config);
    final savedDevices = config['savedDevices'];
    if (savedDevices is List) {
      for (final value in savedDevices.whereType<Map<String, dynamic>>()) {
        try {
          final peer = Peer.fromJson(value);
          if (peer.pin != identity.pin && state.verified.contains(peer.pin)) {
            state._savedDevices[peer.pin] = state._rememberable(peer);
          }
        } on FormatException {
          continue;
        } on TypeError {
          continue;
        }
      }
    }
    final automatic = config['autoAccept'];
    if (automatic is List) {
      state._automatic.addAll(
        automatic.whereType<String>().where(state.isDeviceSaved),
      );
    }
    if (Platform.isAndroid) {
      final target = config['androidTarget'];
      final label = config['androidLabel'];
      if (target is String &&
          label is String &&
          (target == 'downloads' || target.startsWith('content://'))) {
        state._androidTarget = target;
        state._androidLabel = label;
      } else if (config['inboxOnly'] != true && target == null) {
        // Older versions did not record an explicit Inbox only choice.
        // Never publish a previously private inbox on upgrade.
        if (config.isEmpty &&
            await platformFiles.invokeMethod<bool>('supportsDownloads') ==
                true) {
          state._androidTarget = 'downloads';
          state._androidLabel = 'Downloads/Bytween';
        }
      }
    } else if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      if (!isPortable) {
        try {
          await journal.configureDownloads(await getDownloadsDirectory());
        } on UnsupportedError {
          // Some platform providers explicitly lack a Downloads lookup.
          // Keep the private inbox and still restore any custom folder.
        } on Exception {
          // Some desktops have no registered Downloads directory.
        }
      }
      final folder = config['saveFolder'];
      // Only Windows and Linux persist custom paths. A Mac sandbox
      // cannot restore arbitrary folder access from a path alone.
      if (!Platform.isMacOS && folder is String && p.isAbsolute(folder)) {
        journal.selectedFolder = Directory(folder);
      }
    }
    state._scheduleReconnect();
    return state;
  }

  Future<void> updateSettings({String? deviceName, bool? allowPlain}) async {
    if (deviceName != null) {
      if (deviceName.trim().isEmpty ||
          deviceName.trim().length > 32 ||
          utf8.encode(deviceName.trim()).length > 48) {
        throw const TransferException(
          'Enter a device name of up to 32 characters and 48 bytes.',
        );
      }
      final changed = name != deviceName.trim();
      name = deviceName.trim();
      if (changed && listening) {
        await _unadvertise();
        await _advertise();
        refreshQr();
      }
    }
    if (allowPlain != null) this.allowPlain = allowPlain;
    await _saveSettings();
    notifyListeners();
  }

  Future<void> _saveSettings() {
    final data = {
      'name': name,
      'startupUpdates': startupUpdates,
      'allowPlain': allowPlain,
      'experimentalDockEnabled': desktopDockEnabled,
      'appearance': appearance.value,
      'collection': collection.value.name,
      ..._shellSettings(),
      'verified': verified.toList(),
      'autoAccept': _automatic.toList(),
      if (journal.selectedFolder != null)
        'saveFolder': journal.selectedFolder!.path,
      if (Platform.isAndroid && _androidTarget == null) 'inboxOnly': true,
      if (_androidTarget != null) 'androidTarget': _androidTarget,
      if (_androidLabel != null) 'androidLabel': _androidLabel,
      'savedDevices': savedDevices.map((peer) => peer.toJson()).toList(),
    };
    final previous = _settingsWrite;
    _settingsWrite = () async {
      try {
        await previous;
      } catch (_) {
        // A failed write does not block the next change.
      }
      await saveJson(File(p.join(journal.root.path, 'settings.json')), data);
    }();
    return _settingsWrite;
  }

  Future<void> trust(Peer peer) async {
    verified.add(peer.pin);
    if (isDeviceSaved(peer.pin)) _savedDevices[peer.pin] = _rememberable(peer);
    await _saveSettings();
    notifyListeners();
  }

  Future<void> setDesktopDockEnabled(bool enabled) async {
    desktopDockEnabled = enabled;
    await _saveSettings();
    notifyListeners();
  }

  Peer _rememberable(Peer peer) =>
      Peer(peer.name, peer.host, peer.port, peer.pin);

  Future<void> saveDevice(Peer peer) async {
    if (!verified.contains(peer.pin) || peer.pin == identity.pin) {
      throw const TransferException('Verify this device before saving it.');
    }
    final endpoint = await probePeer(peer.host, peer.port, pin: peer.pin);
    if (!verified.contains(peer.pin)) {
      throw const TransferException('Verify this device before saving it.');
    }
    _savedDevices[peer.pin] = endpoint;
    await _saveSettings();
    notifyListeners();
  }

  Future<void> removeSavedDevice(String pin) async {
    _automatic.remove(pin);
    _savedDevices.remove(pin);
    await _saveSettings();
    notifyListeners();
  }

  Future<void> forgetDevices() async {
    _automatic.clear();
    verified.clear();
    _savedDevices.clear();
    await _saveSettings();
    notifyListeners();
  }

  bool acceptsTransfers(String pin) => _nearbyReceivers[pin] ?? true;
  Map<String, int> _nearbyVersions = {};
  int? protocolVersion(String pin) => _nearbyVersions[pin];
  Future<void> saveVerifiedDevice(Peer peer) async {
    if (peer.pin == identity.pin || !isPin(peer.pin)) {
      throw const TransferException('This device cannot be saved.');
    }
    verified.add(peer.pin);
    _savedDevices[peer.pin] = _rememberable(peer);
    await _saveSettings();
    notifyListeners();
  }

  Future<void> _startListener({int? port}) async {
    try {
      await receiver.start(port: port ?? defaultPort);
    } on SocketException {
      await receiver.start(port: 0);
    }
  }

  Future<void> discover({bool refresh = false}) async {
    if (_discovering) return;
    _discovering = true;
    unawaited(_beacon.refresh().catchError((_) {}));
    try {
      if (_linuxDiscovery != null) {
        if (!refresh) return;
        await _linuxUpdates?.cancel();
        await _linuxDiscovery?.close();
        _linuxDiscovery = null;
      }
      if (_discovery != null) {
        if (!refresh) return;
        final previous = _discovery!;
        _discovery = null;
        previous.removeListener(_updatePeers);
        await nsd.stopDiscovery(previous);
      }
      discoveryNotice = null;
      nearby = [];
      _nearbyEndpoints = {};
      if (Platform.isLinux) {
        final discovery = await LinuxDiscovery.start(serviceType);
        _linuxDiscovery = discovery;
        _linuxUpdates = discovery.changes.listen((_) => _updatePeers());
        _updatePeers();
        return;
      }
      final discovery = await nsd.startDiscovery(
        serviceType,
        ipLookupType: nsd.IpLookupType.v4,
      );
      _discovery = discovery;
      discovery.addListener(_updatePeers);
      _updatePeers();
    } catch (_) {
      discoveryNotice =
          'Automatic discovery is unavailable. Scan a QR or enter an address.';
      notifyListeners();
    } finally {
      _discovering = false;
    }
  }

  void _updatePeers() {
    if (_disposed) return;
    final adverts = <String, List<DiscoveryAdvert>>{};
    for (final service
        in _linuxDiscovery?.services ??
            _discovery?.services ??
            <nsd.Service>[]) {
      final pin = utf8.decode(service.txt?['pin'] ?? [], allowMalformed: true);
      if (pin == identity.pin || !isPin(pin)) continue;
      final name = utf8.decode(service.txt?['n'] ?? [], allowMalformed: true);
      final port = service.port;
      if (name.isEmpty ||
          name.length > 80 ||
          port == null ||
          port < 1 ||
          port > 65535) {
        continue;
      }
      final advertised = service.txt?['ips'];
      final hosts = {
        for (final address in service.addresses ?? <InternetAddress>[])
          address.address,
        if (advertised != null && advertised.length <= 127)
          ...utf8.decode(advertised, allowMalformed: true).split(','),
      };
      String text(String key) =>
          utf8.decode(service.txt?[key] ?? [], allowMalformed: true);
      notePeerPlatform(pin, text('os'));
      (adverts[pin] ??= []).add((
        name: name,
        port: port,
        hosts: [
          for (final host in hosts)
            if (isLocal(host) && !host.startsWith('127.')) host,
        ],
        version: int.tryParse(text('v')) ?? 1,
        receives: text('rx') != '0',
      ));
    }
    for (final hint in _beacon.hints) {
      final peer = hint.peer;
      if (peer.pin == identity.pin) continue;
      if (!adverts.containsKey(peer.pin)) notePeerPlatform(peer.pin, hint.os);
      (adverts[peer.pin] ??= []).add((
        name: peer.name,
        port: peer.port,
        hosts: [peer.host],
        version: 2,
        receives: hint.receives,
      ));
    }
    final previous = _nearbyEndpoints;
    final merged = mergeAdverts(adverts);
    _nearbyReceivers = merged.sharing;
    _nearbyVersions = merged.versions;
    _nearbyEndpoints = merged.endpoints;
    nearby =
        _nearbyEndpoints.values.map((endpoints) => endpoints.first).toList()
          ..sort((a, b) => a.name.compareTo(b.name));
    for (final job in jobs.where((job) => job.autoResume)) {
      final old = previous[job.peer.pin] ?? const [];
      final current = _nearbyEndpoints[job.peer.pin] ?? const [];
      if (current.any(
        (peer) => !old.any(
          (other) => other.host == peer.host && other.port == peer.port,
        ),
      )) {
        _reconnectAttempts.remove(job.id);
      }
    }
    _scheduleReconnect();
    notifyListeners();
  }

  Future<void> receive(bool enabled) async {
    _rememberReceive(enabled);
    if (_changingReceiver || listening == enabled) return;
    _changingReceiver = true;
    try {
      if (enabled) {
        receiver.acceptTransfers = true;
        if (receiver.port == null) {
          await _startListener();
        } else {
          await _unadvertise();
        }
        await refreshAddresses();
        refreshQr();
        await _advertise();
      } else {
        _qrTimer?.cancel();
        qr = null;
        await _unadvertise();
        await receiver.stop();
      }
    } finally {
      _changingReceiver = false;
      notifyListeners();
    }
  }

  Future<void> _advertise() async {
    if (receiver.port case final port?) {
      _beacon.publish(name, port, receiver.acceptTransfers);
    }
    try {
      final service = nsd.Service(
        name: '${name.charactersSafe(48)} · ${identity.pin.substring(0, 6)}',
        type: serviceType,
        port: receiver.port,
        txt: {
          'n': Uint8List.fromList(utf8.encode(name)),
          'pin': Uint8List.fromList(utf8.encode(identity.pin)),
          'v': Uint8List.fromList(utf8.encode('2')),
          'os': Uint8List.fromList(utf8.encode(Platform.operatingSystem)),
          'rx': Uint8List.fromList(
            utf8.encode(receiver.acceptTransfers ? '1' : '0'),
          ),
          if (addresses.isNotEmpty)
            'ips': Uint8List.fromList(
              utf8.encode(addresses.take(maxDiscoveryAddresses).join(',')),
            ),
        },
      );
      if (Platform.isLinux) {
        _linuxRegistration = await registerLinuxService(service);
      } else {
        _advertisement = await nsd.register(service);
      }
    } catch (_) {
      discoveryNotice =
          'Automatic discovery is unavailable. Use the receiver QR or address.';
    }
  }

  Future<void> _unadvertise() async {
    _beacon.withdraw();
    final linux = _linuxRegistration;
    _linuxRegistration = null;
    await linux?.close();
    final registration = _advertisement;
    _advertisement = null;
    if (registration != null) {
      try {
        await nsd.unregister(registration);
      } catch (_) {
        // The listener still shuts down if platform discovery is unavailable.
      }
    }
  }

  Future<void> refreshAddresses() async {
    final previous = address;
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    addressInterfaces = {
      for (final adapter in interfaces)
        for (final ip in adapter.addresses)
          if (isLocal(ip.address) && !ip.isLoopback) ip.address: adapter.name,
    };
    addresses = addressInterfaces.keys.toList()
      ..sort(
        (a, b) =>
            _addressPriority(addressInterfaces[a]!)
                .compareTo(_addressPriority(addressInterfaces[b]!)),
      );
    final match = addresses.indexOf(previous ?? '');
    addressIndex = match < 0 ? 0 : match;
    notifyListeners();
  }

  Future<void> refreshNetwork() async {
    final previous = addresses;
    await refreshAddresses();
    if (listening && !_changingReceiver && !listEquals(previous, addresses)) {
      refreshQr();
      await _unadvertise();
      await _advertise();
    }
    await discover(refresh: true);
  }

  void refreshQr({int? index}) {
    if (index != null) addressIndex = index;
    _qrTimer?.cancel();
    final host = address;
    qr = listening && host != null ? receiver.invite(host) : null;
    if (qr != null) {
      _qrTimer = Timer(const Duration(minutes: 2), () {
        qr = null;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<List<String>> importMobile({required bool folder}) async {
    final target = Directory(p.join(journal.imports.path, secret()));
    final documents = Directory(
      p.join(journal.documents.path, p.basename(target.path)),
    );
    try {
      final paths = await platformFiles.invokeListMethod<String>(
        folder ? 'importFolder' : 'importFiles',
        Platform.isAndroid
            ? {'target': target.path, 'documents': documents.path}
            : target.path,
      );
      return paths ?? [];
    } on PlatformException catch (error) {
      if (await target.exists()) await target.delete(recursive: true);
      if (await documents.exists()) await documents.delete(recursive: true);
      throw TransferException(
        error.message ?? 'The selected items could not be opened.',
      );
    }
  }

  Future<List<String>?> takeSharedItems({
    Future<void> Function(String)? onText,
  }) async {
    final id = secret();
    final target = p.join(journal.imports.path, id);
    final documents = p.join(journal.documents.path, id);
    try {
      final value = await platformFiles.invokeMapMethod<String, dynamic>(
        'takeSharedItems',
        {'target': target, 'documents': documents},
      );
      if (value == null) return null;
      if (value['text'] case final String text) {
        await onText?.call(text);
        return null;
      }
      return List<String>.from(value['paths'] as List? ?? []);
    } on PlatformException catch (error) {
      for (final path in [target, documents]) {
        final folder = Directory(path);
        if (await folder.exists()) await folder.delete(recursive: true);
      }
      throw TransferException(
        error.message ?? 'The shared items could not be opened.',
      );
    }
  }

  bool _documentSource(String path) =>
      Platform.isAndroid && p.isWithin(journal.documents.path, path);

  Future<SourceLease> _openSource(String path) async {
    if (!_documentSource(path)) return (file: File(path), close: null);
    try {
      final fd = await platformFiles.invokeMethod<int>(
        'openDocumentSource',
        path,
      );
      if (fd == null || fd < 0) {
        throw const FileSystemException('Document descriptor is unavailable');
      }
      return (
        file: File('/proc/self/fd/$fd'),
        close: () =>
            platformFiles.invokeMethod<void>('closeDocumentSource', fd),
      );
    } on PlatformException {
      throw const TransferException(
        'The selected file is unavailable. Restore access to it and resume, or select it again.',
      );
    }
  }

  Future<FileStat> _statSource(String path) async {
    final lease = await _openSource(path);
    try {
      return await lease.file.stat();
    } finally {
      await lease.close?.call();
    }
  }

  Future<List<String>> stageMac(List<String> paths) async {
    if (!Platform.isMacOS || paths.isEmpty) return paths;
    final target = await Directory(p.join(journal.imports.path, secret()))
        .create();
    try {
      return await Isolate.run(() async {
        final manifest = await buildManifest(paths);
        for (final entry in manifest) {
          final path = safePath(target.path, entry.path);
          if (entry.directory) {
            await Directory(path).create();
          } else {
            if (!tryClone(entry.source!, path)) {
              await File(entry.source!).copy(path);
            }
          }
        }
        return manifest
            .where((e) => !e.path.contains('/'))
            .map((e) => safePath(target.path, e.path))
            .toList();
      });
    } catch (_) {
      await target.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> removeUnusedImport(String path) async {
    if (_documentSource(path)) {
      await platformFiles.invokeMethod<void>('releaseDocumentSource', {
        'path': path,
        'root': journal.documents.path,
      });
      return;
    }
    if (!p.isWithin(journal.imports.path, path)) return;
    // Each staged selection is exclusively owned by the send draft until queued.
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        await Directory(path).delete(recursive: true);
      } else if (type == FileSystemEntityType.file) {
        await File(path).delete();
      }
      final parent = Directory(p.dirname(path));
      if (p.isWithin(journal.imports.path, parent.path) &&
          await parent.exists() &&
          await parent.list().isEmpty) {
        await parent.delete();
      }
    } on PathNotFoundException {
      // Transfer completion and history cleanup can remove the same staging folder.
    }
  }

  Future<Job> createJob(
    Peer peer,
    List<String> selection,
    bool encrypted, {
    bool receiverConnects = false,
    bool queued = false,
  }) async {
    if (queued && (receiverConnects || !_savedDevices.containsKey(peer.pin))) {
      throw const TransferException(
        'Save a verified device before queuing a transfer.',
      );
    }
    if (!queued && _transfers.where(sender.isRunning).take(2).length == 2) {
      throw const TransferException(
        'Pause an active send before starting another.',
      );
    }
    final entries = await buildManifest(
      selection,
      statSource: Platform.isAndroid ? _statSource : null,
    );
    final job = await sender.create(
      peer,
      entries,
      encrypted: encrypted,
      receiverConnects: receiverConnects,
      queued: queued,
    );
    jobs.add(job);
    if (!_disposed) notifyListeners();
    return job;
  }

  Future<void> drainQueue() async {
    if (_drainingQueue) return;
    final waiting = jobs.where((job) => job.state == JobState.queued).toList()
      ..sort((a, b) => a.created.compareTo(b.created));
    if (waiting.isEmpty) return;
    _drainingQueue = true;
    try {
      for (final job in waiting) {
        if (jobs.where(sender.isRunning).length >= 2) break;
        final peer = nearbyDevice(job.peer.pin);
        if (peer == null || !isDeviceSaved(peer.pin)) continue;
        final Peer endpoint;
        try {
          endpoint = await connect(peer, useDiscoveredAddresses: true);
        } on Exception {
          continue;
        }
        if (job.state == JobState.queued && isDeviceSaved(endpoint.pin)) {
          await run(job, endpoint: endpoint);
        }
      }
    } finally {
      _drainingQueue = false;
    }
  }

  Future<PickupInvitation> makePickupCode({PickupQr? qr}) async {
    await refreshAddresses();
    final host = addresses.firstOrNull;
    if (host == null) {
      throw const TransferException('Connect to Wi-Fi and try again.');
    }
    return PickupInvitation.open(host, identity, qr: qr);
  }

  Future<nsd.Registration> advertisePickup(PickupInvitation invitation) {
    final ticket = invitation.qr!;
    return nsd.register(
      nsd.Service(
        name: 'Bytween ${ticket.discoveryKey.substring(0, 20)}',
        type: pickupServiceType,
        port: invitation.code.port,
        txt: {
          'topic': Uint8List.fromList(ascii.encode(ticket.discoveryKey)),
          'pin': Uint8List.fromList(ascii.encode(identity.pin)),
          'ip': Uint8List.fromList(ascii.encode(invitation.code.host)),
        },
      ),
    );
  }

  Future<PickupCode?> findPickup(
    PickupQr ticket,
    Future<void> cancelled,
  ) async {
    final linux = Platform.isLinux
        ? await LinuxDiscovery.start(pickupServiceType)
        : null;
    final discovery = linux == null
        ? await nsd.startDiscovery(pickupServiceType)
        : null;
    final found = Completer<PickupCode?>();
    void discover() {
      if (found.isCompleted) return;
      for (final service in linux?.services ?? discovery!.services) {
        final txt = service.txt;
        final topic = utf8.decode(txt?['topic'] ?? [], allowMalformed: true);
        final pin = utf8.decode(txt?['pin'] ?? [], allowMalformed: true);
        final host = utf8.decode(txt?['ip'] ?? [], allowMalformed: true);
        final port = service.port;
        if (topic == ticket.discoveryKey &&
            isPin(pin) &&
            pin != identity.pin &&
            isLocal(host) &&
            !host.startsWith('127.') &&
            port != null &&
            port > 0 &&
            port <= 65535) {
          found.complete(
            PickupCode.forPhone(host, port, pin, discovered: true),
          );
          return;
        }
      }
    }

    final subscription = linux?.changes.listen((_) => discover());
    discovery?.addListener(discover);
    try {
      discover();
      final remaining = ticket.expires.difference(DateTime.now());
      return await Future.any([
        found.future,
        cancelled.then<PickupCode?>((_) => null),
      ]).timeout(
        remaining,
        onTimeout: () => throw const TransferException(
          'No connection. Use a phone code or try a personal hotspot.',
        ),
      );
    } finally {
      if (discovery != null) {
        discovery.removeListener(discover);
        nsd.stopDiscovery(discovery).ignore();
      }
      await subscription?.cancel();
      await linux?.close();
    }
  }

  Future<void> receiveByCode(PickupCode code, {PickupQr? qr}) async {
    if (identity.pin.startsWith(code.pinPrefix)) {
      throw const TransferException(
        'Enter the code from the phone that is sending.',
      );
    }
    if (qr != null && !qr.expires.isAfter(DateTime.now())) {
      throw const TransferException('This receive QR expired. Show a new one.');
    }
    final socket = await dialPickup(code, identity, name);
    try {
      await receiver.receiveConnected(
        socket,
        senderPinPrefix: code.pinPrefix,
        invite: qr?.proof,
      );
    } finally {
      socket.destroy();
    }
  }

  Future<void> run(
    Job job, {
    Peer? endpoint,
    SecureSocket? connectedSocket,
    String? connectedInvite,
    bool reconnect = false,
  }) async {
    if (!job.encrypted) {
      throw const TransferException(
        'Start a new encrypted transfer to send these files.',
      );
    }
    if (_transfers.where(sender.isRunning).take(2).length == 2 &&
        !sender.isRunning(job)) {
      throw const TransferException(
        'Pause an active send before starting another.',
      );
    }
    if (!reconnect) _reconnectAttempts.remove(job.id);
    final updated = nearbyDevice(job.peer.pin);
    try {
      await sender.run(
        job,
        endpoint: endpoint ?? updated,
        connectedSocket: connectedSocket,
        connectedInvite: connectedInvite,
        reconnect: reconnect,
      );
      if (job.state.terminal) await _releaseSources(job);
    } finally {
      if (!job.autoResume) _reconnectAttempts.remove(job.id);
      _scheduleReconnect();
    }
  }

  bool isReconnecting(Job job) =>
      !job.incoming &&
      job.encrypted &&
      !job.receiverConnects &&
      job.state == JobState.interrupted &&
      job.autoResume &&
      (_reconnectAttempts[job.id] ?? 0) < _reconnectDelays.length;

  Future<void> pauseSend(Job job) async {
    if (sender.isRunning(job)) {
      sender.pause(job);
      return;
    }
    if (!isReconnecting(job)) return;
    job.autoResume = false;
    job.state = JobState.paused;
    job.error = null;
    _reconnectAttempts.remove(job.id);
    await journal.write(job);
    if (!_disposed) notifyListeners();
  }

  void _scheduleReconnect() {
    if (_disposed ||
        _reconnecting ||
        jobs.where(sender.isRunning).length >= 2) {
      return;
    }
    final attempts = jobs.where(isReconnecting).fold(_reconnectDelays.length, (
      fewest,
      job,
    ) {
      final count = _reconnectAttempts[job.id] ?? 0;
      return count < fewest ? count : fewest;
    });
    if (attempts == _reconnectDelays.length) return;
    final delay = Duration(seconds: _reconnectDelays[attempts]);
    final nextAttempt = DateTime.now().add(delay);
    if (_reconnectAt case final scheduled?
        when !nextAttempt.isBefore(scheduled)) {
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectAt = nextAttempt;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      _reconnectAt = null;
      unawaited(_resumeInterrupted());
    });
  }

  Future<void> _resumeInterrupted() async {
    _reconnecting = true;
    try {
      for (final job in jobs.where(isReconnecting).toList()) {
        if (_disposed || jobs.where(sender.isRunning).length >= 2) break;
        if (!isReconnecting(job)) continue;
        final attempts = _reconnectAttempts[job.id] ?? 0;
        try {
          final endpoint = await connect(
            job.peer,
            useDiscoveredAddresses: true,
          );
          if (_disposed || !isReconnecting(job) || sender.isRunning(job)) {
            continue;
          }
          if (jobs.where(sender.isRunning).length >= 2) break;
          _reconnectAttempts[job.id] = attempts + 1;
          await run(job, endpoint: endpoint, reconnect: true);
        } catch (_) {
          if (isReconnecting(job)) _reconnectAttempts[job.id] = attempts + 1;
        }
      }
    } finally {
      _reconnecting = false;
      _scheduleReconnect();
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> cancel(Job job, {bool keepCompleted = true}) async {
    if (job.incoming) {
      await receiver.cancel(job, keepCompleted: keepCompleted);
    } else {
      _reconnectAttempts.remove(job.id);
      await sender.cancel(job);
      await _releaseSources(job);
    }
  }

  // --- v3 shell ---
  /// Saved Receive choice. On for new installs; it stays on across restarts
  /// until the user turns it off.
  bool receiveWanted = true;

  /// OS notifications for incoming requests and finished transfers.
  bool notificationsEnabled = false;

  /// Offers waiting for review, oldest first. [offer] is the first of them.
  final pendingOffers = <ReceiveOffer>[];

  /// Set by [load], so the running app starts Receive automatically while
  /// widget tests and other hosts that build an [AppState] directly do not.
  bool _autoReceive = false;
  bool _restartingReceive = false;
  bool _checkingReceive = false;
  Timer? _receiveWatch;
  int _noticeCursor = 0;
  DateTime _lastReceiveCheck = DateTime.now();
  String? _networkSignature;

  void _shellOffer(ReceiveOffer? value) {
    if (value != null && _offerOnCooldown(value)) return;
    // Receiver has already checked the signature, peer fingerprint and manifest.
    if (value != null &&
        listening &&
        value.job.encrypted &&
        autoAccepts(value.job.peer.pin)) {
      value.decide(true);
      return;
    }
    pendingOffers.removeWhere((pending) => pending.isSettled);
    if (value != null && !pendingOffers.contains(value)) {
      pendingOffers.add(value);
      unawaited(
        value.settled.then((_) {
          _offerSettled(value);
          pendingOffers.remove(value);
          offer = pendingOffers.firstOrNull;
          if (!_disposed) notifyListeners();
        }),
      );
    }
    offer = pendingOffers.firstOrNull;
    if (!_disposed) notifyListeners();
  }

  void _readShellSettings(Map<String, dynamic> config) {
    receiveWanted = !config.containsKey('receive') || config['receive'] == true;
    notificationsEnabled = config['notifications'] == true;
    _autoReceive = true;
  }

  Map<String, Object?> _shellSettings() => {
    'receive': receiveWanted,
    'notifications': notificationsEnabled,
  };

  /// Remembers an explicit Receive change so it survives a restart.
  void _rememberReceive(bool enabled) {
    if (_restartingReceive || receiveWanted == enabled) return;
    receiveWanted = enabled;
    unawaited(_saveSettings().catchError((_) {}));
  }

  Future<void> setNotificationsEnabled(bool enabled) async {
    notificationsEnabled = enabled;
    await _saveSettings();
    notifyListeners();
  }

  /// Starts Receive if the saved choice is on, then keeps the listener and
  /// its announcement healthy after network changes and sleep or wake.
  void startAutoReceive() {
    if (!_autoReceive || _receiveWatch != null || _disposed) return;
    if (receiveWanted && !listening) {
      unawaited(receive(true).catchError((_) {}));
    }
    _lastReceiveCheck = DateTime.now();
    _receiveWatch = Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(checkReceive()),
    );
  }

  /// Checks that Receive still works. [resumed] treats the check like a wake
  /// from sleep (used when a phone app returns to the foreground).
  Future<void> checkReceive({bool resumed = false}) async {
    if (!_autoReceive || _checkingReceive || _disposed) return;
    _checkingReceive = true;
    try {
      final now = DateTime.now();
      // Timers stop while the computer sleeps, so a long gap means a wake.
      final woke =
          resumed ||
          now.difference(_lastReceiveCheck) > const Duration(seconds: 30);
      _lastReceiveCheck = now;
      // A disconnected send stays terminal. Retry its notice only.
      final notices = jobs.where((job) => job.cancelNoticePending).toList();
      for (var i = 0; i < 4 && i < notices.length; i++) {
        final job = notices[_noticeCursor++ % notices.length];
        unawaited(
          sender
              .deliverCancellation(job, endpoint: nearbyDevice(job.peer.pin))
              .catchError((Object _) {}),
        );
      }
      if (!receiveWanted || _changingReceiver) return;
      if (!listening) {
        await receive(true);
        return;
      }
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      final signature = ([
        for (final adapter in interfaces)
          for (final ip in adapter.addresses) '${adapter.name}=${ip.address}',
      ]..sort()).join(',');
      final changed =
          _networkSignature != null && _networkSignature != signature;
      _networkSignature = signature;
      final alive = await _listenerAlive();
      if (woke || changed || !alive) await restartReceive(listener: !alive);
    } catch (_) {
      // Try again on the next check.
    } finally {
      _checkingReceive = false;
    }
  }

  Future<bool> _listenerAlive() async {
    final port = receiver.port;
    if (port == null) return false;
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 2),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Announces Receive again on the current network. With [listener], also
  /// restarts the listening sockets (keeping the port when it is free).
  Future<void> restartReceive({bool listener = false}) async {
    if (_changingReceiver || !listening) return;
    _changingReceiver = true;
    _restartingReceive = true;
    try {
      await _unadvertise();
      if (listener) {
        final port = receiver.port;
        await receiver.stop();
        receiver.acceptTransfers = true;
        await _startListener(port: port);
      }
      await refreshAddresses();
      refreshQr();
      await _advertise();
    } finally {
      _changingReceiver = false;
      _restartingReceive = false;
      if (!_disposed) notifyListeners();
    }
    unawaited(discover(refresh: true).catchError((_) {}));
  }
  // --- end v3 shell ---

  @override
  void dispose() {
    _disposed = true;
    transferProgress.dispose();
    _receiveWatch?.cancel();
    _syncTransferWakelock(); // v3 speed
    _reconnectTimer?.cancel();
    _releaseOnDispose();
    super.dispose();
  }

  // --- v3 speed ---
  /// Keeps the device awake while a transfer moves data, so a phone, TV or
  /// laptop does not sleep (and drop Wi-Fi) halfway through a long transfer.
  Timer? _transferWakeTimer;
  bool _transferAwake = false;

  @visibleForTesting
  bool get transferAwake => _transferAwake;

  bool get _transferMoving => [
    jobs,
    receiver.jobs.values,
  ].any((list) => list.any((job) => job.transferring && job.eta != null));

  void _syncTransferWakelock({bool reassert = false}) {
    if (!_disposed && _transferMoving) {
      _transferWakeTimer ??= Timer.periodic(
        const Duration(seconds: 20),
        (_) => _syncTransferWakelock(reassert: true),
      );
      if (!_transferAwake || reassert) {
        _transferAwake = true;
        unawaited(WakelockPlus.enable().catchError((Object _) {}));
      }
      return;
    }
    _transferWakeTimer?.cancel();
    _transferWakeTimer = null;
    if (_transferAwake) {
      _transferAwake = false;
      unawaited(WakelockPlus.disable().catchError((Object _) {}));
    }
  }

  @override
  void notifyListeners() {
    _syncTransferWakelock();
    super.notifyListeners();
  }
  // --- end v3 speed ---

  Future<void> _releaseSources(Job job) async {
    for (final entry in job.entries.where(
      (entry) => !entry.path.contains('/'),
    )) {
      final source = entry.source;
      if (source != null && _documentSource(source)) {
        await removeUnusedImport(source);
        continue;
      }
      if (source == null || !p.isWithin(journal.imports.path, source)) continue;
      final segments = p.split(p.relative(source, from: journal.imports.path));
      if (segments.length < 2) continue;
      await removeUnusedImport(
        p.join(journal.imports.path, segments[0], segments[1]),
      );
    }
  }

  Future<void> clearHistory({bool? preserveInbox}) async {
    final privateInbox =
        preserveInbox ?? (Platform.isAndroid || Platform.isIOS);
    for (final job
        in allJobs
            .where(
              (job) =>
                  job.state.terminal &&
                  !job.fileChoicePending &&
                  !job.cancelNoticePending &&
                  !sender.isRunning(job),
            )
            .toList()) {
      if (job.incoming) {
        // The inbox record is the only way back into private app storage.
        if (privateInbox &&
            (job.state == JobState.cancelledKept ||
                (job.state == JobState.complete &&
                    await journal.destination(job).exists()))) {
          continue;
        }
        await receiver.forget(job);
      } else {
        await _releaseSources(job);
        await journal.remove(job);
        jobs.remove(job);
      }
    }
    notifyListeners();
  }

  // --- v3 winreach ---
  /// Platform each nearby device advertised ("os" in its discovery record).
  final peerPlatforms = <String, String>{};

  void notePeerPlatform(String pin, String os) {
    if (RegExp(r'^[a-z]{2,12}$').hasMatch(os)) peerPlatforms[pin] = os;
  }

  /// Explains why [peer] does not answer. See docs/INSTALL.md.
  Future<UnreachableDiagnosis> diagnoseUnreachable(Peer peer) =>
      diagnosePeerReachability(
        peer: peer,
        endpoints: [...?_nearbyEndpoints[peer.pin], ?_savedDevices[peer.pin]],
        peerPlatform: peerPlatforms[peer.pin],
        listed: _nearbyEndpoints.containsKey(peer.pin),
        nearbyCount: nearby.length,
      );
  // --- end v3 winreach ---

  // --- v3 hardening ---
  /// Endpoints and names a pinned TLS probe confirmed, by device pin.
  final _verifiedEndpoints = <String, Set<(String, int)>>{};
  final _verifiedNames = <String, String>{};

  /// Records an endpoint that passed a pinned TLS probe.
  @visibleForTesting
  Peer noteVerified(Peer peer) {
    final endpoints = _verifiedEndpoints[peer.pin] ??= {};
    endpoints.remove((peer.host, peer.port));
    endpoints.add((peer.host, peer.port));
    while (endpoints.length > maxDiscoveryAddresses) {
      endpoints.remove(endpoints.first);
    }
    if (peer.name.isNotEmpty) _verifiedNames[peer.pin] = peer.name;
    // Retain the last successfully pinned native address through discovery
    // gaps. Neither browser URLs nor unverified announcements belong here.
    final saved = _savedDevices[peer.pin];
    if (saved != null &&
        verified.contains(peer.pin) &&
        (peer.host != saved.host || peer.port != saved.port)) {
      _savedDevices[peer.pin] = Peer(
        saved.name,
        peer.host,
        peer.port,
        saved.pin,
      );
      unawaited(_saveSettings().catchError((_) {}));
    }
    return peer;
  }

  /// Merges discovery records. Records are unauthenticated, so a device that
  /// copies another's pin must not raise its capabilities, rename it or push
  /// its real addresses out. One record per pin is trusted for capabilities:
  /// one at a verified endpoint, else at the saved address, else the first.
  /// The name comes from the saved device or a verified probe when known.
  /// Verified endpoints are listed first.
  @visibleForTesting
  ({
    Map<String, List<Peer>> endpoints,
    Map<String, bool> sharing,
    Map<String, int> versions,
  })
  mergeAdverts(Map<String, List<DiscoveryAdvert>> adverts) {
    final endpoints = <String, List<Peer>>{};
    final sharing = <String, bool>{};
    final versions = <String, int>{};
    for (final MapEntry(key: pin, value: records) in adverts.entries) {
      final verified = _verifiedEndpoints[pin] ?? const {};
      final saved = _savedDevices[pin];
      bool at(DiscoveryAdvert advert, bool Function((String, int)) test) =>
          advert.hosts.any((host) => test((host, advert.port)));
      final trusted =
          records.where((a) => at(a, verified.contains)).firstOrNull ??
          records
              .where(
                (a) =>
                    saved != null &&
                    at(a, (e) => e == (saved.host, saved.port)),
              )
              .firstOrNull ??
          records.first;
      final name = saved?.name ?? _verifiedNames[pin] ?? trusted.name;
      final all = <(String, int)>{
        for (final record in [trusted, ...records])
          for (final host in record.hosts) (host, record.port),
      };
      final ranked = [
        ...all.where(verified.contains),
        ...all.where((e) => !verified.contains(e)),
      ].take(maxDiscoveryAddresses);
      if (ranked.isEmpty) continue;
      endpoints[pin] = [
        for (final (host, port) in ranked) Peer(name, host, port, pin),
      ];
      sharing[pin] = trusted.receives;
      versions[pin] = trusted.version;
    }
    return (endpoints: endpoints, sharing: sharing, versions: versions);
  }

  /// Declines by sender pin and by address: consecutive count and the time
  /// until which new offers are declined without a prompt.
  final _offerDeclines = <String, ({int count, DateTime until})>{};
  final _autoDeclined = Expando<bool>();

  /// Cooldown after the user declines an offer: 30 s, doubling on each
  /// repeat, up to 10 minutes.
  static Duration offerCooldown(int declines) =>
      Duration(seconds: min(600, 30 << min(declines - 1, 5)));

  static List<String> _offerKeys(ReceiveOffer offer) => [
    'pin:${offer.job.peer.pin}',
    'ip:${offer.job.peer.host}',
  ];

  bool _offerOnCooldown(ReceiveOffer offer) {
    if (_disposed) {
      offer.decide(false);
      return true;
    }
    final now = DateTime.now();
    final blocked = _offerKeys(offer)
        .any((key) => _offerDeclines[key]?.until.isAfter(now) ?? false);
    if (!blocked) return false;
    _autoDeclined[offer] = true;
    offer.decide(false);
    return true;
  }

  @visibleForTesting
  void debugOfferSettled(ReceiveOffer offer) => _offerSettled(offer);

  @visibleForTesting
  bool debugOnCooldown(ReceiveOffer offer) => _offerOnCooldown(offer);
  void _offerSettled(ReceiveOffer offer) {
    if (offer.job.state == JobState.declined && !offer.explicitlyDeclined) {
      return;
    }
    if (_autoDeclined[offer] == true) return;
    final keys = _offerKeys(offer);
    if (offer.job.state != JobState.declined) {
      keys.forEach(_offerDeclines.remove);
      return;
    }
    final now = DateTime.now();
    _offerDeclines.removeWhere(
      (_, value) => now.difference(value.until) > const Duration(hours: 1),
    );
    for (final key in keys) {
      final count = (_offerDeclines[key]?.count ?? 0) + 1;
      _offerDeclines[key] = (
        count: count,
        until: now.add(offerCooldown(count)),
      );
    }
  }

  void _releaseOnDispose() {
    collection.dispose();
    appearance.dispose();
    _beacon.dispose();
    _qrTimer?.cancel();
    final discovery = _discovery;
    _discovery = null;
    discovery?.removeListener(_updatePeers);
    if (discovery != null) {
      unawaited(nsd.stopDiscovery(discovery).catchError((_) {}));
    }
    unawaited(_linuxUpdates?.cancel());
    unawaited(_linuxDiscovery?.close().catchError((_) {}));
    unawaited(_unadvertise().catchError((_) {}));
    unawaited(receiver.stop().catchError((_) {}));
  }

  // --- end v3 hardening ---
}

int _addressPriority(String interface) {
  final name = interface.toLowerCase();
  if (RegExp(r'vpn|tailscale|virtual|^(tun|tap|utun|wg|ppp|veth)')
      .hasMatch(name)) {
    return 2;
  }
  if (RegExp(r'wi[- ]?fi|ethernet|^(wlan|eth|en|ap)').hasMatch(name)) return 0;
  return 1;
}

extension on String {
  String charactersSafe(int bytes) {
    var result = '';
    for (final rune in runes) {
      final next = '$result${String.fromCharCode(rune)}';
      if (utf8.encode(next).length > bytes) break;
      result = next;
    }
    return result;
  }
}

// --- v3 hardening ---
/// One discovery record for a device, before records are merged.
typedef DiscoveryAdvert = ({
  String name,
  int port,
  List<String> hosts,
  int version,
  bool receives,
});
// --- end v3 hardening ---
