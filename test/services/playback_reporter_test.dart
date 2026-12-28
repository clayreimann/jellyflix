import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/playback_reporter.dart';

void main() {
  late StreamController<Duration> positions;
  late DateTime time;
  late List<(String, int)> reports;

  setUp(() {
    positions = StreamController<Duration>.broadcast(sync: true);
    time = DateTime(2000);
    reports = [];
  });

  void report() {
    PlaybackReporter(
      positions: positions.stream,
      start: const Duration(seconds: 60),
      now: () => time,
      onStart: (p) => reports.add(('start', p.inSeconds)),
      onProgress: (p) => reports.add(('progress', p.inSeconds)),
      onStop: (p) => reports.add(('stop', p.inSeconds)),
    );
  }

  void at(int elapsed, int position) {
    time = DateTime(2000).add(Duration(seconds: elapsed));
    positions.add(Duration(seconds: position));
  }

  test('throttles progress and stops at the last position', () async {
    report();
    at(1, 61);
    at(5, 65);
    at(9, 69);
    at(10, 70);
    at(11, 71);
    await positions.close();
    expect(reports,
        [('start', 60), ('progress', 65), ('progress', 70), ('stop', 71)]);
  });

  test('ignores zero', () async {
    report();
    at(10, 0);
    await positions.close();
    expect(reports, [('start', 60), ('stop', 60)]);
  });

  test('swallows failing reports', () async {
    final errors = <Object>[];
    PlaybackReporter(
      positions: positions.stream,
      start: Duration.zero,
      interval: Duration.zero,
      onStart: (_) => throw StateError('start'),
      onProgress: (_) async => throw StateError('progress'),
      onStop: (_) => Future.error(StateError('stop')),
      onError: errors.add,
    );
    positions.add(const Duration(seconds: 1));
    await positions.close();
    await pumpEventQueue();
    expect(errors, hasLength(3));
  });
}
