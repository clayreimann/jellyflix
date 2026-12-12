import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/components/episode_download_button.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:jellyflix/services/download_queue.dart';
import 'package:material_ui/material_ui.dart';
import 'package:universal_io/io.dart';

import '../helpers/download_test_env.dart';

void main() {
  final downloads = useTemporaryDocumentsDirectory();
  EpisodeDownloadState state(int? progress,
          {bool downloading = false, bool queued = false}) =>
      EpisodeDownloadState.from(
          progress: progress, isDownloading: downloading, isQueued: queued);

  test('maps download progress to what the button offers', () {
    expect(state(null), EpisodeDownloadState.none);
    expect(state(null, queued: true), EpisodeDownloadState.queued);
    // being set up: no folder yet
    expect(state(null, downloading: true), EpisodeDownloadState.downloading);
    expect(state(40, downloading: true), EpisodeDownloadState.downloading);
    // stopped part way, e.g. after an app restart
    expect(state(40), EpisodeDownloadState.paused);
    expect(state(100), EpisodeDownloadState.complete);
    // the flag stays set after a background transfer finishes
    expect(state(100, downloading: true), EpisodeDownloadState.complete);
  });

  test('a download that has started is no longer shown as queued', () {
    expect(state(0, downloading: true, queued: true),
        EpisodeDownloadState.downloading);
    expect(state(100, queued: true), EpisodeDownloadState.complete);
  });

  group('button', () {
    late DownloadQueue queue;

    Future<void> pumpButton(WidgetTester tester, String itemId) async {
      queue = DownloadQueue(
          start: (_) async {},
          isDone: (_) async => false,
          maxConcurrent: () => 1);
      addTearDown(queue.dispose);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          downloadProvider
              .overrideWith((ref, id) => newDownloadService(itemId: id)),
          downloadQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: EpisodeDownloadButton(itemId: itemId)),
        ),
      ));
    }

    /// Lets the file checks (real IO) finish, then rebuilds.
    Future<void> settle(WidgetTester tester) async {
      // each file access completes in a real async gap, then its result is
      // handled in the test's fake async zone
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
            () => Future.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
    }

    testWidgets('offers Download for an episode that is not downloaded',
        (tester) async {
      await pumpButton(tester, "none");
      await settle(tester);
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
    });

    testWidgets('a downloaded episode shows a check; removing asks first',
        (tester) async {
      await tester.runAsync(() => createDownloadFolder(downloads(), "done", {
            "main.m3u8": "#EXTM3U\n#EXTINF:6.0,\n0.ts\n",
            "0.ts": "x",
          }));
      await pumpButton(tester, "done");
      await settle(tester);
      expect(find.byIcon(Icons.download_done_rounded), findsOneWidget);

      await tester.tap(find.byIcon(Icons.download_done_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Cancel"));
      await tester.pumpAndSettle();
      expect(Directory("${downloads()}/done").existsSync(), isTrue);

      await tester.tap(find.byIcon(Icons.download_done_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, "Delete Download"));
      await settle(tester);
      expect(Directory("${downloads()}/done").existsSync(), isFalse);
      expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
    });
  });
}
