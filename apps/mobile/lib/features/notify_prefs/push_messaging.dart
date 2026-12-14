// FCM message handling: foreground messages refresh the alerts inbox; tapping a
// notification (app in background, or `getInitialMessage` for a cold start)
// opens the matching existing route via the pure `pushTapRoute` mapper.
//
// Only constructed by `main.dart`, and only after Firebase initialized from the
// native config — a build without Firebase never reaches this file's runtime.
import 'dart:async';

import 'package:factory_finder/features/notify_prefs/push_routes.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

/// Wires Firebase Messaging streams to app callbacks. Best effort: every
/// Firebase call is guarded, so a missing plugin leaves a silent no-op.
class PushMessagingBridge {
  PushMessagingBridge({required this.openRoute, this.onForegroundMessage});

  /// Opens an internal route, e.g. `GoRouter.go`. Only ever called with a
  /// value returned by [pushTapRoute] (allowlisted + guarded).
  final void Function(String route) openRoute;

  /// Called for a foreground message (the user is already in the app, so the
  /// app refreshes the inbox instead of navigating).
  final void Function()? onForegroundMessage;

  final List<StreamSubscription<RemoteMessage>> _subscriptions = [];
  bool _started = false;

  bool get isStarted => _started;

  /// Subscribes to message streams and handles the cold-start tap. Safe to
  /// call once; later calls are ignored.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      final messaging = FirebaseMessaging.instance;
      _subscriptions.add(FirebaseMessaging.onMessage.listen((_) {
        try {
          onForegroundMessage?.call();
        } catch (_) {
          // Foreground refresh must never throw into the stream.
        }
      }));
      _subscriptions.add(FirebaseMessaging.onMessageOpenedApp.listen(_handleTap));
      final initial = await messaging.getInitialMessage();
      if (initial != null) _handleTap(initial);
    } catch (_) {
      // Plugin/config not available on this platform: nothing to listen to.
    }
  }

  void _handleTap(RemoteMessage message) {
    final route = pushTapRoute(message.data);
    if (route == null) return;
    try {
      openRoute(route);
    } catch (_) {
      // A navigation failure (e.g. router disposed during tests) is not fatal.
    }
  }

  Future<void> dispose() async {
    for (final sub in _subscriptions) {
      try {
        await sub.cancel();
      } catch (_) {
        // Ignore: the stream may already be closed.
      }
    }
    _subscriptions.clear();
    _started = false;
  }
}
