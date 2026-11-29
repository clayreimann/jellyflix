import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/download_service.dart';

void main() {
  const tick = Duration(milliseconds: 1);

  test('a failed progress check is retried instead of ending the stream',
      () async {
    var calls = 0;
    Future<int?> check() async {
      calls++;
      if (calls == 2) throw const FormatException("half-written file");
      return calls == 1 ? 40 : 100;
    }

    final values = await DownloadService.pollProgress(check, tick).toList();
    expect(values, [40, 100]);
    expect(calls, 3);
  });

  test('polling stops once the download is complete', () async {
    var calls = 0;
    Future<int?> check() async {
      calls++;
      return 100;
    }

    final values = await DownloadService.pollProgress(check, tick).toList();
    expect(values, [100]);
    expect(calls, 1);
  });

  test('polling continues while there is no download yet', () async {
    var calls = 0;
    Future<int?> check() async {
      calls++;
      return calls < 3 ? null : 100;
    }

    final values = await DownloadService.pollProgress(check, tick).toList();
    expect(values, [null, null, 100]);
  });
}
