import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:jellyflix/models/screen_paths.dart';

bool isPlayerLocation(String location) =>
    location.endsWith('/${ScreenPaths.player}');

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
    return isPlayerLocation(router.routeInformationProvider.value.uri.path) ||
        isPlayerLocation(router.routerDelegate.currentConfiguration.lastOrNull
                ?.matchedLocation ??
            '');
  }

  void _refresh() {
    if (_isPlayerOpen) {
      if (_heldOn != null) return;
      _heldOn = _router().routerDelegate..addListener(_onNavigation);
    } else {
      _release();
      notifyListeners();
    }
  }

  // deferred, as the delegate can notify during a build or inside pop
  void _onNavigation() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (_heldOn != null) _refresh();
      })
      ..ensureVisualUpdate();
  }

  void _release() {
    _heldOn?.removeListener(_onNavigation);
    _heldOn = null;
  }

  @override
  void dispose() {
    _subscription.cancel();
    _release();
    super.dispose();
  }
}
