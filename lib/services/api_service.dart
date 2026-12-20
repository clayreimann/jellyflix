import 'package:jellyflix/services/locks.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:jellyflix/models/user.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jellyflix/navigation/app_router.dart';
import 'package:jellyflix/services/device_info_service.dart';
import 'package:jellyflix/services/jfx_logger.dart';
import 'package:jellyflix/services/offline_library_cache.dart';
import 'package:media_kit/media_kit.dart';
import 'package:tentacle/tentacle.dart';
import 'package:built_collection/built_collection.dart';

enum AuthCheck { valid, rejected, unreachable, signedOut }

class ApiService {
  late final JfxLogger _logger;
  final DeviceInfoService _deviceInfoService = DeviceInfoService();
  Tentacle? _jellyfinApi;
  User? _user;
  final StreamController<void> _unauthorized = StreamController.broadcast();
  bool _unauthorizedSignalled = false;

  /// Fires once per token when a request (other than sign-in) gets 401.
  Stream<void> get onUnauthorized => _unauthorized.stream;
  Map<String, String> headers = {
    "Accept": "application/json",
    "Accept-Language": "en-US,en;q=0.5",
    "Accept-Encoding": "gzip, deflate",
    "Authorization":
        "MediaBrowser Client=\"Jellyflix\", Device=\"notset\", DeviceId=\"Unknown Device Id\", Version=\"10.8.11\"",
    "Content-Type": "application/json",
    "Connection": "keep-alive",
  };

  PlaybackInfoResponse? playbackInfo;

  User? get currentUser => _user;

  /// True while the server is unreachable. Library calls are then answered
  /// from [OfflineLibraryCache] instead of the network.
  bool offline = false;

  OfflineLibraryCache? get offlineCache =>
      (_user?.serverAdress == null || _user?.id == null)
          ? null
          : OfflineLibraryCache.forUser(_user!.serverAdress!, _user!.id!);

  /// Runs [online] and stores the result in the offline cache. When offline
  /// (or the request fails) the cached value is returned instead.
  Future<T> _withOfflineCache<T>({
    required Future<T> Function() online,
    required T? Function(OfflineLibraryCache cache) cached,
    void Function(OfflineLibraryCache cache, T value)? store,
  }) async {
    final cache = offlineCache;
    if (cache != null) await cache.ensureLoaded();
    if (!offline) {
      try {
        final value = await online();
        if (cache != null && store != null) {
          try {
            store(cache, value);
          } catch (e) {
            _logger.warning("OfflineCache: could not store value: $e");
          }
        }
        return value;
      } catch (e) {
        _logger.error("Request failed: ${_describeError(e)}");
        final value = cache == null ? null : cached(cache);
        if (value == null) rethrow;
        _logger.verbose("OfflineCache: request failed, using cache: $e");
        return value;
      }
    }
    final value = cache == null ? null : cached(cache);
    if (value == null) {
      throw Exception("Not available offline");
    }
    return value;
  }

  /// Downloads metadata for every library (movies, shows, episodes) into the
  /// offline cache. Skipped if a sync happened recently unless [force].
  final SingleFlight<void> _syncing = SingleFlight();

  /// Only one sync runs at a time; asking again while one is running waits
  /// for it instead of fetching the whole library twice.
  Future<void> syncOfflineLibrary({bool force = false}) =>
      _syncing.run(() => _syncOfflineLibrary(force: force));

  Future<void> _syncOfflineLibrary({bool force = false}) async {
    if (offline || _user == null || _jellyfinApi == null) return;
    final cache = offlineCache!;
    await cache.ensureLoaded();
    if (!force &&
        cache.syncedAt != null &&
        DateTime.now().difference(cache.syncedAt!) <
            const Duration(hours: 6)) {
      return;
    }
    _logger.verbose("OfflineCache: syncing library");
    final folders = await getMediaFolders();
    for (var folder in folders) {
      final itemsResponse = await _jellyfinApi!.getItemsApi().getItems(
            userId: _user!.id!,
            headers: headers,
            parentId: folder.id,
            recursive: true,
            enableTotalRecordCount: false,
            includeItemTypes: BuiltList<BaseItemKind>(
                [BaseItemKind.movie, BaseItemKind.series, BaseItemKind.boxSet]),
            fields: BuiltList<ItemFields>([
              ItemFields.overview,
              ItemFields.genres,
              ItemFields.dateCreated,
              ItemFields.providerIds,
            ]),
          );
      cache.putLibraryItems(folder.id!, itemsResponse.data!.items!.toList());

      if (folder.collectionType == CollectionType.tvshows) {
        final episodesResponse = await _jellyfinApi!.getItemsApi().getItems(
              userId: _user!.id!,
              headers: headers,
              parentId: folder.id,
              recursive: true,
              enableTotalRecordCount: false,
              includeItemTypes:
                  BuiltList<BaseItemKind>([BaseItemKind.episode]),
              fields: BuiltList<ItemFields>([ItemFields.overview]),
            );
        final Map<String, List<BaseItemDto>> bySeries = {};
        for (var e in episodesResponse.data!.items!) {
          if (e.seriesId == null) continue;
          bySeries.putIfAbsent(e.seriesId!, () => []).add(e);
        }
        bySeries.forEach((seriesId, episodes) {
          episodes.sort((a, b) {
            final season = (a.parentIndexNumber ?? 0)
                .compareTo(b.parentIndexNumber ?? 0);
            return season != 0
                ? season
                : (a.indexNumber ?? 0).compareTo(b.indexNumber ?? 0);
          });
          cache.putEpisodes(seriesId, episodes);
        });
      }
    }
    cache.syncedAt = DateTime.now();
    await cache.save();
    _logger.verbose("OfflineCache: library synced");
  }

  ApiService({required logger}) {
    _logger = logger;
  }

  Dio _newDio(String baseUrl) {
    final dio = Dio(BaseOptions(
      baseUrl: baseUrl,
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 5),
    ));
    dio.interceptors.add(InterceptorsWrapper(
      onResponse: (response, handler) {
        _logger.verbose(
            "HTTP ${response.requestOptions.method} ${response.requestOptions.uri.path} -> ${response.statusCode}");
        handler.next(response);
      },
      onError: (e, handler) {
        _logger.error("HTTP request failed: ${_describeError(e)}");
        if (e.response?.statusCode == 401 &&
            !_isSignInPath(e.requestOptions.uri.path) &&
            !_unauthorizedSignalled) {
          _unauthorizedSignalled = true;
          _unauthorized.add(null);
        }
        handler.next(e);
      },
    ));
    return dio;
  }

  static bool _isSignInPath(String path) {
    final p = path.toLowerCase();
    return p.contains("/users/authenticate") || p.contains("/quickconnect/");
  }

  static String _truncate(String text, [int max = 2048]) =>
      text.length <= max ? text : "${text.substring(0, max)}...[truncated]";

  /// Never includes the query string, headers or credentials.
  static String _describeError(Object e) {
    if (e is DioException) {
      final body = e.response?.data;
      final text = body == null
          ? ""
          : _truncate(body is String ? body : body.toString());
      return "${e.requestOptions.method} ${e.requestOptions.uri.path} "
          "status=${e.response?.statusCode} type=${e.type.name} "
          "${e.response == null ? 'error=${e.message ?? e.error} ' : ''}body=$text";
    }
    return e.toString();
  }

  Future<String> buildHeader() async {
    var model = await _deviceInfoService.getDeviceModel();
    var deviceId = await _deviceInfoService.getDeviceId();
    var version = await _deviceInfoService.getVersion();
    return "MediaBrowser Client=\"Jellyflix\", Device=\"$model\", DeviceId=\"$deviceId\", Version=\"$version\"";
  }

  Future<User> login(String baseUrl, String username, String pw) async {
    // TODO add error handling
    String authHeader = await buildHeader();
    final api = Tentacle(dio: _newDio(baseUrl));
    _jellyfinApi = api;

    var response = await api.getUserApi().authenticateUserByName(
        authenticateUserByName: AuthenticateUserByName((b) => b
          ..username = username
          ..pw = pw),
        headers: _signInHeaders(authHeader));

    _jellyfinApi = api;

    _unauthorizedSignalled = false;
    headers["Authorization"] =
        "$authHeader, Token=\"${response.data!.accessToken!}\"";

    headers["Origin"] = baseUrl;
    _user = User(
      id: response.data!.user!.id,
      name: response.data!.user!.name,
      password: pw,
      serverAdress: baseUrl,
      token: response.data!.accessToken!,
    );
    return _user!;
  }

  Future<void> registerAccessToken(User user) async {
    _user = user;

    String authHeader = await buildHeader();

    _jellyfinApi = Tentacle(
        dio: _newDio(user.serverAdress!));

    _unauthorizedSignalled = false;
    headers["Authorization"] = "$authHeader, Token=\"${user.token}\"";

    headers["Origin"] = user.serverAdress!;
  }

  Future<User?> loginByQuickConnect(String baseUrl,
      Function(String) secretCallback, CancelToken token) async {
    String authHeader = await buildHeader();
    final signInHeaders = _signInHeaders(authHeader);
    // Local client: an auth check may reset _jellyfinApi while this polls.
    final api = Tentacle(dio: _newDio(baseUrl));
    _jellyfinApi = api;

    var response = await api
        .getQuickConnectApi()
        .initiateQuickConnect(headers: signInHeaders);

    final code = response.data?.code;
    final secret = response.data?.secret;
    if (response.statusCode != 200 || code == null || secret == null) {
      return null;
    }

    secretCallback(code);

    while (!token.isCancelled) {
      await Future.delayed(const Duration(milliseconds: 500));
      if (token.isCancelled) break;
      final stateResponse = await api.getQuickConnectApi().getQuickConnectState(
          secret: secret, headers: signInHeaders, cancelToken: token);
      if (stateResponse.data?.authenticated != true) continue;

      final auth = await api.getUserApi().authenticateWithQuickConnect(
            quickConnectDto: QuickConnectDto((b) => b..secret = secret),
            headers: signInHeaders,
            cancelToken: token,
          );
      if (auth.statusCode != 200) {
        return null;
      }

      _jellyfinApi = api;
      _unauthorizedSignalled = false;
      headers["Authorization"] =
          "$authHeader, Token=\"${auth.data!.accessToken!}\"";
      headers["Origin"] = baseUrl;
      _user = User(
        id: auth.data!.user!.id,
        name: auth.data!.user!.name,
        serverAdress: baseUrl,
        token: auth.data!.accessToken!,
      );
      return _user;
    }

    return null;
  }

  /// Request headers without any saved (possibly revoked) token.
  Map<String, String> _signInHeaders(String authHeader) =>
      {...headers, "Authorization": authHeader};

  Future<void> logout() async {
    _user = null;
    _jellyfinApi = null;
  }

  Future<AuthCheck> checkAuthentication() async {
    if (_user == null) {
      return AuthCheck.signedOut;
    }
    try {
      var response = await _jellyfinApi!.getUserApi().getCurrentUser(
            headers: headers,
          );
      return response.data!.id == _user!.id
          ? AuthCheck.valid
          : AuthCheck.rejected;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) return AuthCheck.rejected;
      return AuthCheck.unreachable;
    } catch (e) {
      return AuthCheck.unreachable;
    }
  }

  Future<BaseItemDto> getItemDetails(String id) async {
    return _withOfflineCache(
      online: () async {
        var response = await _jellyfinApi!.getUserLibraryApi().getItem(
              userId: _user!.id!,
              itemId: id,
              headers: headers,
            );
        return response.data!;
      },
      cached: (cache) => cache.getItem(id),
      store: (cache, item) => cache.putItem(item),
    );
  }

  String getImageUrl(String id, ImageType type) {
    return "${_user!.serverAdress}/Items/$id/Images/${type.name}";
  }

  Future<List<BaseItemDto>> getContinueWatching({String? parentId}) async {
    if (offline) return [];
    var response = await _jellyfinApi!.getItemsApi().getResumeItems(
        userId: _user!.id!,
        parentId: parentId,
        headers: headers,
        mediaTypes: [MediaType.video].toBuiltList());
    return response.data!.items!.toList();
  }

  Future<List<BaseItemDto>> getLatestItems(CollectionType collectionType,
      {int? limit}) async {
    if (offline) return [];
    List<BaseItemDto> items = [];
    var folders = await getMediaFolders();
    // get all movie collections and their ids
    var movieCollections = folders.where((element) {
      return element.collectionType == collectionType;
    }).toList();
    var movieCollectionIds = movieCollections.map((e) {
      return e.id!;
    }).toList();
    if (limit != null) {
      limit = (limit / movieCollectionIds.length).floor();
      if (limit == 0) {
        limit = 1;
      }
    }

    for (var id in movieCollectionIds) {
      var response = await _jellyfinApi!.getUserLibraryApi().getLatestMedia(
          userId: _user!.id!,
          parentId: id,
          headers: headers,
          fields: BuiltList<ItemFields>([ItemFields.overview]),
          limit: limit);

      // add response to list
      items.addAll(response.data!);
    }
    return items;
  }

  Future<List<BaseItemDto>> getMediaFolders() async {
    return _withOfflineCache(
      online: () async {
        var response = await _jellyfinApi!
            .getUserViewsApi()
            .getUserViews(userId: _user!.id!, headers: headers);
        // keep only video folders
        var folders = response.data!.items!.where((element) {
          return element.collectionType == CollectionType.movies ||
              element.collectionType == CollectionType.tvshows;
        }).toList();
        return folders;
      },
      cached: (cache) => cache.getFolders(),
      store: (cache, folders) => cache.putFolders(folders),
    );
  }

  Future<List<BaseItemDto>> getEpisodes(String id) async {
    return _withOfflineCache(
      online: () async {
        var response = await _jellyfinApi!.getTvShowsApi().getEpisodes(
            userId: _user!.id!,
            seriesId: id,
            headers: headers,
            fields: [ItemFields.mediaSources, ItemFields.overview]
                .toBuiltList());
        return response.data!.items!.toList();
      },
      cached: (cache) {
        final episodes = cache.getEpisodes(id);
        return episodes.isEmpty ? null : episodes;
      },
      store: (cache, episodes) => cache.putEpisodes(id, episodes),
    );
  }

  Future<List<BaseItemDto>> getFilterItems({
    List<BaseItemDto>? genreIds,
    String? searchTerm,
    bool? isPlayed,
    List<ItemSortBy>? sortBy,
    int? limit,
    int? startIndex,
    List<BaseItemKind>? includeItemTypes,
    List<SortOrder>? sortOrder,
    List<ItemFilter>? filters,
    double? minCommunityRating,
    String? parentId,
  }) async {
    var ids = genreIds == null
        ? null
        : BuiltList<String>.from(genreIds.map((e) => e.id!));
    final itemTypes = includeItemTypes ??
        [
          BaseItemKind.movie,
          BaseItemKind.series,
          BaseItemKind.episode,
          BaseItemKind.boxSet
        ];
    List<BaseItemDto> fromCache() {
      final cache = offlineCache;
      if (cache == null) return [];
      return cache.queryItems(
        parentId: parentId,
        includeItemTypes: itemTypes,
        genreIds: ids?.toList(),
        searchTerm: searchTerm,
        filters: [
          ...?filters,
          if (isPlayed == true) ItemFilter.isPlayed,
          if (isPlayed == false) ItemFilter.isUnplayed,
        ],
        sortBy: sortBy?.firstOrNull,
        sortOrder: sortOrder?.firstOrNull,
        startIndex: startIndex,
        limit: limit,
      );
    }

    if (offline) {
      await offlineCache?.ensureLoaded();
      return fromCache();
    }
    try {
      var response = await _jellyfinApi!.getItemsApi().getItems(
            userId: _user!.id!,
            headers: headers,
            genreIds: ids,
            searchTerm: searchTerm,
            recursive: true,
            isPlayed: isPlayed,
            filters: filters?.toBuiltList(),
            sortBy: sortBy?.toBuiltList(),
            sortOrder:
                sortOrder == null ? null : BuiltList<SortOrder>(sortOrder),
            limit: limit,
            startIndex: startIndex,
            enableTotalRecordCount: false,
            minCommunityRating: minCommunityRating,
            parentId: parentId,
            includeItemTypes: BuiltList<BaseItemKind>(
              includeItemTypes ??
                  [
                    BaseItemKind.movie,
                    BaseItemKind.series,
                    BaseItemKind.episode,
                    BaseItemKind.boxSet
                  ],
            ),
            fields: BuiltList<ItemFields>(
              [
                ItemFields.overview,
                ItemFields.providerIds,
                ItemFields.mediaSources
              ],
            ),
          );

      final items = response.data!.items!.toList();
      await offlineCache?.ensureLoaded();
      offlineCache?.putItems(items);
      return items;
    } catch (e) {
      await offlineCache?.ensureLoaded();
      return fromCache();
    }
  }

  Future<List<BaseItemDto>> getGenres(
      {List<BaseItemKind>? includeItemTypes}) async {
    if (offline) {
      final cache = offlineCache;
      if (cache == null) return [];
      await cache.ensureLoaded();
      return cache.genres(includeItemTypes: includeItemTypes);
    }
    var response = await _jellyfinApi!.getGenresApi().getGenres(
          userId: _user!.id!,
          headers: headers,
          includeItemTypes: (includeItemTypes ??
                  [
                    BaseItemKind.movie,
                    BaseItemKind.series,
                    BaseItemKind.episode,
                    BaseItemKind.boxSet
                  ])
              .toBuiltList(),
        );
    return response.data!.items!.toList();
  }

  /// Retrieves the stream URL and playback information for a video.
  ///
  /// Returns a [Future] that completes with a tuple containing the stream URL
  /// and the [PlaybackInfoResponse] object.
  ///
  /// The [streamUrl] is a [String] representing the URL of the video stream.
  /// The [playbackInfo] is a [PlaybackInfoResponse] object containing information
  /// about the playback, such as duration, bitrate, and video format.
  ///
  /// maxStreamingBitrate is the default bitrate set in the settings if null
  /// audioStreamIndex is the default audioStreamIndex set by jellyfin if null
  /// subtitleStreamIndex is the default subtitleStreamIndex set by jellyfin if null
  Future<PlaybackInfoResponse> getPlaybackInfo({
    required String itemId,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    int? maxStreamingBitrate,
    int? startTimeTicks,
  }) async {
    Response<PlaybackInfoResponse> response = await postPlaybackInfoRequest(
        itemId,
        maxStreamingBitrate,
        audioStreamIndex,
        subtitleStreamIndex,
        startTimeTicks,
        false);

    if ((response.data!.mediaSources!.toList().first.supportsDirectStream ==
            false) &&
        response.data!.mediaSources!.first.supportsTranscoding == true) {
      if (response.data!.mediaSources!.first.transcodingUrl == null) {
        response = await postPlaybackInfoRequest(itemId, maxStreamingBitrate,
            audioStreamIndex, subtitleStreamIndex, startTimeTicks, true);
      }
    }
    return response.data!;
  }

  String getStreamUrl(PlaybackInfoResponse playbackInfo) {
    if (playbackInfo.mediaSources!.first.supportsDirectStream == true) {
      String url =
          "${_user!.serverAdress}/Videos/${playbackInfo.mediaSources!.first.id}/stream.${playbackInfo.mediaSources!.first.container}?mediaSourceId=${playbackInfo.mediaSources!.first.id}&AudioStreamIndex=${playbackInfo.mediaSources!.first.defaultAudioStreamIndex!}&SubtitleStreamIndex=${playbackInfo.mediaSources!.first.defaultSubtitleStreamIndex ?? -1}&Static=true";
      _logger.info("Stream url: $url");
      return url;
    } else if (playbackInfo.mediaSources!.first.supportsTranscoding == true) {
      String url =
          "${_user!.serverAdress}${playbackInfo.mediaSources!.first.transcodingUrl}";
      _logger.info("Stream url: $url");
      return url;
    }
    throw Exception("Couldn't get stream url");
  }

  Future<Response<PlaybackInfoResponse>> postPlaybackInfoRequest(
      String itemId,
      int? maxStreaminBitrate,
      int? audioStreamIndex,
      int? subtitleStreamIndex,
      int? startTimeTicks,
      bool forceTranscoding) async {
    var deviceProfile = DeviceProfileBuilder();
    deviceProfile.directPlayProfiles = ListBuilder([
      DirectPlayProfile((b) => b..type = DlnaProfileType.video),
    ]);
    deviceProfile.transcodingProfiles = ListBuilder<TranscodingProfile>([
      TranscodingProfile(
        (b) => b
          ..container = "ts"
          ..type = DlnaProfileType.video
          ..audioCodec = "aac,ac3,eac3"
          ..videoCodec = "h264,hevc"
          ..protocol = MediaStreamProtocol.hls,
      )
    ]);

    deviceProfile.containerProfiles = ListBuilder<ContainerProfile>([]);
    deviceProfile.subtitleProfiles = ListBuilder<SubtitleProfile>([
      SubtitleProfile((b) => b
        ..format = "vtt"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "vtt"
        ..method = SubtitleDeliveryMethod.external_),
      SubtitleProfile((b) => b
        ..format = "ssa"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "ssa"
        ..method = SubtitleDeliveryMethod.external_),
      SubtitleProfile((b) => b
        ..format = "ass"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "ass"
        ..method = SubtitleDeliveryMethod.external_),
      SubtitleProfile((b) => b
        ..format = "srt"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "srt"
        ..method = SubtitleDeliveryMethod.external_),
      SubtitleProfile((b) => b
        ..format = "pgs"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "pgs"
        ..method = SubtitleDeliveryMethod.external_),
      SubtitleProfile((b) => b
        ..format = "pgssub"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "pgssub"
        ..method = SubtitleDeliveryMethod.external_),
      SubtitleProfile((b) => b
        ..format = "dvdsub"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "dvdsub"
        ..method = SubtitleDeliveryMethod.external_),
      SubtitleProfile((b) => b
        ..format = "dvbsub"
        ..method = SubtitleDeliveryMethod.embed),
      SubtitleProfile((b) => b
        ..format = "dvbsub"
        ..method = SubtitleDeliveryMethod.external_),
    ]);
    var response = await _jellyfinApi!.getMediaInfoApi().getPostedPlaybackInfo(
          itemId: itemId,
          headers: headers,
          playbackInfoDto: PlaybackInfoDto((b) => b
            ..userId = _user!.id!
            ..mediaSourceId = itemId
            ..autoOpenLiveStream = true
            ..enableDirectPlay = !forceTranscoding
            ..enableDirectStream = !forceTranscoding
            ..startTimeTicks = startTimeTicks
            ..maxStreamingBitrate =
                maxStreaminBitrate ?? 1000000000 // TODO set in settings
            ..audioStreamIndex =
                audioStreamIndex // should use the default audioStream determined by jellyfin if null
            ..subtitleStreamIndex = subtitleStreamIndex
            ..deviceProfile = deviceProfile),
        );

    playbackInfo = response.data;
    return response;
  }

  Future<int> authorizeQuickConnect(String secret) async {
    try {
      var response =
          await _jellyfinApi!.getQuickConnectApi().authorizeQuickConnect(
                code: secret,
                headers: headers,
              );
      if (response.data! == true) {
        return 200;
      } else {
        return 400;
      }
    } on DioException catch (_) {
      return _.response!.statusCode ?? 400;
    }
  }

  Future<List<BaseItemDto>> getTopTenPopular() async {
    if (offline) return [];
    // TODO cache to increase performance
    // get locale
    Locale locale = Localizations.localeOf(navigatorKey.currentContext!);
    String countryCode = locale.countryCode ?? locale.languageCode;
    countryCode = countryCode.toUpperCase();
    Response responseMovie;
    // get top 10000 from url
    try {
      responseMovie = await Dio().get(
          "https://raw.githubusercontent.com/jellyflix-app/popular-movies-data/main/$countryCode-popular-movie.json");
    } catch (e) {
      responseMovie = await Dio().get(
          "https://raw.githubusercontent.com/jellyflix-app/popular-movies-data/main/US-popular-movie.json");
    }
    // TMDB tv shows regions filter doesn't work
    var responseTv = await Dio().get(
        "https://raw.githubusercontent.com/jellyflix-app/popular-movies-data/main/US-popular-tv.json");

    List movieJson = jsonDecode(responseMovie.data);
    List tvJson = jsonDecode(responseTv.data);

    List<BaseItemDto> library = await getFilterItems(
        includeItemTypes: [BaseItemKind.movie, BaseItemKind.series]);
    List<BaseItemDto> movieLibrary = library.where((element) {
      return element.type == BaseItemKind.movie;
    }).toList();
    List<BaseItemDto> tvLibrary = library.where((element) {
      return element.type == BaseItemKind.series;
    }).toList();
    library = movieLibrary + tvLibrary;

    List<dynamic> popular = matchItemWithPopularity(movieLibrary, movieJson);
    List<dynamic> popularTv = matchItemWithPopularity(tvLibrary, tvJson);

    popular.addAll(popularTv);

    // sort by popularity
    popular.sort((a, b) {
      return b["p"].compareTo(a["p"]);
    });

    // find the top then in library
    List<BaseItemDto> top10 = [];
    for (var i = 0; i < popular.length; i++) {
      var movie = popular[i];
      int movieId = movie["i"];
      for (var element in library) {
        if (element.providerIds == null) continue;
        if (element.providerIds!["Tmdb"] == null) continue;
        if (int.parse(element.providerIds!["Tmdb"]!) == movieId) {
          top10.add(element);
          break;
        }
      }

      if (top10.length == 10) {
        break;
      }
    }

    return top10;
  }

  List<dynamic> matchItemWithPopularity(
      List<BaseItemDto> library, List<dynamic> movieJson) {
    var popular = [];
    // check if providerId in library is in json file and return the movieJson entry
    for (var movie in library) {
      if (movie.providerIds == null) continue;
      var movieId = movie.providerIds!["Tmdb"];
      if (movieId != null) {
        var movieEntry = movieJson.firstWhere((element) {
          return element["i"] == int.parse(movieId);
        }, orElse: () => null);
        if (movieEntry != null) {
          popular.add(movieEntry);
        }
      }
    }

    // sort by popularity
    popular.sort((a, b) {
      return b["p"].compareTo(a["p"]);
    });
    return popular;
  }

  Future<void> reportStartPlayback(int positionTicks) async {
    await _jellyfinApi!.getPlaystateApi().reportPlaybackStart(
        headers: headers,
        playbackStartInfo: PlaybackStartInfo((b) => b
          ..itemId = playbackInfo!.mediaSources!.first.id!
          ..mediaSourceId = playbackInfo!.mediaSources!.first.id!
          ..playbackStartTimeTicks =
              DateTime.now().millisecondsSinceEpoch * 10000
          ..positionTicks = positionTicks
          ..playSessionId = playbackInfo!.playSessionId
          ..audioStreamIndex =
              playbackInfo!.mediaSources!.first.defaultAudioStreamIndex
          ..subtitleStreamIndex =
              playbackInfo!.mediaSources!.first.defaultSubtitleStreamIndex));
  }

  Future<void> reportPlaybackProgress(int positionTicks,
      {int? audioStreamIndex, int? subtitleStreamIndex}) async {
    await _jellyfinApi!.getPlaystateApi().reportPlaybackProgress(
        headers: headers,
        playbackProgressInfo: PlaybackProgressInfo((b) => b
          ..itemId = playbackInfo!.mediaSources!.first.id!
          ..mediaSourceId = playbackInfo!.mediaSources!.first.id!
          ..positionTicks = positionTicks
          ..playSessionId = playbackInfo!.playSessionId
          ..audioStreamIndex = audioStreamIndex ??
              playbackInfo!.mediaSources!.first.defaultAudioStreamIndex
          ..subtitleStreamIndex = subtitleStreamIndex ??
              playbackInfo!.mediaSources!.first.defaultSubtitleStreamIndex));
  }

  reportStopPlayback(int positionTicks,
      {String? itemId, String? playSessionId}) async {
    await _jellyfinApi!.getPlaystateApi().reportPlaybackStopped(
        headers: headers,
        playbackStopInfo: PlaybackStopInfo((b) => b
          ..itemId = itemId ?? playbackInfo?.mediaSources?.first.id
          ..mediaSourceId = itemId ?? playbackInfo?.mediaSources?.first.id
          ..positionTicks = positionTicks
          ..playSessionId = playSessionId ?? playbackInfo?.playSessionId));
  }

  Future<List<BaseItemDto>> getNextUpEpisode({String? seriesId}) async {
    if (offline) return [];
    try {
      Response<BaseItemDtoQueryResult> response = await _jellyfinApi!
          .getTvShowsApi()
          .getNextUp(
              headers: headers,
              seriesId: seriesId,
              enableTotalRecordCount: false,
              userId: _user!.id!,
              disableFirstEpisode: true);
      return response.data!.items!.toList();
    } catch (e) {
      return [];
    }
  }

  Future<List<BaseItemDto>> continueWatchingAndNextUp() async {
    var continueWatching = await getContinueWatching();
    var nextUp = await getNextUpEpisode();

    // keep only unique items
    nextUp = nextUp.where((element) {
      return !continueWatching.contains(element);
    }).toList();

    return continueWatching + nextUp;
  }

  Future<List<BaseItemDto>> similarItems(String itemId, {int? limit}) async {
    if (offline) return [];
    var similarItems = await _jellyfinApi!.getLibraryApi().getSimilarItems(
          headers: headers,
          userId: _user!.id!,
          itemId: itemId,
          limit: limit,
          fields: [ItemFields.overview].toBuiltList(),
        );

    return similarItems.data!.items!.toList();
  }

  Future<List<BaseItemDto>> similarItemsByLastWatched() async {
    var recentlyPlayed = await getFilterItems(
        isPlayed: true, sortBy: [ItemSortBy.datePlayed], limit: 1);
    if (recentlyPlayed.isEmpty) {
      return [];
    }
    if (recentlyPlayed.first.type == BaseItemKind.episode) {
      return await similarItems(recentlyPlayed.first.seriesId!);
    }
    return await similarItems(recentlyPlayed.first.id!);
  }

  Future<List<BaseItemDto>> getPlaylistItems(String playlistId) async {
    var response = await _jellyfinApi!.getPlaylistsApi().getPlaylistItems(
          headers: headers,
          userId: _user!.id!,
          playlistId: playlistId,
        );
    return response.data!.items!.toList();
  }

  Future<String> getWatchlistId() async {
    var views = await _jellyfinApi!
        .getUserViewsApi()
        .getUserViews(userId: _user!.id!, headers: headers);
    // firstWhere views name == playlist
    Response<BaseItemDtoQueryResult>? playlist;
    for (var view in views.data!.items!) {
      if (view.collectionType == CollectionType.playlists) {
        String? playlistsId = view.id;
        // abort if no playlists folder exists
        if (playlistsId == null) {
          break;
        }

        // filter playlist by name
        playlist = await _jellyfinApi!.getItemsApi().getItems(
              userId: _user!.id!,
              headers: headers,
              includeItemTypes: BuiltList<BaseItemKind>(
                [
                  BaseItemKind.folder,
                ],
              ),
              parentId: playlistsId,
              searchTerm: "watchlist",
            );
        break;
      }
    }

    if (playlist != null && playlist.data!.items!.isNotEmpty) {
      return playlist.data!.items!.first.id!;
    } else {
      // create watchlist playlist
      var playlistResult = await _jellyfinApi!.getPlaylistsApi().createPlaylist(
            headers: headers,
            createPlaylistDto: CreatePlaylistDto(
              (b) => b
                ..isPublic = false
                ..name = "watchlist"
                ..userId = _user!.id!,
            ),
          );

      return playlistResult.data!.id!;
    }
  }

  Future<List<BaseItemDto>> getWatchlist() async {
    if (offline) return [];
    String watchlistId = await getWatchlistId();

    var watchlist = await getPlaylistItems(watchlistId);

    return watchlist;
  }

  Future<void> updateWatchlist(String itemId, bool add) async {
    String watchlistId = await getWatchlistId();
    if (add) {
      await _jellyfinApi!.getPlaylistsApi().addItemToPlaylist(
          headers: headers,
          userId: _user!.id!,
          playlistId: watchlistId,
          ids: [itemId].toBuiltList());
    } else {
      var watchlistItems = await getWatchlist();
      // get playlist item id
      String playlistItemId = watchlistItems.firstWhere((element) {
            return element.id! == itemId;
          }).playlistItemId ??
          "";
      await _jellyfinApi!.getPlaylistsApi().removeItemFromPlaylist(
            headers: headers,
            playlistId: watchlistId,
            entryIds: [playlistItemId].toBuiltList(),
          );
    }
  }

  Future<List<RecommendationDto>> getRecommendations() async {
    if (offline) return [];
    //! api only exists for movies
    var folders = await getMediaFolders();

    var movieCollections = folders.where((element) {
      return element.collectionType == CollectionType.movies;
    }).toList();
    var movieCollectionIds = movieCollections.map((e) {
      return e.id!;
    }).toList();

    List<RecommendationDto> recommendations = [];
    for (String folderId in movieCollectionIds) {
      var response = await _jellyfinApi!.getMoviesApi().getMovieRecommendations(
            userId: _user!.id!,
            headers: headers,
            parentId: folderId,
          );
      // add response to list
      recommendations.addAll(response.data!);
    }

    return recommendations;
  }

  Future<void> startLibraryScan() async {
    await _jellyfinApi!.getLibraryApi().refreshLibrary(
          headers: headers,
        );
  }

  Future<List<BaseItemDto>> getHeaderRecommendation() async {
    return await getFilterItems(
            sortBy: [ItemSortBy.dateCreated],
            sortOrder: [SortOrder.descending],
            includeItemTypes: [BaseItemKind.movie],
            limit: 3) +
        await getFilterItems(
            sortBy: [ItemSortBy.dateLastContentAdded],
            sortOrder: [SortOrder.descending],
            includeItemTypes: [BaseItemKind.series],
            limit: 4);
  }

  /// Sets where the user is in an item, and when they were there (used to
  /// send positions saved while offline). Needs Jellyfin 10.9 or later;
  /// older servers get a stop report instead, which records the position
  /// but stamps it with the current time.
  Future<void> saveUserItemData(
      {required String itemId,
      required int positionTicks,
      required bool played,
      required DateTime lastPlayed}) async {
    try {
      await _jellyfinApi!.getItemsApi().updateItemUserData(
          itemId: itemId,
          userId: _user!.id!,
          headers: headers,
          updateUserItemDataDto: UpdateUserItemDataDto((b) => b
            ..playbackPositionTicks = played ? 0 : positionTicks
            ..played = played
            ..lastPlayedDate = lastPlayed.toUtc()));
    } on DioException catch (e) {
      if (e.response?.statusCode != 404 && e.response?.statusCode != 405) {
        rethrow;
      }
      if (played) {
        await markAsPlayed(itemId: itemId, played: true);
      } else {
        await reportStopPlayback(positionTicks, itemId: itemId);
      }
    }
  }

  Future<void> markAsPlayed(
      {required String itemId, required bool played}) async {
    if (played) {
      await _jellyfinApi!
          .getPlaystateApi()
          .markPlayedItem(userId: _user!.id!, itemId: itemId, headers: headers);
    } else {
      await _jellyfinApi!.getPlaystateApi().markUnplayedItem(
          userId: _user!.id!, itemId: itemId, headers: headers);
    }
  }

  /// Fetches the Jellyfin user setting that controls whether episode thumbnails
  /// are shown instead of the series poster in Continue Watching / Next Up.
  Future<bool> getUseEpisodeImagesInNextUpAndResume() async {
    try {
      final response =
          await _jellyfinApi!.getDisplayPreferencesApi().getDisplayPreferences(
                displayPreferencesId: 'usersettings',
                client: 'emby',
                userId: _user!.id!,
                headers: headers,
              );
      print(response.data);
      print("bla");
      print(response.data?.customPrefs);

      final value =
          response.data?.customPrefs?['useEpisodeImagesInNextUpAndResume'];
      return value == 'true';
    } catch (e) {
      return false;
    }
  }

  /// Saves the Jellyfin user setting that controls whether episode thumbnails
  /// are shown instead of the series poster in Continue Watching / Next Up.
  Future<void> setUseEpisodeImagesInNextUpAndResume(bool value) async {
    final response =
        await _jellyfinApi!.getDisplayPreferencesApi().getDisplayPreferences(
              displayPreferencesId: 'usersettings',
              client: 'emby',
              userId: _user!.id!,
              headers: headers,
            );
    final prefs = response.data!;
    final updated = prefs.rebuild((b) {
      b.customPrefs['useEpisodeImagesInNextUpAndResume'] = value.toString();
    });
    await _jellyfinApi!.getDisplayPreferencesApi().updateDisplayPreferences(
          displayPreferencesId: 'usersettings',
          client: 'emby',
          displayPreferencesDto: updated,
          userId: _user!.id!,
          headers: headers,
        );
  }

  Future<bool?> ping({User? user}) async {
    user ?? _user;
    // returns false if serverAdress is null or server is unreachable
    if (user?.serverAdress == null) {
      return null;
    }

    try {
      var result = await Dio()
          .get(
            "${user!.serverAdress!}/System/Ping",
          )
          .timeout(const Duration(seconds: 2));
      // A captive portal (hotel/plane Wi-Fi) answers with a 200 HTML page;
      // that isn't the server.
      final body = result.data;
      final looksLikeHtml =
          body is String && body.trimLeft().startsWith("<");
      if (result.statusCode == 200 && !looksLikeHtml) {
        return true;
      } else {
        return false;
      }
    } catch (e) {
      return false;
    }
  }

  Future<SubtitleTrack> getExternalSubtitleTrack(
      {required String deliveryUrl}) async {
    if (deliveryUrl.split("?")[0].endsWith(".vtt")) {
      var response = await Dio().get(_user!.serverAdress! + deliveryUrl);
      String subtitleData = cleanVttSubtitle(response.data);
      return SubtitleTrack.data(subtitleData);
    } else {
      return SubtitleTrack.uri(_user!.serverAdress! + deliveryUrl);
    }
  }

  Future<Uint8List> getExternalSubtitle({required String deliveryUrl}) async {
    var response = await Dio().get(
      _user!.serverAdress! + deliveryUrl,
      options: Options(responseType: ResponseType.bytes),
    );
    if (deliveryUrl.split("?")[0].endsWith(".vtt")) {
      // convert to String and clean the subtitle
      String subtitleData = utf8.decode(response.data);
      subtitleData = cleanVttSubtitle(subtitleData);
      return utf8.encode(subtitleData);
    } else {
      return response.data;
    }
  }

  String cleanVttSubtitle(String vtt) {
    final lines = vtt.split('\n');
    final result = <String>[];
    for (var line in lines) {
      // Skip lines that contain 'Region:' or 'region:'
      if (!line.startsWith('Region:') && !line.contains('region:')) {
        result.add(line);
      } else if (line.contains('region:')) {
        // Remove 'region:' parameter within timestamp lines
        final modifiedLine = line.replaceAll(RegExp(r'region:[^\s]+'), '');
        result.add(modifiedLine.trim());
      }
    }
    return result.join("\n");
  }
}
