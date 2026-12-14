import 'package:factory_finder/core/api/api_client.dart';
import 'package:factory_finder/core/api/auth.dart';
import 'package:factory_finder/core/models/models.dart';
import 'package:factory_finder/features/deals/deals_models.dart';
import 'package:factory_finder/features/deals/deals_repository.dart';
import 'package:factory_finder/features/deals/screens/deal_detail_screen.dart';
import 'package:factory_finder/features/deals/widgets/deal_shipment_card.dart';
import 'package:factory_finder/features/requests/data/rfq_models.dart';
import 'package:factory_finder/features/tracking/data/tracking_models.dart';
import 'package:factory_finder/features/tracking/data/tracking_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../widgets/test_app.dart';

class _FixedAuth extends AuthController {
  _FixedAuth(Ref ref, Me me) : super(ref) {
    state = me;
  }
}

/// Scriptable tracking repo: shipments filtered by deal, refresh advances once.
class _FakeTracking extends MockTrackingRepository {
  _FakeTracking(this.byDeal);

  Map<String, Shipment> byDeal;
  final List<String> refreshed = <String>[];

  @override
  Future<List<Shipment>> shipments({String? dealId}) async {
    if (dealId == null) return byDeal.values.toList();
    final s = byDeal[dealId];
    return s == null ? const <Shipment>[] : <Shipment>[s];
  }

  @override
  Future<Shipment> refresh(String id) async {
    refreshed.add(id);
    final updated = _shipment(status: ShipmentStatus.delivered, eta: null);
    byDeal = {for (final e in byDeal.entries) e.key: updated};
    return updated;
  }
}

Shipment _shipment({
  String dealId = 'deal_1',
  ShipmentStatus status = ShipmentStatus.inTransit,
  String? eta = '2026-11-20T10:00:00Z',
}) =>
    Shipment.fromJson({
      'id': 'shp_deal',
      'reference': 'CSQU3054383',
      'reference_type': 'container',
      'status': status.wire,
      'eta': eta,
      'deal_id': dealId,
      'events': [
        {
          'status': 'in_transit',
          'description': 'Vessel under way',
          'location': {'name': 'South China Sea'},
          'timestamp': '2026-10-11T03:51:38Z',
        },
        {
          'status': 'departed',
          'description': 'Vessel departed',
          'timestamp': '2026-10-09T02:46:23Z',
        },
      ],
    });

Deal _deal({String? buyerId = 'usr_buyer', String? supplierUserId = 'usr_sup'}) => Deal(
      id: 'deal_1',
      requestId: 'req_1',
      offerId: 'off_1',
      subtotal: const Money(amount: '1000.00', currency: 'USD'),
      commission: const Money(amount: '30.00', currency: 'USD'),
      status: kDealInFulfilment,
      createdAt: DateTime.utc(2026, 10, 14),
      buyerId: buyerId,
      supplierUserId: supplierUserId,
    );

Future<void> _pumpCard(
  WidgetTester tester,
  TrackingRepository repo, {
  String dealId = 'deal_1',
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final router = GoRouter(routes: [
    GoRoute(
      path: '/',
      builder: (_, __) => Scaffold(
        body: SingleChildScrollView(child: DealShipmentCard(dealId: dealId)),
      ),
    ),
    GoRoute(
      path: '/logistics/tracking/:id',
      builder: (_, s) => Scaffold(body: Text('detail:${s.pathParameters['id']}')),
    ),
  ]);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [trackingRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await settle(tester, frames: 4);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  setUpWidgetTests();

  group('DealShipmentCard', () {
    testWidgets('shows normalized status, latest event, ETA and opens tracking on tap',
        (tester) async {
      final repo = _FakeTracking({'deal_1': _shipment()});
      await _pumpCard(tester, repo);
      expect(find.byKey(const Key('deal_shipment_card')), findsOneWidget);
      expect(find.text('Shipment status'), findsOneWidget);
      expect(find.text('In transit'), findsOneWidget); // normalized status chip
      expect(find.text('Vessel under way'), findsOneWidget); // latest event
      expect(find.textContaining('2026/11/20'), findsOneWidget); // ETA
      await tester.tap(find.byKey(const Key('deal_shipment_card')));
      await settle(tester, frames: 4);
      expect(find.text('detail:shp_deal'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('inline refresh pulls the new status', (tester) async {
      final repo = _FakeTracking({'deal_1': _shipment()});
      await _pumpCard(tester, repo);
      expect(find.text('In transit'), findsOneWidget);
      await tester.tap(find.byKey(const Key('deal_shipment_refresh')));
      await settle(tester, frames: 5);
      expect(repo.refreshed, ['shp_deal']);
      expect(find.text('Delivered'), findsOneWidget);
      expect(find.textContaining('2026/11/20'), findsNothing);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('renders nothing without a linked shipment', (tester) async {
      await _pumpCard(tester, _FakeTracking({'deal_other': _shipment(dealId: 'deal_other')}));
      expect(find.byKey(const Key('deal_shipment_card')), findsNothing);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });

    testWidgets('supplier sees the shipment card and the track button on the deal', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final deals = MockDealsRepository();
      final deal = _deal();
      deals.track(deal);
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, __) => const DealDetailScreen(dealId: 'deal_1')),
        GoRoute(
          path: '/logistics/tracking/:id',
          builder: (_, s) => Scaffold(body: Text('detail:${s.pathParameters['id']}')),
        ),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dealsRepositoryProvider.overrideWithValue(deals),
            trackingRepositoryProvider.overrideWithValue(_FakeTracking({'deal_1': _shipment()})),
            // pin the caller to the supplier side of the deal (live mode disables the mock demo role)
            apiClientProvider.overrideWithValue(ApiClient(baseUrl: 'http://fake', isMock: false)),
            authProvider.overrideWith((ref) => _FixedAuth(ref, const Me(id: 'usr_sup', name: 'Supplier'))),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await settle(tester, frames: 6);
      expect(find.byKey(const Key('deal_shipment_card')), findsOneWidget);
      expect(find.byKey(const Key('deal_track_shipment')), findsOneWidget);
      expect(find.text('In transit'), findsOneWidget);
      await _unmount(tester);
    });
  });
}
