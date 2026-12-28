import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/resume_position.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  int? after(int position, {int duration = 100, bool completed = false}) =>
      resumeTicks(PlayerState(
          position: Duration(seconds: position),
          duration: Duration(seconds: duration),
          completed: completed));

  test('resumes at the position in ticks', () {
    expect(after(42), 420000000);
    expect(after(89), 890000000);
  });

  test('starts over once watched', () {
    expect(after(90), 0);
    expect(after(0, completed: true), 0);
  });

  test('keeps the previous start if playback never began', () {
    expect(after(0), isNull);
    expect(after(0, duration: 0), isNull);
  });

  test('resumes when the duration is unknown', () {
    expect(after(42, duration: 0), 420000000);
  });
}
