import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart'
    show Ed25519, KeyPairType, SimplePublicKey, Signature;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../distribution.dart';
import '../portable.dart';

const appVersion = '1.2.1';
const _publicKey = 'wBNFECpSmgXfJdagTc23W2YsiYZNOcJozikwcaqzys8=';
const _releases = 'https://github.com/AppsForMac/Bytween/releases/download';
const coffee = 'https://buymeacoffee.com/samaypandey';
const repository = 'https://github.com/AppsForMac/Bytween';

String? packageSuffix(
  String system,
  String architecture, {
  bool zip = false,
  bool deb = false,
  bool image = false,
}) {
  if (system == 'android') return 'Android-and-TV.apk';
  if (system == 'macos') return 'macOS.dmg';
  if (!['arm64', 'x64'].contains(architecture)) return null;
  final arm = architecture == 'arm64';
  if (system == 'windows') {
    return 'Windows-$architecture-${zip ? 'PortableUpdate.exe' : 'Setup.exe'}';
  }
  if (system == 'linux') {
    if (deb) return 'Linux-${arm ? 'arm64' : 'amd64'}.deb';
    return 'Linux-${arm ? 'aarch64' : 'x86_64'}.${image ? 'AppImage' : 'tar.gz'}';
  }
  return null;
}

String? get updatePackage => !directDistribution
    ? null
    : packageSuffix(
        Platform.operatingSystem,
        Abi.current().toString().split('_').last,
        zip: portable,
        deb: Platform.resolvedExecutable == '/opt/bytween/bytween',
        image: Platform.environment.containsKey('APPIMAGE'),
      );

List<int> _parts(String version) {
  if (!RegExp(r'^(0|[1-9]\d{0,5})(\.(0|[1-9]\d{0,5})){2}$').hasMatch(version)) {
    throw const FormatException();
  }
  return version.split('.').map(int.parse).toList();
}

bool newer(String candidate, String current) {
  final a = _parts(candidate), b = _parts(current);
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

class Package {
  const Package(this.version, this.name, this.size, this.digest);
  final String version, name, digest;
  final int size;

  static Future<Package> verify(
    Map<String, dynamic> envelope,
    String suffix,
  ) async {
    final payload = base64Decode(envelope['payload'] as String);
    final proof = Signature(
      base64Decode(envelope['signature'] as String),
      publicKey: SimplePublicKey(
        base64Decode(_publicKey),
        type: KeyPairType.ed25519,
      ),
    );
    if (!await Ed25519().verify(payload, signature: proof)) {
      throw const FormatException('Invalid release signature');
    }
    final manifest = jsonDecode(utf8.decode(payload)) as Map;
    final version = manifest['version'] as String;
    _parts(version);
    final name = 'Bytween-$version-$suffix';
    final item = manifest['files'][name] as Map;
    final size = item['size'] as int, digest = item['sha256'] as String;
    if (p.basename(name) != name ||
        size <= 0 ||
        size > 512 * 1024 * 1024 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
      throw const FormatException();
    }
    return Package(version, name, size, digest);
  }

  Future<void> validate(File file) async {
    if (await file.length() != size ||
        (await sha256.bind(file.openRead()).single).toString() != digest) {
      throw const FormatException('Corrupt download');
    }
  }

  Future<File> download(void Function(double) progress) async {
    if (name != 'Bytween-$version-$updatePackage' ||
        !newer(version, appVersion)) {
      throw const FormatException();
    }
    final base = Directory(
      p.join((await getTemporaryDirectory()).path, 'bytween-updates'),
    );
    await base.create(recursive: true);
    final directory = await base.createTemp('download-');
    final file = File(p.join(directory.path, name));
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      var url = Uri.parse('$_releases/v$version/$name');
      for (var i = 0; i < 5; i++) {
        if (url.scheme != 'https' ||
            url.userInfo.isNotEmpty ||
            url.port != 443 ||
            !const {
              'github.com',
              'release-assets.githubusercontent.com',
              'objects.githubusercontent.com',
            }.contains(url.host)) {
          throw const FormatException();
        }
        final request = await client.getUrl(url);
        request.followRedirects = false;
        final response = await request.close().timeout(
          const Duration(seconds: 25),
        );
        if (response.isRedirect) {
          url = url.resolve(response.headers.value('location')!);
          await response.drain<void>().timeout(const Duration(seconds: 10));
          continue;
        }
        if (response.statusCode != 200) {
          throw const HttpException('Package unavailable');
        }
        var total = 0;
        final sink = file.openWrite();
        try {
          await sink.addStream(
            response.timeout(const Duration(seconds: 30)).map((chunk) {
              total += chunk.length;
              if (total > size) throw const FormatException();
              progress(total / size);
              return chunk;
            }),
          );
        } finally {
          await sink.close();
        }
        await validate(file);
        return file;
      }
      throw const HttpException('Too many redirects');
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}

Future<Map<String, dynamic>> projectData(String path) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 7);
  try {
    final request = await client.getUrl(Uri.https('bytween.app', path));
    request.followRedirects = false;
    final response = await request.close().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) throw const HttpException('Unavailable');
    final bytes = <int>[];
    await for (final block in response.timeout(const Duration(seconds: 8))) {
      if (bytes.length + block.length > 65536) throw const FormatException();
      bytes.addAll(block);
    }
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  } finally {
    client.close(force: true);
  }
}

Future<Package?> checkRelease() async {
  final suffix = updatePackage;
  if (suffix == null) return null;
  final release = await Package.verify(
    await projectData('/updates/stable.json'),
    suffix,
  );
  return newer(release.version, appVersion) ? release : null;
}

// Only update a standard user-writable layout. Stage on the same filesystem,
// retain the previous release, and never replace unrelated program folders.
Future<String> installLinuxPortable(Package package, File file) async {
  await package.validate(file);
  if (file.path.endsWith('.AppImage')) {
    final target = File(Platform.environment['APPIMAGE']!);
    if (!p.isAbsolute(target.path) ||
        !target.path.endsWith('.AppImage') ||
        await FileSystemEntity.type(target.path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException();
    }
    final stage = await target.parent.createTemp('.bytween-');
    final copy = await file.copy(p.join(stage.path, 'new.AppImage'));
    await package.validate(copy);
    if ((await Process.run('/bin/chmod', ['u+x', copy.path])).exitCode != 0) {
      throw const FormatException();
    }
    final backup = await target.copy(p.join(stage.path, 'previous.AppImage'));
    await copy.rename(target.path);
    return backup.path;
  }
  final dir = File(Platform.resolvedExecutable).parent;
  if (p.basename(dir.path) != 'Bytween' ||
      !await File(p.join(dir.path, 'Bytween')).exists() ||
      !await File(p.join(dir.path, 'lib/libapp.so')).exists()) {
    throw const FormatException();
  }
  final stage = await dir.parent.createTemp('.bytween-');
  final result = await Process.run('/usr/bin/tar', [
    '-xzf',
    file.path,
    '-C',
    stage.path,
  ]);
  final fresh = Directory(p.join(stage.path, 'Bytween'));
  if (result.exitCode != 0 ||
      !await File(p.join(fresh.path, 'bytween')).exists()) {
    throw const FormatException();
  }
  final backup = await dir.rename(p.join(stage.path, 'previous'));
  try {
    await fresh.rename(dir.path);
  } catch (_) {
    await backup.rename(dir.path);
    rethrow;
  }
  return backup.path;
}
