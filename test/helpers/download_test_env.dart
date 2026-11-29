import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/models/user.dart';
import 'package:jellyflix/services/api_service.dart';
import 'package:jellyflix/services/connectivity_service.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:jellyflix/services/jfx_logger.dart';
import 'package:tentacle/tentacle.dart';
import 'package:universal_io/io.dart';

/// Points getApplicationDocumentsDirectory at a fresh temporary folder for
/// each test, so DownloadService works on real files. Call from main().
/// Returns a getter for the current test's downloads folder.
String Function() useTemporaryDocumentsDirectory() {
  late Directory documents;
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    documents = await Directory.systemTemp.createTemp("jellyflix_test_");
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => documents.path);
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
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

/// An ApiService with no signed-in user. Calls the tests don't set up fail
/// loudly through noSuchMethod.
class FakeApiService implements ApiService {
  /// Called for getPlaybackInfo; lets a test hold a download's setup.
  Future<PlaybackInfoResponse> Function()? onGetPlaybackInfo;

  /// Called for getItemDetails.
  Future<BaseItemDto> Function(String id)? onGetItemDetails;

  /// Called for reportStopPlayback.
  Future<void> Function()? onReportStopPlayback;

  int reportStopCalls = 0;

  @override
  User? get currentUser => null;

  @override
  Map<String, String> headers = {};

  @override
  Future<PlaybackInfoResponse> getPlaybackInfo(
      {required String itemId,
      int? maxStreamingBitrate,
      int? audioStreamIndex,
      int? subtitleStreamIndex,
      int? startTimeTicks}) {
    final handler = onGetPlaybackInfo;
    if (handler == null) throw UnimplementedError("getPlaybackInfo");
    return handler();
  }

  @override
  Future<BaseItemDto> getItemDetails(String id) {
    final handler = onGetItemDetails;
    if (handler == null) throw UnimplementedError("getItemDetails");
    return handler(id);
  }

  @override
  String getStreamUrl(PlaybackInfoResponse playbackInfo) =>
      "https://server/Videos/${playbackInfo.mediaSources!.first.id}/stream.mkv?Static=true";

  @override
  reportStopPlayback(int positionTicks,
      {String? itemId, String? playSessionId}) async {
    reportStopCalls++;
    await onReportStopPlayback?.call();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class FakeConnectivityService implements ConnectivityService {
  final StreamController<bool> controller = StreamController<bool>.broadcast();

  @override
  Stream<bool> get connectionStatusStream => controller.stream;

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
