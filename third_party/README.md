# Windows plugin compatibility

The Windows implementations of `nsd_windows` 3.0.1 and
`flutter_secure_storage_windows` 4.2.2 are included under their original
licenses. Their C++ sources use explicit Flutter channel value conversions
required by the SDK. The discovery plugin also reports unsupported discovery
under Wine, where the native DNS-SD entry points can be stubs.

## Parallel transfer workers

The Linux and Android worker libraries include Go standard library code under the [Go license](../native/lanes/GO-LICENSE). Bytween implements its own range transport inspired by [croc](https://github.com/schollz/croc/tree/v11.7.2). CI downloads croc and LocalSend for comparison only. Neither application ships inside Bytween.
