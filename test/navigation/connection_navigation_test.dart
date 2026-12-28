import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/components/navigation_drawer_tile.dart';
import 'package:jellyflix/l10n/generated/app_localizations.dart';
import 'package:jellyflix/models/auth_state.dart';
import 'package:jellyflix/models/user.dart';
import 'package:jellyflix/providers/api_provider.dart';
import 'package:jellyflix/providers/auth_provider.dart';
import 'package:jellyflix/providers/connectivity_provider.dart';
import 'package:jellyflix/providers/database_provider.dart';
import 'package:jellyflix/providers/download_provider.dart';
import 'package:jellyflix/providers/router_provider.dart';
import 'package:jellyflix/screens/download_screen.dart';
import 'package:jellyflix/screens/home_screen.dart';
import 'package:jellyflix/screens/profile_screen.dart';
import 'package:jellyflix/services/api_service.dart';
import 'package:jellyflix/services/auth_service.dart';
import 'package:jellyflix/services/connectivity_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tentacle/tentacle.dart';

import '../support/memory_database.dart';

class _FakeAuthService implements AuthService {
  bool reachable = true;

  @override
  User? get currentProfile => User(id: 'alice', serverAdress: 'http://server');

  @override
  Future<bool?> checkServerReachable(
          {String? profileId, Duration timeout = const Duration(seconds: 2)}) =>
      // slower than the router's redirect, like a real ping
      Future.delayed(const Duration(milliseconds: 50), () => reachable);

  @override
  Future<bool> checkAuthentication() async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeConnectivity implements ConnectivityService {
  @override
  bool isConnected = true;

  @override
  Future<bool> checkConnectivityOnce() async => isConnected;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyApi implements ApiService {
  @override
  Map<String, String> get headers => {};

  @override
  String getImageUrl(String id, ImageType type) => 'http://server/$id';

  @override
  Future<List<RecommendationDto>> getRecommendations() async => [];

  @override
  dynamic noSuchMethod(Invocation invocation) => Future.value(<BaseItemDto>[]);
}

void main() {
  late _FakeAuthService auth;
  late _FakeConnectivity connectivity;
  late ProviderContainer container;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, {double width = 800}) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    auth = _FakeAuthService();
    connectivity = _FakeConnectivity();
    container = ProviderContainer(overrides: [
      authProvider.overrideWithValue(auth),
      connectivityProvider.overrideWithValue(connectivity),
      apiProvider.overrideWithValue(_EmptyApi()),
      databaseProvider.overrideWith((ref, name) => MemoryDatabase()),
      getDownloadsProvider.overrideWith((ref) async => <String>[]),
    ]);
    addTearDown(container.dispose);
    container.read(authStateProvider.notifier).state = AuthState.loggedIn;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: container.read(routerProvider).router,
      ),
    ));
    await settle(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
  }

  Future<void> loseServer(WidgetTester tester) async {
    auth.reachable = false;
    unawaited(container.read(updateServerReachableProvider.future));
    await settle(tester);
    expect(find.byType(DownloadScreen), findsOneWidget);
  }

  Future<void> tap(WidgetTester tester, IconData icon) async {
    await tester.tap(find.byIcon(icon));
    await settle(tester);
  }

  testWidgets('the rail highlight follows a redirect', (tester) async {
    await open(tester);
    await loseServer(tester);
    expect(
        tester
            .widget<NavigationRail>(find.byType(NavigationRail))
            .selectedIndex,
        2);
  });

  testWidgets('the bottom bar highlight follows a redirect', (tester) async {
    await open(tester, width: 500);
    await loseServer(tester);
    expect(
        tester
            .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
            .currentIndex,
        2);
  });

  testWidgets('the drawer highlight follows a redirect', (tester) async {
    await open(tester, width: 1400);
    await loseServer(tester);
    final selected = tester
        .widgetList<NavigationDrawerTile>(find.byType(NavigationDrawerTile))
        .map((tile) => tile.selected);
    expect(selected, [false, false, true, false, false]);
  });

  testWidgets('one tap goes Home once the server is back', (tester) async {
    await open(tester);
    await loseServer(tester);
    auth.reachable = true;
    await tap(tester, Icons.home_rounded);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(DownloadScreen), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('Home stays closed while still offline', (tester) async {
    await open(tester);
    await loseServer(tester);
    await tap(tester, Icons.home_rounded);
    expect(find.byType(DownloadScreen), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('Downloads and Profile open offline', (tester) async {
    await open(tester);
    await loseServer(tester);
    // the profile page trips a debug-only ink warning
    final report = FlutterError.onError!;
    FlutterError.onError = (details) {
      if (!'${details.exception}'.startsWith('ListTile background')) {
        report(details);
      }
    };
    await tap(tester, Icons.person_rounded);
    expect(find.byType(ProfileScreen), findsOneWidget);
    await tap(tester, Icons.file_download_outlined);
    expect(find.byType(DownloadScreen), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    FlutterError.onError = report;
  });

  testWidgets('one failed connectivity reading keeps Home', (tester) async {
    await open(tester);
    connectivity.isConnected = false;
    container.read(authStateStreamControllerProvider).add(AuthState.loggedIn);
    await settle(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(DownloadScreen), findsNothing);
  });
}
