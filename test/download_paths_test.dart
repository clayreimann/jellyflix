import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/download_service.dart';

void main() {
  const now =
      "/var/mobile/Containers/Data/Application/NEW-ID/Documents/jellyflix/downloads";

  test('saved paths follow the app folder after an update', () {
    expect(
        DownloadService.relocatePath(
            "/var/mobile/Containers/Data/Application/OLD-ID/Documents/jellyflix/downloads/abc/main.m3u8",
            now),
        "$now/abc/main.m3u8");
  });

  test('paths already in the current folder are unchanged', () {
    expect(DownloadService.relocatePath("$now/abc/abc.mp4", now),
        "$now/abc/abc.mp4");
  });

  test('paths outside the downloads folder are unchanged', () {
    expect(DownloadService.relocatePath("/somewhere/else.mp4", now),
        "/somewhere/else.mp4");
  });
}
