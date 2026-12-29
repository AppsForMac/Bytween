"""Verify the source download independently of the checkout used to test it."""
from pathlib import PurePosixPath
import subprocess
import sys
import tarfile


def verify(revision):
    required = set(subprocess.check_output([
        'git', 'ls-tree', '-r', '--name-only', revision, '--',
        'lib', 'assets', 'native', 'test', 'third_party', 'pubspec.yaml',
        'pubspec.lock', 'android', 'ios', 'macos', 'linux', 'windows', 'LICENSE',
        'tool/platform_lab/probe.dart', 'tool',
    ], text=True).splitlines())
    required = {path for path in required if not path.startswith('tool/') or
                path.count('/') == 1 or path == 'tool/platform_lab/probe.dart'}
    if not required or 'lib/main.dart' not in required:
        raise RuntimeError('No application source found')
    excluded = ('docs/benchmarks/', 'tool/lab/', 'tool/phone_pc/', 'tool/tv_lab/')
    with subprocess.Popen(['git', 'archive', '--format=tar', revision],
                          stdout=subprocess.PIPE) as proc:
        with tarfile.open(fileobj=proc.stdout, mode='r|') as files:
            for member in files:
                if member.isdir():
                    continue
                path = member.name
                required.discard(path)
                if (path.startswith(excluded) or
                        (path.startswith('tool/platform_lab/') and
                         path != 'tool/platform_lab/probe.dart') or
                        (path.startswith('.github/workflows/') and
                         PurePosixPath(path).name.endswith(('-lab.yml', 'speed.yml',
                                                          'platform-metrics.yml', 'merged-benchmark.yml')))):
                    raise RuntimeError(f'Unexpected lab entry in source archive: {path}')
        if proc.wait():
            raise RuntimeError('Source archive failed')
    if required:
        raise RuntimeError(f'Missing application files: {sorted(required)}')


if __name__ == '__main__':
    verify(sys.argv[1] if len(sys.argv) > 1 else 'HEAD')
