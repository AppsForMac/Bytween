import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart' show rootBundle, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'portable.dart';
import 'core/identity.dart';
import 'tv/tv_platform.dart';

import 'ui/home.dart';
import 'ui/incoming_requests.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'Geist',
    ], await rootBundle.loadString('assets/fonts/Geist-OFL.txt'));
  });
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'Go standard library',
    ], await rootBundle.loadString('native/lanes/GO-LICENSE'));
  });
  if (portable) {
    runApp(PortableUnlock((id) => runApp(BytweenApp(portableIdentity: id))));
    return;
  }
  // Android TV, Google TV and Fire TV get the 10-foot layout.
  runApp(BytweenApp(tv: await TvPlatform.isTv()));
}

// A held remote OK must not answer the next request when the first closes.
// Arrow keys still repeat for scrolling through long histories.
const _tvAcceptKeys = [
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.gameButtonA,
];
final tvShortcuts = <ShortcutActivator, Intent>{
  for (final e in WidgetsApp.defaultShortcuts.entries)
    if (!(e.key is SingleActivator &&
        e.value is ActivateIntent &&
        _tvAcceptKeys.contains((e.key as SingleActivator).trigger)))
      e.key: e.value,
  for (final key in _tvAcceptKeys)
    SingleActivator(key, includeRepeats: false): const ActivateIntent(),
};

String androidDisplayName(String value) {
  var result = '';
  for (final part in value.trim().characters) {
    final next = result + part;
    if (next.length > 32 || utf8.encode(next).length > 48) break;
    result = next;
  }
  return result.trim();
}

class BytweenApp extends StatefulWidget {
  const BytweenApp({super.key, this.tv = false, this.portableIdentity});
  final Identity? portableIdentity;
  final bool tv;

  @override
  State<BytweenApp> createState() => _BytweenState();
}

class _BytweenState extends State<BytweenApp> {
  final _navigator = GlobalKey<NavigatorState>();
  final _loaded = ValueNotifier<AppState?>(null);
  late Future<AppState> load = _load();

  Future<AppState> _load() async {
    final state = await AppState.load(
      portableIdentity: widget.portableIdentity,
    );
    if (Platform.isAndroid &&
        (state.name == 'localhost' || state.name == 'Bytween device')) {
      final name = await TvPlatform.deviceName();
      if (name != null && name.trim().isNotEmpty) {
        await state
            .updateSettings(deviceName: androidDisplayName(name))
            .catchError((_) {});
      }
    }
    if (mounted) {
      _loaded.value = state;
      state.appearance.addListener(_retheme);
      state.collection.addListener(_retheme);
      _retheme();
    }
    return state;
  }

  void _retheme() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _loaded.value?.appearance.removeListener(_retheme);
    _loaded.value?.collection.removeListener(_retheme);
    _loaded.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Bytween',
    shortcuts: widget.tv ? tvShortcuts : null,
    theme: bytweenTheme(
      brightness: Brightness.light,
      collection: _loaded.value?.collection.value,
    ),
    darkTheme: bytweenTheme(collection: _loaded.value?.collection.value),
    themeMode: switch (_loaded.value?.appearance.value) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    },
    debugShowCheckedModeBanner: false,
    navigatorKey: _navigator,
    // Incoming requests float above every page, sheet and dialog.
    builder: (context, child) => ValueListenableBuilder(
      valueListenable: _loaded,
      builder: (context, app, _) => IncomingRequestsHost(
        app: app,
        tv: widget.tv,
        navigatorKey: _navigator,
        child: child ?? const SizedBox.shrink(),
      ),
    ),
    home: FutureBuilder(
      future: load,
      builder: (context, snapshot) {
        if (snapshot.data case final state?) {
          return Home(state: state, tv: widget.tv);
        }
        return Scaffold(
          body: Center(
            child: snapshot.hasError
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Bytween couldn’t open its local storage.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () => setState(() => load = _load()),
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  )
                : const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      BrandMark(size: 76),
                      SizedBox(height: 24),
                      SizedBox(
                        width: 96,
                        child: LinearProgressIndicator(
                          semanticsLabel: 'Opening Bytween',
                        ),
                      ),
                    ],
                  ),
          ),
        );
      },
    ),
  );
}
