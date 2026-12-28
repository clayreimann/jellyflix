import 'dart:async';

typedef PlaybackReport = FutureOr<void> Function(Duration position);
typedef PlaybackProgressReport = FutureOr<void> Function(
  Duration position,
  bool isPaused,
);

/// Best-effort start, progress and stop reports, ending with [positions].
class PlaybackReporter {
  PlaybackReporter({
    required Stream<Duration> positions,
    required Stream<bool> playing,
    required Duration start,
    required PlaybackReport onStart,
    required PlaybackProgressReport onProgress,
    required PlaybackReport onStop,
    this.onError,
    Duration interval = const Duration(seconds: 5),
  }) : _position = start {
    var isPaused = false;
    var hasPlayed = false;
    void progress() => _send(() => onProgress(_position, isPaused));

    _send(() => onStart(_position));
    final timer = Timer.periodic(interval, (_) => progress());
    final playingSubscription = playing.listen((isPlaying) {
      hasPlayed |= isPlaying;
      // not playing while first buffering isn't a pause
      final paused = hasPlayed && !isPlaying;
      if (paused == isPaused) return;
      isPaused = paused;
      progress();
    });
    positions.listen(
      (position) {
        if (position != Duration.zero) _position = position;
      },
      onDone: () {
        timer.cancel();
        playingSubscription.cancel();
        _send(() => onStop(_position));
      },
    );
  }

  final void Function(Object error)? onError;
  Duration _position;

  Future<void> _send(FutureOr<void> Function() report) async {
    try {
      await report();
    } catch (e) {
      onError?.call(e);
    }
  }
}
