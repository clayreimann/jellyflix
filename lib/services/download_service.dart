import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_downloader/flutter_downloader.dart';
import 'package:jellyflix/models/playback_info_response_serializer.dart';
import 'package:jellyflix/services/jfx_logger.dart';
import 'package:jellyflix/services/player_helper.dart';
import 'package:universal_io/io.dart';
import 'package:tentacle/tentacle.dart';
import 'package:path_provider/path_provider.dart';
import 'package:async/async.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';

import 'package:jellyflix/models/download_metadata.dart';
import 'package:jellyflix/navigation/app_router.dart';
import 'package:jellyflix/providers/scaffold_key.dart';
import 'package:jellyflix/services/api_service.dart';
import 'package:jellyflix/services/connectivity_service.dart';
import 'package:jellyflix/services/locks.dart';

class DownloadService {
  static final Map<String, DownloadService> _instances = {};

  static final StreamController<String> _changes =
      StreamController<String>.broadcast();

  /// Emits an item id whenever a download is added or removed (or its
  /// artwork lands on disk), so lists of downloads can refresh while they
  /// stay on screen.
  static Stream<String> get changes => _changes.stream;

  void _notifyChanged() => _changes.add(itemId);

  /// Announces a change to [itemId] that happened outside this service, such
  /// as the item joining or leaving the download queue.
  static void notifyChanged(String itemId) => _changes.add(itemId);

  /// One lock per item: starting, resuming, canceling and removing a
  /// download each take several awaited steps on the same folder and
  /// background tasks, and must not interleave.
  static final KeyedLocks _locks = KeyedLocks();
  Future<T> _locked<T>(Future<T> Function() body) => _locks.run(itemId, body);

  /// Every progress check of a finished download ends in completeDownload,
  /// often several at once (each row and button showing the item).
  final SingleFlight<void> _completing = SingleFlight();

  final ApiService _api;
  CancelableOperation<void>? _download;
  late final String itemId;
  late final ConnectivityService connectivityService;
  late final JfxLogger logger;
  Dio? _dio;

  bool isDownloading = false;

  /// Set from [downloadItem] until its setup (on Android and iOS) or its
  /// whole transfer (on desktop) has finished, failed or been canceled.
  bool _starting = false;
  int _starts = 0;
  CancelToken cancelToken = CancelToken();
  List<String> downloadTaskIds = [];
  int? totalChunks;

  factory DownloadService(
    api, {
    required String itemId,
    required ConnectivityService connectivityService,
    required JfxLogger logger,
  }) {
    if (_instances.containsKey(itemId)) {
      return _instances[itemId]!;
    } else {
      final instance = DownloadService._internal(api,
          itemId: itemId,
          connectivityService: connectivityService,
          logger: logger);
      _instances[itemId] = instance;
      return instance;
    }
  }

  DownloadService._internal(
    this._api, {
    required this.itemId,
    required this.connectivityService,
    required this.logger,
  }) {
    if (_api.currentUser != null) {
      _dio = Dio(
        BaseOptions(
          headers: _api.headers,
          baseUrl: _api.currentUser!.serverAdress!,
        ),
      );
    }
    connectivityService.connectionStatusStream.listen((isConnected) {
      if (isConnected && _api.currentUser?.serverAdress != null) {
        _dio = Dio(
          BaseOptions(
            headers: _api.headers,
            baseUrl: _api.currentUser!.serverAdress!,
          ),
        );
      } else {
        _dio = null;
      }
    });
  }

  static Future<List<String>> getDownloadedItems() async {
    var downloadDir = await getDownloadDirectory();
    // nothing has been downloaded yet (or everything was removed)
    if (!await Directory(downloadDir).exists()) {
      return [];
    }

    // get all folders in downloadDir
    var contents = await Directory(downloadDir)
        .list()
        .where((event) => event is Directory)
        .map((event) => event.path.split(Platform.pathSeparator).last)
        .toList();
    return contents;
  }

  Future<String> getDownloadedItemPath() async {
    var downloadDir = await getDownloadDirectory();
    return "$downloadDir${Platform.pathSeparator}$itemId${Platform.pathSeparator}main.m3u8";
  }

  Future<PlaybackInfoResponse> getDownloadInfo(
      {int? audioStreamIndex,
      int? subtitleStreamIndex,
      required int downloadBitrate}) async {
    return (await _api.getPlaybackInfo(
        itemId: itemId,
        maxStreamingBitrate: downloadBitrate,
        audioStreamIndex: audioStreamIndex,
        subtitleStreamIndex: subtitleStreamIndex));
  }

  void downloadItem(
      {int? audioStreamIndex,
      int? subtitleStreamIndex,
      required int downloadBitrate}) {
    final token = cancelToken;
    _starting = true;
    // only the latest start's end clears the flag, not an earlier canceled
    // one that finishes late
    final start = ++_starts;
    void started() {
      if (start == _starts) _starting = false;
    }

    _download = CancelableOperation.fromFuture(
      _locked(() => _downloadItem(
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            downloadBitrate: downloadBitrate,
            token: token,
          )),
      onCancel: () {
        isDownloading = false;
        started();
        logger.warning("Downloads: Download canceled");
      },
    )..value.whenComplete(started).onError((error, stackTrace) {
        isDownloading = false;
        logger.error("Downloads: Error downloading item: $itemId: $stackTrace",
            error: error);
      });
    logger.verbose("Downloads: Downloading item: $itemId");
  }

  Future<void> _downloadItem(
      {int? audioStreamIndex,
      int? subtitleStreamIndex,
      required int downloadBitrate,
      required CancelToken token}) async {
    // Canceled while waiting for the lock or between two steps: stop here.
    // Canceling the operation doesn't stop this future, so without these
    // checks a download canceled during setup carried on, recreated its
    // folder and enqueued its tasks.
    void checkCanceled() {
      if (token.isCancelled) throw StateError("download canceled");
    }

    checkCanceled();
    isDownloading = true;
    PlaybackInfoResponse playbackInfo = await _api.getPlaybackInfo(
        itemId: itemId,
        maxStreamingBitrate: downloadBitrate,
        audioStreamIndex: audioStreamIndex,
        subtitleStreamIndex: subtitleStreamIndex);
    logger.verbose("Downloads: PlaybackInfo: $playbackInfo");

    checkCanceled();
    String streamUrl = _api.getStreamUrl(playbackInfo);
    await writeMetadataToFile(playbackInfo, streamUrl);
    checkCanceled();

    logger.verbose("Downloads: Stream URL: $streamUrl");

    MediaStream? subtitle;
    String? subtitlePath;

    if (subtitleStreamIndex != null && subtitleStreamIndex != -1) {
      PlayerHelper helper =
          PlayerHelper(playbackInfo: playbackInfo, logger: logger);

      subtitle = helper.subtitles
          .firstWhere((element) => element.index == subtitleStreamIndex);
      subtitlePath = await downloadSubtitle(subtitle);
      checkCanceled();
    }

    logger.verbose("Downloads: Subtitle downloaded to path: $subtitlePath");

    if (playbackInfo.mediaSources![0].transcodingUrl == null) {
      await writePlaybackInfoToFile(playbackInfo,
          subtitle: subtitle, subtitlePath: subtitlePath);
      checkCanceled();
      await downloadDirectStream(streamUrl);
    } else {
      await writePlaybackInfoToFile(playbackInfo,
          subtitle: subtitle,
          subtitlePath: subtitlePath,
          audioStreamIndex: audioStreamIndex);
      checkCanceled();
      await downloadTranscodedStream(
          playbackInfo.mediaSources![0].transcodingUrl!,
          token: token);
    }
  }

  Future<String> downloadSubtitle(MediaStream subtitle) async {
    // create download directory if it doesn't exist
    var downloadDirectory = await getDownloadDirectory();
    logger.verbose("Downloads: Download directory: $downloadDirectory");
    if (!await Directory(downloadDirectory).exists()) {
      await Directory(downloadDirectory).create(recursive: true);
    }

    if (subtitle.deliveryMethod == SubtitleDeliveryMethod.external_) {
      logger.verbose("Downloads: Download external subtitle: $subtitle");
      // download external subtitle
      var externalSubtitle =
          await _api.getExternalSubtitle(deliveryUrl: subtitle.deliveryUrl!);
      String fileName = subtitle.deliveryUrl!.split("?")[0].split("/").last;
      String downloadPath =
          "$downloadDirectory${Platform.pathSeparator}$itemId";
      // create download directory if it doesn't exist
      if (!await Directory(downloadPath).exists()) {
        await Directory(downloadPath).create(recursive: true);
      }
      await File(downloadPath + Platform.pathSeparator + fileName)
          .writeAsBytes(externalSubtitle);
      logger.verbose(
          "Downloads: External subtitle downloaded: $downloadPath/$fileName");
      return downloadPath + Platform.pathSeparator + fileName;
    } else {
      throw Exception("Subtitle is not external");
    }
  }

  Future<void> writeMetadataToFile(
    PlaybackInfoResponse playbackInfo,
    String streamUrl,
  ) async {
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";

    BaseItemDto itemDetails = await _api.getItemDetails(itemId);

    // create download directory if it doesn't exist
    if (!await Directory(downloadPath).exists()) {
      await Directory(downloadPath).create(recursive: true);
    }

    int? downloadSize;
    MediaSourceInfo sourceInfo = playbackInfo.mediaSources![0];
    String path = "$downloadPath${Platform.pathSeparator}main.m3u8";
    if (sourceInfo.transcodingUrl == null) {
      downloadSize = int.parse(
          (await _dio!.head(streamUrl)).headers.value("content-length")!);
      // the same name _cancelableDownloadDirectStream saves the file under
      path =
          "$downloadPath${Platform.pathSeparator}${directStreamFileName(itemId, streamUrl)}";
    }

    var metadata = DownloadMetadata(
            id: itemId,
            name: itemDetails.name!,
            type: itemDetails.type!,
            runTimeTicks: itemDetails.runTimeTicks!,
            seriesName: itemDetails.seriesName ?? "",
            seriesId: itemDetails.seriesId ?? "",
            indexNumber: itemDetails.indexNumber ?? 0,
            parentIndexNumber: itemDetails.parentIndexNumber ?? 0,
            path: path,
            downloadSize: downloadSize)
        .toJson();

    // write metadata to file
    await writeAtomically("$downloadPath${Platform.pathSeparator}metadata.json",
        jsonEncode(metadata));
    // the item now has metadata, so it can be listed
    _notifyChanged();

    // download backdrop image
    try {
      var imageUrl = _api.getImageUrl(itemId, ImageType.backdrop);
      await _dio!.download(
          imageUrl, "$downloadPath${Platform.pathSeparator}image.jpg");
    } on DioException catch (e) {
      if (e.response!.statusCode == 404) {
        var imageUrl = _api.getImageUrl(itemId, ImageType.primary);
        await _dio!.download(
            imageUrl, "$downloadPath${Platform.pathSeparator}image.jpg");
      }
    }
    // artwork is now on disk
    _notifyChanged();
  }

  Future<void> writePlaybackInfoToFile(PlaybackInfoResponse playbackInfo,
      {MediaStream? subtitle,
      String? subtitlePath,
      int? audioStreamIndex}) async {
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";

    // create download directory if it doesn't exist
    if (!await Directory(downloadPath).exists()) {
      await Directory(downloadPath).create(recursive: true);
    }

    List<MediaStream> streamsToKeep = [];

    for (var stream in playbackInfo.mediaSources![0].mediaStreams!) {
      if ((stream.type == MediaStreamType.audio &&
              stream.index! == audioStreamIndex) ||
          (stream.type == MediaStreamType.audio &&
              stream.deliveryMethod == null &&
              playbackInfo.mediaSources![0].transcodingUrl == null) ||
          stream.type == MediaStreamType.video ||
          (stream.type == MediaStreamType.subtitle &&
              stream.deliveryMethod == SubtitleDeliveryMethod.embed)) {
        streamsToKeep.add(stream);
      }
    }

    if (subtitle != null && subtitlePath != null) {
      MediaStream updatedSubtitle =
          subtitle.rebuild((b) => b..deliveryUrl = subtitlePath);
      streamsToKeep.add(updatedSubtitle);
    } else if (subtitle != null || subtitlePath != null) {
      throw Exception(
          "Subtitle and subtitlePath must be either both null or both not null");
    }

    PlaybackInfoResponse updatedInfo = playbackInfo.rebuild((b) {
      if (b.mediaSources.isNotEmpty) {
        // Update only the first media source
        b.mediaSources[0] = b.mediaSources[0].rebuild((ms) {
          ms.mediaStreams.replace(streamsToKeep);
        });
      }
    });

    // write playback info to file
    await writeAtomically(
        "$downloadPath${Platform.pathSeparator}playback_info.json",
        PlaybackInfoResponseSerializer.toJson(updatedInfo));
  }

  Future<PlaybackInfoResponse> getPlaybackInfoFromFile() async {
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";

    var info = PlaybackInfoResponseSerializer.fromJson(
        await File("$downloadPath${Platform.pathSeparator}playback_info.json")
            .readAsString());
    // downloaded subtitles are stored as absolute file paths, which can
    // point at an old app folder (see relocatePath)
    return info.rebuild((b) {
      for (int i = 0; i < b.mediaSources.length; i++) {
        b.mediaSources[i] = b.mediaSources[i].rebuild((ms) {
          final streams = ms.mediaStreams.build().map((stream) {
            final url = stream.deliveryUrl;
            if (url == null || url.startsWith("http")) {
              return stream;
            }
            return stream.rebuild(
                (st) => st..deliveryUrl = relocatePath(url, downloadDirectory));
          }).toList();
          ms.mediaStreams.replace(streams);
        });
      }
    });
  }

  Future<String> getMetadataImagePath() async {
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";
    return "$downloadPath${Platform.pathSeparator}image.jpg";
  }

  Future<DownloadMetadata> getMetadata() async {
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";

    // check if file exists
    if (!await File("$downloadPath${Platform.pathSeparator}metadata.json")
        .exists()) {
      throw Exception("Metadata file not found");
    }

    var metadataString =
        await File("$downloadPath${Platform.pathSeparator}metadata.json")
            .readAsString();

    var metadata = DownloadMetadata.fromJson(json.decode(metadataString));
    if (metadata.path != null) {
      metadata.path = relocatePath(metadata.path!, downloadDirectory);
    }
    if (metadata.path == null || !await File(metadata.path!).exists()) {
      // Fall back to the playable file that is actually in the folder.
      // Downloads made before the direct-stream file name was recorded
      // correctly stored "<mediaSourceId>.<container>", which doesn't match
      // the saved file for items with several versions or a container
      // reported as a list (e.g. "mov,mp4,m4a").
      metadata.path = await _findPlayableFile(downloadPath) ?? metadata.path;
    }

    return metadata;
  }

  /// Downloads store absolute file paths, but iOS gives the app a new data
  /// folder (a new container id) when the app is updated or reinstalled, so
  /// a stored path can point at a folder that no longer exists. This maps a
  /// stored path onto the current downloads folder.
  @visibleForTesting
  static String relocatePath(String storedPath, String downloadDirectory) {
    if (storedPath.startsWith(downloadDirectory)) return storedPath;
    const marker = "/jellyflix/downloads/";
    final normalized = storedPath.replaceAll("\\", "/");
    final index = normalized.lastIndexOf(marker);
    if (index == -1) return storedPath;
    final relative = normalized.substring(index + marker.length);
    return "$downloadDirectory${Platform.pathSeparator}${relative.replaceAll("/", Platform.pathSeparator)}";
  }

  Future<String?> _findPlayableFile(String downloadPath) async {
    final main = File("$downloadPath${Platform.pathSeparator}main.m3u8");
    if (await main.exists()) return main.path;
    final dir = Directory(downloadPath);
    if (!await dir.exists()) return null;
    await for (var entity in dir.list()) {
      final name = entity.path.split(Platform.pathSeparator).last;
      if (entity is File && name.startsWith("$itemId.")) {
        return entity.path;
      }
    }
    return null;
  }

  Future<void> resumeDownload() => _locked(_resumeDownload);

  Future<void> _resumeDownload() async {
    // Already resuming or downloading in this app session (on desktop the
    // transfer runs in _download). Two transfers of the same files at once
    // would corrupt them.
    if (!(Platform.isAndroid || Platform.isIOS) &&
        _download != null &&
        !_download!.isCompleted) {
      return;
    }
    // Resume download
    bool masterM3UExists = await File(
            "${await getDownloadDirectory()}${Platform.pathSeparator}$itemId${Platform.pathSeparator}master.m3u8")
        .exists();
    bool mainM3UExists = await File(
            "${await getDownloadDirectory()}${Platform.pathSeparator}$itemId${Platform.pathSeparator}main.m3u8")
        .exists();
    if (Platform.isAndroid || Platform.isIOS) {
      isDownloading = true;
      _download = CancelableOperation.fromFuture(
        _resumeMobileDownload(),
        onCancel: () {
          isDownloading = false;
          logger.warning("Downloads: Download canceled");
        },
      )..value.whenComplete(() {}).onError((error, stackTrace) {
          isDownloading = false;
          logger.error(
              "Downloads: Error resuming download: $itemId: $stackTrace",
              error: error);
        });
      // Re-enqueueing is quick: finish it while holding the lock, so two
      // resumes (a double tap) can't both enqueue the same segments.
      await _download!.valueOrCancellation().catchError((_) => null);
    } else if (masterM3UExists && mainM3UExists) {
      isDownloading = true;
      _download = CancelableOperation.fromFuture(
        _resumeTranscodedDownload(),
        onCancel: () {
          isDownloading = false;
          logger.warning("Downloads: Download canceled");
        },
      )..value.whenComplete(() {}).onError((error, stackTrace) {
          isDownloading = false;
          logger.error(
              "Downloads: Error resuming download: $itemId: $stackTrace",
              error: error);
        });
    } else if (await File(
            "${await getDownloadDirectory()}${Platform.pathSeparator}$itemId${Platform.pathSeparator}temp_download_data")
        .exists()) {
      isDownloading = true;
      _download = CancelableOperation.fromFuture(
        _resumeDirectStreamDownload(),
        onCancel: () {
          isDownloading = false;
          logger.warning("Downloads: Download canceled");
        },
      )..value.whenComplete(() {}).onError((error, stackTrace) {
          isDownloading = false;
          logger.error(
              "Downloads: Error resuming download: $itemId: $stackTrace",
              error: error);
        });
    } else {
      await _removeDownload();
      rootScaffoldMessengerKey.currentState?.showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(navigatorKey.currentContext!)!
              .couldNotResumeDownload)));
    }
  }

  _resumeMobileDownload() async {
    var tasks = await FlutterDownloader.loadTasksWithRawQuery(
        query:
            "SELECT * FROM task WHERE saved_dir LIKE '%downloads${Platform.pathSeparator}$itemId%'");
    if (tasks != null && tasks.isNotEmpty) {
      List removeTasks = [];
      // check if file already exists
      for (var task in tasks) {
        if (await File(task.savedDir + Platform.pathSeparator + task.filename!)
            .exists()) {
          await FlutterDownloader.remove(taskId: task.taskId);
          logger.verbose(
              "Downloads: File already exists, removing task: ${task.taskId} (${task.filename})");
          // remove task from list
          removeTasks.add(task);
        }
      }
      for (var task in removeTasks) {
        tasks.remove(task);
      }
    }
    if (tasks != null && tasks.isNotEmpty) {
      // Only tasks that stopped. Running and enqueued tasks are still on
      // their way; re-enqueueing them downloaded every segment twice.
      var failedTasks =
          tasks.where((element) => needsRequeue(element.status)).toList();
      if (failedTasks.isNotEmpty) {
        for (var task in failedTasks) {
          logger.verbose(
              "Downloads: Restarting download for task: ${task.taskId} (${task.filename})");
          await _enqueueUpdatedDownloadUrl(task);
          await FlutterDownloader.remove(taskId: task.taskId);
        }
      }
      tasks = await FlutterDownloader.loadTasksWithRawQuery(
          query:
              "SELECT * FROM task WHERE saved_dir LIKE '%downloads${Platform.pathSeparator}$itemId%'");
      logger.verbose("Downloads: Tasks after resuming: ${tasks?.length}");
    }
    // tasks can be empty if all tasks were removed and they haven't been reported correctly by FlutterDownloader
  }

  /// Whether a background task stopped and has to be enqueued again to
  /// resume. Running and enqueued tasks are still on their way.
  @visibleForTesting
  static bool needsRequeue(DownloadTaskStatus status) =>
      status == DownloadTaskStatus.failed ||
      status == DownloadTaskStatus.canceled ||
      status == DownloadTaskStatus.paused ||
      status == DownloadTaskStatus.undefined;

  _enqueueUpdatedDownloadUrl(DownloadTask task) async {
    // Replace the api_key parameter value in the URL with the current user's token, until the next '&'
    String newUrl = task.url.replaceFirst(
      RegExp(r'api_key=[a-zA-Z0-9]+(?=&)'),
      'api_key=${_api.currentUser!.token}',
    );
    await FlutterDownloader.enqueue(
      url: newUrl,
      savedDir: task.savedDir,
      fileName: task.filename,
      showNotification: false,
      openFileFromNotification: false,
    );
  }

  _resumeTranscodedDownload() async {
    // this transfer's token (cancelDownload replaces the field)
    final cancelToken = this.cancelToken;
    // open main.m3u8
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";
    var mainM3U =
        await File("$downloadDirectory/$itemId/main.m3u8").readAsString();

    var prefix = "${_api.currentUser!.serverAdress}/Videos/$itemId/";

    for (var line in mainM3U.split("\n")) {
      if (line.startsWith("hls1/main")) {
        var fileName = line.split("/").last.split("?").first;
        var pattern = line
            .split("&")
            .firstWhere((element) => element.startsWith("api_key"));
        line = line.replaceAll(pattern, "api_key=${_api.currentUser!.token}");
        await _dio!.download(
            prefix + line, "$downloadPath${Platform.pathSeparator}$fileName",
            cancelToken: cancelToken);
        mainM3U = mainM3U.replaceAll(line, fileName);
        await writeAtomically(
            "$downloadPath${Platform.pathSeparator}main.m3u8", mainM3U);
      } else {}
    }
  }

  _resumeDirectStreamDownload() async {
    // this transfer's token (cancelDownload replaces the field)
    final cancelToken = this.cancelToken;
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";

    if (await File("$downloadPath${Platform.pathSeparator}temp_download_data")
            .exists() &&
        await File("$downloadPath${Platform.pathSeparator}temp_chunk0")
            .exists()) {
      // load temp_download_data
      var tempDownloadData =
          await File("$downloadPath${Platform.pathSeparator}temp_download_data")
              .readAsString();
      var tempData = tempDownloadData.split("\n");
      var streamUrl = tempData[0];
      var contentLength = int.parse(tempData[1]);
      var localFilePath = tempData[2];

      // check if temp_chunk files exist
      var list = await Directory(downloadPath).list().toList();
      List<FileSystemEntity> chunks = list
          .where((element) => element.path
              .split(Platform.pathSeparator)
              .last
              .startsWith("temp_chunk"))
          .toList();
      // get size of all chunks
      var downloadedSize = 0;
      for (var chunk in chunks) {
        var stats = await chunk.stat();
        downloadedSize += stats.size;
      }
      if (downloadedSize < contentLength) {
        // download remaining data
        var tempFile = File(
            "$downloadPath${Platform.pathSeparator}temp_chunk${chunks.length}");
        Options options = Options(
          headers: {
            "Range": "bytes=$downloadedSize-",
          },
        );
        await _dio!.download(
          streamUrl,
          tempFile.path,
          options: options,
          cancelToken: cancelToken,
        );
        for (int i = 0; i <= chunks.length; i++) {
          var chunk =
              File("$downloadPath${Platform.pathSeparator}temp_chunk$i");
          var bytes = await chunk.readAsBytes();
          await File(localFilePath).writeAsBytes(bytes, mode: FileMode.append);
          await chunk.delete();
        }
      } else {
        for (int i = 0; i < chunks.length; i++) {
          var chunk =
              File("$downloadPath${Platform.pathSeparator}temp_chunk$i");
          var bytes = await chunk.readAsBytes();
          await File(localFilePath).writeAsBytes(bytes, mode: FileMode.append);
          await chunk.delete();
        }
      }
      // delete temp_download_data
      await File("$downloadPath${Platform.pathSeparator}temp_download_data")
          .delete();
    } else {
      await removeDownload();
    }
  }

  /// Whether this item is still being set up or transferred, so it takes
  /// one of the download queue's slots. On Android and iOS the transfer
  /// runs in the background downloader, including after an app restart.
  Future<bool> isTransferring() async {
    if (_starting) return true;
    return (await _tasksForItem()).any((task) =>
        task.status == DownloadTaskStatus.running ||
        task.status == DownloadTaskStatus.enqueued);
  }

  /// This item's tasks in the background downloader (Android and iOS),
  /// including ones from a previous app session.
  Future<List<DownloadTask>> _tasksForItem() async {
    if (!(Platform.isAndroid || Platform.isIOS)) return [];
    return await FlutterDownloader.loadTasksWithRawQuery(
            query:
                "SELECT * FROM task WHERE saved_dir LIKE '%downloads${Platform.pathSeparator}$itemId%' OR file_name LIKE '$itemId.%'") ??
        [];
  }

  Future<void> removeDownload() => _locked(_removeDownload);

  Future<void> _removeDownload() async {
    // Stop and forget this item's background tasks, so they don't keep
    // downloading into (and recreate) the folder removed below
    for (var task in await _tasksForItem()) {
      await FlutterDownloader.remove(
          taskId: task.taskId, shouldDeleteContent: true);
    }
    // Remove downloaded file
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";

    // Remove downloaded files
    if (await Directory(downloadPath).exists()) {
      await Directory(downloadPath).delete(recursive: true);
    }
    _notifyChanged();
  }

  static Future<String> getDownloadDirectory() async {
    // Get download directory
    final Directory appDocumentsDir = await getApplicationDocumentsDirectory();
    return "${appDocumentsDir.path}${Platform.pathSeparator}jellyflix${Platform.pathSeparator}downloads";
  }

  Future<void> downloadTranscodedStream(String streamUrl,
      {CancelToken? token}) async {
    final cancelToken = token ?? this.cancelToken;
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";
    var playlistPath = "$downloadPath${Platform.pathSeparator}main.m3u8";

    logger.verbose("Downloads: Download directory: $downloadDirectory");

    // create download directory if it doesn't exist
    if (!await Directory(downloadPath).exists()) {
      await Directory(downloadPath).create(recursive: true);
    }
    var masterM3U = await _dio!.get(streamUrl, cancelToken: cancelToken);
    await writeAtomically(
        "$downloadPath${Platform.pathSeparator}master.m3u8", masterM3U.data);
    var prefix =
        "${streamUrl.split("/").sublist(0, streamUrl.split("/").length - 1).join("/")}/";
    var mainM3U = await _dio!
        .get(prefix + masterM3U.data.split("\n")[2], cancelToken: cancelToken);
    String playlist = mainM3U.data;
    List<String> lines = playlist.split("\n");
    String segmentFileName(String line) =>
        line.split("/").last.split("?").first;

    if (Platform.isAndroid || Platform.isIOS) {
      // The background downloader fetches the segments, so the playlist can
      // point at the local files right away. Written once: rewriting it for
      // every segment let progress checks read a half-written playlist.
      await writeAtomically(
          playlistPath,
          lines
              .map((line) =>
                  line.startsWith("hls1/main") ? segmentFileName(line) : line)
              .join("\n"));
      for (var line in lines) {
        if (line.startsWith("hls1/main")) {
          if (cancelToken.isCancelled) {
            throw StateError("download canceled");
          }
          var taskId = await FlutterDownloader.enqueue(
            url: _api.currentUser!.serverAdress! + prefix + line,
            savedDir: downloadPath,
            fileName: segmentFileName(line),
            showNotification: false,
            openFileFromNotification: false,
          );
          downloadTaskIds.add(taskId!);
        }
      }
      return;
    }

    // Desktop: keep the original playlist and point each line at its local
    // file once it's downloaded; resuming picks up the remaining lines.
    await writeAtomically(playlistPath, playlist);
    for (var line in lines) {
      if (line.startsWith("hls1/main")) {
        var fileName = segmentFileName(line);
        await _dio!.download(
            prefix + line, "$downloadPath${Platform.pathSeparator}$fileName",
            cancelToken: cancelToken);
        playlist = playlist.replaceFirst(line, fileName);
        await writeAtomically(playlistPath, playlist);
      }
    }
  }

  /// The file name a direct-stream download is saved under:
  /// `<itemId>.<extension of the stream URL>`.
  @visibleForTesting
  static String directStreamFileName(String itemId, String streamUrl) {
    var fileExtension =
        streamUrl.split("/").last.split("?").first.split(".").last;
    return "$itemId.$fileExtension";
  }

  static int _tmpCounter = 0;

  /// Writes via a temporary file and a rename, so a reader (a progress
  /// check, a row loading its metadata) never sees a half-written file.
  /// Each write gets its own temporary name, so two writers never share one.
  @visibleForTesting
  static Future<void> writeAtomically(String path, String contents) async {
    final tmp = File("$path.${_tmpCounter++}.tmp");
    await tmp.writeAsString(contents, flush: true);
    await tmp.rename(path);
  }

  Future<void> downloadDirectStream(String streamUrl) async {
    if (Platform.isAndroid || Platform.isIOS) {
      // Only enqueues a background task: do it as part of the setup (and
      // inside its lock), so a cancel can't run before the task exists and
      // leave it behind.
      await _cancelableDownloadDirectStream(streamUrl);
      return;
    }
    _download = CancelableOperation.fromFuture(
      _cancelableDownloadDirectStream(streamUrl),
      onCancel: () {
        isDownloading = false;
      },
    )..value.whenComplete(() {}).onError((error, stackTrace) {
        isDownloading = false;
      });
  }

  _cancelableDownloadDirectStream(String streamUrl) async {
    // this transfer's token (cancelDownload replaces the field)
    final cancelToken = this.cancelToken;
    var downloadDirectory = await getDownloadDirectory();
    var downloadPath = "$downloadDirectory${Platform.pathSeparator}$itemId";
    var fileName = directStreamFileName(itemId, streamUrl);

    logger.verbose("Downloads: Download directory: $downloadPath");

    if (Platform.isAndroid || Platform.isIOS) {
      await FlutterDownloader.enqueue(
        url: streamUrl,
        savedDir: downloadPath,
        fileName: fileName,
        showNotification: false,
        openFileFromNotification: false,
        headers: _api.headers,
      );
    } else {
      // get download info
      var downloadInfo = await _dio!.head(streamUrl);

      var contentLength =
          int.parse(downloadInfo.headers.value("content-length")!);

      var localFilePath = "$downloadPath${Platform.pathSeparator}$fileName";
      var localFile = File(localFilePath);

      // write temp_download_data to file
      await writeAtomically(
          "$downloadPath${Platform.pathSeparator}temp_download_data",
          "$streamUrl\n$contentLength\n${localFile.path}");

      var tempFile = File("$downloadPath${Platform.pathSeparator}temp_chunk0");

      await _dio!.download(
        streamUrl,
        tempFile.path,
        cancelToken: cancelToken,
      );

      // rename file
      await tempFile.rename(localFilePath);
      // remove temp_download_data
      await File("$downloadPath${Platform.pathSeparator}temp_download_data")
          .delete();
    }
  }

  /// Polls [calculateProgress] every [interval] seconds until the download
  /// is complete. A failed check (e.g. a file moved while it was read) is
  /// retried on the next tick instead of ending the stream, which used to
  /// leave rows showing an error or a stale percentage.
  Stream<int?> downloadProgress(int interval) =>
      pollProgress(calculateProgress, Duration(seconds: interval));

  @visibleForTesting
  static Stream<int?> pollProgress(
      Future<int?> Function() check, Duration interval) async* {
    while (true) {
      int? progress;
      bool ok = true;
      try {
        progress = await check();
      } catch (_) {
        ok = false;
      }
      if (ok) {
        yield progress;
        if (progress != null && progress >= 100) return;
      }
      await Future.delayed(interval);
    }
  }

  Future<int?> calculateProgress() async {
    var downloadDirectory = await getDownloadDirectory();
    // check if folder exists in downloadDirectory
    if (await Directory("$downloadDirectory${Platform.pathSeparator}$itemId")
            .exists() &&
        await File(
                "$downloadDirectory${Platform.pathSeparator}$itemId${Platform.pathSeparator}main.m3u8")
            .exists()) {
      // Counted on every check rather than cached: a total read from an
      // incomplete playlist stayed wrong for the rest of the session.
      var mainM3U = await File(
              "$downloadDirectory${Platform.pathSeparator}$itemId${Platform.pathSeparator}main.m3u8")
          .readAsString();

      totalChunks = mainM3U
          .split("\n")
          .where((element) => element.startsWith("#EXTINF:"))
          .length;

      // get all files in folder
      var contents =
          await Directory("$downloadDirectory${Platform.pathSeparator}$itemId")
              .list()
              .toList();
      // get all files with .ts extension
      var downloadedChunks =
          contents.where((element) => element.path.endsWith(".ts")).length;
      if (totalChunks == 0) {
        return 0;
      } else {
        int progress = (downloadedChunks / totalChunks! * 100).toInt();
        if (progress == 100) {
          await completeDownload();
        }
        return progress;
      }
    } else if (await File(
            "$downloadDirectory${Platform.pathSeparator}$itemId${Platform.pathSeparator}metadata.json")
        .exists()) {
      // read metadata file
      DownloadMetadata metadata = await getMetadata();
      // calculate progress for direct stream downloads
      if (metadata.downloadSize != null &&
          !await File(
                  "$downloadDirectory${Platform.pathSeparator}$itemId${Platform.pathSeparator}main.m3u8")
              .exists()) {
        // check if chunks exist
        var contents = await Directory(
                "$downloadDirectory${Platform.pathSeparator}$itemId")
            .list()
            .toList();

        if (Platform.isAndroid || Platform.isIOS) {
          var tasks = await FlutterDownloader.loadTasksWithRawQuery(
            query: "SELECT * FROM task WHERE file_name LIKE '$itemId.%'",
          );
          // it's more reliable to check if the file exists in the download directory than checking the status
          if (contents
              .where((element) => element.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith(itemId))
              .isNotEmpty) {
            await completeDownload();
            return 100;
          } else if (tasks != null && tasks.isNotEmpty) {
            tasks.sort((a, b) => a.timeCreated.compareTo(b.timeCreated));
            if (tasks.last.progress == 100) {
              await completeDownload();
            }
            return tasks.last.progress;
          }
        } else {
          // check if chunks exist
          contents.where((element) => element.path
              .split(Platform.pathSeparator)
              .last
              .startsWith("temp_chunk"));
          if (contents.isNotEmpty) {
            int downloadedSize = 0;
            for (var chunk in contents) {
              // skip metadata file and image
              if (chunk.path.endsWith("metadata.json") ||
                  chunk.path.endsWith("image.jpg")) {
                continue;
              }
              var stats = await chunk.stat();
              downloadedSize += stats.size;
            }
            var progress =
                (downloadedSize / metadata.downloadSize! * 100).toInt();
            if (progress == 100) {
              await completeDownload();
            }
            return progress;
          }
        }
      }
    }
    return null;
  }

  /// Overlapping calls share one run.
  Future<void> completeDownload() => _completing.run(_completeDownload);

  Future<void> _completeDownload() async {
    isDownloading = false;
    if (Platform.isAndroid || Platform.isIOS) {
      // Only this item's finished tasks. Removing every finished task (as
      // before) raced with other downloads finishing at the same time, e.g.
      // several episodes of a season, and the errors ended their progress.
      List<DownloadTask> tasks;
      try {
        tasks = await _tasksForItem();
      } catch (e) {
        return;
      }
      for (var task in tasks) {
        if (task.status != DownloadTaskStatus.complete) continue;
        try {
          await FlutterDownloader.remove(taskId: task.taskId);
        } catch (e) {
          // already removed elsewhere; nothing to do
        }
      }
    }
  }

  Future<void> cancelDownload() {
    // Stop a setup or transfer in progress right away (setup checks the
    // token between steps), then clean up once it has let go of the lock.
    // Downloads started after this get a fresh token.
    final token = cancelToken;
    cancelToken = CancelToken();
    token.cancel();
    // a canceled download no longer takes a download queue slot
    _starting = false;
    return _locked(_cancelDownload);
  }

  Future<void> _cancelDownload() async {
    isDownloading = false;
    if (Platform.isAndroid || Platform.isIOS) {
      for (var taskId in downloadTaskIds) {
        await FlutterDownloader.cancel(taskId: taskId);
      }
      // removeDownload below also removes tasks that aren't in
      // downloadTaskIds: direct-stream tasks and tasks from a previous app
      // session
      downloadTaskIds = [];
    }
    // cancel the future (there is none if this item hasn't been started or
    // resumed since the app launched)
    await _download?.cancel();
    await _removeDownload();
    try {
      // ends the transcoding session on the server
      await _api.reportStopPlayback(0, itemId: itemId);
    } catch (e) {
      // offline or the server is gone; the local download is removed anyway
      logger.warning("Downloads: Could not report stop for $itemId: $e");
    }
  }

  static Future<void> cancelAndDeleteAllDownloads() async {
    if (Platform.isAndroid || Platform.isIOS) {
      var tasks = await FlutterDownloader.loadTasks() ?? [];
      for (var task in tasks) {
        await FlutterDownloader.remove(taskId: task.taskId);
      }
    }
    // Only items that are downloading need canceling (an instance exists for
    // every item a download button was shown for); the folder removal below
    // takes care of the rest. A copy, as the map can change while this
    // awaits.
    for (DownloadService instance in _instances.values.toList()) {
      if (!instance.isDownloading) continue;
      try {
        await instance.cancelDownload();
      } catch (e) {
        instance.logger.warning(
            "Downloads: Could not cancel ${instance.itemId}, removing it: $e");
      }
    }
    // delete all downloads
    var downloadDir = await getDownloadDirectory();
    if (await Directory(downloadDir).exists()) {
      await Directory(downloadDir).delete(recursive: true);
    }
    _changes.add("");
    // show snackbar
    rootScaffoldMessengerKey.currentState?.showSnackBar(SnackBar(
        content: Text(AppLocalizations.of(navigatorKey.currentContext!)!
            .allDownloadsRemoved)));
  }
}
