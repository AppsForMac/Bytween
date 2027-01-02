"""Build unsigned Android packages from source without changing the checkout."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
# Flutter embeds the generated Dart registrant URI. A random workspace path
# changes the binary. Reserve this directory exclusively, even across checkouts.
WORK = Path('/tmp/bytween-fdroid-build')
ABIS = ('armeabi-v7a', 'arm64-v8a', 'x86_64')


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def check_listing():
    version = re.search(r'^version: (\S+)\+(\d+)$',
                        (ROOT / 'pubspec.yaml').read_text(), re.M)
    require(version, 'Missing version in pubspec.yaml')
    listing = ROOT / 'fastlane/metadata/android/en-US'
    for part, limit in [('title', 30), ('short_description', 80),
                        ('full_description', 4000), ('changelogs/' + version[2], 500)]:
        text = (listing / (part + '.txt')).read_text(encoding='utf8').strip()
        require(0 < len(text) <= limit, 'Check listing length for ' + part)
    return version[1], version[2]


def validate(apk, sdk, version, code):
    tools = sdk / 'build-tools/36.0.0'
    manifest = subprocess.check_output([tools / 'aapt', 'dump', 'badging', apk], text=True)
    for field in ["name='io.github.appsformac.bytween'", f"versionName='{version}'",
                  f"versionCode='{code}'", "sdkVersion:'24'", "targetSdkVersion:'36'",
                  'leanback-launchable-activity:', "uses-feature-not-required: name='android.hardware.camera'"]:
        require(field in manifest, 'Unexpected manifest, missing ' + field)
    require('android.permission.REQUEST_INSTALL_PACKAGES' not in manifest, 'Unexpected self-update permission')
    require('application-debuggable' not in manifest, 'Debug build')
    require("uses-permission: name='android.permission.CAMERA'" in manifest, 'Missing camera permission')
    subprocess.run([tools / 'zipalign', '-c', '-P', '16', '4', apk], check=True)
    with zipfile.ZipFile(apk) as package:
        require(package.testzip() is None, 'Damaged APK')
        for abi in ABIS:
            for lib in ('app', 'flutter', 'bytween_lanes'):
                package.getinfo(f'lib/{abi}/lib{lib}.so')
    unsigned = WORK / 'build/app/outputs/apk/release/app-release-unsigned.apk'
    require(unsigned.read_bytes() == apk.read_bytes(), 'Expected the unsigned Gradle output')


def build(env, sdk, version, code):
    # Never reuse an existing directory or remove another build's files.
    try:
        WORK.mkdir(mode=0o700)
    except FileExistsError:
        raise SystemExit(f'Workspace already exists: {WORK}. Check for another build.')
    try:
        def run(*args, **kwargs):
            return subprocess.run(args, cwd=WORK, env=env, check=True, **kwargs)

        ignore = shutil.ignore_patterns('build', '.gradle', '.dart_tool', '.cxx',
                                       'local.properties', 'key.properties', 'jniLibs',
                                       'GeneratedPluginRegistrant.java', '*.keystore', '*.jks',
                                       'gradlew', 'gradlew.bat', 'gradle-wrapper.jar')
        for name in ('android', 'assets', 'lib', 'native', 'third_party', 'tool/fdroid'):
            shutil.copytree(ROOT / name, WORK / name, ignore=ignore)
        for name in ('pubspec.yaml', 'pubspec.lock', '.metadata', 'tool/android-lanes.sh',
                     'tool/build-lanes.sh', 'tool/prepare-fdroid.sh'):
            shutil.copyfile(ROOT / name, WORK / name)
        if 'mobile_scanner:' in (WORK / 'pubspec.yaml').read_text():
            run('bash', 'tool/prepare-fdroid.sh', '--in-place')
        require((WORK / 'lib/ui/qr_camera.dart').read_bytes() ==
                (WORK / 'tool/fdroid/qr_camera.dart.in').read_bytes(), 'Unexpected QR adapter')
        run('flutter', 'pub', 'get', '--enforce-lockfile')
        plugins = json.loads((WORK / '.flutter-plugins-dependencies').read_text())
        names = {p['name'] for p in plugins['plugins']['android']}
        require('qr_code_scanner_plus' in names and 'mobile_scanner' not in names,
                'Check Android QR dependencies')
        run('bash', 'tool/android-lanes.sh')
        run('flutter', 'build', 'apk', '--release', '--no-pub')
        deps = run('android/gradlew', '-p', 'android', ':app:dependencies',
                   '--configuration', 'releaseRuntimeClasspath', '--console=plain',
                   stdout=subprocess.PIPE, text=True).stdout
        for marker in ('com.google.mlkit:', 'com.google.android.gms:', 'com.google.firebase:',
                       'com.google.android.play:', 'mobile_scanner', ' FAILED'):
            require(marker not in deps, 'Unexpected runtime dependency or resolution error: ' + marker)
        require('com.google.zxing:core:3.5.4' in deps and
                'com.journeyapps:zxing-android-embedded:4.3.0' in deps, 'Check ZXing dependencies')
        apk = WORK / 'build/app/outputs/flutter-apk/app-release.apk'
        validate(apk, sdk, version, code)
        return apk.read_bytes()
    finally:
        shutil.rmtree(WORK)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify', action='store_true', help='require two byte-identical builds')
    parser.add_argument('--out', type=Path, default=ROOT / 'build/fdroid/Bytween-unsigned.apk')
    args = parser.parse_args()
    require(not args.out.exists(), 'Choose a new --out path, the APK already exists')
    env = os.environ.copy()
    for key in ('BYTWEEN_KEYSTORE', 'BYTWEEN_PASSWORD_FILE'):
        env.pop(key, None)
    sdk = Path(env.get('ANDROID_HOME') or env['ANDROID_SDK_ROOT']).resolve()
    env['ANDROID_HOME'] = env['ANDROID_SDK_ROOT'] = str(sdk)
    env['ANDROID_NDK_HOME'] = str(sdk / 'ndk/28.2.13676358')
    env['GOTOOLCHAIN'] = 'local'
    require(Path(env['ANDROID_NDK_HOME']).is_dir(), 'Install NDK 28.2.13676358')
    require(sys.platform in ('linux', 'darwin'), 'Build on Linux or macOS')
    require(subprocess.check_output(['go', 'env', 'GOVERSION'], env=env, text=True).strip()
            == 'go1.27.5', 'Use Go 1.27.5')
    flutter = json.loads(subprocess.check_output(['flutter', '--version', '--machine'],
                                                 env=env, text=True))
    require(flutter['frameworkRevision'] == 'ae9b586f34a8443573f82ef57c3bf914a908cbf7',
            'Use Flutter 3.50.1')
    version, code = check_listing()
    first = build(env, sdk, version, code)
    print('First SHA-256', hashlib.sha256(first).hexdigest(), flush=True)
    if args.verify:
        second = build(env, sdk, version, code)
        print('Second SHA-256', hashlib.sha256(second).hexdigest())
        require(first == second, 'The two builds differ')
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open('xb') as output:
        output.write(first)
    print('Unsigned APK', args.out)


if __name__ == '__main__':
    main()
