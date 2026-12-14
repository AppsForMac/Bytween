# Release history

## Unreleased

- Use parallel Go workers for large direct transfers between compatible Linux and Android builds. Keep existing HTTPS uploads for older peers.
- Handle sender disconnects during streamed acknowledgements and check for writes still in progress before resuming.
- Add Android TV emulator tests and separate encrypted and clear-payload comparisons in [GitHub CI](docs/benchmarks/parallel.md).
- Batch encrypted network I/O on Linux with system OpenSSL 3 and keep the Dart TLS fallback. Begin writing large ranges to storage earlier on Linux x86-64.
- Overlap writes for small files and allow parallel, resumable transfers for eligible batches from 24 MiB up to but excluding 64 MiB on updated peers.
- Compare six other open-source transfer workflows and the original release in the [transfer lab](docs/benchmarks/README.md).

## 1.0.0 • 2026-12-14

First standalone open-source release. The version sequence starts here.

- Send files and directory trees between nearby devices with explicit approval, transfer progress, cancellation and recovery.
- Pair by verification code, address or QR. Save devices for later.
- Use the Android TV launcher, remote controls, TV inbox and local export.
- Choose from nine glass palettes in system, light or dark mode.
- Build for Android, iOS, macOS, Windows and Linux from one Flutter project.

See the [install guide](docs/INSTALL.md) for operating system limits and the GitHub release for binary checksums.
