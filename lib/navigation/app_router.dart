import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/models/auth_state.dart';

import 'package:jellyflix/components/adaptive.dart';
import 'package:jellyflix/components/responsive_navigation_bar.dart';
import 'package:jellyflix/models/screen_paths.dart';
import 'package:jellyflix/providers/api_provider.dart';
import 'package:jellyflix/providers/auth_provider.dart';
import 'package:jellyflix/providers/connectivity_provider.dart';
import 'package:jellyflix/screens/detail_screen.dart';
import 'package:jellyflix/screens/download_screen.dart';
import 'package:jellyflix/screens/downloaded_show_screen.dart';
import 'package:jellyflix/screens/home_screen.dart';
import 'package:jellyflix/screens/library_screen.dart';
import 'package:jellyflix/screens/loading_screen.dart';
import 'package:jellyflix/screens/login_password_screen.dart';
import 'package:jellyflix/screens/login_quickconnect_screen.dart';
import 'package:jellyflix/screens/login_wrapper_screen.dart';
import 'package:jellyflix/screens/profile_screen.dart';
import 'package:jellyflix/screens/search_screen.dart';
import 'package:jellyflix/screens/player_screen.dart';
import 'package:jellyflix/services/player_helper.dart';

final navigatorKey = GlobalKey<NavigatorState>();
final shellNavigatorKey = GlobalKey<NavigatorState>();

class AppRouter {
  GoRouter get router => _goRouter;

  late Ref _ref;

  AppRouter(Ref ref) {
    _ref = ref;
  }

  late final GoRouter _goRouter = GoRouter(
    debugLogDiagnostics: true,
    initialLocation: ScreenPaths.login,
    routes: [
      StatefulShellRoute.indexedStack(
          builder: (context, state, child) => Scaffold(
                body: child,
              ),
          //navigatorKey: shellNavigatorKey,
          pageBuilder: (context, state, child) {
            return NoTransitionPage(
                child: ResponsiveNavigationBar(
              navigationShell: child,
            ));
          },
          branches: [
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: ScreenPaths.home,
                  pageBuilder: (context, state) =>
                      buildPageWithDefaultTransition(
                    context: context,
                    state: state,
                    child: const HomeScreen(),
                  ),
                  routes: [
                    ...buildSharedRoutes(ScreenPaths.home),
                  ],
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: ScreenPaths.search,
                  pageBuilder: (context, state) =>
                      buildPageWithDefaultTransition(
                    context: context,
                    state: state,
                    child: const SearchScreen(),
                  ),
                  routes: [
                    ...buildSharedRoutes(ScreenPaths.search),
                  ],
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: ScreenPaths.downloads,
                  pageBuilder: (context, state) =>
                      buildPageWithDefaultTransition(
                    context: context,
                    state: state,
                    child: const DownloadScreen(),
                  ),
                  routes: [
                    ...buildSharedRoutes(ScreenPaths.downloads),
                    GoRoute(
                      name: ScreenPaths.downloads + ScreenPaths.downloadedShow,
                      path: ScreenPaths.downloadedShow,
                      pageBuilder: (context, state) => CupertinoPage(
                        child: DownloadedShowScreen(
                          seriesId: state.uri.queryParameters['seriesId']!,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  name: ScreenPaths.library,
                  path: ScreenPaths.library,
                  pageBuilder: (context, state) =>
                      buildPageWithDefaultTransition(
                    context: context,
                    state: state,
                    child: LibraryScreen(
                      filterTypeParam: state.uri.queryParameters['filterType'],
                      genreFilterParam:
                          state.uri.queryParameters['genreFilter'],
                      pageNumberParam: state.uri.queryParameters['pageNumber'],
                      sortOrderParam: state.uri.queryParameters['sortOrder'],
                      sortTypeParam: state.uri.queryParameters['sortType'],
                      libraryParam: state.uri.queryParameters['library'],
                    ),
                  ),
                  routes: [
                    ...buildSharedRoutes(ScreenPaths.library),
                  ],
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: ScreenPaths.profile,
                  pageBuilder: (context, state) =>
                      buildPageWithDefaultTransition(
                    context: context,
                    state: state,
                    child: const ProfileScreen(),
                  ),
                  routes: [
                    ...buildSharedRoutes(ScreenPaths.profile),
                  ],
                ),
              ],
            ),
          ]),
      GoRoute(
        path: ScreenPaths.login,
        pageBuilder: (context, state) => buildPageWithDefaultTransition(
          context: context,
          state: state,
          maintainState: false,
          child: const LoginWrapperScreen(),
        ),
      ),
      GoRoute(
        path: '${ScreenPaths.login}/:server/${LoginRouteNames.password}',
        name: LoginRouteNames.password,
        pageBuilder: (context, state) => buildPushedPage(
          context: context,
          state: state,
          maintainState: false,
          child: LoginPasswordScreen(
              serverAddress: state.pathParameters['server']!),
        ),
      ),
      GoRoute(
        path: '${ScreenPaths.login}/:server/${LoginRouteNames.quickConnect}',
        name: LoginRouteNames.quickConnect,
        pageBuilder: (context, state) => buildPushedPage(
          context: context,
          state: state,
          maintainState: false,
          child: LoginQuickConnectScreen(
              serverAddress: state.pathParameters['server']!),
        ),
      ),
      GoRoute(
          path: ScreenPaths.loading,
          pageBuilder: (context, state) => buildPageWithDefaultTransition(
              context: context, state: state, child: const LoadingScreen())),
    ],
    errorBuilder: (context, state) {
      //TODO Add 404 screen
      print("Error: ${state.error}");
      print("Error");
      return const LoadingScreen();
    },
    redirect: (context, state) async {
      final isGoingToLogin = state.matchedLocation == ScreenPaths.login ||
          state.matchedLocation.startsWith('${ScreenPaths.login}/');
      final isGoingToLoading = state.matchedLocation == ScreenPaths.loading;
      final isConnected =
          await _ref.read(connectivityProvider).checkConnectivityOnce();

      // start connection check
      _ref.read(updateServerReachableProvider);

      if (isConnected &&
          (_ref.read(authStateProvider.notifier).state == AuthState.loggedIn ||
              _ref.read(authStateProvider.notifier).state ==
                  AuthState.loggedOut ||
              _ref.read(authStateProvider.notifier).state ==
                  AuthState.unknown)) {
        if ((isGoingToLogin || isGoingToLoading) &&
            _ref.read(authStateProvider.notifier).state == AuthState.loggedIn) {
          return ScreenPaths.home;
        } else if (!isGoingToLogin &&
            !isGoingToLoading &&
            _ref.read(authStateProvider.notifier).state ==
                AuthState.loggedOut) {
          return ScreenPaths.login;
        }
        return null;
      } else {
        final authState = _ref.read(authStateProvider.notifier).state;
        final offline = !isConnected || authState == AuthState.offline;
        final authService = _ref.read(authProvider);
        final hasProfile = authService.currentProfileid() != null;
        final target = offlineRedirect(
          location: state.matchedLocation,
          offline: offline,
          hasProfile: hasProfile,
        );
        if (target == ScreenPaths.downloads && offline && hasProfile) {
          // Use the saved profile without contacting the server, so the
          // downloads, cached library and artwork belong to the right user.
          final api = _ref.read(apiProvider);
          api.offline = true;
          if (api.currentUser == null) {
            await authService.restoreOfflineSession();
          }
        }
        return target;
      }
    },
    refreshListenable: GoRouterRefreshStream(_ref),
    navigatorKey: navigatorKey,
  );

  CustomTransitionPage buildPageWithDefaultTransition<T>({
    required BuildContext context,
    required GoRouterState state,
    required Widget child,
    bool maintainState = true,
  }) {
    return CustomTransitionPage<T>(
      key: state.pageKey,
      child: child,
      maintainState: maintainState,
      transitionsBuilder: (context, animation, secondaryAnimation, child) =>
          FadeTransition(opacity: animation, child: child),
    );
  }

  /// A page pushed on top of another one. On iOS it slides in from the
  /// right and can be swiped back from the left edge; elsewhere it keeps
  /// the default fade.
  Page buildPushedPage<T>({
    required BuildContext context,
    required GoRouterState state,
    required Widget child,
    bool maintainState = true,
  }) {
    if (isCupertinoPlatform) {
      return CupertinoPage<T>(
        key: state.pageKey,
        maintainState: maintainState,
        child: child,
      );
    }
    return buildPageWithDefaultTransition<T>(
      context: context,
      state: state,
      maintainState: maintainState,
      child: child,
    );
  }

  List<GoRoute> buildSharedRoutes(String parentPath) {
    return [
      GoRoute(
        name: parentPath + ScreenPaths.detail,
        path: ScreenPaths.detail,
        pageBuilder: (context, state) => CupertinoPage(
          child: DetailScreen(
            parentPath: parentPath,
            itemId: state.uri.queryParameters['id']!,
          ),
        ),
      ),
      GoRoute(
        name: parentPath + ScreenPaths.player,
        path: ScreenPaths.player,
        pageBuilder: (context, state) => buildPageWithDefaultTransition(
          context: context,
          state: state,
          child: PlayerScreen(
              startTimeTicks:
                  int.parse(state.uri.queryParameters['startTimeTicks'] ?? "0"),
              playerHelper: state.extra as PlayerHelper,
              title: state.uri.queryParameters['title'] ?? ""),
        ),
      ),
    ];
  }
}

class GoRouterRefreshStream extends ChangeNotifier {
  final Ref _ref;
  GoRouterRefreshStream(this._ref) {
    _ref.watch(authStateStreamControllerProvider).stream.listen((event) {
      notifyListeners();
    });
  }
}

/// Where to go while the server can't be reached (or before we know).
///
/// Only Downloads, the Library (served from the offline cache) and Profile
/// work offline. Login and the loading screen would wait for the server
/// forever, so with a saved profile they go straight to Downloads; picking
/// a profile on the profile screen lands there too. Returns null to stay.
String? offlineRedirect({
  required String location,
  required bool offline,
  required bool hasProfile,
}) {
  final isGoingToLogin = location == ScreenPaths.login;
  final isGoingToLoading = location == ScreenPaths.loading;
  if (isGoingToLogin || isGoingToLoading) {
    return offline && hasProfile ? ScreenPaths.downloads : null;
  }
  if (location.startsWith(ScreenPaths.downloads) ||
      location.startsWith(ScreenPaths.library) ||
      location == ScreenPaths.profile) {
    return null;
  }
  return ScreenPaths.downloads;
}
