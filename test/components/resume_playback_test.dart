import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/components/episode_list.dart';
import 'package:jellyflix/components/image_banner.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';
import 'package:jellyflix/models/screen_paths.dart';
import 'package:jellyflix/providers/api_provider.dart';
import 'package:jellyflix/providers/database_provider.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:jellyflix/providers/player_helper_provider.dart';
import 'package:jellyflix/services/api_service.dart';
import 'package:jellyflix/services/download_service.dart';
import 'package:jellyflix/services/player_helper.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:tentacle/tentacle.dart';

import '../support/memory_database.dart';

class _FakePlayer implements Player {
  @override
  PlayerState state = const PlayerState();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHelper implements PlayerHelper {
  @override
  final _FakePlayer player = _FakePlayer();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeApi implements ApiService {
  final episodes = <BaseItemDto>[];

  @override
  Map<String, String> get headers => {};

  @override
  String getImageUrl(String id, ImageType type) => 'http://server/$id';

  @override
  Future<void> markAsPlayed(
      {required String itemId, required bool played}) async {}

  @override
  Future<List<BaseItemDto>> getEpisodes(String id) async => episodes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownload implements DownloadService {
  @override
  bool get isDownloading => false;

  @override
  Future<int?> calculateProgress() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BaseItemDto _item(BaseItemKind type) => BaseItemDto((b) => b
  ..id = 'item'
  ..name = 'Item'
  ..type = type
  ..seasonId = 'season'
  ..seasonName = 'Season 1'
  ..backdropImageTags.replace(const [])
  ..userData.key = 'item'
  ..userData.itemId = 'item'
  ..userData.played = false
  ..userData.playbackPositionTicks = 100000000);

void main() {
  late _FakeHelper helper;
  late _FakeApi api;
  late List<String?> starts;
  late GoRouter router;

  Future<void> open(WidgetTester tester, Widget child) async {
    router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => Scaffold(body: child)),
      GoRoute(
          name: ScreenPaths.player,
          path: '/${ScreenPaths.player}',
          builder: (_, state) {
            starts.add(state.uri.queryParameters['startTimeTicks']);
            return const Scaffold();
          }),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiProvider.overrideWithValue(api),
        databaseProvider.overrideWith((ref, name) => MemoryDatabase()),
        downloadProvider.overrideWith((ref, id) => _FakeDownload()),
        playerHelperProvider.overrideWith((ref, request) => helper),
      ],
      child: MaterialApp.router(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  /// Plays up to [seconds] and closes the player.
  Future<void> watch(WidgetTester tester, Finder play, int seconds) async {
    await tester.tap(play);
    await settle(tester);
    helper.player.state = PlayerState(
        position: Duration(seconds: seconds),
        duration: const Duration(seconds: 100));
    router.pop();
    await settle(tester);
  }

  setUp(() {
    helper = _FakeHelper();
    api = _FakeApi();
    starts = [];
  });

  testWidgets('the banner resumes where the player was closed', (tester) async {
    await open(tester,
        ImageBanner(items: [_item(BaseItemKind.movie)], parentPath: ''));
    final play = find.text('Play');
    await watch(tester, play, 30);
    await watch(tester, play, 0);
    await watch(tester, play, 95);
    await watch(tester, play, 0);
    expect(starts, ['100000000', '300000000', '300000000', '0']);
  });

  testWidgets('an episode resumes until it is marked as played',
      (tester) async {
    final episode = _item(BaseItemKind.episode);
    api.episodes.add(episode);
    final episodes = StreamController<List<BaseItemDto>>();
    addTearDown(episodes.close);
    final resumeFrom = <String, int>{};
    await open(
        tester,
        SingleChildScrollView(
          child: EpisodeList(
              data: _item(BaseItemKind.series),
              markedAsPlayed: ValueNotifier(false),
              itemId: 'series',
              episodeStreamController: episodes,
              parentPath: '',
              resumeFrom: resumeFrom),
        ));
    episodes.add([episode]);
    await settle(tester);

    final play = find.text('Item');
    await watch(tester, play, 30);
    await watch(tester, play, 40);
    await tester.tap(find.byIcon(Icons.more_vert));
    await settle(tester);
    await tester.tap(find.text('Mark as played'));
    await settle(tester);
    await watch(tester, play, 0);
    expect(starts, ['100000000', '300000000', '100000000']);
  });
}
