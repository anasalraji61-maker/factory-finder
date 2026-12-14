# Status snapshot - 2026-12-14

A current snapshot, rewritten in place (not a log). History lives in git, `docs/DECISIONS.md` and `docs/decisions/*`.

**Phase position:** Phases 0-3 are done on mock adapters; Phase 4 (real data) is blocked on owner input; Phases 5-6 are built as off-by-default skeletons. See `docs/ROADMAP.md`.

## ملخص 14 ديسمبر 2026

**ما أُنجز**
- **CI الموبايل**: كان أحمر على `main` بسبب `assistant_entry_test` (كان يفترض نصاً إنجليزياً والتطبيق افتراضياً عربي)؛ ثُبّتت اللغة داخل الاختبار وتم دفع الإصلاح إلى `main` مباشرة.
- **RFQ — عروض مضادة (counter offers)** كاملة: `POST /v1/offers/{id}/counter` + `Offer.parent_offer_id` في العقد، خدمة RFQ مع فعل حالة `counter` ووراثة هوية المورّد، هجرة `0008`، نافذة عرض مضاد لدى المشتري، وقبول/رفض العرض المضاد لدى المورّد، مع 13 اختبار pytest و12 اختبار Dart.
- **ربط الشحنة بالصفقة**: `deal_id` اختياري في `ShipmentCreate`/`Shipment` وفلتر `GET /v1/shipments?deal_id`، هجرة tracking `0005`، وبطاقة تتبّع على شاشة الصفقة (حالة/آخر حدث/ETA/تحديث) للطرفين بدل زر ينقلك خارجها.
- **الإشعارات الفورية (FCM)**: `firebase_core` + `firebase_messaging` اختياريان، مصدر FCM حقيقي يرجع بأمان إلى `NoopPushTokenSource` عند غياب الإعداد، طلب إذن يبدأه المستخدم (لا طلب تلقائي)، وتوجيه النقر إلى `/alerts` و`/chat/:id` و`/logistics/tracking/:id`، وإضافة `POST_NOTIFICATIONS` و`minSdk 23` إلى مولّد مجلدات المنصات.
- **بناء قابل للتشغيل**: مجلدات `android/` و`ios/` أصبحت مُلتزمة (مولّدة بـFlutter 3.50.3 ومُصحّحة: اسم عربي، صلاحيات، صلاحية إشعارات، Info.plist) وأصبح البناء المحلي ممكنًا دون `flutter create`.
- **الإعلان ← الحاسبة بضغطة**: زر "احسب الكلفة" في صفحة الإعلان أصبح له مفتاح ثابت واختبار واجهة يغطّي التنقّل والتعبئة المسبقة مع الاحتفاظ بوجهة المشتري.

**تحقق**
- Python محليًا وعلى CI: `services/rfq` **197** اختبارًا و`services/tracking` **438** اختبارًا (منها اختبارات الهجرة ومطابقتها للنماذج) — خضر، و`ruff` نظيف.
- CI على GitHub: `backend` و`e2e` و`mobile` (analyze + test + debug APK) خضر بعد إصلاحين (static FirebaseMessaging streams، وترتيب استيراد في اختبار RFQ، وتجاوز RenderFlex في نافذة العرض المضاد).
- **قيود بيئة التطوير**: سياسة Windows Application Control تحجب `dartaotruntime.exe`، لذلك `flutter analyze/test` لا يعملان على هذه الآلة ويُشغَّلان على CI؛ وbash (MSYS) محجوب أيضاً، لذا تُنفَّذ سكربتات المنصات عبر نسخة Python مطابقة.

**مطلوب منك (إضافات اليوم)**
- [ ] `google-services.json` + حساب خدمة FCM على الخادم؛ بدونهما يبقى الدفع `Noop` ولا تصل إشعارات حقيقية.
- [ ] تجربة APK على جهاز حقيقي (لم يُشغَّل التطبيق على جهاز بعد) و`make compose-e2e`.
- [ ] keystore وأسرار الإصدار الأربعة ثم `mobile-release` لتوقيع AAB.
- [ ] روابط سياسة الخصوصية وحذف الحساب قبل رفع المتجر.

---

## ملخص 16 أكتوبر 2026 (سابق)

**ما أُنجز يومها**
- **البوابة `/v1/home`**: مهلة لكل قسم (per-section timeout) ووضع متدهور (`degraded`): إن تأخر قسم أو سقط يُعاد الباقي مع تحذير بدل الانتظار؛ وتوحيد أخطاء 4xx غير المغلّفة إلى صيغة `{error:{code,message}}`. هذا يُغلق ملاحظات الـfuzz (`docs/fixes/fuzz-findings.md`).
- **اللوجستيات (أمان)**: حدود صارمة على الأعداد العشرية والكميات والأوزان (منع DoS بقيم مثل `1e999999`) في `POST /v1/quotes/landed-cost` و`/v1/fx/convert`، وحد أرقام في الإشعارات (`docs/fixes/security-review-2026-10-l.md`).
- **الإدارة**: إجراء "حل" (resolve) لأحداث/مراجعات الدفع في لوحة المشرف.
- **التطبيق**: شاشة تعريفية (onboarding intro)؛ و`docs/MOBILE_GAPS.md` يحوي أهم 10 فجوات (أولها جانب المورد في RFQ ثم بناء قابل للتشغيل ثم push حقيقي).
- **الإصدار**: workflow `mobile-release` وملف `docs/RELEASE.md` (مفتاح التوقيع، أسرار GitHub، APK/AAB).
- **القانون**: مسودات جديدة في `docs/legal/` (سياسة الخصوصية، شروط الخدمة، إجابات Data Safety). **هي المعتمدة وتحلّ محل** `docs/PRIVACY_POLICY.draft.md` و`docs/TERMS.draft.md` (الأقدم، تبقى للمرجع فقط). كلها مسودات تحتاج محامياً.
- **المزودون**: دليل `docs/PROVIDERS_AR.md` لتحويل المحوّلات الوهمية إلى حقيقية قانونياً.
- **اختبار الحمل** (`make load-test`): 2219 طلباً، 0 أخطاء 5xx/4xx، لكن البوابة فشلت: p95 للبحث 2037 مللي ثانية (حد 2000) وللمساعد 3268.

**مفتوح (أداء)**: البحث هو الرافعة التالية (وقت المعالج في ترتيب sourcing وإثراء الثقة وتسلسل البوابة، والطلب البارد الأول 1.1-4.7 ثانية)؛ والمساعد يرثه. الأرقام على mock وSQLite ونواتين مشتركتين، وليست طاقة إنتاج.

**مطلوب منك (إضافات اليوم)**
- [ ] مفتاح التوقيع (keystore `.jks` و`key.properties`) يبقى خارج Git ومحمياً بـ`.gitignore`؛ خزّنه في مكانين آمنين وأضف الأسرار الأربعة في GitHub.
- [ ] إعداد Firebase: مشروع، `google-services.json`، وحساب خدمة للخادم (بدونها لا push حقيقي).
- [ ] رابط حذف الحساب (deletion URL) لصفحة Play Console (Data safety): صفحة ويب عامة تشرح طلب الحذف، إضافة لشاشة الحذف داخل التطبيق.
- [ ] مراجعة قانونية لمسودات `docs/legal/` ونشرها على رابط عام (رابط سياسة الخصوصية مطلوب للمتجر).

---

**ملخص 15 أكتوبر 2026 (سابق)**
**ما أُنجز**
- **الجغرافيا**: بوابة مدن بحجم ~920 مدينة (عربي/إنكليزي)، واختبار قناع اليابسة للممرات البحرية (أُصلحت 6 حواف). البيانات ما زالت بثقة منخفضة بانتظار مراجعة خبير.
- **التتبع**: دليل شركات الشحن (carrier directory)، تطبيع الحالات وفق معيار DCSA، واقتراحات تصحيح الأخطاء الإملائية في أرقام الحاويات.
- **الثقة**: نقطة إدارية لتحرير المطالبة (release claim) تُخفي وثائق المورد المُفرَج عنه (هجرة trust 0003)، وتربطها البوابة بإلغاء/رفض المطالبة.
- **تصليب RFQ والدفع والشحن**: هجرات Alembic جديدة (rfq 0001-0007، payments 0001-0003، gateway 0001)، فهارس فريدة وقفل للسباقات، تقريب IQD، مراجعة المدفوعات المتأخرة، وشرح ترتيب عروض الشحن.
- **المساعد**: مجموعة توجيه من 165 حالة (routing_cases.json) مع بطاقة `rfq_draft` (مسودة فقط، لا إرسال).
- **المراسلة**: `client_id` لمنع تكرار الرسائل (idempotency).
- **التطبيق**: بوابة المصادقة وإعادة التوجيه، مسح البيانات المحلية عند الخروج، ووسم تقدير اللوجستيات (estimate/range) في الواجهة.
- **الإدارة**: واجهة المشرف (`apps/admin`) مع سجل تدقيق للمطالبات.
- **الإنتاج**: حراس تفشل-مغلقة (fail-closed) عند `FF_ENV=production` (التوكنات ومفاتيح التجزئة والتوقيع، وإيقاف صفحات التوثيق)، و`docker-compose.prod.yml`.
- **الاختبارات**: 4 سكربتات e2e (`e2e`، `e2e-extended`، `e2e-scenarios`، `e2e-privacy`) وأمثلة العقود (`make contract-examples`)، وإعادة التحقق من PostgreSQL (`docs/fixes/postgres-verification-2026-10.md`).

**دفعة لاحقة (15 أكتوبر)**
- **التطبيق**: CI الخاص بالموبايل أصبح أخضر (أكثر من 1100 اختبار).
- **المنتج**: اقتراح رمز HS (HS suggest)، كشف نوع المرجع (reference detect) في التتبع، كتم المنشورات في الخلاصة (feed mutes)، تجنّب المضائق البحرية (chokepoint avoid)، وقائمة تحقق الاستيراد (import checklist).
- **الإدارة والدفع**: طابور مراجعة المدفوعات في لوحة المشرف (payments review admin queue).
- **الأمان والتشغيل**: خنق التسجيل (register throttle)، فحص انحراف المراقبة (obs drift check)، `make compose-check`، `make secrets-scan`، `contract-lint`، واختبارات سجل الامتثال (compliance registry).
- **الإشعارات والبيانات**: إلغاء تسجيل رمز الدفع (push token unregister)، ترقيم RFQ بالمفتاح (keyset pagination)، وسقف الإشعارات على مستوى قاعدة البيانات (DB-level notification cap).

**مفتوح بصراحة**
- contract-lint: بقي 72 ملاحظة.
- خمسة ملفات `.whl` مرفوعة (tracked) في `packages/py-common` وينبغي إزالتها من المستودع.
- قرار مطلوب: هل نكشف `/metrics`؟ (لم يُحسم).
- قرار مطلوب: حد تأخر التتبع 12 ساعة أم 24 ساعة.
- تعداد الحسابات عند التسجيل (registration enumeration): بقي أثر متبقٍّ.
- RFQ: يوصى بجعل `require_both_invoices` مفعّلاً (true) في الإنتاج.
- إجراءات GitHub غير مثبّتة بـ SHA (`docs/requests/infra-pin-actions.md`).
- المحولات الحقيقية هياكل مبنية على بيانات اصطناعية ولم تُجرَّب على واجهات حقيقية.
- جداول الرسوم الجمركية مؤكدة جزئياً فقط.
- `docker compose` لم يُشغَّل فعلياً قط: شغّل أنت `make compose-e2e`.
- سباقات تعدد النسخ اختُبرت على SQLite فقط.
- بناء Flutter (compile) والتحليل يجريان على GitHub فقط، لا محلياً.

**مطلوب منك**: حساب بيانات موردين مرخّص، مزوّد أسعار شحن، `make compose-e2e` وتجربة APK على هاتف، مراجعة مخلّص جمركي، أسرار الإنتاج. التفاصيل في `docs/OWNER_GUIDE_AR.md`.

---

## 1. What exists

**15 backend services** (all behind the gateway, which is the only published port; contracts in `contracts/openapi/*.yaml`, route list in `docs/API_OVERVIEW.md`):
gateway :8000, sourcing, logistics, geo, trust, rfq, messaging, tracking, notifications, assistant, demand, payments, media, feed :8113, freight :8114.

- gateway: `/v1/home` aggregates sections with a per-section timeout and returns `degraded` with warnings instead of failing or stalling; non-envelope 4xx from upstreams are normalised to `{error:{code,message}}`; auth (refresh rotation, logout, logout-all, token versioning, password reset/change, email verification), supplier claims (admin approval), per-upstream circuit breaker, rate limits (optional Redis), WebSocket tickets, `FF_ENV=production` fail-closed guard, admin passthroughs.
- sourcing: mock + native (supplier-published, bulk import up to 100) + licensed-provider skeleton; bilingual search, facets, recommendations/similar, price history, moderation and reports, HS code finder (~690 indicative codes).
- logistics: landed cost for sea/air/road, duties/VAT (41 countries), FX, carriers, compliance advisor (documents, certificates, incoterms), forwarder quote as a cost override (main-leg line is exact, `estimate=false`, extra flag `quoted: true`).
- geo (66 countries, 249 hubs of which 159 sea, 174-node sea lane graph; `GET /v1/distance?avoid=` excludes chokepoints suez, bab_el_mandeb, hormuz, malacca, panama, gibraltar, bosphorus; lane data labelled `confidence: low`, `as_of: 2026-10`, port coordinates `medium`), trust (score v2, verification documents with private files, reviews signal; the review summary may carry optional `first_review_at`/`last_review_at` UTC timestamps, parsed and passed through, not a scoring input), rfq (requests/offers, invite-only requests, deals, deal lifecycle, verified-deal reviews), messaging (REST + WebSocket, attachments, block/mute/archive), tracking (providers skeletons, outbox relay; reference validation with typo `suggestions`, `carrier_suggestion` from an offline directory of 45 ocean carriers and 69 airlines, indicative, `as_of` 2026-10, ocean rows high/medium/low confidence; provider status mapped by data table `status_map.json`), notifications (alerts, digests, delivery adapters off by default), assistant (rules + cards, optional LLM), demand (public-reply drafts, compliance guards, opt-outs, human approval), payments (mock + USDT-TRC20 skeleton, ledger, signed webhooks), media (re-encoded images, private files with signed URLs), feed (posts, follow, likes, comments), freight (forwarder marketplace: quotes, comparison, award, ratings).

**Admin console** (`apps/admin`, served by the gateway when `FF_GATEWAY_SERVE_ADMIN=true`): supplier claims, moderation, demand drafts, payment events (with a resolve action), verification documents (incl. private file viewing), forwarders, feed moderation.

**Mobile app** (Flutter, ar default + en, RTL) features: onboarding, discover/search with facets, listing and supplier pages, one-tap listing → landed-cost calculator, trust v2 and verification badge, landed-cost calculator (with awarded forwarder quote), FX, carriers, requests/offers (buyer **and** seller, incl. counter offers and a counter accept/reject flow), deals and payment invoices, deal reviews, deal → shipment tracking card (status/latest event/ETA), chat (REST + WebSocket, attachments, block/mute), tracking and shipment alerts, assistant cards, watchlist/alerts/saved searches/compare, feed (posts, follow), freight (requests, quotes, comparison), my products (publish, images, bulk import), analytics, supplier claim and verification, notification prefs (incl. user-triggered FCM permission + tap routing), settings (default currency, dark theme, Arabic digits, accessibility), onboarding intro, privacy (export/delete account), offline cache and persistence. 40+ test files incl. widget smoke tests.

**Data:** 165 listings / 83 suppliers (mock), 25 carriers, duty and freight tables are approximations.

## 2. Verification state

| Area | State |
|---|---|
| Python services | Unit/API tests and ruff green locally on mocks (no network). SQLite in tests. |
| Contracts | `scripts/contract_check.py` (routes) and `scripts/contract_validate.py` (238 responses, 0 drift) run locally and in CI. |
| Fuzz | `scripts/fuzz_contracts.py` (`make fuzz`): the only open finding (slow `/v1/home`) is addressed by the per-section timeout; re-run to confirm (`docs/fixes/fuzz-findings.md`). |
| Load | `make load-test` 2026-10-16: 2219 req, 0 5xx/4xx, but the p95 gate FAILED on search (2037 ms) and assistant (3268 ms); see open perf item below and `docs/PERFORMANCE.md`. |
| End to end | `scripts/e2e.py` 35 steps through the gateway (local processes); extended e2e passes. `make compose-e2e` has never been run in a real Docker environment. |
| PostgreSQL 16 | Verified 2026-10-15 (`docs/fixes/postgres-verification-2026-10.md`): all 11 Alembic services upgrade/downgrade/`alembic check` clean; every suite re-run on real PG paths (FOR UPDATE, advisory locks, JSONB); one real bug found and fixed (notifications `mark_alerts_read`). Gateway has no Alembic (create_all only). Not verified: multi-replica concurrency, connection pool, `pg_dump` restore, `FF_ENV=production` + TLS URLs, compose `pg` profile. |
| Flutter app | Mobile CI is green (analyze + 1200+ tests) and builds a debug APK / iOS simulator app. `android/` and `ios/` platform folders are now committed (generated with Flutter 3.50.3, patched by `tool/ci_prepare_platforms.sh`), so a local build no longer needs `flutter create`. Not done: a real-device run, signed release, and a live backend smoke from a phone. |
| Push (FCM) | Code path complete and opt-in: `firebase_core`/`firebase_messaging` added, real token source with a safe Noop fallback, user-triggered permission, foreground/tap routing, `/v1/devices` registration on login. Unverified end-to-end: needs `google-services.json` + a server service account (no real FCM credentials). |
| Docker images / compose | `docker compose config` validated only; images never built here. |
| Real providers | Alibaba, freight rates, tracking, TronGrid, FCM/SMTP: skeletons, off by default, wire shapes UNVERIFIED. |
| Supply chain | `docs/fixes/supply-chain-review-2026-10.md`: no secrets in tree, pip-audit clean after raising floors, Docker hardening, workflow permissions. `.github/dependabot.yml` (weekly: actions, pip per service, docker, pub); `make audit` runs pip-audit per module (non-fatal, skipped if not installed). Actions are not yet SHA-pinned (`docs/requests/infra-pin-actions.md`). |

## 3. Security reviews

| Round | Scope | Report |
|---|---|---|
| a | Gateway/claims/refresh tokens/CORS (first QA) | `docs/fixes/security-review-2026-10.md` |
| b | Payments ledger race, demand cap, notification email | `docs/fixes/security-review-2026-10-b.md` |
| c | Internal-token fail-open (production guard), is_active re-check | `docs/fixes/security-review-2026-10-c.md` |
| d | Feed, freight, trust verification, private media, licensed feeds, assistant | `docs/fixes/security-review-2026-10-d.md` |
| e | Account deletion/export, analytics, recommendations, trust persistence, CI | `docs/fixes/security-review-2026-10-e.md` |
| f | Assistant, notifications, demand, payments, messaging: caps, erasure, client IP | `docs/fixes/security-review-2026-10-f.md` |
| g | rfq, tracking, geo: invite-only RFQs, refund hides reviews, text sanitising | `docs/fixes/security-review-2026-10-g.md` |
| h | Gateway: password policy/reset, token version, circuit breaker, WS limits | `docs/fixes/security-review-2026-10-h.md` |
| l | Cross-service pass: unbounded Decimals DoS on public logistics endpoints fixed, notifications money pattern bounded | `docs/fixes/security-review-2026-10-l.md` |

Also: `logistics-accuracy-review-2026-10.md`, `media-review-2026-10.md`, `payments-usdt-review-2026-10.md`, `perf-review-2026-10.md`, `mobile-review-2026-10.md`, `contract-drift.md` (resolved), `e2e-extended-findings.md`.

## 4. Open items

### Needs owner input
- Licensed supplier data account (Alibaba Open Platform or licensed provider) and a freight-rate provider; until then everything is mock (Phase 4).
- Run `make compose-e2e` and a real-device APK test on your machine (the platform folders are committed now, so `flutter build apk --debug` works without `flutter create`).
- Production secrets and `FF_ENV=production`, TLS reverse proxy, Postgres URL options (`docs/OWNER_GUIDE.ar.md`, `docs/DEPLOY.md`).
- Product decisions: admin identity (single shared `X-Admin-Token`, no SSO/per-admin tokens); register enumeration (409 `account_exists`); USDT/USD booking policy and reconciliation of unmatched transfers; whether PDFs are accepted for verification; supplier-to-user resolution beyond claims.
- Legal drafts: `docs/legal/` (`PRIVACY_POLICY.md`, `TERMS_OF_SERVICE.md`, `data-safety-answers.md`) are the current set and SUPERSEDE the older `docs/PRIVACY_POLICY.draft.md` and `docs/TERMS.draft.md` (kept for reference only). Need a lawyer.
- Release setup (`docs/RELEASE.md`): keep the upload keystore out of git (gitignored), add the 4 GitHub secrets, Firebase config (`google-services.json`, service account) and a public account-deletion URL for Play Console.
- Real-provider conversion guide: `docs/PROVIDERS_AR.md`.

### Needs verification by experts
- Customs broker: duties/VAT tables (41 countries, 2-digit HS rates; US Section 301/IEEPA, Mexico, Brazil/India/Nigeria cascades, Iraq levies not modelled), HS codes, compliance advisor content.
- Freight forwarder: rate table ("approx. rate table v1") and road-freight model vs real quotes on 3 lanes (Phase 4 exit); inland Iraq trucking looks low.
- Live-API checks of unverified wire shapes: TronGrid (confirmations field, block endpoint, pagination), tracking providers, FCM/SMTP.
- Hub coordinates (some unverified); Postgres under real concurrency and pooling.
- Accessibility/RTL on device (RTL send icon, image_picker process death).

### Engineering backlog
- Performance (open, from the load test): search p95 2037 ms at 30 concurrent workers and assistant p95 3268 ms (cold first query 1.1-4.7 s). Profile sourcing ranking, trust enrichment and gateway serialisation; the assistant inherits search cost. Re-run `make load-test` alone after changes.
- Mobile gaps: `docs/MOBILE_GAPS.md` (updated 2026-12-14 — seller side of RFQ, one-tap listing → landed cost, deal → shipment and the runnable build are now implemented; remaining: real FCM credentials, a device run, live-backend validation, payment UX, export/share + legal links, PDF verification uploads).
- Logistics: low open items from review l (sourcing identity-header guard is a path allow-list; freight attachment URL host spellings).
- Gateway: bcrypt 72-byte truncation (pre-hash + version marker); require `iss`/`aud` after one refresh TTL; uvicorn flags `--no-server-header --timeout-keep-alive 5` (`docs/requests/gateway-uvicorn-flags.md`); WS ticket store in-process unless Redis.
- Per-process state to move to Redis/DB before more than one replica: rate limits (gateway, messaging), assistant quota, sourcing caches.
- Internal-token guard still fails open when `FF_INTERNAL_TOKEN` is unset and `FF_ENV` is not production.
- Freight: ratings need payment/tracking evidence; accept `revision` optional (require in v2). Feed: commenter `user_id` exposed; admin actions on feed/freight have no audit log. Messaging legacy single `attachment` allows any https host unless allow-list set.
- Trust: true uploader check for private verification files (media owner endpoint or HMAC proof, `docs/requests/trust-media-ownership.md`).
- Media: signed URL replay in TTL, byte quota ignores variants, ICC profile dropped, no malware scan, sweeper local-disk only, lower `FF_MEDIA_MAX_PIXELS` on small hosts.
- Sourcing erase job could delete a new claimant's listings on retry (claim epoch needed).
- Payments: reconciliation report for unmatched transfers, `amount` required on confirmed webhooks in v2, `TRUNCATE` revoke on audit tables (deploy docs).
- Logistics: batch geo lookups for cold quotes; JSON blob columns need write-time caps.
- Notifications: price alerts are same-currency only (no FX, no absolute threshold).
- Geo: sea network added (done, `docs/requests/data-geo-sea-nodes.md`); remaining: expert check of lane graph and port coordinates; avoiding hormuz/bosphorus makes Gulf/Black Sea ports unreachable (422 `sea_route_unavailable`).
- Seed data for live mobile tests: approved forwarder, review, analytics events (`docs/requests/mobile-live-seed.md`).
- Supply chain: pin base images by digest and actions by SHA (third-party actions still on tags, list in `docs/requests/infra-pin-actions.md`), lock file with hashes, scheduled `pip-audit` in CI (only local `make audit` exists today), commit `pubspec.lock`, `read_only` containers once on Postgres.
- Cosmetic/ops: gateway sends `X-RateLimit-*` only on 429; no data-consent endpoint beyond export/delete.
