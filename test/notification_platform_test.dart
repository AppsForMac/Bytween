import 'package:bytween/ui/notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Wine skips the unsupported native toast manager', () {
    expect(
      canInitializeToasts(
        windows: true,
        providesSymbol: (name) => name == 'wine_get_version',
      ),
      isFalse,
    );
  });

  test('ordinary Windows still initializes native toasts', () {
    expect(
      canInitializeToasts(windows: true, providesSymbol: (_) => false),
      isTrue,
    );
  });

  test('non-Windows platforms never load a Windows library', () {
    expect(
      canInitializeToasts(
        windows: false,
        providesSymbol: (_) => throw StateError('unexpected Windows lookup'),
      ),
      isTrue,
    );
  });
}
