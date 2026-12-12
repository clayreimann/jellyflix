import 'package:material_ui/material_ui.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';
import 'package:jellyflix/components/download_item_tile.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/models/downloaded_library.dart';
import 'package:jellyflix/models/screen_paths.dart';
import 'package:jellyflix/providers/download_provider.dart';

class DownloadScreen extends HookConsumerWidget {
  const DownloadScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Text(AppLocalizations.of(context)!.downloads),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context).buttonTheme.colorScheme!.onSecondary,
                borderRadius: BorderRadius.circular(5),
              ),
              child: const Text(
                'Beta',
                style: TextStyle(
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
      body: switch (ref.watch(downloadedLibraryProvider)) {
        AsyncValue(:final value?) when !value.isEmpty =>
          _DownloadList(library: value),
        AsyncValue(isLoading: true, hasValue: false) =>
          const Center(child: CircularProgressIndicator()),
        _ => Center(
            child: Text(AppLocalizations.of(context)!.noDownloads),
          ),
      },
    );
  }
}

/// Movies by title, then each show by name with its episodes under season
/// headings.
class _DownloadList extends StatelessWidget {
  final DownloadedLibrary library;

  const _DownloadList({required this.library});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final textTheme = Theme.of(context).textTheme;

    // flattened, so the list stays lazy however many downloads there are
    final rows = <Widget Function()>[];
    void header(String text, TextStyle? style) => rows.add(() => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(text, style: style),
        ));
    // keyed, so a row's state stays with its item when the list changes
    void tile(String itemId, {bool showSeriesName = true}) =>
        rows.add(() => DownloadItemTile(
            key: ValueKey(itemId),
            itemId: itemId,
            showSeriesName: showSeriesName,
            parentBranch: ScreenPaths.downloads));

    if (library.movies.isNotEmpty) {
      header(l10n.movies, textTheme.titleLarge);
      for (var movie in library.movies) {
        tile(movie.id);
      }
    }
    for (var show in library.shows) {
      header(show.seriesName, textTheme.titleLarge);
      for (var season in show.seasons) {
        if (season.seasonNumber != null) {
          header("${l10n.season} ${season.seasonNumber}",
              textTheme.titleSmall);
        }
        for (var episode in season.episodes) {
          tile(episode.id, showSeriesName: false);
        }
      }
    }
    for (var itemId in library.pending) {
      tile(itemId);
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: rows.length,
      itemBuilder: (context, index) => rows[index](),
    );
  }
}
