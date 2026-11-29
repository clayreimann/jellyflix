import 'dart:convert';

import 'package:built_collection/built_collection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/models/playback_info_response_serializer.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:tentacle/tentacle.dart';
import 'package:universal_io/io.dart';

import 'helpers/download_test_env.dart';

const _oldContainer =
    "/var/mobile/Containers/Data/Application/OLD-ID/Documents/jellyflix/downloads";

String _metadataJson(String itemId, String? path) => jsonEncode({
      "Id": itemId,
      "Name": "Episode",
      "Type": "episode",
      "RunTimeTicks": 0,
      "SeriesName": "",
      "SeriesId": "",
      "IndexNumber": 1,
      "ParentIndexNumber": 1,
      "Path": path,
      "DownloadSize": null,
    });

void main() {
  group('relocatePath', () {
    const now =
        "/var/mobile/Containers/Data/Application/NEW-ID/Documents/jellyflix/downloads";

    test('saved paths follow the app folder after an update', () {
      expect(DownloadService.relocatePath("$_oldContainer/abc/main.m3u8", now),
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

    test('nested files keep their place under the item folder', () {
      expect(
          DownloadService.relocatePath(
              "$_oldContainer/abc/subs/English.srt", now),
          "$now/abc/subs/English.srt");
    });

    test('Windows-style separators in a stored path are understood', () {
      expect(
          DownloadService.relocatePath(
              r"C:\Users\old\Documents\jellyflix\downloads\abc\abc.mkv", now),
          "$now/abc/abc.mkv");
    });
  });

  group('directStreamFileName', () {
    test('uses the item id, not the media source id', () {
      // an item with several versions streams another media source
      expect(
          DownloadService.directStreamFileName("item1",
              "https://server/Videos/source2/stream.mkv?mediaSourceId=source2&Static=true"),
          "item1.mkv");
    });

    test('keeps the extension from the stream URL as is', () {
      // the container can be reported as a list; the file is saved under
      // the same name, so the stored path matches it
      expect(
          DownloadService.directStreamFileName("item1",
              "https://server/Videos/item1/stream.mov,mp4,m4a?Static=true"),
          "item1.mov,mp4,m4a");
    });
  });

  group('getMetadata', () {
    final downloads = useTemporaryDocumentsDirectory();

    test('maps a path from an old app folder onto the current one', () async {
      final service = newDownloadService();
      final id = service.itemId;
      await createDownloadFolder(downloads(), id, {
        "main.m3u8": "#EXTM3U",
        "metadata.json": _metadataJson(id, "$_oldContainer/$id/main.m3u8"),
      });
      final metadata = await service.getMetadata();
      expect(metadata.path,
          "${downloads()}${Platform.pathSeparator}$id${Platform.pathSeparator}main.m3u8");
      expect(await File(metadata.path!).exists(), isTrue);
    });

    test('falls back to the direct-stream file actually in the folder',
        () async {
      final service = newDownloadService();
      final id = service.itemId;
      // the name stored by older versions: <mediaSourceId>.<container>
      await createDownloadFolder(downloads(), id, {
        "$id.mp4": "video",
        "image.jpg": "",
        "metadata.json":
            _metadataJson(id, "$_oldContainer/$id/source2.mov,mp4,m4a"),
      });
      final metadata = await service.getMetadata();
      expect(metadata.path,
          "${downloads()}${Platform.pathSeparator}$id${Platform.pathSeparator}$id.mp4");
    });

    test('falls back to the playlist when no path was stored', () async {
      final service = newDownloadService();
      final id = service.itemId;
      await createDownloadFolder(downloads(), id, {
        "main.m3u8": "#EXTM3U",
        "metadata.json": _metadataJson(id, null),
      });
      final metadata = await service.getMetadata();
      expect(metadata.path, endsWith("main.m3u8"));
    });

    test('keeps the mapped path when there is no playable file yet', () async {
      // e.g. a direct-stream download still in progress
      final service = newDownloadService();
      final id = service.itemId;
      await createDownloadFolder(downloads(), id, {
        "metadata.json": _metadataJson(id, "$_oldContainer/$id/$id.mkv"),
      });
      final metadata = await service.getMetadata();
      expect(metadata.path,
          "${downloads()}${Platform.pathSeparator}$id${Platform.pathSeparator}$id.mkv");
    });

    test('a missing metadata file is still an error', () async {
      final service = newDownloadService();
      await createDownloadFolder(downloads(), service.itemId);
      await expectLater(service.getMetadata(), throwsException);
    });
  });

  group('getPlaybackInfoFromFile', () {
    final downloads = useTemporaryDocumentsDirectory();

    PlaybackInfoResponse info(String id) => PlaybackInfoResponse((b) => b
      ..mediaSources = ListBuilder([
        MediaSourceInfo((s) => s
          ..id = id
          ..mediaStreams = ListBuilder([
            MediaStream((m) => m
              ..type = MediaStreamType.video
              ..index = 0),
            MediaStream((m) => m
              ..type = MediaStreamType.subtitle
              ..index = 2
              ..deliveryMethod = SubtitleDeliveryMethod.external_
              ..deliveryUrl = "$_oldContainer/$id/English.srt"),
            MediaStream((m) => m
              ..type = MediaStreamType.subtitle
              ..index = 3
              ..deliveryMethod = SubtitleDeliveryMethod.external_
              ..deliveryUrl =
                  "https://server/Videos/$id/Subtitles/3/0/Stream.srt"),
          ]))
      ]));

    test('maps downloaded subtitles onto the current app folder', () async {
      final service = newDownloadService();
      final id = service.itemId;
      await createDownloadFolder(downloads(), id, {
        "playback_info.json": PlaybackInfoResponseSerializer.toJson(info(id)),
      });
      final streams = (await service.getPlaybackInfoFromFile())
          .mediaSources!
          .first
          .mediaStreams!;
      expect(streams[1].deliveryUrl,
          "${downloads()}${Platform.pathSeparator}$id${Platform.pathSeparator}English.srt");
    });

    test('leaves server URLs and streams without a URL alone', () async {
      final service = newDownloadService();
      final id = service.itemId;
      await createDownloadFolder(downloads(), id, {
        "playback_info.json": PlaybackInfoResponseSerializer.toJson(info(id)),
      });
      final streams = (await service.getPlaybackInfoFromFile())
          .mediaSources!
          .first
          .mediaStreams!;
      expect(streams[0].deliveryUrl, isNull);
      expect(streams[2].deliveryUrl,
          "https://server/Videos/$id/Subtitles/3/0/Stream.srt");
    });
  });
}
