import 'dart:async';

import 'package:factory_finder/app.dart';
import 'package:factory_finder/core/auth_bootstrap.dart';
import 'package:factory_finder/core/router/app_router.dart';
import 'package:factory_finder/core/router/auth_gate.dart';
import 'package:factory_finder/core/storage/key_value_store.dart';
import 'package:factory_finder/core/storage/persistence.dart';
import 'package:factory_finder/features/notify_prefs/firebase_push_token_source.dart';
import 'package:factory_finder/features/notify_prefs/push_messaging.dart';
import 'package:factory_finder/features/notify_prefs/push_registration.dart';
import 'package:factory_finder/features/onboarding/intro_state.dart';
import 'package:factory_finder/features/watchlist/data/watch_repository.dart'
    show alertsProvider, unreadAlertsProvider;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerFeatureStrings();

  // Push is OPT-IN: Firebase initializes only when the build carries the native
  // config (android google-services.json / iOS GoogleService-Info.plist, see
  // docs/FIREBASE_SETUP.md). Without it `ensureInitialized` resolves false and
  // the app keeps NoopPushTokenSource — startup never fails and nothing is
  // ever prompted here (the OS dialog is user-triggered from notification prefs).
  // Started concurrently with local storage so it adds no serial startup cost.
  final pushInit = FirebasePushTokenSource.ensureInitialized();

  KeyValueStore prefs;
  KeyValueStore secure;
  try {
    prefs = await SharedPrefsStore.open();
    secure = SecureTokenStore();
  } catch (_) {
    prefs = MemoryStore();
    secure = MemoryStore();
  }
  final settings = await PersistedSettings.load(prefs);
  // Installs that finished the older first-run flow never see the intro.
  final introDone = settings.onboardingDone || await loadIntroDone(prefs);
  final pushReady = await pushInit;

  final container = ProviderContainer(overrides: [
    keyValueStoreProvider.overrideWithValue(prefs),
    secureStoreProvider.overrideWithValue(secure),
    ...settings.overrides(),
    introDoneProvider.overrideWith((ref) => introDone),
    // Only swap the default no-op source when Firebase really is available.
    if (pushReady)
      pushTokenSourceProvider.overrideWithValue(FirebasePushTokenSource()),
  ]);
  final router = createAppRouter(
    showOnboarding: !settings.onboardingDone,
    auth: AuthGate.fromContainer(container),
  );

  runApp(UncontrolledProviderScope(
    container: container,
    child: FactoryFinderApp(router: router),
  ));
  restoreSessionOnStart(container);

  if (pushReady) {
    // Tap routing (background tap + cold-start getInitialMessage) and inbox
    // refresh on foreground messages. Fire-and-forget: never delays startup.
    unawaited(
      PushMessagingBridge(
        openRoute: router.go,
        onForegroundMessage: () {
          // The bell badge / inbox read state changed server-side; refresh.
          container.invalidate(alertsProvider);
          container.invalidate(unreadAlertsProvider);
        },
      ).start(),
    );
  }
}
