# Contributing to Bytween

Start with the [build guide](docs/BUILD.md) and the [protocol overview](docs/PROTOCOL.md). Use an issue for a reproducible bug or proposed change. Report vulnerabilities [privately](SECURITY.md).

The scope is direct one-time file and folder transfers on phones, computers and TVs. Keep the core usable without accounts, subscription services or internet access. Maintain keyboard, D-pad and touch access, large text, both brightness modes and reduced motion.

1. Fork the repository and create a branch from main. Keep each change focused. Do not commit generated artifacts, secrets, real user files or device identifiers.
2. Add a regression test. For transfer changes, check consent, invalid paths, interruptions and integrity. For UI changes provide light and dark screenshots with sample data and report the tested screen sizes.
3. Run the formatting, analysis and test commands in [Build](docs/BUILD.md). Check the affected native platforms when possible.
4. Open a pull request with the problem, behavior change, reproduction, checks run and untested cases. Update documentation and third-party notices when needed.

Submit only code you have permission to contribute under the project's [MIT license](LICENSE).
