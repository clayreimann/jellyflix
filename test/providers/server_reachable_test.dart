import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:jellyflix/models/auth_state.dart';
import 'package:jellyflix/providers/auth_provider.dart';
import 'package:jellyflix/services/auth_service.dart';

class _FakeAuthService implements AuthService {
  final answers = <bool>[];
  final timeouts = <Duration>[];

  @override
  Future<bool?> checkServerReachable(
      {String? profileId,
      Duration timeout = const Duration(seconds: 2)}) async {
    timeouts.add(timeout);
    return answers.removeAt(0);
  }

  @override
  Future<bool> checkAuthentication() async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeAuthService auth;
  late ProviderContainer container;
  late List<AuthState> emitted;

  Future<void> check(AuthState? from, List<bool> answers) async {
    container.read(authStateProvider.notifier).state = from;
    auth.answers.addAll(answers);
    await container.read(updateServerReachableProvider.future);
    await pumpEventQueue();
  }

  setUp(() {
    auth = _FakeAuthService();
    container =
        ProviderContainer(overrides: [authProvider.overrideWithValue(auth)]);
    addTearDown(container.dispose);
    emitted = [];
    container.read(authStateStreamControllerProvider).stream.listen(emitted.add);
  });

  test('a single failed ping keeps a signed-in session', () async {
    await check(AuthState.loggedIn, [false, true]);
    expect(container.read(authStateProvider), AuthState.loggedIn);
    expect(emitted, isEmpty);
  });

  test('two failed pings go offline', () async {
    await check(AuthState.loggedIn, [false, false]);
    expect(container.read(authStateProvider), AuthState.offline);
    expect(emitted, [AuthState.offline]);
  });

  test('at launch one failed ping is enough', () async {
    await check(null, [false]);
    expect(container.read(authStateProvider), AuthState.offline);
    expect(auth.timeouts, [const Duration(seconds: 2)]);
  });

  test('the second ping waits longer', () async {
    await check(AuthState.loggedIn, [false, true]);
    expect(auth.timeouts,
        [const Duration(seconds: 2), const Duration(seconds: 5)]);
  });
}
