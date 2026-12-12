import 'package:jellyflix/models/download_metadata.dart';
import 'package:tentacle/tentacle.dart';

/// One season of a downloaded show, episodes in episode order.
class DownloadedSeason {
  /// Season number, or null when the server didn't report one.
  final int? seasonNumber;
  final List<DownloadMetadata> episodes;

  DownloadedSeason(this.seasonNumber, this.episodes);
}

/// The downloaded episodes of one show, grouped by season.
class DownloadedShow {
  final String? seriesId;
  final String seriesName;
  final List<DownloadedSeason> seasons;

  DownloadedShow(this.seriesId, this.seriesName, this.seasons);

  int get episodeCount =>
      seasons.fold(0, (count, season) => count + season.episodes.length);
}

/// Downloads sorted for the Downloads tab: movies (and anything else that
/// isn't an episode) by title, shows by name with their episodes by season
/// and episode number, and the ids whose metadata isn't readable yet (a
/// download that is still being set up) at the end.
class DownloadedLibrary {
  final List<DownloadMetadata> movies;
  final List<DownloadedShow> shows;
  final List<String> pending;

  DownloadedLibrary({
    required this.movies,
    required this.shows,
    required this.pending,
  });

  bool get isEmpty => movies.isEmpty && shows.isEmpty && pending.isEmpty;

  factory DownloadedLibrary.from(
    Iterable<DownloadMetadata> items, {
    Iterable<String> pending = const [],
  }) {
    final movies = <DownloadMetadata>[];
    final episodesByShow = <String, List<DownloadMetadata>>{};

    for (var item in items) {
      if (item.type == BaseItemKind.episode) {
        // seriesId is the stable key; fall back to the name for metadata
        // saved without one (stored as "")
        final key = (item.seriesId?.isNotEmpty ?? false)
            ? "id:${item.seriesId}"
            : "name:${item.seriesName ?? ""}";
        episodesByShow.putIfAbsent(key, () => []).add(item);
      } else {
        movies.add(item);
      }
    }

    movies.sort((a, b) => compareTitles(a.name, b.name));

    final shows = episodesByShow.values.map((episodes) {
      episodes.sort((a, b) {
        final season = _compareNullableInts(
          a.parentIndexNumber,
          b.parentIndexNumber,
        );
        if (season != 0) return season;
        final episode = _compareNullableInts(a.indexNumber, b.indexNumber);
        if (episode != 0) return episode;
        return compareTitles(a.name, b.name);
      });
      final seasons = <DownloadedSeason>[];
      for (var episode in episodes) {
        if (seasons.isEmpty ||
            seasons.last.seasonNumber != episode.parentIndexNumber) {
          seasons.add(DownloadedSeason(episode.parentIndexNumber, []));
        }
        seasons.last.episodes.add(episode);
      }
      final first = episodes.first;
      return DownloadedShow(first.seriesId, first.seriesName ?? "", seasons);
    }).toList()..sort((a, b) => compareTitles(a.seriesName, b.seriesName));

    return DownloadedLibrary(
      movies: movies,
      shows: shows,
      pending: pending.toList(),
    );
  }

  /// Case-insensitive title order that ignores a leading "The", "A" or "An",
  /// as Jellyfin's own sort names do.
  static int compareTitles(String a, String b) {
    final result = _sortKey(a).compareTo(_sortKey(b));
    return result != 0 ? result : a.compareTo(b);
  }

  static final _article = RegExp(r'^(the|a|an)\s+', caseSensitive: false);

  static String _sortKey(String title) =>
      title.trim().replaceFirst(_article, "").toLowerCase();

  /// Numbered entries first, in order; entries without a number after them.
  static int _compareNullableInts(int? a, int? b) {
    if (a == b) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }
}
