import 'dart:async';

typedef PlaybackReport = FutureOr<void> Function(Duration position);

/// Best-effort start, progress and stop reports, ending with [positions].
class PlaybackReporter {
  PlaybackReporter({
    required Stream<Duration> positions,
    required Duration start,
    required PlaybackReport onStart,
    required PlaybackReport onProgress,
    required PlaybackReport onStop,
    this.onError,
    Duration interval = const Duration(seconds: 5),
    DateTime Function() now = DateTime.now,
  }) : _position = start {
    var lastReport = now();
    _send(onStart);
    positions.listen((position) {
      if (position == Duration.zero) return;
      _position = position;
      if (now().difference(lastReport) < interval) return;
      lastReport = now();
      _send(onProgress);
    }, onDone: () => _send(onStop));
  }

  final void Function(Object error)? onError;
  Duration _position;

  Future<void> _send(PlaybackReport report) async {
    try {
      await report(_position);
    } catch (e) {
      onError?.call(e);
    }
  }
}
