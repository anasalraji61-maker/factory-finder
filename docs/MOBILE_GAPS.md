# Mobile gaps audit (updated 2026-12-14)

Read-only audit of `apps/mobile/lib` against CLAUDE.md section 1 and `docs/ROADMAP.md`. The previous edition (2026-10-16) was written before the December wave, which closed most of its top gaps; this edition records the state after that wave: seller-side RFQ counter offers, one-tap listing → landed cost, deal → shipment tracking, opt-in FCM push, and committed `android/`/`ios/` folders. Status: implemented / partial / missing. "Implemented" means the screen, repository and route exist and are covered by mock or contract tests, not that it was verified on a device or a live backend.

## Capability matrix

| Capability | Status | Files | What is missing |
|---|---|---|---|
| Search products / materials / production lines, new + used | implemented | `discover/screens/search_screen.dart`, `discover/data/search_facets.dart`, `discover/data/discover_models.dart` | Verify facets cover production line and used on the live API. Results are 165 mock listings (backend Phase 4). |
| Supplier trust score view | implemented | `trust/trust_widgets.dart`, `core/widgets/trust_badge.dart`, `discover/screens/supplier_screen.dart`, `reviews/screens/reviews_list_screen.dart` | Only as good as the mock trust data. |
| Landed cost to buyer's city | implemented | `logistics/screens/calculator_screen.dart`, `results_screen.dart`, `sensitivity_section.dart`, `hs_picker.dart`, `fx/`, `carriers/` | One tap from a listing now seeds the calculator with the listing data while keeping the buyer's saved city (`listing_detail_screen.dart` + `test/discover/listing_calc_cta_test.dart`). Static duty and freight tables, estimates only (backend). No prefill from a deal. |
| Freight forwarder compare / award | implemented | `freight/` (create request, quote comparison, accept, forwarder apply and inbox) | Awarded quote returns to the calculator as an override only if the user navigates back manually. No forwarder chat or contact path. |
| Shipment tracking | implemented | `tracking/` (list, detail, add sheet, validators), `deals/widgets/deal_shipment_card.dart` | The deal screen now shows the shipment status/latest event/ETA for both parties and links into tracking (`deal_id` is carried on create, filterable in the list). Providers are still skeletons, so status timestamps are mock. |
| RFQ reverse marketplace with offers | implemented | `requests/` (create, list, detail with offers, accept **and** seller: open requests, make offer, withdraw, counter) | Seller side is complete including counter offers (`POST /v1/offers/{id}/counter`) and seller accept/reject of a counter. Remaining nicety: a cross-request "my offers" inbox, an "invited" badge/filter, and kind/destination filters + paging on `/requests/open`. |
| Messaging | implemented | `messages/` (REST + WebSocket, attachments, block, mute) | No push when offline, no typing indicator, no read receipts. |
| Alerts (price drop, watchlist) | partial | `watchlist/`, `notify_prefs/` (`push_registration.dart`, `firebase_push_token_source.dart`, `push_messaging.dart`, `push_routes.dart`) | The FCM path is wired end to end in code (user-triggered permission, token refresh, tap routing to `/alerts`, `/chat/:id`, `/logistics/tracking/:id`), but no real Firebase project exists yet: without `google-services.json` + a server service account the app falls back to `NoopPushTokenSource` and only the in-app alerts list works. |
| Arabic assistant | implemented | `assistant/` (cards, routes to listings and tracking), `discover/widgets/assistant_entry_card.dart` | Entry is a card on Discover with example prompts; no voice input. |
| Social feed | implemented | `feed/` (posts, follow, mute, composer gated to suppliers) | Entry is a card/icon on the Discover header only. Not a tab. |
| Deals / payments with commission | partial | `deals/`, `payments/` (invoice, USDT, `commission` invoice kind, cancel) | Deal → shipment now works both ways (create from a deal, status back on the deal). Payments are mock and USDT-TRC20 only: no card payments, no QR/wallet deep link, no receipt export. |
| Supplier claim / verification | implemented | `supplier_claim/`, `trust/verification_screen.dart`, `verification_form_sheet.dart`, `my_products/` | PDF decision is open (STATUS). Images only via `image_picker`, no `file_picker`. |
| Settings / privacy / account deletion | implemented | `settings/`, `privacy/` (export, delete), `auth/password_screens.dart` | Export result has no save or share path (no `share_plus`/`path_provider` in `pubspec.yaml`). No in-app link to the privacy policy or terms (drafts only). |
| Onboarding | implemented | `onboarding/` | No language/country/city capture feeding the calculator default (needs check). |
| Demand matching (Phase 5) | missing in app | none | Backend only, admin console only. Acceptable for now. |

## Cross-cutting notes

- `android/` and `ios/` are now committed (generated with Flutter 3.50.3, patched by `tool/ci_prepare_platforms.sh`: localized label, permissions incl. `POST_NOTIFICATIONS`, `minSdk 23`, iOS usage strings). A local `flutter build apk --debug` no longer needs `flutter create`. Still no real-device run and no signed release.
- `FF_MOCK` defaults to true (`core/api/api_client.dart`). Live repositories exist but have not run against a live backend (`test/live`, `test/live_contract`).
- Crash reporting, analytics SDK and deep-link configuration (`app_links`, `url_launcher`) are still absent from `pubspec.yaml`.
- No Firebase config in the repo (by design): push stays opt-in until the owner adds `google-services.json` and the server service account.
- Phases 4 and 6 (real data, store release) block every "implemented" item from being real.

## Remaining gaps by user value

1. **Real push notifications.** The code is done; it needs a Firebase project (`google-services.json`, service account) and a device test. Until then alerts never reach a closed app.
2. **Runnable, verified build.** `android/`+`ios/` are committed and CI builds a debug APK / simulator app, but nothing has run on a phone and the release signing secrets are still missing.
3. **Live backend validation.** Default is mock mode, and no live smoke has run against a deployed gateway. First task: run `test/live_contract` against `make dev`.
4. **Payment UX hardening.** Wallet deep link and QR for USDT, receipt share/export, and a commission breakdown visible to the supplier. Needed before the first paid commission (Phase 6).
5. **Deal-to-landed-cost prefill.** A listing pre-fills the calculator; a deal (goods value, quantity, incoterm already agreed) still does not.
6. **Seller convenience in RFQ.** "My offers across requests", invited badge/filter, and paging/filters on the open-requests list.
7. **Assistant and feed discoverability.** Both are Discover cards now; the assistant is the strongest Arabic-first feature and may deserve a floating entry or a tab.
8. **Data export and legal links.** Export has no save or share path, and no in-app privacy/terms screens (drafts exist). Required for store review.
9. **Verification document upload for PDFs and trust-file previews.** Images only. Decide the PDF policy and add `file_picker`.
10. **Offline/real-time polish.** No push for offline chat, no typing indicators/read receipts, no crash reporting.

Not mobile work: real supplier data, real freight rates, USA and Europe origins (Phase 4) and card payments (UK company, Phase 6).
