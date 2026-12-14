# Security policy

The current stable release receives security fixes. Upgrade both endpoints together.

Use [GitHub private vulnerability reporting](https://github.com/AppsForMac/Bytween/security/advisories/new). Provide the release, operating systems, expected and actual behavior and a minimal reproduction with synthetic files. Please avoid public disclosure while a fix is being prepared. Never attach real transfer contents, private keys, live invitation codes, unredacted addresses or personal logs.

Bytween is intended for trusted local networks. Check codes on the actual devices and review every incoming request. Treat received files as untrusted until you verify them. Do not expose the listener to the internet. Review [how transfers work](docs/PROTOCOL.md) and [signing limitations](docs/INSTALL.md) before deployment. There has been no independent security certification.
