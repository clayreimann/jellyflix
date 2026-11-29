import 'dart:async';

import 'package:built_collection/built_collection.dart';
import 'package:flutter_downloader/flutter_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:tentacle/tentacle.dart';
import 'package:universal_io/io.dart';

import 'helpers/download_test_env.dart';

PlaybackInfoResponse _playbackInfo(String id) => PlaybackInfoResponse((b) => b
  ..mediaSources = ListBuilder([
    MediaSourceInfo((s) => s
      ..id = id
      ..container = "mkv"
      ..supportsDirectStream = true)
  ]));

String _playlist(int segments) => [
      "#EXTM3U",
      "#EXT-X-TARGETDURATION:6",
      for (var i = 0; i < segments; i++) ...["#EXTINF:6.0,", "main$i.ts"],
      "#EXT-X-ENDLIST",
    ].join("\n");

void main() {
  final downloads = useTemporaryDocumentsDirectory();

  String folder(String itemId) =>
      "${downloads()}${Platform.pathSeparator}$itemId";

  group('cancel during setup', () {
    test('a download canceled while fetching playback info stops there',
        () async {
      final playbackInfo = Completer<PlaybackInfoResponse>();
      var detailsRequested = false;
      final api = FakeApiService()
        ..onGetPlaybackInfo = (() => playbackInfo.future)
        ..onGetItemDetails = (id) async {
          detailsRequested = true;
          throw StateError("setup should have stopped");
        };
      final service = newDownloadService(api: api);

      service.downloadItem(downloadBitrate: 1000);
      await Future.delayed(Duration.zero);
      expect(service.isDownloading, isTrue);

      final canceled = service.cancelDownload();
      // the server answers after the cancel
      playbackInfo.complete(_playbackInfo(service.itemId));
      await canceled;

      // setup didn't go on to write metadata or recreate the folder
      expect(detailsRequested, isFalse);
      expect(await Directory(folder(service.itemId)).exists(), isFalse);
      expect(service.isDownloading, isFalse);
    });

    test('remove waits for a setup in progress instead of racing it', () async {
      final playbackInfo = Completer<PlaybackInfoResponse>();
      final api = FakeApiService()
        ..onGetPlaybackInfo = (() => playbackInfo.future)
        ..onGetItemDetails = (id) async {
          // setup creates the folder as soon as it has the item details
          await Directory(folder(id)).create(recursive: true);
          throw StateError("stop here");
        };
      final service = newDownloadService(api: api);

      service.downloadItem(downloadBitrate: 1000);
      await Future.delayed(Duration.zero);
      var removed = false;
      final removal = service.removeDownload().then((_) => removed = true);
      await Future.delayed(const Duration(milliseconds: 10));
      expect(removed, isFalse, reason: "remove ran in the middle of setup");

      playbackInfo.complete(_playbackInfo(service.itemId));
      await removal;
      // the folder setup created is gone: remove ran after it, not before
      expect(await Directory(folder(service.itemId)).exists(), isFalse);
    });
  });

  group('HLS progress', () {
    test(
        'counts segments on every check, so a half-written playlist '
        'read early does not stick', () async {
      final service = newDownloadService();
      final id = service.itemId;
      // a progress check lands while the playlist has no segments yet
      await createDownloadFolder(downloads(), id, {"main.m3u8": "#EXTM3U\n"});
      expect(await service.calculateProgress(), 0);

      // the full playlist is in place and every segment is downloaded
      await createDownloadFolder(downloads(), id, {
        "main.m3u8": _playlist(3),
        "main0.ts": "",
        "main1.ts": "",
        "main2.ts": "",
      });
      expect(await service.calculateProgress(), 100);
    });

    test('reports the share of segments on disk', () async {
      final service = newDownloadService();
      await createDownloadFolder(downloads(), service.itemId, {
        "main.m3u8": _playlist(4),
        "main0.ts": "",
      });
      expect(await service.calculateProgress(), 25);
    });

    test('polling a finished download stops after reporting 100', () async {
      final service = newDownloadService();
      await createDownloadFolder(downloads(), service.itemId, {
        "main.m3u8": _playlist(1),
        "main0.ts": "",
      });
      final values = await service.downloadProgress(0).toList();
      expect(values, [100]);
      expect(service.isDownloading, isFalse);
    });
  });

  group('progress polling', () {
    const tick = Duration(milliseconds: 1);

    test('a failed check is retried instead of ending the stream', () async {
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

    test('several failures in a row are all retried', () async {
      var calls = 0;
      Future<int?> check() async {
        calls++;
        if (calls < 5) throw const FileSystemException("moved");
        return 100;
      }

      expect(await DownloadService.pollProgress(check, tick).toList(), [100]);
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
  });

  group('completeDownload', () {
    test('overlapping calls share one run', () async {
      final service = newDownloadService()..isDownloading = true;
      final first = service.completeDownload();
      final second = service.completeDownload();
      expect(identical(first, second), isTrue);
      await first;
      expect(service.isDownloading, isFalse);
      // a later call runs again
      expect(identical(service.completeDownload(), first), isFalse);
    });
  });

  group('writeAtomically', () {
    test('concurrent writers never collide or leave temporary files', () async {
      await createDownloadFolder(downloads(), "x");
      final path = "${folder("x")}${Platform.pathSeparator}metadata.json";
      final contents =
          List.generate(20, (i) => '{"n":$i,"pad":"${"a" * 5000}"}');
      await Future.wait(
          contents.map((c) => DownloadService.writeAtomically(path, c)));
      expect(contents, contains(await File(path).readAsString()));
      final names = await Directory(folder("x"))
          .list()
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .toList();
      expect(names, ["metadata.json"]);
    });

    test('a reader never sees a partly written file', () async {
      await createDownloadFolder(downloads(), "y");
      final path = "${folder("y")}${Platform.pathSeparator}main.m3u8";
      final small = _playlist(1);
      final large = _playlist(5000);
      await DownloadService.writeAtomically(path, small);
      var done = false;
      final writes = () async {
        for (var i = 0; i < 20; i++) {
          await DownloadService.writeAtomically(path, i.isEven ? large : small);
        }
        done = true;
      }();
      while (!done) {
        final read = await File(path).readAsString();
        expect(read == small || read == large, isTrue,
            reason: "read ${read.length} characters");
      }
      await writes;
    });
  });

  group('resume', () {
    test('only stopped background tasks are enqueued again', () {
      expect(DownloadService.needsRequeue(DownloadTaskStatus.failed), isTrue);
      expect(DownloadService.needsRequeue(DownloadTaskStatus.canceled), isTrue);
      expect(DownloadService.needsRequeue(DownloadTaskStatus.paused), isTrue);
      expect(
          DownloadService.needsRequeue(DownloadTaskStatus.undefined), isTrue);
      // still on their way: enqueueing them again downloads them twice
      expect(DownloadService.needsRequeue(DownloadTaskStatus.running), isFalse);
      expect(
          DownloadService.needsRequeue(DownloadTaskStatus.enqueued), isFalse);
      expect(
          DownloadService.needsRequeue(DownloadTaskStatus.complete), isFalse);
    });
  });
}
