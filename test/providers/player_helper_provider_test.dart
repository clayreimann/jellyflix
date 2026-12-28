import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/providers/api_provider.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:jellyflix/providers/logger_provider.dart';
import 'package:jellyflix/providers/player_helper_provider.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:jellyflix/services/jfx_logger.dart';
import 'package:jellyflix/services/offline_player_helper.dart';
import 'package:jellyflix/services/stream_player_helper.dart';

class FakeDownload implements DownloadService {
  FakeDownload(this.progress);

  final Future<int?> Function() progress;

  @override
  Future<int?> calculateProgress() => progress();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeLogger implements JfxLogger {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeOffline implements OfflinePlayerHelper {
  FakeOffline(this.itemId);

  final String itemId;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeStream implements StreamPlayerHelper {
  FakeStream(this.itemId);

  final String itemId;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late List<String> streamed;
  late int apiReads;

  ProviderContainer container(Map<String, Future<int?> Function()> progress) {
    streamed = [];
    apiReads = 0;
    final container = ProviderContainer(overrides: [
      apiProvider.overrideWith((ref) {
        apiReads++;
        throw StateError('no server');
      }),
      loggerProvider.overrideWithValue(FakeLogger()),
      downloadProvider.overrideWith(
          (ref, id) => FakeDownload(progress[id] ?? () async => null)),
      reportingOfflinePlayerHelperProvider
          .overrideWith((ref, id) async => FakeOffline(id)),
      streamPlayerHelperProvider.overrideWith((ref, id) async {
        streamed.add(id);
        return FakeStream(id);
      }),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  Future<Object> load(ProviderContainer container, String itemId,
          [String? downloadId]) =>
      container.read(
          playerHelperProvider((itemId: itemId, downloadId: downloadId))
              .future);

  test('plays a complete download without the server', () async {
    final helper = await load(container({'a': () async => 100}), 'a');
    expect(helper, isA<FakeOffline>());
    expect(streamed, isEmpty);
    expect(apiReads, 0);
  });

  test('looks the download up by item id, streams by source id', () async {
    final downloaded = container({'item': () async => 100});
    final helper = await load(downloaded, 'source', 'item');
    expect((helper as FakeOffline).itemId, 'item');

    await load(container({}), 'source', 'item');
    expect(streamed, ['source']);
  });

  test('streams another version than the downloaded one', () async {
    final helper = await load(container({'a': () async => 100}), 'b');
    expect((helper as FakeStream).itemId, 'b');
  });

  for (final entry in <String, Future<int?> Function()>{
    'no': () async => null,
    'a partial': () async => 99,
    'an unreadable': () async => throw const FormatException(),
  }.entries) {
    test('streams with ${entry.key} download', () async {
      final helper = await load(container({'a': entry.value}), 'a');
      expect(helper, isA<FakeStream>());
      expect(streamed, ['a']);
    });
  }
}
