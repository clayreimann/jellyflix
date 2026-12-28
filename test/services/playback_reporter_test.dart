import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/playback_reporter.dart';

void main() {
  late StreamController<Duration> positions;
  late StreamController<bool> playing;
  late List<(String, int, bool?)> reports;

  setUp(() {
    positions = StreamController<Duration>.broadcast(sync: true);
    playing = StreamController<bool>.broadcast(sync: true);
    reports = [];
  });

  void report() {
    PlaybackReporter(
      positions: positions.stream,
      playing: playing.stream,
      start: const Duration(seconds: 60),
      onStart: (p) => reports.add(('start', p.inSeconds, null)),
      onProgress: (p, paused) => reports.add(('progress', p.inSeconds, paused)),
      onStop: (p) => reports.add(('stop', p.inSeconds, null)),
    );
  }

  void at(int seconds) => positions.add(Duration(seconds: seconds));

  Future<void> wait(WidgetTester tester, int seconds) =>
      tester.pump(Duration(seconds: seconds));

  testWidgets('reports the last position every interval', (tester) async {
    report();
    at(61);
    await wait(tester, 4);
    expect(reports, [('start', 60, null)]);
    at(65);
    await wait(tester, 1);
    expect(reports.last, ('progress', 65, false));
    await positions.close();
  });

  testWidgets('keeps reporting a pause at the same position', (tester) async {
    report();
    playing.add(true);
    at(62);
    playing.add(false);
    expect(reports.last, ('progress', 62, true));
    await wait(tester, 5);
    await wait(tester, 5);
    expect(reports.skip(1), List.filled(3, ('progress', 62, true)));
    await positions.close();
  });

  testWidgets('reports pause and resume at once, ignoring repeats', (
    tester,
  ) async {
    report();
    playing
      ..add(true)
      ..add(false)
      ..add(false)
      ..add(true)
      ..add(true);
    expect(reports.skip(1), [('progress', 60, true), ('progress', 60, false)]);
    await positions.close();
  });

  testWidgets('initial buffering is not a pause', (tester) async {
    report();
    playing.add(false);
    await wait(tester, 5);
    expect(reports.skip(1), [('progress', 60, false)]);
    await positions.close();
  });

  testWidgets('stops once and reports nothing after', (tester) async {
    report();
    playing.add(true);
    at(70);
    await positions.close();
    playing.add(false);
    await wait(tester, 20);
    expect(reports, [('start', 60, null), ('stop', 70, null)]);
    expect(playing.hasListener, isFalse);
  });

  testWidgets('ignores zero', (tester) async {
    report();
    at(0);
    await positions.close();
    expect(reports, [('start', 60, null), ('stop', 60, null)]);
  });

  testWidgets('swallows failing reports', (tester) async {
    final errors = <Object>[];
    PlaybackReporter(
      positions: positions.stream,
      playing: playing.stream,
      start: Duration.zero,
      onStart: (_) => throw StateError('start'),
      onProgress: (_, __) async => throw StateError('progress'),
      onStop: (_) => Future.error(StateError('stop')),
      onError: errors.add,
    );
    await wait(tester, 5);
    await positions.close();
    await tester.pump();
    expect(errors, hasLength(3));
  });
}
