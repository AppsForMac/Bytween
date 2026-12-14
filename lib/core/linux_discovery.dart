import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dbus/dbus.dart';
import 'package:nsd/nsd.dart' show Service;

const _avahi = 'org.freedesktop.Avahi';
const _server = '$_avahi.Server';
const _browser = '$_avahi.ServiceBrowser';
const _entry = '$_avahi.EntryGroup';
const _ipv4 = DBusInt32(0);
const _anyInterface = DBusInt32(-1);
const _flags = DBusUint32(0);

typedef _ServiceKey = (int interface, String name, String type, String domain);

DBusRemoteObject _object(DBusClient client, DBusObjectPath path) =>
    DBusRemoteObject(client, name: _avahi, path: path);

class LinuxDiscovery {
  LinuxDiscovery._(this._client);

  final DBusClient _client;
  final _changes = StreamController<void>.broadcast();
  final _services = <_ServiceKey, Service>{};
  final _resolving = <_ServiceKey, Object>{};
  StreamSubscription<DBusSignal>? _subscription;
  DBusObjectPath? _path;
  bool _closed = false;

  Iterable<Service> get services => _services.values;
  Stream<void> get changes => _changes.stream;

  static Future<LinuxDiscovery> start(String type) async {
    final discovery = LinuxDiscovery._(DBusClient.system());
    final client = discovery._client;
    final server = _object(client, DBusObjectPath('/'));
    final buffered = <DBusSignal>[];
    try {
      final owner = await client
          .getNameOwner(_avahi)
          .timeout(const Duration(seconds: 3));
      if (owner == null) throw const SocketException('Avahi is not running');
      discovery._subscription =
          DBusSignalStream(client, sender: owner, interface: _browser).listen((
            signal,
          ) {
            if (discovery._path == null) {
              if (buffered.length < 128) buffered.add(signal);
            } else {
              discovery._changed(signal, server);
            }
          });
      final opened = await server
          .callMethod(_server, 'ServiceBrowserNew', [
            _anyInterface,
            _ipv4,
            DBusString(type),
            const DBusString('local'),
            _flags,
          ], replySignature: DBusSignature('o'))
          .timeout(const Duration(seconds: 3));
      discovery._path = opened.returnValues.single.asObjectPath();
      for (final signal in buffered) {
        discovery._changed(signal, server);
      }
      buffered.clear();
      return discovery;
    } catch (_) {
      await discovery.close();
      rethrow;
    }
  }

  void _changed(DBusSignal signal, DBusRemoteObject server) {
    if (_closed || signal.path != _path || signal.values.length != 6) return;
    if (signal.name != 'ItemNew' && signal.name != 'ItemRemove') return;
    final values = signal.values;
    final key = (
      values[0].asInt32(),
      values[2].asString(),
      values[3].asString(),
      values[4].asString(),
    );
    if (signal.name == 'ItemRemove') {
      _resolving.remove(key);
      if (_services.remove(key) != null) _changes.add(null);
      return;
    }
    final attempt = _resolving[key] = Object();
    unawaited(_resolve(server, values.take(5).toList(), key, attempt));
  }

  Future<void> _resolve(
    DBusRemoteObject server,
    List<DBusValue> fields,
    _ServiceKey key,
    Object attempt,
  ) async {
    try {
      final reply = await server
          .callMethod(_server, 'ResolveService', [
            ...fields,
            _ipv4,
            _flags,
          ], replySignature: DBusSignature('iissssisqaayu'))
          .timeout(const Duration(seconds: 5));
      if (_closed || _resolving[key] != attempt) return;
      final values = reply.returnValues;
      final address = InternetAddress.tryParse(values[7].asString());
      if (address == null) return;
      final txt = <String, Uint8List>{};
      for (final row in (values[9] as DBusArray).children) {
        final bytes = row.asByteArray().toList();
        final separator = bytes.indexOf(61);
        if (separator <= 0) continue;
        final key = ascii.decode(
          bytes.take(separator).toList(),
          allowInvalid: true,
        );
        txt[key] = Uint8List.fromList(bytes.sublist(separator + 1));
      }
      _services[key] = Service(
        name: key.$2,
        type: key.$3,
        addresses: [address],
        port: values[8].asUint16(),
        txt: txt,
      );
      _changes.add(null);
    } on Exception {
      // A device can leave while Avahi resolves its address.
    } finally {
      if (_resolving[key] == attempt) _resolving.remove(key);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription?.cancel();
    await _client.close();
    await _changes.close();
  }
}

Future<DBusClient> registerLinuxService(Service service) async {
  final client = DBusClient.system();
  try {
    final server = _object(client, DBusObjectPath('/'));
    final response = await server
        .callMethod(
          _server,
          'EntryGroupNew',
          [],
          replySignature: DBusSignature('o'),
        )
        .timeout(const Duration(seconds: 3));
    final group = _object(client, response.returnValues.single.asObjectPath());
    await group
        .callMethod(_entry, 'AddService', [
          _anyInterface,
          _ipv4,
          _flags,
          DBusString(service.name!),
          DBusString(service.type!),
          const DBusString(''),
          const DBusString(''),
          DBusUint16(service.port!),
          DBusArray(DBusSignature('ay'), [
            for (final entry in service.txt!.entries)
              DBusArray.byte([
                ...ascii.encode('${entry.key}='),
                ...?entry.value,
              ]),
          ]),
        ])
        .timeout(const Duration(seconds: 3));
    await group
        .callMethod(_entry, 'Commit', [])
        .timeout(const Duration(seconds: 3));
    return client;
  } catch (_) {
    await client.close();
    rethrow;
  }
}
