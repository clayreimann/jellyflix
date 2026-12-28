import 'package:media_kit/media_kit.dart';

/// Start ticks for playing again after [state], null to keep the previous start.
int? resumeTicks(PlayerState state) {
  final position = state.position;
  if (state.completed ||
      (state.duration > Duration.zero && position >= state.duration * 0.9)) {
    return 0;
  }
  if (position == Duration.zero) return null;
  return position.inMicroseconds * 10;
}
