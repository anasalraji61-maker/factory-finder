// Real, OPT-IN Firebase Cloud Messaging implementation of PushTokenSource.
//
// Enabled by `main.dart` only when `FirebasePushTokenSource.ensureInitialized()`
// reports that a Firebase app could be created from the platform's native
// config (android/app/google-services.json or ios/Runner/GoogleService-Info.plist,
// see docs/FIREBASE_SETUP.md). There is deliberately no generated
// firebase_options.dart and no credential in the repo: a build without that
// config keeps `NoopPushTokenSource` and this class is never constructed.
//
// Every method is defensive: once the app started without Firebase config a
// stale override can never crash the UI (missing plugin / missing config are
// swallowed and degrade to "no permission, no token").
import 'package:factory_finder/features/notify_prefs/push_registration.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

class FirebasePushTokenSource implements PushTokenSource {
  static bool _initialized = false;

  /// True when a Firebase app exists (initialized by this class or elsewhere).
  /// Defensive: probing the plugin before any binding exists must not throw.
  static bool get isAvailable {
    if (_initialized) return true;
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Initializes the default Firebase app from the platform's native config.
  ///
  /// Never throws: a missing/invalid config just returns false, so the caller
  /// keeps `NoopPushTokenSource` and the app starts normally.
  static Future<bool> ensureInitialized({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    try {
      if (Firebase.apps.isNotEmpty) {
        _initialized = true;
        return true;
      }
      await Firebase.initializeApp().timeout(timeout);
      _initialized = true;
    } catch (_) {
      // No google-services.json / GoogleService-Info.plist / web options, or
      // no plugin binding: push stays off. Not an error worth surfacing.
      _initialized = false;
    }
    return _initialized;
  }

  Future<FirebaseMessaging?> _messaging() async {
    if (!isAvailable) return null;
    try {
      return FirebaseMessaging.instance;
    } catch (_) {
      return null;
    }
  }

  /// iOS `AuthorizationStatus` → the app's three-state model. Written with
  /// if/else (not an exhaustive switch) so a future enum value cannot break
  /// compilation. On Android this reflects the POST_NOTIFICATIONS grant
  /// (version 13+) / the app-level notification toggle (older versions).
  static PushPermission _map(NotificationSettings settings) {
    final s = settings.authorizationStatus;
    if (s == AuthorizationStatus.authorized ||
        s == AuthorizationStatus.provisional) {
      return PushPermission.granted;
    }
    if (s == AuthorizationStatus.denied) return PushPermission.denied;
    return PushPermission.unknown;
  }

  @override
  String get platform {
    // dart:io Platform is unavailable on web; defaultTargetPlatform is safe
    // everywhere and matches the two contract platforms.
    return defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';
  }

  @override
  Future<PushPermission> permission() async {
    final fm = await _messaging();
    if (fm == null) return PushPermission.unknown;
    try {
      return _map(await fm.getNotificationSettings());
    } catch (_) {
      return PushPermission.unknown;
    }
  }

  @override
  Future<PushPermission> requestPermission() async {
    final fm = await _messaging();
    if (fm == null) return PushPermission.unknown;
    try {
      return _map(await fm.requestPermission());
    } catch (_) {
      return PushPermission.unknown;
    }
  }

  @override
  Future<String?> token() async {
    final fm = await _messaging();
    if (fm == null) return null;
    try {
      return await fm.getToken();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> deleteToken() async {
    final fm = await _messaging();
    if (fm == null) return;
    try {
      await fm.deleteToken();
    } catch (_) {
      // Best effort: the token is also invalidated server-side on unregister.
    }
  }

  @override
  Stream<String> get onTokenRefresh async* {
    final fm = await _messaging();
    if (fm == null) return;
    yield* fm.onTokenRefresh;
  }
}
