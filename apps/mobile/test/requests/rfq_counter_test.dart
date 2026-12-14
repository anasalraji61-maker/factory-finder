import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:factory_finder/core/api/api_client.dart';
import 'package:factory_finder/core/models/models.dart';
import 'package:factory_finder/features/requests/data/mock_rfq.dart';
import 'package:factory_finder/features/requests/data/rfq_models.dart';
import 'package:factory_finder/features/requests/data/rfq_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../widgets/test_app.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.body);

  final Object body;
  final List<RequestOptions> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    return ResponseBody.fromString(jsonEncode(body), 200, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    });
  }

  @override
  void close({bool force = false}) {}
}

ApiClient _live(_Adapter a) {
  final dio = Dio(BaseOptions(baseUrl: 'http://fake'))..httpClientAdapter = a;
  return ApiClient(baseUrl: 'http://fake', isMock: false, dio: dio);
}

RfqRepository _mockRepo([MockRfqBackend? b]) => RfqRepository(
      ApiClient(baseUrl: 'http://fake', isMock: true),
      b ?? MockRfqBackend(),
    );

const Map<String, dynamic> _offerJson = {
  'id': 'off_9',
  'request_id': 'req_5',
  'supplier_user_id': 'u1',
  'supplier_ref': 'sup_1',
  'supplier_name': 'Acme',
  'price': {'amount': '7.5', 'currency': 'USD'},
  'status': 'active',
  'created_at': '2026-10-15T00:00:00Z',
  'updated_at': '2026-10-15T00:00:00Z',
};

const Map<String, dynamic> _counterJson = {
  'id': 'off_counter',
  'request_id': 'req_5',
  'supplier_user_id': 'u1',
  'supplier_ref': 'sup_1',
  'supplier_name': 'Acme',
  'price': {'amount': '11', 'currency': 'USD'},
  'status': 'active',
  'parent_offer_id': 'off_9',
  'created_at': '2026-10-15T00:00:00Z',
  'updated_at': '2026-10-15T00:00:00Z',
};

OfferDraft _counterDraft(Offer parent, {String amount = '11'}) =>
    OfferDraft.counter(
      parent,
      price: Money(amount: amount, currency: 'USD'),
      moq: 200,
      leadTimeDays: 20,
      note: 'meet at $amount',
    );

/// An offer the mock user submitted as a supplier on someone else's request.
Offer _seedSellerOffer(MockRfqBackend b) => b.submitOffer(
      'req_005',
      const OfferDraft(price: Money(amount: '5', currency: 'USD'), supplierName: 'My Co'),
    );

void main() {
  group('counter offer model', () {
    test('Offer carries parent_offer_id through JSON', () {
      final counter = Offer.fromJson(_counterJson);
      expect(counter.isCounter, isTrue);
      expect(counter.parentOfferId, 'off_9');
      final json = jsonDecode(jsonEncode(counter.toJson())) as Map<String, dynamic>;
      expect(json['parent_offer_id'], 'off_9');
      expect(Offer.fromJson(json).toJson(), counter.toJson());

      final plain = Offer.fromJson(_offerJson);
      expect(plain.isCounter, isFalse);
      expect(plain.parentOfferId, isNull);
      expect(plain.toJson().containsKey('parent_offer_id'), isFalse);
    });

    test('OfferDraft.counter builds the CounterOfferCreate body', () {
      final parent = Offer.fromJson(_offerJson);
      final draft = _counterDraft(parent);
      expect(draft.supplierName, parent.supplierName);
      expect(draft.parentOfferId, parent.id);
      // CounterOfferCreate: price + optional terms; no supplier identity, no parent id.
      expect(draft.toCounterJson(), {
        'price': {'amount': '11', 'currency': 'USD'},
        'moq': 200,
        'lead_time_days': 20,
        'notes': 'meet at 11',
      });
      // The plain OfferCreate body still carries the supplier name.
      expect(draft.toJson()['supplier_name'], parent.supplierName);
      expect(draft.toJson().containsKey('parent_offer_id'), isFalse);
    });
  });

  group('mock backend counter offers', () {
    test('counter creates an active linked offer and declines the parent', () {
      final b = MockRfqBackend();
      final parent = b.findOffer('off_001')!;
      final counter = b.counterOffer('off_001', _counterDraft(parent, amount: '40'));
      expect(counter.isCounter, isTrue);
      expect(counter.parentOfferId, 'off_001');
      expect(counter.requestId, 'req_001');
      expect(counter.supplierId, parent.supplierId);
      expect(counter.supplierName, parent.supplierName);
      expect(counter.unitPrice.amount, '40');
      expect(counter.status, OfferStatus.active);

      expect(b.findOffer('off_001')!.status, OfferStatus.rejected);
      final counters = b.offers['req_001']!.where((o) => o.parentOfferId == 'off_001');
      expect(counters.map((o) => o.id), [counter.id]);
      expect(b.requests.firstWhere((r) => r.id == 'req_001').offerCount, 4);

      // The supplier sees the counter among their own offers.
      final sellerSees = b.myOffers('req_001', userId: parent.supplierId!);
      expect(sellerSees.map((o) => o.id), contains(counter.id));
    });

    test('409 on a non-active offer and on countering a counter', () {
      final b = MockRfqBackend();
      final parent = b.findOffer('off_001')!;
      final counter = b.counterOffer('off_001', _counterDraft(parent));
      expect(
        () => b.counterOffer('off_001', _counterDraft(parent)),
        throwsA(isA<ApiException>()
            .having((e) => e.status, 'status', 409)
            .having((e) => e.code, 'code', 'invalid_offer_transition')),
      );
      expect(
        () => b.counterOffer(counter.id, _counterDraft(parent)),
        throwsA(isA<ApiException>()
            .having((e) => e.status, 'status', 409)
            .having((e) => e.code, 'code', 'counter_not_supported')),
      );
    });

    test('403 for a caller who is not the buyer, 404 for an unknown offer', () {
      final b = MockRfqBackend();
      final parent = b.findOffer('off_001')!;
      expect(
        () => b.counterOffer('off_001', _counterDraft(parent), userId: 'usr_stranger'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 403)),
      );
      expect(
        () => b.counterOffer('off_missing', _counterDraft(parent)),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 404)),
      );
    });

    test('rejectOffer declines an active offer and rejects a replay', () {
      final b = MockRfqBackend();
      expect(b.rejectOffer('off_002').status, OfferStatus.rejected);
      expect(
        () => b.rejectOffer('off_002'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 409)),
      );
      expect(
        () => b.rejectOffer('off_missing'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 404)),
      );
    });
  });

  group('live repository', () {
    test('counterOffer POSTs the CounterOfferCreate body', () async {
      final a = _Adapter(_counterJson);
      final parent = Offer.fromJson(_offerJson);
      final created = await RfqRepository(_live(a)).counterOffer(parent, _counterDraft(parent));
      expect(created.id, 'off_counter');
      expect(created.isCounter, isTrue);
      expect(created.parentOfferId, 'off_9');
      expect(a.calls.single.method, 'POST');
      expect(a.calls.single.path, '/v1/offers/off_9/counter');
      final body = a.calls.single.data as Map;
      expect(body, {
        'price': {'amount': '11', 'currency': 'USD'},
        'moq': 200,
        'lead_time_days': 20,
        'notes': 'meet at 11',
      });
      expect(body.containsKey('supplier_name'), isFalse);
      expect(body.containsKey('parent_offer_id'), isFalse);
    });

    test('rejectOffer POSTs to /v1/offers/{id}/reject', () async {
      final a = _Adapter({..._offerJson, 'status': 'rejected'});
      final rejected = await RfqRepository(_live(a)).rejectOffer(Offer.fromJson(_offerJson));
      expect(rejected.status, OfferStatus.rejected);
      expect(a.calls.single.method, 'POST');
      expect(a.calls.single.path, '/v1/offers/off_9/reject');
    });
  });

  group('counter offer screens', () {
    testWidgets('buyer counters a received seller offer', (tester) async {
      final b = MockRfqBackend();
      await pumpApp(
        tester,
        logicalSize: const Size(540, 2600),
        location: '/requests/req_001',
        overrides: [rfqRepositoryProvider.overrideWithValue(_mockRepo(b))],
      );
      await settle(tester, frames: 12);

      final button = find.byKey(const ValueKey<String>('offer-counter-off_001'));
      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);

      final price = find.byKey(const ValueKey<String>('counter-price'));
      expect(price, findsOneWidget);
      await tester.enterText(price, '40');
      await tester.enterText(find.byKey(const ValueKey<String>('counter-moq')), '150');
      final send = find.byKey(const ValueKey<String>('counter-send'));
      await tester.ensureVisible(send);
      await tester.tap(send);
      await settle(tester, frames: 16);

      final created = b.offers['req_001']!.where((o) => o.isCounter).toList();
      expect(created.length, 1);
      expect(created.single.parentOfferId, 'off_001');
      expect(created.single.unitPrice.amount, '40');
      expect(created.single.moq, 150);
      expect(b.findOffer('off_001')!.status, OfferStatus.rejected);

      // The buyer sees their counter and the countered original.
      expect(
        find.byKey(ValueKey<String>('offer-counter-pill-${created.single.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('offer-countered-pill-off_001')),
        findsOneWidget,
      );
      await disposeApp(tester);
    });

    testWidgets('seller sees the counter and accepts it', (tester) async {
      final b = MockRfqBackend();
      final seed = _seedSellerOffer(b);
      final counter = b.counterOffer(
        seed.id,
        _counterDraft(seed, amount: '4.5'),
        userId: 'usr_other1', // the request's buyer
      );
      await pumpApp(
        tester,
        logicalSize: const Size(540, 2600),
        location: '/requests/req_005/offer',
        overrides: [rfqRepositoryProvider.overrideWithValue(_mockRepo(b))],
      );
      await settle(tester, frames: 12);

      expect(
        find.byKey(ValueKey<String>('offer-counter-received-${counter.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey<String>('offer-countered-${seed.id}')),
        findsOneWidget,
      );
      // The supplier did not create the counter, so they cannot withdraw it.
      expect(
        find.byKey(ValueKey<String>('offer-withdraw-${counter.id}')),
        findsNothing,
      );

      final accept = find.byKey(ValueKey<String>('offer-counter-accept-${counter.id}'));
      await tester.ensureVisible(accept);
      await tester.tap(accept);
      await settle(tester, frames: 16);
      expect(b.findOffer(counter.id)!.status, OfferStatus.accepted);
      expect(
        find.byKey(ValueKey<String>('offer-counter-accept-${counter.id}')),
        findsNothing,
      );
      await disposeApp(tester);
    });

    testWidgets('seller rejects the counter', (tester) async {
      final b = MockRfqBackend();
      final seed = _seedSellerOffer(b);
      final counter = b.counterOffer(
        seed.id,
        _counterDraft(seed, amount: '4.5'),
        userId: 'usr_other1',
      );
      await pumpApp(
        tester,
        logicalSize: const Size(540, 2600),
        location: '/requests/req_005/offer',
        overrides: [rfqRepositoryProvider.overrideWithValue(_mockRepo(b))],
      );
      await settle(tester, frames: 12);

      final reject = find.byKey(ValueKey<String>('offer-counter-reject-${counter.id}'));
      await tester.ensureVisible(reject);
      await tester.tap(reject);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey<String>('counter-reject-confirm')));
      await settle(tester, frames: 16);
      expect(b.findOffer(counter.id)!.status, OfferStatus.rejected);
      expect(
        find.byKey(ValueKey<String>('offer-counter-reject-${counter.id}')),
        findsNothing,
      );
      await disposeApp(tester);
    });
  });
}
