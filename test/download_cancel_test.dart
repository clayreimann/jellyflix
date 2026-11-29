import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:universal_io/io.dart';

import 'helpers/download_test_env.dart';

void main() {
  final downloads = useTemporaryDocumentsDirectory();

  Future<bool> exists(String itemId) =>
      Directory("${downloads()}${Platform.pathSeparator}$itemId").exists();

  group('cancelDownload', () {
    test('works on an item that was never started in this session', () async {
      // e.g. after an app restart; _download used to be an unset `late`
      final service = newDownloadService();
      await createDownloadFolder(downloads(), service.itemId);
      await service.cancelDownload();
      expect(await exists(service.itemId), isFalse);
      expect(service.isDownloading, isFalse);
    });

    test('cancels the running transfer and hands out a fresh token', () async {
      final service = newDownloadService();
      final running = service.cancelToken;
      await service.cancelDownload();
      expect(running.isCancelled, isTrue);
      expect(service.cancelToken, isNot(same(running)));
      expect(service.cancelToken.isCancelled, isFalse);
    });

    test('offline: a failed stop report neither throws nor poisons the token',
        () async {
      final api = FakeApiService()
        ..onReportStopPlayback =
            () async => throw const SocketException("offline");
      final service = newDownloadService(api: api);
      await createDownloadFolder(downloads(), service.itemId);

      await service.cancelDownload();

      expect(api.reportStopCalls, 1);
      expect(await exists(service.itemId), isFalse);
      // the next download of this item must not be canceled from the start
      expect(service.cancelToken.isCancelled, isFalse);
    });
  });

  group('cancelAndDeleteAllDownloads', () {
    test('removes everything even when idle items have a service', () async {
      // a service exists for every item a download button was shown for
      final idle = newDownloadService();
      final downloaded = newDownloadService();
      await createDownloadFolder(downloads(), downloaded.itemId);
      await createDownloadFolder(downloads(), "other");

      await DownloadService.cancelAndDeleteAllDownloads();

      expect(await Directory(downloads()).exists(), isFalse);
      expect(idle.isDownloading, isFalse);
    });

    test('cancels only the items that are downloading', () async {
      final idleApi = FakeApiService();
      final activeApi = FakeApiService();
      newDownloadService(api: idleApi);
      final active = newDownloadService(api: activeApi)..isDownloading = true;
      final running = active.cancelToken;

      await DownloadService.cancelAndDeleteAllDownloads();

      expect(running.isCancelled, isTrue);
      expect(active.isDownloading, isFalse);
      expect(activeApi.reportStopCalls, 1);
      // no stop report (a server call) for items that weren't downloading
      expect(idleApi.reportStopCalls, 0);
    });

    test('keeps going when canceling one item fails', () async {
      final active = newDownloadService(
          api: FakeApiService()
            ..onReportStopPlayback = () async => throw StateError("boom"))
        ..isDownloading = true;
      await createDownloadFolder(downloads(), active.itemId);
      await DownloadService.cancelAndDeleteAllDownloads();
      expect(await Directory(downloads()).exists(), isFalse);
    });

    test('announces the change so the Downloads list refreshes', () async {
      await createDownloadFolder(downloads(), "a");
      final announced = DownloadService.changes.first;
      await DownloadService.cancelAndDeleteAllDownloads();
      await announced.timeout(const Duration(seconds: 1));
    });
  });

  group('cancelAndDeleteDownloadProvider', () {
    test('removes downloads every time it is used, not just the first',
        () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await createDownloadFolder(downloads(), "first");
      await container.read(cancelAndDeleteDownloadProvider)();
      expect(await Directory(downloads()).exists(), isFalse);

      await createDownloadFolder(downloads(), "second");
      await container.read(cancelAndDeleteDownloadProvider)();
      expect(await Directory(downloads()).exists(), isFalse);
    });
  });
}
