# Captro update-path and launch follow-up — November 21, 2026

This is an internal TestFlight candidate, not permission for a public release. This pass follows `2026-11-21-readiness.md`; its earlier results are not silently relabeled as new tests. Home photos, Notes conversations, layout, Support, free/paid Clubs, pricing and payment gates are unchanged. No production schema/data mutations were made in this follow-up. The existing code-only Worker workflow deployed the narrowly scoped Hono dependency patch, with unchanged bindings/configuration hash and no migrations.

## Actual upgrade baseline

Read-only Apple audit run **44941934231** identifies the live App Store version as **1.0 (290.1)**, uploaded July 3, minimum iOS 17.0. GitHub archive run **28692171351** maps it to source **6d4cb9e37c0e0a0a34cf362845491cc77f711dfa**, branch `codex/supabase-primary-architecture`. The recent internal baseline **1.0.1 (769.1)** is not the public-version upgrade baseline.

Source comparison confirms the bundle identifier, entitlement file, Keychain service `com.captro.auth`, legacy service `com.mira.auth`, and token account names remain compatible. This is a code comparison, **not a signed physical-device Keychain upgrade test**. Existing native authentication tests use isolated session storage rather than claiming real Keychain persistence.

Existing Favorites SQL extends canonical save interactions, imports old single-collection saves once and reconciles older clients' save deletions. The backend suite executes these compatibility fixtures in PostgreSQL-compatible PGlite. Notification routing tests exercise historical typed post/message/group targets and reject arbitrary URLs. Neither proves all old push payloads against a real App Store installation.

Required before public release: keep public 290.1 installed on an older supported iPhone with a disposable staging/test account; record sign-in state, owned post identifiers, Favorites/collections, and delivered old notifications. Update in place without deleting the app, verify these again, then test a separate clean installation. Use test media and capture only fixture content. Repeat with interrupted connectivity. No suitable physical device has been confirmed; these checks remain **unverified**.

## New fix and regression evidence

`MIRAAPIClient` previously treated every DELETE as grounds to erase the complete Notes list/model and reply draft. Deleting a personal Favorite collection therefore invalidated unrelated Notes and could expose an empty loading screen on return. Personal Favorites, notification-token and music-Favorite deletes now preserve discussion state. Content deletion, unknown DELETE routes, blocking, privacy and account boundaries still invalidate it.

The new paired native regression seeds 40 Notes and a reply draft, deletes an unrelated collection, then reopens the list. It records retained row count, retained draft and requests on a fresh cache hit. Baseline source **3d4fc25**, CI **44940886662**; candidate native source **51a1cf5**, CI **44941216139**. Baseline runtime reproduced the bug: 40 seeded Notes became 0, pagination cursor was lost, the draft was erased, and reopening issued 1 unnecessary list request. Candidate runtime passed: all 40 rows and the pagination cursor retained, draft retained, 0 fresh-cache return requests. All 110 selected native regression tests passed in 19.9 seconds (build time excluded), on the hosted iPhone 13 mini simulator with Xcode 26.6/iOS 26.5. This does not claim the every-tab flash was reproduced on a physical iPhone.

Already fixed before this pass: 120-second Notes freshness, shared account-scoped list models, refresh of all loaded pages, coalesced requests, stable viewport, immediate serialized latest-intent Favorites and +/−, bounded media prefetch/downsampling, and single-player ownership. These were inspected and regression-tested rather than rewritten.

## Safety and backend checks

- Local backend suite: **474/474 passed**, approximately **40.1 seconds** after the Hono patch. Includes legacy Favorites, authorization, reporting, moderator version/idempotency, blocking, spam limits, cleanup checkpoint/retry and disabled-payment fixtures. This is not a live-charge test.
- Staging run **44941218363**: **7 real checks passed**, with two disposable accounts and signed-out requests. DM/private-media record isolation, unauthorized Note edits/admin actions, exact-item reports and moderator removal/replay, ordinary-member bidirectional Club blocking, concurrent spam rejection, deletion reauthentication/immediate hiding/session revocation. No real users' private data used.
- Additional staging run **44943517246** passed **8 checks**, adding the exact public 290.1 `/library/save` and `/library/saved` routes against current Favorites. A legacy collection was preserved, not duplicated on re-read, invisible to the other account, and old-client unsave retained the original post. This is backend old-client compatibility, not an actual installed-app upgrade.
- Final staging run **44946482052** passed **9 checks**, adding a real free Club/group-message report, moderator queue evidence and exact removal while retaining the unrelated message. A subsequent aggregate query verified zero remaining disposable Auth accounts, app accounts and fixture posts. This is fixture cleanup, not proof of scheduled customer deletion.
- Permanent provider cleanup and private CDN/R2 byte access remain unverified. The cleanup manifest gate remains off; do not enable destructive deletion without inventory and financial-retention review.

## Backend dependency fix

The installed Hono 4.13.13 was covered by [the upstream wildcard middleware authorization advisory](https://github.com/honojs/hono/security/advisories/GHSA-h7mg-cq63-vhpq). Updated only Hono to 4.13.16 and added actual-router regressions for equivalent parameter patterns, broad handlers, and encoded line terminators. All six path cases deny unauthenticated requests; the complete 474-test suite and TypeScript check pass. This does not claim a customer-data exploit was reproduced. The deployment guard allows exactly package.json/package-lock.json relative to audited Worker source ea719362, with exact version/configuration checks; no application route, migration, payment binding or secret is changed. Staging run **44944998715** repeated all 8 checks successfully on the patched dependency. Production run **44945229084** passed compile, all 474 tests, live security-schema checks and post-deploy browsing/anonymous-denial checks. New Worker **7c13f59e-2bf5-4b81-96c7-f4046119320d**, source **84a629f90560ab71e6db1a9a5d9b41c07ada5099**; configuration hash unchanged. This is an API security patch, not a public App Store release.

## Health monitoring

`captro-launch-health.yml` is installed on the default branch independently of app/backend releases, commit **5e2bc453**. First run **44941845082** and post-security-rollout run **44945962883** passed. It is scheduled at minutes 11, 26, 41 and 56, subject to GitHub scheduling delays. It queries only aggregate counts and probes public browsing without retaining the response body.

Alerts fail the workflow for: at least 5 sign-in failures and 25% failure rate in 15 minutes; at least 3 upload failures and 20% rate; a crash summary in the last hour; unresolved reports older than 24 hours; unavailable browsing/monitoring. The new app sends anonymous credential-outcome enums and a deduplicated MetricKit crash count using the existing bounded telemetry queue. No credentials, message bodies, raw crash diagnostics, or account identifiers are added to those events.

First check observed no new auth/upload signals; **absence is not proof of health**. MetricKit is delayed/best-effort. Threshold tests passed, but delivery of an alert to the owner's email/phone has not been verified; GitHub Actions notification settings determine delivery. Inspect the private admin queue for exact report evidence, never public workflow logs.

Existing operational controls: business ordering pause and current payment-readiness gates; compiled Worker reliability maintenance mode can pause its documented write routes without an iPhone update while allowing reads/webhooks/existing payment confirmation. It is not a universal dynamic video/chat kill switch. No switches or payment settings were changed.

## Rollback before any production data change

1. Record current Worker version **be996260-71a5-4ded-828e-3e7bac5d252a**, configuration hash **1301827a84a80cfca3d2dca6ee31e08e346a1d2a4125da2e603c849f2a21f33a**, migration versions and internal build 769.1. Verify a recoverable backup/PITR window and rehearse restoration in an isolated project before a future data migration.
2. This candidate changes no schema. Stop internal distribution if regression appears; eligible testers may select 769.1 under Previous Builds, without deleting the app. Confirm compatibility first. Public App Store releases cannot be instantly downgraded; they require a corrected higher build. Reinstalling is not a safe rollback plan.
3. Preserve the deployed security fixes. Do not roll the Worker back to a revision that reopens report/block/privacy gaps or the patched Hono routing advisory. Prefer a narrow forward fix or the existing scoped maintenance gate.
4. Do not run destructive down migrations or restore a production snapshot over newer user writes. Use additive compatibility changes, verify old-client fixtures, and recover affected records from a separately restored backup with an audited reconciliation plan.
5. Never reset payment flags, replay charges, drop entitlements, or delete transaction history as a rollback step.

## Still blocks public launch

- Stream retention remains unconfirmed: November 27 deletion warning, subscription API HTTP 403, five sampled playable clips but zero stored-backup records for them. Playback does not prove retention. No new video upload test or billing change performed.
- Advertised permanent deletion schedule has not been demonstrated across Auth, database, legacy stores and media; manifest gate remains closed.
- Private media byte delivery/revocation, physical upgrade/fresh install, review-account complete flow, and older-iPhone slow-network performance remain unverified.
- Live age-rating/16+ policy mismatch and broken developer-domain link still need the prepared metadata corrections and privacy-label review. Verified replacement website/support/privacy/terms URLs return HTTP 200; no public store metadata was published.
- Whole-repository/development-tool advisories remain. Production dependency audits for the candidate API and admin app each report zero after patching Hono 4.13.13 to 4.13.16; this is not a whole-repository clearance.

## Performance claims

No physical-device cold-launch, profile-open, Home hitch, FPS, memory, or slow-Wi-Fi before/after numbers are available. Native CI provides deterministic row retention/request-count/state tests only. Do not invent device timings from CI duration. No layout/media architecture was changed without device measurements.

## Files changed in this follow-up

- `ios_native/MIRA/Sources/MIRANative/Services/MIRAAPIClient.swift`
- `ios_native/MIRA/Sources/MIRANative/Services/MIRAObservability.swift`
- `ios_native/MIRA/Sources/MIRANative/Services/MIRAPerformance.swift`
- `ios_native/MIRA/Tests/MIRANativeTests/CaptroTeaNotesStateTests.swift`
- `ios_native/MIRA/Tests/MIRANativeTests/CaptroPublicationTransportTests.swift`
- `.github/workflows/captro-launch-health.yml`
- `scripts/app-store/launch-health.mjs`
- `scripts/app-store/launch-readiness-audit.mjs`
- `backend-cf/tests/launch_health.test.mjs`
- `backend-cf/scripts/staging-launch-security.mjs`
- `backend-cf/package.json`
- `backend-cf/package-lock.json`
- `backend-cf/tests/router_authorization.test.mjs`
- `backend-cf/scripts/verify-tea-release.mjs`
- This report.

Archive attempt 44943239751 stopped before building because the existing release gate requires both phone stages, whereas successful validation 44941216139 used only iPhone 13 mini. No gate was weakened. Run **44943360722 passed 110/110 tests on iPhone 17 and 110/110 on iPhone 13 mini**, with the same 40-row/draft/zero-request result on each. Internal archive **44945856165** uses that successful identical-native-tree attestation and successfully uploaded **1.0.1 (784.1)** from source **84a629f90560ab71e6db1a9a5d9b41c07ada5099**.

## Verified TestFlight availability

Read-only Apple run **44948315754**, November 21 at **3:49 PM EST**, confirms build **784.1**: upload **COMPLETE**, processing **VALID**, not expired, internal state **IN_BETA_TESTING**, distributed to **Captro private** and **Captro private2**, both with automatic internal distribution. Open TestFlight → Captro → Update → **1.0.1 (784.1)**. This verifies server-side availability to the existing groups, not installation on the user's phone.

Apple returned a nonblocking future SDK warning: uploads starting April 2027 require iOS 27 SDK/Xcode 27; this build uses iOS 26.5 SDK. No public App Store release was submitted. The public-launch blockers above remain unresolved; internal availability does not clear them.
