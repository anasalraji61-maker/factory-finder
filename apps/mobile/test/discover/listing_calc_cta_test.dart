import 'package:factory_finder/features/discover/data/mock_catalog.dart';
import 'package:factory_finder/features/logistics/data/quote_request.dart';
import 'package:factory_finder/features/logistics/screens/calculator_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../widgets/test_app.dart';

/// Gap 5 of docs/MOBILE_GAPS.md: "listing to landed cost in one tap".
/// The listing page must hand the listing to the calculator (prefilled) while
/// keeping the buyer's saved destination.
void main() {
  setUpWidgetTests();

  testWidgets('listing detail one-tap opens the calculator prefilled from the listing',
      (tester) async {
    final listing = mockListings.first;
    await pumpApp(
      tester,
      location: '/listing/${listing.id}',
      logicalSize: const Size(540, 2400),
    );

    expect(find.byKey(const ValueKey<String>('listing-calc-cost')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('listing-calc-cost')));
    await settle(tester);

    expect(find.byType(CalculatorScreen), findsOneWidget);
    // The calculator's banner echoes the prefill model's own title, so the
    // assertion follows the implementation instead of guessing a locale.
    final expectedTitle = ListingPrefill.fromListing(listing).title;
    expect(
      find.descendant(
        of: find.byType(CalculatorScreen),
        matching: find.textContaining(expectedTitle),
      ),
      findsOneWidget,
      reason: 'the calculator should show the prefilled-from-listing banner',
    );
    expect(find.byKey(const ValueKey<String>('calc_prefill_failed')), findsNothing);

    await disposeApp(tester);
  });
}
