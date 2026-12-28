import 'dart:async';
import 'dart:convert';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/async_lock.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:universal_io/io.dart';

import 'helpers/download_test_env.dart';

void main() {
  final downloads = useDownloadTestEnvironment();

  Directory folder(DownloadService service) =>
      Directory("${downloads()}${Platform.pathSeparator}${service.itemId}");

  Future<TaskRecord?> record(DownloadService service) =>
      FileDownloader().database.recordForId("media-${service.itemId}");

  Future<void> until(FutureOr<bool> Function() condition) async {
    for (var i = 0; i < 100; i++) {
      if (await condition()) return;
      await Future.delayed(const Duration(milliseconds: 20));
    }
    fail("timed out");
  }

  /// Long enough for a start that wasn't stopped to enqueue its task.
  Future<void> settle() => Future.delayed(const Duration(milliseconds: 400));

  /// Folder prepared and task handed to the downloader.
  Future<void> expectDownloading(DownloadService service) async {
    await until(() async => await record(service) != null);
    await settle();
    expect(await record(service), isNotNull);
    expect((await service.getMetadata()).name, "Movie");
    expect(await service.calculateProgress(), isNotNull);
  }

  Future<void> expectGone(DownloadService service) async {
    await settle();
    expect(await folder(service).exists(), isFalse);
    expect(await record(service), isNull);
    expect(await service.calculateProgress(), isNull);
    expect(service.isDownloading, isFalse);
  }

  Future<void> interrupted(DownloadService service) => createDownloadFolder(
        downloads(),
        service.itemId,
        {
          "metadata.json": jsonEncode({
            "Id": service.itemId,
            "Name": "Movie",
            "Type": "movie",
            "RunTimeTicks": 1,
            "FileName": "media.mkv",
            "DownloadBitrate": 1,
          })
        },
      );

  tearDown(() async {
    await FileDownloader().reset(group: DownloadService.downloadGroup);
    await FileDownloader().database.deleteAllRecords();
  });

  test('AsyncLock runs one body at a time and survives errors', () async {
    final lock = AsyncLock();
    final log = <String>[];
    final failing = lock.run(() async {
      log.add("a start");
      await Future.delayed(const Duration(milliseconds: 5));
      log.add("a end");
      throw StateError("a");
    });
    final next = lock.run(() async => log.add("b"));
    await expectLater(failing, throwsStateError);
    await next;
    expect(log, ["a start", "a end", "b"]);
  });

  test('starting twice prepares the download once', () async {
    final api = FakeApiService();
    final service = newDownloadService(api: api)
      ..downloadItem(downloadBitrate: 1)
      ..downloadItem(downloadBitrate: 1);
    await expectDownloading(service);
    expect(api.setups, 1);
  });

  for (final gap in [0, 20, 150]) {
    test('resuming twice, $gap ms apart, keeps the download', () async {
      final api = FakeApiService()
        ..onGetItemDetails =
            () => Future.delayed(const Duration(milliseconds: 100));
      final service = newDownloadService(api: api);
      await interrupted(service);
      final first = service.resumeDownload();
      await Future.delayed(Duration(milliseconds: gap));
      await Future.wait([first, service.resumeDownload()]);
      await expectDownloading(service);
      expect(api.setups, 1);
    });
  }

  test('canceling right after resuming wins', () async {
    final service = newDownloadService();
    await interrupted(service);
    final resume = service.resumeDownload();
    await service.cancelDownload();
    await resume;
    await expectGone(service);
  });

  test('cancel does not wait for a slow server', () async {
    final api = FakeApiService()..onGetPlaybackInfo = () => Completer().future;
    final service = newDownloadService(api: api)
      ..downloadItem(downloadBitrate: 1);
    await until(() => api.setups == 1);
    await service.cancelDownload().timeout(const Duration(seconds: 1));
    await expectGone(service);
  });

  test('cancel sticks at any point of the setup', () async {
    Future<void> cancelAfter(int delay) async {
      final api = FakeApiService()
        ..onGetItemDetails =
            () => Future.delayed(const Duration(milliseconds: 20));
      final service = newDownloadService(api: api)
        ..downloadItem(downloadBitrate: 1);
      await Future.delayed(Duration(milliseconds: delay));
      await service.cancelDownload();
      await expectGone(service);
    }

    await Future.wait(
        [for (var delay = 0; delay <= 120; delay += 5) cancelAfter(delay)]);
  });

  test('cancel sticks while the task is being enqueued', () async {
    final api = FakeApiService();
    final service = newDownloadService(api: api);
    Future<void>? cancel;
    var reads = 0;
    api.onHeaders = () {
      if (++reads == 2) cancel = service.cancelDownload();
    };
    service.downloadItem(downloadBitrate: 1);
    await until(() => cancel != null);
    await cancel;
    await expectGone(service);
  });

  test('downloading again right after canceling keeps the new one', () async {
    for (var delay = 0; delay <= 80; delay += 20) {
      final api = FakeApiService()
        ..onGetItemDetails =
            () => Future.delayed(const Duration(milliseconds: 40));
      final service = newDownloadService(api: api)
        ..downloadItem(downloadBitrate: 1);
      await Future.delayed(Duration(milliseconds: delay));
      final cancel = service.cancelDownload();
      service.downloadItem(downloadBitrate: 1);
      await cancel;
      await expectDownloading(service);
    }
  });

  test('a failed start leaves nothing behind', () async {
    final api = FakeApiService()
      ..onGetItemDetails = () async => throw StateError("server");
    final service = newDownloadService(api: api)
      ..downloadItem(downloadBitrate: 1);
    await expectGone(service);
  });

  test('progress goes on after a failed check', () async {
    final service = newDownloadService();
    final dir = await createDownloadFolder(
        downloads(), service.itemId, {"metadata.json": '{"Id": "x'});
    final events = <Object?>[];
    final sub =
        service.downloadProgress(1).listen(events.add, onError: events.add);
    await Future.delayed(const Duration(milliseconds: 300));
    await interrupted(service);
    await until(() => events.isNotEmpty);
    await sub.cancel();
    expect(events, [0]);
    expect(await dir.exists(), isTrue);
  });

  test('an error that persists is reported once', () async {
    final service = newDownloadService();
    await createDownloadFolder(
        downloads(), service.itemId, {"metadata.json": '{"Id": "x'});
    final events = <Object?>[];
    final sub =
        service.downloadProgress(0).listen(events.add, onError: events.add);
    await Future.delayed(const Duration(milliseconds: 300));
    expect(events, [isA<FormatException>()]);
    await interrupted(service);
    await until(() => events.length > 1);
    await sub.cancel();
    expect(events[1], 0);
  });
}
