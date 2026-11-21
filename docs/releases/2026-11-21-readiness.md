# Captro release readiness — November 21, 2026

The requested release is an internal TestFlight update. No public App Store submission, new payment activation, billing change, or production-media deletion is authorized/performed.

## Changes

- Ported the user's attached patch onto the current release branch: Home Tea shortcut removed; Notes filters are All, Clubs, Events, Nearby; Home Favorites and Notes +/- update immediately with a serialized last-intent writer. Collections and private Favorite semantics remain.
- Added exact-item reporting/blocking entry points to Notes, individual/general/inline replies and Club messages, using the existing report sheet and admin queue.
- Versioned admin operations now remove the exact reported Note/reply/message, retaining records and auditable decisions. Reason, actor role, optimistic version and idempotency checks remain enforced. Legacy admin write routes remain disabled.
- Club reads filter blocked/inactive members from history, quoted text, pins, saved links and unread indicators. Legacy group reads also filter blocked senders before pagination; block-list lookup no longer truncates after 50 relationships.
- Tea and legacy linked-Club text writes use the existing objectionable-text screen. Rejected content is not published; moderation-service failure returns a retryable error instead of pretending success. Allow/reject/unavailable paths passed automated tests; no live-provider end-to-end posting test is claimed.
- Concurrent post, reply, message and upload writes now use the existing atomic D1 rate-limit counter; the prior KV read/modify/write could lose increments during bursts. Staging reproduced that race before the fix.
- Direct REST/Realtime group reads now also enforce blocked-author and removed-message restrictions. Existing membership policies remain mandatory. Legacy unattributed pins are withheld when a block relationship makes attribution unsafe.
- New-account creation requires the existing current 16+ consent. Existing accounts remain usable; this is not age verification.

## Evidence

- Backend suite: 470/470 passing in CI. Typechecking and Worker dry compile passed. After the restrictive RLS migration, the release validator was updated to require both membership and block policies; all 14 live catalog checks pass. Five validator tests reject missing/weakened policies, extra permissive grants and helper privilege drift.
- Admin production build: passed. Current versioned removal tests cover ordinary/support denial, exact target, safe replay, and stale versions.
- Real staging, run 44938765290: two disposable Supabase accounts plus signed-out requests against the candidate Worker. Passed DM/private-media *record* isolation, Note ownership, admin denial, exact Note/reply reporting, moderator removal/replay/stale-version rejection, direct REST bidirectional group blocking/roster/pins, concurrent spam limits across posts/Notes/replies/DMs/uploads, deletion reauthentication, immediate content hiding, old-session rejection. Seven checks passed; disposable accounts/content were cleaned up in finally. No customer records or live charges were used.
- Club PostgreSQL tests passed bidirectional ordinary-member blocks for history, quotes, pins, saved links, direct targets and inactive accounts.
- Production database functions were compared with repository originals before replacement; no newer function changes overwritten. Additive safety migration applied through Supabase migration tool.
- Final API deployment 44939736294 succeeded (Worker be996260-71a5-4ded-828e-3e7bac5d252a; source ea71936): preserved binding hash 1301827a84a80cfca3d2dca6ee31e08e346a1d2a4125da2e603c849f2a21f33a. No Stripe/payment activation variables changed. Support/free/paid Club and historical financial systems retained.
- Admin dashboard deployment 44938009493 succeeded using the same active Worker API as the iPhone app. Browser fixture smoke passed exact inline-reply display, moderator removal with confirmation, and denial for read-only support. Screenshot: artifacts/admin-tea/tea-report-moderator.png (isolated fixtures, not production data). Vite is now 7.3.8; admin npm audit reports zero vulnerabilities.

## Public-release blockers / limits

1. **Stream retention unresolved.** Actual Cloudflare notice warns of permanent video deletion November 27, 2026 after subscription expiry. Billing-read request returns HTTP 403. Read-only audit 44938826557: five existing clips return HTTP 200 master playlists, child playlists and media segments. The D1 video-backup inventory is empty and zero of those five have a stored backup record. This is not proof there are no backups elsewhere, a decoder test, full R2 coverage, a new-upload test, or proof the warning is cleared. No new video upload was attempted while storage safety is unresolved. Do not release publicly until the subscription/retention state and backup coverage are verified.
2. **Permanent deletion unverified.** Current cleanup requires CAPTRO_ACCOUNT_CLEANUP_MANIFEST=verified-v1. It is not enabled without a reviewed cross-store inventory and financial-retention policy. Account hiding/session denial passed, but the advertised 30-day permanent cleanup was not proven. Do not enable destructive cleanup blindly.
3. **Store metadata still needs publication approval/review.** Intended minimum is 16+, but live rating currently has no override. Captro.app fails to load; verified replacement support/privacy/terms pages return HTTP 200. Draft corrections are in the adjacent JSON. Existing live listing was not published or changed. Privacy labels need reconciliation against the actual service inventory; a manifest alone is not a completed privacy review.
4. **Private media byte delivery not verified.** Staging proved record/API authorization only. Cross-account CDN/R2/signed URL tests remain required.
5. **No physical-iPhone or simulator validation performed in this pass.** The native archive and signing/authentication checks passed; Apple processing status is recorded below. Swift optimistic-state regression tests were updated but not executed on an Apple runtime. No live payments tested.
6. **App Review account limitations.** A dedicated non-admin review login was created and native password login/role denial verified. Credentials are kept outside the repository at C:/Users/The-s/.codex/private/captro-app-review.json. Existing phone-verification gates were not bypassed; full review-device onboarding/posting still needs verification. No review submission was made.

The admin dependency advisory found in this pass was fixed. GitHub still reports advisories on the default branch; this is not a whole-repository dependency clearance.

## Metadata sources

Apple age-rating definitions: https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/
Apple age-rating setup: https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating/

## TestFlight

Archive run 44937778443 passed compilation, signing/authentication validation and IPA export. Its upload was correctly stopped by the old database-policy validator after the restrictive RLS migration. Retry run 44939738811 uses that exact signed IPA, with identical native source tree bb50de062fd062d79ece528bcb61cef0f934aa06 and the updated live security validator. Upload succeeded in retry run 44939738811. Apple status run 44940297314 confirmed **1.0.1 (769.1)**: upload COMPLETE, processing VALID, not expired, internalBuildState IN_BETA_TESTING, assigned to the existing internal groups **Captro private** and **Captro private2**, both with automatic distribution. This is available to those testers; it is not a public App Store release. Open TestFlight → Captro → Update and check build 769.1. No simulator validation is claimed. Apple returned only an SDK advisory for April 2027; it did not reject this upload.

## Exact changed files

Repository: `C:/Users/The-s/AppData/Local/Temp/captro-app-polish-20261119`

Branch: `feature/notes-inline-threads-20261120`. Paths below are relative to that repository, compared with starting native release revision `be58d53`.

```text
.github/workflows/admin-web-deploy.yml
.github/workflows/native-ios-testflight.yml
admin-web/package-lock.json
admin-web/src/Console.tsx
admin-web/src/api.ts
admin-web/tests/console.browser.mjs
backend-cf/scripts/staging-launch-security.mjs
backend-cf/scripts/stripe-sandbox-runtime.mjs
backend-cf/scripts/verify-tea-release.mjs
backend-cf/src/admin-console.ts
backend-cf/src/age-consent.ts
backend-cf/src/index.ts
backend-cf/src/tea-clubs.ts
backend-cf/src/tea-conversations.ts
backend-cf/src/tea-safety.ts
backend-cf/tests/admin_console.test.mjs
backend-cf/tests/helpers/native-ui-contract.mjs
backend-cf/tests/security_boundaries.test.mjs
backend-cf/tests/security_schema_gate.test.mjs
backend-cf/tests/tea-clubs.test.mjs
backend-cf/tests/tea-safety.test.mjs
docs/notes-spacing-tabs-20261120.txt
docs/releases/2026-11-21-readiness.md
docs/releases/2026-11-21-store-metadata-draft.json
ios_native/MIRA/LayoutUITests/EditorialMenuTests.swift
ios_native/MIRA/LayoutUITests/FavoritesTests.swift
ios_native/MIRA/LayoutUITests/HomeFullBleedTests.swift
ios_native/MIRA/LayoutUITests/NativeConsistencyTests.swift
ios_native/MIRA/LayoutUITests/NativePolishTests.swift
ios_native/MIRA/LayoutUITests/NotesRootTests.swift
ios_native/MIRA/LayoutUITests/TeaClubTests.swift
ios_native/MIRA/LayoutUITests/TeaConversationTests.swift
ios_native/MIRA/LayoutUITests/TeaInlineReplyTests.swift
ios_native/MIRA/LayoutUITests/TeaNoteTests.swift
ios_native/MIRA/LayoutUITests/TeaTests.swift
ios_native/MIRA/Sources/MIRANative/App/MIRANativeRootView.swift
ios_native/MIRA/Sources/MIRANative/Components/CaptroFavoriteButton.swift
ios_native/MIRA/Sources/MIRANative/Components/CaptroTeaInterestControl.swift
ios_native/MIRA/Sources/MIRANative/Components/MIRAReportSheet.swift
ios_native/MIRA/Sources/MIRANative/Screens/CaptroTeaClubView.swift
ios_native/MIRA/Sources/MIRANative/Screens/CaptroTeaConversationsView.swift
ios_native/MIRA/Sources/MIRANative/Screens/CaptroTeaView.swift
ios_native/MIRA/Sources/MIRANative/Screens/MainFeedView.swift
ios_native/MIRA/Sources/MIRANative/Services/CaptroFavoritesStore.swift
ios_native/MIRA/Sources/MIRANative/Services/CaptroTeaNotesState.swift
ios_native/MIRA/Tests/MIRANativeTests/CaptroFavoritesTests.swift
ios_native/MIRA/Tests/MIRANativeTests/CaptroTeaNotesStateTests.swift
scripts/app-store/launch-readiness-audit.mjs
scripts/app-store/prepare-review-account.mjs
scripts/app-store/security-schema-checks.sql
supabase/migrations/20261121172516_tea_report_and_block_safety.sql
supabase/migrations/20261121190047_club_block_read_boundary.sql
```
