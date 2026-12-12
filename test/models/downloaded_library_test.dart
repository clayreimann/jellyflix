import 'package:flutter_test/flutter_test.dart';
import 'package:jellyflix/models/download_metadata.dart';
import 'package:jellyflix/models/downloaded_library.dart';
import 'package:tentacle/tentacle.dart';

DownloadMetadata movie(String id, String name) => DownloadMetadata(
    id: id,
    name: name,
    type: BaseItemKind.movie,
    runTimeTicks: 0,
    seriesName: "",
    seriesId: "",
    indexNumber: 0,
    parentIndexNumber: 0,
    path: null);

DownloadMetadata episode(String id, String series, int season, int number,
        {String? seriesId}) =>
    DownloadMetadata(
        id: id,
        name: "Episode $number",
        type: BaseItemKind.episode,
        runTimeTicks: 0,
        seriesName: series,
        seriesId: seriesId ?? "id-$series",
        indexNumber: number,
        parentIndexNumber: season,
        path: null);

void main() {
  test('movies are sorted by title, ignoring case and a leading article', () {
    final library = DownloadedLibrary.from([
      movie("1", "zodiac"),
      movie("2", "The Matrix"),
      movie("3", "Alien"),
      movie("4", "A Bug's Life"),
    ]);
    expect(library.movies.map((m) => m.name),
        ["Alien", "A Bug's Life", "The Matrix", "zodiac"]);
    expect(library.shows, isEmpty);
  });

  test('episodes are grouped by show and season, in episode order', () {
    final library = DownloadedLibrary.from([
      episode("a", "Severance", 2, 1),
      episode("b", "Andor", 1, 3),
      episode("c", "Severance", 1, 2),
      episode("d", "Andor", 1, 1),
      episode("e", "Severance", 1, 1),
    ]);
    expect(library.shows.map((s) => s.seriesName), ["Andor", "Severance"]);
    final severance = library.shows[1];
    expect(severance.seasons.map((s) => s.seasonNumber), [1, 2]);
    expect(severance.seasons[0].episodes.map((e) => e.id), ["e", "c"]);
    expect(severance.episodeCount, 3);
    expect(library.shows[0].seasons.single.episodes.map((e) => e.id),
        ["d", "b"]);
  });

  test('shows with the same name but different ids stay apart', () {
    final library = DownloadedLibrary.from([
      episode("a", "The Office", 1, 1, seriesId: "us"),
      episode("b", "The Office", 1, 1, seriesId: "uk"),
    ]);
    expect(library.shows, hasLength(2));
  });

  test('episodes saved without a series id group by name', () {
    final library = DownloadedLibrary.from([
      episode("a", "Andor", 1, 1, seriesId: ""),
      episode("b", "Andor", 1, 2, seriesId: ""),
    ]);
    expect(library.shows.single.episodeCount, 2);
  });

  test('items without metadata yet are kept, at the end', () {
    final library = DownloadedLibrary.from([], pending: ["x"]);
    expect(library.isEmpty, isFalse);
    expect(library.pending, ["x"]);
    expect(DownloadedLibrary.from([]).isEmpty, isTrue);
  });
}
