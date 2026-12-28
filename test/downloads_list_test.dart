import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:universal_io/io.dart';

import 'helpers/download_test_env.dart';

void main() {
  final downloads = useDownloadTestEnvironment();

  group('getDownloadedItems', () {
    test('is empty when nothing has been downloaded yet', () async {
      // the downloads folder doesn't exist; this used to throw
      expect(await Directory(downloads()).exists(), isFalse);
      expect(await DownloadService.getDownloadedItems(), isEmpty);
    });

    test('lists one id per item folder and ignores loose files', () async {
      await createDownloadFolder(downloads(), "a");
      await createDownloadFolder(downloads(), "b");
      await File("${downloads()}${Platform.pathSeparator}stray.txt")
          .writeAsString("x");
      expect((await DownloadService.getDownloadedItems())..sort(), ["a", "b"]);
    });
  });

  group('changes', () {
    test('removing a download announces its id', () async {
      final service = newDownloadService();
      await createDownloadFolder(downloads(), service.itemId);
      final announced = DownloadService.changes.first;
      await service.removeDownload();
      expect(await announced, service.itemId);
      expect(
          await Directory(
                  "${downloads()}${Platform.pathSeparator}${service.itemId}")
              .exists(),
          isFalse);
    });
  });

  group('getDownloadsProvider', () {
    late ProviderContainer container;
    late ProviderSubscription<AsyncValue<List<String>>> sub;

    // Like opening the Downloads tab: the list is read once and the
    // subscription keeps the autoDispose provider alive, as the mounted tab
    // does.
    void openTab() {
      container = ProviderContainer();
      sub = container.listen(getDownloadsProvider, (_, __) {});
    }

    tearDown(() {
      sub.close();
      container.dispose();
    });

    Future<List<String>> settled() async {
      // past the provider's debounce, then wait for the reload to finish
      await Future.delayed(const Duration(milliseconds: 400));
      return container.read(getDownloadsProvider.future);
    }

    test('picks up a download added while the tab is mounted', () async {
      openTab();
      expect(await container.read(getDownloadsProvider.future), isEmpty);

      final service = newDownloadService();
      await createDownloadFolder(downloads(), service.itemId);
      // nothing announced yet: the list is the one read on first build
      expect(await container.read(getDownloadsProvider.future), isEmpty);

      // the service announces new metadata the same way it announces removal
      final other = newDownloadService();
      await createDownloadFolder(downloads(), other.itemId);
      await other.removeDownload();
      expect(await settled(), [service.itemId]);
    });

    test('drops a removed download while the tab is mounted', () async {
      final service = newDownloadService();
      await createDownloadFolder(downloads(), service.itemId);
      openTab();
      expect(
          await container.read(getDownloadsProvider.future), [service.itemId]);

      await service.removeDownload();
      expect(await settled(), isEmpty);
    });

    test('several changes together reload the list once', () async {
      var builds = 0;
      container = ProviderContainer();
      sub = container.listen(getDownloadsProvider, (_, next) {
        if (next.hasValue && !next.isLoading) builds++;
      });
      await container.read(getDownloadsProvider.future);
      builds = 0;

      for (var i = 0; i < 5; i++) {
        final service = newDownloadService();
        await createDownloadFolder(downloads(), service.itemId);
        await service.removeDownload();
      }
      await settled();
      await Future.delayed(Duration.zero);
      expect(builds, 1);
    });
  });

  group('remove all downloads', () {
    test('works every time, not once per launch', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      for (var i = 0; i < 2; i++) {
        final folder = await createDownloadFolder(downloads(), "all$i");
        await container.read(cancelAndDeleteDownloadProvider)();
        expect(await folder.exists(), isFalse);
      }
    });

    test('survives a download button appearing while it runs', () async {
      final service = newDownloadService()..isDownloading = true;
      final folder = await createDownloadFolder(downloads(), service.itemId);
      final removal = DownloadService.cancelAndDeleteAllDownloads();
      newDownloadService();
      await removal;
      expect(await folder.exists(), isFalse);
    });

    test('refreshes the list', () async {
      final announced = DownloadService.changes.first;
      await DownloadService.cancelAndDeleteAllDownloads();
      await announced;
    });
  });
}
