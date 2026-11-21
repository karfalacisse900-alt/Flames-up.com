# Captro release readiness — November 21, 2026

The requested release is an internal TestFlight update. No public App Store submission, new payment activation, billing change, or production-media deletion is authorized/performed.

## Changes

- Ported the user's attached patch onto the current release branch: Home Tea shortcut removed; Notes filters are All, Clubs, Events, Nearby; Home Favorites and Notes +/- update immediately with a serialized last-intent writer. Collections and private Favorite semantics remain.
- Added exact-item reporting/blocking entry points to Notes, individual/general/inline replies and Club messages, using the existing report sheet and admin queue.
- Versioned admin operations now remove the exact reported Note/reply/message, retaining records and auditable decisions. Reason, actor role, optimistic version and idempotency checks remain enforced. Legacy admin write routes remain disabled.
- Club reads filter blocked/inactive members from history, quoted text, pins, saved links and unread indicators. Legacy group reads also filter blocked senders before pagination; block-list lookup no longer truncates after 50 relationships.
- Tea text writes use the existing objectionable-text screen. Rejected content is not published; moderation-service failure returns a retryable error instead of pretending success.
- New-account creation requires the existing current 16+ consent. Existing accounts remain usable; this is not age verification.

## Evidence

- Backend suite: 470/470 passing locally; CI release workflow also passed typechecking/tests, security schema, financial readiness boundaries, and Worker dry compile.
- Admin production build: passed. Current versioned removal tests cover ordinary/support denial, exact target, safe replay, and stale versions.
- Real staging, run 44936524423: two disposable Supabase accounts plus signed-out requests against the candidate Worker. Passed DM/private-media *record* isolation, Note ownership, admin denial, exact Note/reply reporting, moderator removal/replay/stale-version rejection, deletion reauthentication, immediate content hiding, old-session rejection. Disposable content cleanup attempted in finally; no customer records used.
- Club PostgreSQL tests passed bidirectional ordinary-member blocks for history, quotes, pins, saved links, direct targets and inactive accounts.
- Production database functions were compared with repository originals before replacement; no newer function changes overwritten. Additive safety migration applied through Supabase migration tool.
- API deployment 44937216056: preserved binding hash 1301827a84a80cfca3d2dca6ee31e08e346a1d2a4125da2e603c849f2a21f33a. No Stripe/payment activation variables changed. Support/free/paid Club and historical financial systems retained.
- Admin dashboard deployment 44937219037 succeeded.

## Public-release blockers / limits

1. **Stream retention unresolved.** Actual Cloudflare notice warns of permanent video deletion November 27, 2026 after subscription expiry. Billing-read request returns HTTP 403. Five existing clips return HTTP 200 master and child playlists; that is not a decoder test, backup verification, new-upload test, or proof the warning is cleared. No new video upload was attempted while storage safety is unresolved. Do not release publicly until the subscription/retention state and backup coverage are verified.
2. **Permanent deletion unverified.** Current cleanup requires CAPTRO_ACCOUNT_CLEANUP_MANIFEST=verified-v1. It is not enabled without a reviewed cross-store inventory and financial-retention policy. Account hiding/session denial passed, but the advertised 30-day permanent cleanup was not proven. Do not enable destructive cleanup blindly.
3. **Store metadata still needs publication approval/review.** Intended minimum is 16+, but live rating currently has no override. Captro.app fails to load; verified replacement support/privacy/terms pages return HTTP 200. Draft corrections are in the adjacent JSON. Existing live listing was not published or changed. Privacy labels need reconciliation against the actual service inventory; a manifest alone is not a completed privacy review.
4. **Private media byte delivery not verified.** Staging proved record/API authorization only. Cross-account CDN/R2/signed URL tests remain required.
5. **No physical-iPhone or simulator validation performed in this pass.** Native archive/Apple processing status must be recorded below. Swift optimistic-state regression tests were updated but not executed on an Apple runtime. No live payments tested.
6. **Dependency audit:** admin install reports one high-severity dependency advisory; assess and update before public release. Do not describe the app as ready for public users yet.

## Metadata sources

Apple age-rating definitions: https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/
Apple age-rating setup: https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating/

## TestFlight

Pending native archive and Apple processing verification. Build number must be confirmed, not inferred from a workflow run.
