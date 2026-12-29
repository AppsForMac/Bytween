import 'dart:async';

/// Same policy on both simulator builds. Only the read-only device probe
/// can be repeated. The timer keeps running and the first timeout is logged.
/// ios.sh preserves the original type of the timeout on both builds.
Future<T> simulatorProbe<T>(
  Future<T> Function() attempt,
  void Function() onTimeout,
) async {
  try {
    return await attempt();
  } on TimeoutException {
    onTimeout();
    return attempt();
  }
}
