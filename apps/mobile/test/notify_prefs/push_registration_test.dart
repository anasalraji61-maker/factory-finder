import 'dart:async';

import 'package:factory_finder/core/api/api_client.dart';
import 'package:factory_finder/features/notify_prefs/firebase_push_token_source.dart';
import 'package:factory_finder/features/notify_prefs/notify_prefs_models.dart';
import 'package:factory_finder/features/notify_prefs/push_registration.dart';
import 'package:factory_finder/features/notify_prefs/push_routes.dart';
import 'package:factory_finder/features/watchlist/data/watch_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../widgets/test_app.dart';

class _FakeSource implements PushTokenSource {
  _FakeSource({this.perm = PushPermission.unknown, this.grantOnRequest = true});
  PushPermission perm;
  final bool grantOnRequest;
  String? tok = 'tok_1';
  int requests = 0;
  int deleted = 0;
  final StreamController<String> refresh = StreamController<String>.broadcast();

  @override
  String get platform => 'android';
  @override
  Future<PushPermission> permission() async => perm;
  @override
  Future<PushPermission> requestPermission() async {
    requests++;
    perm = grantOnRequest ? PushPermission.granted : PushPermission.denied;
    return perm;
  }

  @override
  Future<String?> token() async => tok;
  @override
  Future<void> deleteToken() async {
    deleted++;
    tok = null;
  }

  @override
  Stream<String> get onTokenRefresh => refresh.stream;
}

class _Repo extends MockDeviceRepository {
  bool failUnregister = false;
  int? unregisterStatus;
  Completer<void>? gate;

  @override
  Future<String> register({
    required String platform,
    required String token,
    required String locale,
  }) async {
    await gate?.future;
    return super.register(platform: platform, token: token, locale: locale);
  }

  @override
  Future<void> unregister(String deviceId) async {
    if (failUnregister) {
      throw ApiException(status: unregisterStatus ?? 500, code: 'x', message: 'x');
    }
    return super.unregister(deviceId);
  }
}

Future<void> _pump() => Future<void>.delayed(Duration.zero);

void main() {
  group('push token lifecycle', () {
    test('login registers; logout unregisters server-side and deletes token', () async {
      final src = _FakeSource();
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      expect(await c.onLogin(), PushPermission.granted);
      expect(src.requests, 1);
      expect(repo.devices.values, ['tok_1']);
      expect(c.isRegistered, isTrue);

      await c.onLogout();
      expect(repo.devices, isEmpty);
      expect(c.isRegistered, isFalse);
      expect(src.deleted, 1);
    });

    test('denied permission registers nothing', () async {
      final src = _FakeSource(grantOnRequest: false);
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      expect(await c.onLogin(), PushPermission.denied);
      expect(repo.devices, isEmpty);
      expect(c.permission, PushPermission.denied);
    });

    test('prompt=false never shows the OS dialog', () async {
      final src = _FakeSource();
      final c = PushRegistrationController(src, _Repo());
      await c.onLogin(prompt: false);
      expect(src.requests, 0);
      expect(c.isRegistered, isFalse);
    });

    test('previously granted permission skips the prompt', () async {
      final src = _FakeSource(perm: PushPermission.granted);
      final c = PushRegistrationController(src, _Repo());
      await c.onLogin();
      expect(src.requests, 0);
      expect(c.isRegistered, isTrue);
    });

    test('token refresh re-registers; same token is not re-sent', () async {
      final src = _FakeSource();
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      await c.onLogin();
      src.refresh.add('tok_1');
      await _pump();
      expect(repo.devices.length, 1);
      src.refresh.add('tok_2');
      await _pump();
      expect(repo.devices.values, ['tok_2']);
    });

    test('logout still deletes local token when the server call fails', () async {
      final src = _FakeSource();
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      await c.onLogin();
      repo.failUnregister = true;
      await c.onLogout();
      expect(src.deleted, 1);
      expect(c.isRegistered, isFalse);
    });

    test('logout after refresh listener cancelled ignores later refreshes', () async {
      final src = _FakeSource();
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      await c.onLogin();
      await c.onLogout();
      src.refresh.add('tok_late');
      await _pump();
      expect(repo.devices, isEmpty);
    });

    test('registration in flight during logout is undone', () async {
      final src = _FakeSource();
      final repo = _Repo()..gate = Completer<void>();
      final c = PushRegistrationController(src, repo);
      final login = c.onLogin();
      await _pump();
      final logout = c.onLogout();
      repo.gate!.complete();
      await login;
      await logout;
      await _pump();
      expect(repo.devices, isEmpty);
      expect(c.isRegistered, isFalse);
    });

    test('404 on unregister counts as already gone', () async {
      final src = _FakeSource();
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      await c.onLogin();
      repo.failUnregister = true;
      repo.unregisterStatus = 404;
      await c.onLogout();
      expect(c.deviceId, isNull);
    });

    test('Noop source never registers', () async {
      final repo = _Repo();
      final c = PushRegistrationController(NoopPushTokenSource(), repo);
      await c.onLogin();
      expect(repo.devices, isEmpty);
    });
  });

  group('alert deep links', () {
    test('isSafeRouteId accepts opaque ids, rejects path tricks', () {
      for (final ok in ['lst_0041', 'alibaba:123', 'a-b.c', '7']) {
        expect(isSafeRouteId(ok), isTrue, reason: ok);
      }
      for (final bad in [
        '', '..', '../admin', 'a/b', 'a?x=1', 'a#f', ' a', 'a b', '/x',
        'https://evil.test', '%2e%2e', 'a..b', '.hidden',
      ]) {
        expect(isSafeRouteId(bad), isFalse, reason: bad);
      }
      expect(isSafeRouteId(null), isFalse);
    });

    test('PriceAlert.listingRoute is validated and internal', () {
      PriceAlert a(Object? ids) => PriceAlert.fromJson({
            'id': 'a',
            'payload': {'listing_ids': ids},
          });
      expect(a(['lst_1']).listingRoute, '/listing/lst_1');
      expect(a([42]).listingRoute, '/listing/42');
      expect(a(['../../settings']).listingRoute, isNull);
      expect(a(['x/y']).listingRoute, isNull);
      expect(a([null]).listingRoute, isNull);
      expect(a([{'a': 1}]).listingRoute, isNull);
      expect(a([]).listingRoute, isNull);
      expect(a('nope').listingRoute, isNull);
    });

    test('unsafe shipment id gives no tracking route', () {
      final a = PriceAlert.fromJson({
        'id': 'a',
        'rule': 'shipment_status',
        'payload': {
          'shipment': {'shipment_id': '../x'}
        },
      });
      expect(a.trackingRoute, isNull);
    });
  });

  group('prefs model', () {
    test('quiet hours round trip and clear', () {
      final p = NotifyPrefs.fromJson({
        'quiet_hours': {'start': '22:00', 'end': '07:00'},
        'timezone': 'Asia/Dubai',
      });
      expect(p.toUpdateJson()['quiet_hours'], {'start': '22:00', 'end': '07:00'});
      final cleared = p.copyWith(clearQuiet: true).toUpdateJson();
      expect(cleared.containsKey('quiet_hours'), isFalse);
      expect(cleared['clear_quiet_hours'], isTrue);
      expect(cleared['timezone'], 'Asia/Dubai');
    });

    test('half-set or malformed quiet hours are dropped', () {
      expect(NotifyPrefs.fromJson({'quiet_hours': {'start': '25:00', 'end': '07:00'}}).hasQuietHours, isFalse);
      expect(NotifyPrefs.fromJson({'quiet_hours': {'start': '22:00'}}).hasQuietHours, isFalse);
    });

    test('per-rule toggle only touches its rule/channel', () {
      final p = const NotifyPrefs().withChannel('price_drop', 'push', true);
      expect(p.isOn('price_drop', 'push'), isTrue);
      expect(p.isOn('below_target', 'push'), isFalse);
      expect(p.withChannel('price_drop', 'push', false).isOn('price_drop', 'push'), isFalse);
    });
  });

  group('prefs screen', () {
    setUpWidgetTests();

    testWidgets('shows quiet-hours summary with timezone', (tester) async {
      await pumpApp(tester, location: '/notification-prefs', logicalSize: const Size(540, 3200));
      await settle(tester, frames: 8);
      expect(find.byKey(const Key('np_quiet_summary')), findsOneWidget);
      expect(find.textContaining('Asia/Baghdad'), findsWidgets);
    });

    testWidgets('denied push permission shows the banner', (tester) async {
      await pumpApp(
        tester,
        location: '/notification-prefs',
        logicalSize: const Size(540, 3200),
        overrides: [pushPermissionProvider.overrideWith((ref) => PushPermission.denied)],
      );
      await settle(tester, frames: 8);
      expect(find.byKey(const Key('np_push_denied')), findsOneWidget);
    });

    testWidgets('no banner when permission is unknown', (tester) async {
      await pumpApp(tester, location: '/notification-prefs', logicalSize: const Size(540, 3200));
      await settle(tester, frames: 8);
      expect(find.byKey(const Key('np_push_denied')), findsNothing);
    });

    testWidgets('enable push prompts only after the user taps, then shows granted',
        (tester) async {
      final src = _FakeSource(perm: PushPermission.unknown);
      final repo = MockDeviceRepository();
      final controller = PushRegistrationController(src, repo);
      await pumpApp(
        tester,
        location: '/notification-prefs',
        logicalSize: const Size(540, 3200),
        overrides: [pushRegistrationProvider.overrideWithValue(controller)],
      );
      await settle(tester, frames: 10);
      // Startup never asks for the OS permission.
      expect(src.requests, 0);
      expect(find.byKey(const Key('np_enable_push')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('np_enable_push')));
      await tester.tap(find.byKey(const Key('np_enable_push')));
      await settle(tester, frames: 10);

      expect(src.requests, 1);
      expect(repo.devices, isNotEmpty);
      expect(find.byKey(const Key('np_push_enabled')), findsOneWidget);
      await disposeApp(tester);
    });

    testWidgets('denied banner offers a re-prompt and stays when still denied',
        (tester) async {
      final src = _FakeSource(perm: PushPermission.denied, grantOnRequest: false);
      final controller = PushRegistrationController(src, MockDeviceRepository());
      await pumpApp(
        tester,
        location: '/notification-prefs',
        logicalSize: const Size(540, 3200),
        overrides: [
          pushRegistrationProvider.overrideWithValue(controller),
          pushPermissionProvider.overrideWith((ref) => PushPermission.denied),
        ],
      );
      await settle(tester, frames: 10);
      expect(find.byKey(const Key('np_push_denied')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('np_enable_push')));
      await tester.tap(find.byKey(const Key('np_enable_push')));
      await settle(tester, frames: 10);

      expect(src.requests, 1);
      expect(find.byKey(const Key('np_push_denied')), findsOneWidget);
      await disposeApp(tester);
    });
  });

  group('enable push (user-triggered)', () {
    test('grant after an explicit request registers the device', () async {
      final src = _FakeSource(perm: PushPermission.denied);
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      expect(await c.enablePush(), PushPermission.granted);
      expect(src.requests, 1);
      expect(repo.devices.values, ['tok_1']);
      expect(c.isRegistered, isTrue);
    });

    test('a still-denied permission registers nothing', () async {
      final src = _FakeSource(perm: PushPermission.unknown, grantOnRequest: false);
      final repo = _Repo();
      final c = PushRegistrationController(src, repo);
      expect(await c.enablePush(), PushPermission.denied);
      expect(src.requests, 1);
      expect(repo.devices, isEmpty);
      expect(c.permission, PushPermission.denied);
    });

    test('an existing grant does not re-show the OS dialog', () async {
      final src = _FakeSource(perm: PushPermission.granted);
      final c = PushRegistrationController(src, _Repo());
      expect(await c.enablePush(), PushPermission.granted);
      expect(src.requests, 0);
      expect(c.isRegistered, isTrue);
    });

    test('onLogin (startup path) never re-prompts after a denial', () async {
      final src = _FakeSource(perm: PushPermission.denied);
      final c = PushRegistrationController(src, _Repo());
      expect(await c.onLogin(prompt: true), PushPermission.denied);
      expect(src.requests, 0);
    });
  });

  group('push tap routing (pure mapper)', () {
    test('safe route helpers build only internal one-segment routes', () {
      expect(pushChatRoute('conv_1'), '/chat/conv_1');
      expect(pushChatRoute('../settings'), isNull);
      expect(pushChatRoute('a/b'), isNull);
      expect(pushChatRoute(''), isNull);
      expect(pushChatRoute(null), isNull);

      expect(pushTrackingRoute('shp_1'), '/logistics/tracking/shp_1');
      expect(pushTrackingRoute('x/../admin'), isNull);
      expect(pushTrackingRoute('https://evil.test'), isNull);
      expect(pushTrackingRoute(null), isNull);

      expect(safePushRoute('/alerts'), '/alerts');
      expect(safePushRoute(' /alerts '), '/alerts');
      expect(safePushRoute('/chat/conv_1'), '/chat/conv_1');
      expect(safePushRoute('/logistics/tracking/shp_1'), '/logistics/tracking/shp_1');
      for (final bad in <String>[
        '/admin',
        '/alerts?x=1',
        '/chat',
        '/chat/a/b',
        '/logistics/tracking/..',
        'https://evil.test/x',
        'javascript:alert(1)',
        '',
      ]) {
        expect(safePushRoute(bad), isNull, reason: bad);
      }
      expect(safePushRoute(null), isNull);
    });

    test('alert pushes route to the inbox', () {
      // Shape sent today by services/notifications (adapters/push.py).
      expect(
        pushTapRoute({'type': 'alerts', 'count': '1', 'alert_id': 'alt_1'}),
        '/alerts',
      );
      expect(pushTapRoute({'alert_id': 'alt_1'}), '/alerts');
      expect(pushTapRoute({'type': 'price_alert'}), '/alerts');
    });

    test('chat pushes route to /chat/:id', () {
      expect(
        pushTapRoute({'type': 'message', 'conversation_id': 'conv_1'}),
        '/chat/conv_1',
      );
      expect(pushTapRoute({'chat_id': 'conv_2'}), '/chat/conv_2');
      expect(pushTapRoute({'type': 'chat', 'id': 'conv_3'}), '/chat/conv_3');
    });

    test('shipment pushes route to /logistics/tracking/:id', () {
      expect(
        pushTapRoute({'type': 'shipment_status', 'shipment_id': 'shp_1'}),
        '/logistics/tracking/shp_1',
      );
      expect(
        pushTapRoute({'type': 'shipment_delayed', 'reference': 'ABCU1234567'}),
        '/logistics/tracking/ABCU1234567',
      );
      // Defensive nested payload (future server shape).
      expect(
        pushTapRoute({
          'payload': {'shipment_id': 'shp_2'},
        }),
        '/logistics/tracking/shp_2',
      );
    });

    test('an explicit route wins only when it is an existing safe route', () {
      expect(pushTapRoute({'route': '/alerts'}), '/alerts');
      expect(pushTapRoute({'route': '/chat/conv_9'}), '/chat/conv_9');
      expect(
        pushTapRoute({'route': '/logistics/tracking/shp_9'}),
        '/logistics/tracking/shp_9',
      );
      for (final bad in <String>[
        '/admin',
        'https://evil.test/x',
        '/chat/a/b',
        '/alerts?x=1',
        '/logistics/tracking/..',
      ]) {
        expect(pushTapRoute({'route': bad}), isNull, reason: bad);
      }
    });

    test('unsafe ids never build a route', () {
      expect(
        pushTapRoute({'type': 'message', 'conversation_id': '../settings'}),
        isNull,
      );
      expect(pushTapRoute({'conversation_id': 'a/b'}), isNull);
      expect(pushTapRoute({'shipment_id': 'x/../admin'}), isNull);
      expect(pushTapRoute({'shipment_id': '/etc'}), isNull);
    });

    test('empty or unknown payloads stay on the current screen', () {
      expect(pushTapRoute(null), isNull);
      expect(pushTapRoute(const {}), isNull);
      expect(pushTapRoute({'type': 'unrelated', 'foo': 'bar'}), isNull);
    });
  });

  group('Firebase source without config', () {
    test('ensureInitialized falls back to false and never throws', () async {
      final ok = await FirebasePushTokenSource.ensureInitialized(
        timeout: const Duration(milliseconds: 200),
      );
      expect(ok, isFalse);
      expect(FirebasePushTokenSource.isAvailable, isFalse);
    });

    test('a source without Firebase degrades to no permission / no token', () async {
      final src = FirebasePushTokenSource();
      expect(src.platform, anyOf('android', 'ios'));
      expect(await src.permission(), PushPermission.unknown);
      expect(await src.requestPermission(), PushPermission.unknown);
      expect(await src.token(), isNull);
      await src.deleteToken();
      expect(await src.onTokenRefresh.isEmpty, isTrue);
    });
  });
}

