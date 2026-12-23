// Local UI latency probe. No network, production storage or file transfers.
import 'dart:io';
import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:bytween/app_state.dart';
import 'package:bytween/tv/tv_platform.dart';
import 'package:bytween/core/identity.dart';
import 'package:bytween/core/journal.dart';
import 'package:bytween/core/models.dart';
import 'package:bytween/ui/home.dart';
import 'package:bytween/ui/theme.dart';
import 'package:bytween/ui/transfers.dart';
import 'package:material_ui/material_ui.dart';

class Sample extends AppState {
  Sample()
    : super(
        Journal(Directory('/unused'), Directory('/unused/received')),
        Identity.generate(),
        List.generate(
          180,
          (i) => Job(
            id: 'sample$i',
            token: 't',
            peer: Peer('Studio', '127.0.0.1', 1234, 'a' * 64),
            entries: [Entry('Trip $i.mp4', 12345)],
            encrypted: true,
            incoming: false,
            state: JobState.complete,
            created: DateTime.utc(2026, 1, 1, 0, i),
            offsets: [12345],
          ),
        ),
        'Preview',
        false,
      );
  @override
  void startAutoReceive() {}
  @override
  Future<void> discover({bool refresh = false}) async {}
}

final binding = WidgetsFlutterBinding.ensureInitialized();
Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
Element? locate(bool Function(Widget w) f) {
  Element? hit;
  void walk(Element e) {
    if (hit != null) return;
    if (f(e.widget)) {
      hit = e;
      return;
    }
    e.visitChildren(walk);
  }

  walk(binding.rootElement!);
  return hit;
}

int id = 1;
void tap(String label) {
  final e = locate((w) => w is Text && w.data == label);
  if (e == null) throw StateError('Missing $label');
  final b = e.findRenderObject() as RenderBox;
  final p = b.localToGlobal(b.size.center(Offset.zero));
  binding.handlePointerEvent(PointerDownEvent(position: p, pointer: ++id));
  binding.handlePointerEvent(PointerUpEvent(position: p, pointer: id));
}

Future<void> main() async {
  var failed = false;
  try {
    binding.addTimingsCallback((values) {
      frames.addAll(values);
    });
    FlutterError.onError = (d) {
      failed = true;
      debugPrint('PROBE ERROR ${d.exceptionAsString().split("\n").first}');
    };
    final app = Sample();
    final sw = Stopwatch()..start();
    final isTv = await TvPlatform.isTv();
    sw.reset();
    runApp(
      MaterialApp(
        theme: bytweenTheme(),
        home: Home(state: app, tv: isTv),
      ),
    );
    await binding.endOfFrame;
    await binding.endOfFrame;
    debugPrint('PROBE shell_us=${sw.elapsedMicroseconds} tv=$isTv');
    await pause(700);
    for (int i = 0; i < 5; i++) {
      for (final name in ['Transfers', 'Settings', 'Send']) {
        sw.reset();
        tap(name);
        await binding.endOfFrame;
        final us = sw.elapsedMicroseconds;
        if (name == 'Transfers' && locate((w) => w is TransfersPage) == null) {
          throw StateError('no transfer page');
        }
        debugPrint('PROBE $i $name $us');
        await pause(340);
        if (name == 'Transfers' && i == 2) {
          final page = locate((w) => w is TransfersPage);
          if (page != null) {
            final pos = Scrollable.of(page).position;
            debugPrint('PROBE scroll_extent=${pos.maxScrollExtent}');
            if (pos.maxScrollExtent > 0) {
              await pos.animateTo(
                pos.maxScrollExtent.clamp(0, 2700).toDouble(),
                duration: const Duration(milliseconds: 1200),
                curve: Curves.linear,
              );
              pos.jumpTo(0);
              await pause(340);
            }
          }
        }
      }
    }
    await pause(1100);
    final ts = frames.map((f) => f.buildDuration.inMicroseconds).toList()
      ..sort();
    final rs = frames.map((f) => f.rasterDuration.inMicroseconds).toList()
      ..sort();
    if (ts.isNotEmpty) {
      debugPrint(
        'PROBE frames=${ts.length} build95_us=${ts[(ts.length * .95).floor()]} raster95_us=${rs[(rs.length * .95).floor()]} buildOver16=${ts.where((t) => t > 16667).length}',
      );
    }

    debugPrint('PROBE DONE');
  } catch (e, s) {
    failed = true;
    debugPrint('PROBE ABORT $e $s');
  }
  await pause(250);
  exit(failed ? 1 : 0);
}

final frames = <FrameTiming>[];
