import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/models/user.dart';
import 'package:jellyflix/services/api_service.dart';
import 'package:jellyflix/services/connectivity_service.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:jellyflix/services/jfx_logger.dart';
import 'package:tentacle/tentacle.dart';
import 'package:universal_io/io.dart';

const _pathProvider = MethodChannel('plugins.flutter.io/path_provider');

/// Points getApplicationDocumentsDirectory at a fresh temporary folder for
/// each test, so DownloadService works on real files, and sets up the
/// background downloader's desktop implementation with in-memory storage.
/// Call from main(). Returns a getter for the current test's downloads folder.
String Function() useDownloadTestEnvironment() {
  late Directory documents;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // the native implementations need their platform's plugin code
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FileDownloader(persistentStorage: MemoryStorage());
    await FileDownloader().trackTasks();
  });
  tearDownAll(() => debugDefaultTargetPlatformOverride = null);
  setUp(() async {
    documents = await Directory.systemTemp.createTemp("jellyflix_test_");
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, (call) async => documents.path);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, null);
    if (await documents.exists()) {
      await documents.delete(recursive: true);
    }
  });
  return () =>
      "${documents.path}${Platform.pathSeparator}jellyflix${Platform.pathSeparator}downloads";
}

/// Creates `<downloads>/<itemId>` with the given files (name to contents).
Future<Directory> createDownloadFolder(String downloadsDir, String itemId,
    [Map<String, String> files = const {}]) async {
  final dir = await Directory("$downloadsDir${Platform.pathSeparator}$itemId")
      .create(recursive: true);
  for (final entry in files.entries) {
    await File("${dir.path}${Platform.pathSeparator}${entry.key}")
        .writeAsString(entry.value);
  }
  return dir;
}

/// Serves original files (no transcoding). Calls the tests don't need fail
/// loudly through noSuchMethod.
class FakeApiService implements ApiService {
  /// Awaited by getPlaybackInfo, the first step of a download's setup.
  Future<void> Function()? onGetPlaybackInfo;

  /// Awaited by getItemDetails, after the item folder was created.
  Future<void> Function()? onGetItemDetails;

  int setups = 0;

  @override
  User? get currentUser => User(
      id: "user",
      name: "user",
      password: "",
      // nothing listens here: images are skipped, media tasks stay queued
      serverAdress: "http://127.0.0.1:9");

  /// Called when the request headers are read: for the artwork, then for the
  /// media task, right before it is enqueued.
  void Function()? onHeaders;

  @override
  Map<String, String> get headers {
    onHeaders?.call();
    return {};
  }

  @override
  String getImageUrl(String id, ImageType type) => "/$id/${type.name}";

  @override
  Future<PlaybackInfoResponse> getPlaybackInfo(
      {required String itemId,
      int? audioStreamIndex,
      int? subtitleStreamIndex,
      int? maxStreamingBitrate,
      int? startTimeTicks,
      bool forDownload = false}) async {
    setups++;
    await onGetPlaybackInfo?.call();
    return PlaybackInfoResponse((b) => b
      ..mediaSources.add(MediaSourceInfo((s) => s
        ..id = itemId
        ..size = 1000
        ..path = "/media/movie.mkv"
        ..mediaStreams.replace(<MediaStream>[]))));
  }

  @override
  Future<BaseItemDto> getItemDetails(String id) async {
    await onGetItemDetails?.call();
    return BaseItemDto((b) => b
      ..id = id
      ..name = "Movie"
      ..type = BaseItemKind.movie
      ..runTimeTicks = 600000000);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class FakeConnectivityService implements ConnectivityService {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

int _serviceCounter = 0;

/// A DownloadService for a new, unique item id (instances are cached per
/// item id for the lifetime of the app, so tests never share one).
DownloadService newDownloadService({FakeApiService? api, String? itemId}) {
  return DownloadService(api ?? FakeApiService(),
      itemId: itemId ?? "item${_serviceCounter++}",
      connectivityService: FakeConnectivityService(),
      logger: JfxLogger());
}

/// Keeps the background downloader's records in memory.
class MemoryStorage implements PersistentStorage {
  final _records = <String, TaskRecord>{};
  final _paused = <String, Task>{};
  final _resumeData = <String, ResumeData>{};

  void _remove(Map<String, Object> from, String? id) =>
      id == null ? from.clear() : from.remove(id);

  @override
  Future<void> storeTaskRecord(TaskRecord record) async =>
      _records[record.taskId] = record;
  @override
  Future<TaskRecord?> retrieveTaskRecord(String taskId) async =>
      _records[taskId];
  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() async =>
      _records.values.toList();
  @override
  Future<void> removeTaskRecord(String? taskId) async =>
      _remove(_records, taskId);

  @override
  Future<void> storePausedTask(Task task) async => _paused[task.taskId] = task;
  @override
  Future<Task?> retrievePausedTask(String taskId) async => _paused[taskId];
  @override
  Future<List<Task>> retrieveAllPausedTasks() async => _paused.values.toList();
  @override
  Future<void> removePausedTask(String? taskId) async =>
      _remove(_paused, taskId);

  @override
  Future<void> storeResumeData(ResumeData resumeData) async =>
      _resumeData[resumeData.taskId] = resumeData;
  @override
  Future<ResumeData?> retrieveResumeData(String taskId) async =>
      _resumeData[taskId];
  @override
  Future<List<ResumeData>> retrieveAllResumeData() async =>
      _resumeData.values.toList();
  @override
  Future<void> removeResumeData(String? taskId) async =>
      _remove(_resumeData, taskId);

  @override
  (String, int) get currentDatabaseVersion => ("MemoryStorage", 1);
  @override
  Future<(String, int)> get storedDatabaseVersion async =>
      currentDatabaseVersion;
  @override
  Future<void> initialize() async {}
}
