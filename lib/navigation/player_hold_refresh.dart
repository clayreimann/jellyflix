import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:jellyflix/models/screen_paths.dart';

bool isPlayerLocation(String location) =>
    location.endsWith('/${ScreenPaths.player}');

/// Mounted player screens, which outlast the location during the pop transition.
final openPlayers = ValueNotifier<int>(0);

/// Router refreshes from a stream, held while a player is open or opening.
class PlayerHoldRefresh extends ChangeNotifier {
  PlayerHoldRefresh(Stream<Object?> events, this._router) {
    _subscription = events.listen((_) => _refresh());
  }

  // lazy, as the router takes this in its constructor
  final GoRouter Function() _router;
  late final StreamSubscription<Object?> _subscription;
  Listenable? _heldOn;

  // the provider knows of a push at once, the delegate after it is reported
  bool get _isPlayerOpen {
    final router = _router();
    return openPlayers.value > 0 ||
        isPlayerLocation(router.routeInformationProvider.value.uri.path) ||
        isPlayerLocation(
          router
                  .routerDelegate
                  .currentConfiguration
                  .lastOrNull
                  ?.matchedLocation ??
              '',
        );
  }

  /// Whether a redirect must wait for a mounted player, refreshing once it is gone.
  // popping re-runs the redirect, and leaving the branch would freeze the transition
  bool holdRedirect() {
    if (openPlayers.value == 0) return false;
    _hold();
    return true;
  }

  void _hold() {
    if (_heldOn != null) return;
    _heldOn = Listenable.merge([_router().routerDelegate, openPlayers])
      ..addListener(_onChange);
  }

  void _refresh() {
    if (_isPlayerOpen) {
      _hold();
    } else {
      _release();
      notifyListeners();
    }
  }

  // deferred, as these can notify during a build, inside pop or in dispose
  void _onChange() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (_heldOn != null) _refresh();
      })
      ..ensureVisualUpdate();
  }

  void _release() {
    _heldOn?.removeListener(_onChange);
    _heldOn = null;
  }

  @override
  void dispose() {
    _subscription.cancel();
    _release();
    super.dispose();
  }
}
