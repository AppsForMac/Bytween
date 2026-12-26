# Windows plugin compatibility

The Windows implementations of `nsd_windows` 3.0.1 and
`flutter_secure_storage_windows` 4.2.2 are included under their original
licenses. Their C++ sources use explicit Flutter channel value conversions
required by the SDK. The discovery plugin also reports unsupported discovery
under Wine, where the native DNS-SD entry points can be stubs.

## Parallel transfer workers

The native transfer libraries include Go standard library code under the [Go license](../native/lanes/GO-LICENSE).
