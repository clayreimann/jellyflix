import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jellyflix/navigation/player_hold_refresh.dart';

class Extra {}

class Player extends StatefulWidget {
  const Player(this.extra, {super.key});

  final Extra extra;

  @override
  State<Player> createState() => PlayerState();
}

class PlayerState extends State<Player> {
  @override
  void initState() {
    super.initState();
    openPlayers.value++;
  }

  @override
  void dispose() {
    openPlayers.value--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  late StreamController<void> events;
  late PlayerHoldRefresh refresh;
  late GoRouter router;
  late int refreshes;
  late bool online;

  Future<void> start(WidgetTester tester) async {
    events = StreamController<void>.broadcast();
    refresh = PlayerHoldRefresh(events.stream, () => router);
    refreshes = 0;
    online = true;
    router = GoRouter(
      initialLocation: '/home',
      refreshListenable: refresh,
      redirect: (context, state) async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final path = state.matchedLocation;
        return online || isPlayerLocation(path) || refresh.holdRedirect()
            ? null
            : '/downloads';
      },
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (context, state, shell) => shell,
          branches: [
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/home',
                  builder: (context, state) => const SizedBox(),
                  routes: [
                    GoRoute(
                      path: 'player',
                      pageBuilder: (context, state) => CustomTransitionPage(
                        key: state.pageKey,
                        child: Player(state.extra as Extra),
                        transitionsBuilder: (context, animation, _, child) =>
                            FadeTransition(opacity: animation, child: child),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/downloads',
                  builder: (context, state) => const SizedBox(),
                ),
              ],
            ),
          ],
        ),
      ],
    );
    addTearDown(() {
      router.dispose();
      refresh.dispose();
      events.close();
    });
    await tester.pumpWidget(
      WidgetsApp.router(color: const Color(0xFF000000), routerConfig: router),
    );
    await tester.pumpAndSettle();
    refresh.addListener(() => refreshes++);
  }

  Future<void> event(WidgetTester tester) async {
    events.add(null);
    await tester.idle();
  }

  testWidgets('refreshes at once without a player', (tester) async {
    await start(tester);
    await event(tester);
    await tester.pumpAndSettle();
    expect(refreshes, 1);
  });

  testWidgets('holds refreshes until the player is closed', (tester) async {
    await start(tester);
    final extra = Extra();
    router.push('/home/player', extra: extra);
    await event(tester);
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final state = tester.state<PlayerState>(find.byType(Player));

    await event(tester);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.state<PlayerState>(find.byType(Player)), same(state));
    expect(state.widget.extra, same(extra));
    expect(refreshes, 0);

    router.pop();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byType(Player), findsNothing);
    expect(refreshes, 1);
  });

  testWidgets('a refresh right after the push keeps the page', (tester) async {
    await start(tester);
    final extra = Extra();
    router.push('/home/player', extra: extra);
    await tester.pump(const Duration(milliseconds: 20));
    final player = find.byType(Player, skipOffstage: false);
    final state = tester.state<PlayerState>(player);
    await event(tester);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.state<PlayerState>(find.byType(Player)), same(state));
    expect(state.widget.extra, same(extra));
    expect(refreshes, 0);
  });

  for (final notified in [true, false]) {
    testWidgets('closing the player offline disposes it, event: $notified', (
      tester,
    ) async {
      await start(tester);
      router.push('/home/player', extra: Extra());
      await tester.pumpAndSettle();
      final state = tester.state<PlayerState>(find.byType(Player));

      online = false;
      if (notified) await event(tester);
      await tester.pumpAndSettle();
      router.pop();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpAndSettle();

      expect(state.mounted, isFalse);
      expect(openPlayers.value, 0);
      expect(refreshes, 1);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/downloads');
    });
  }
}
