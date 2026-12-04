# Captro pre-publish review — December 3, 2026

## Decision: NO-GO

Reference: TestFlight 1.0.1 (903.1), app source 5da0dee4. Apple read-only check confirms VALID / IN_BETA_TESTING in both private groups. Review changes are on review/prepublish-903-1203 at 36d5c95e; they are not in 903.1. No production deployment, data migration, TestFlight upload or App Store submission was performed in this review.

Production Worker reports version 7ce0ba6d-d34d-49a2-86d9-d6292da82c41, annotation Notes publishing fallback c6bda04471f355951778b584e82e3bb39924a8a7. A complete source-to-deployed-bundle equivalence was not established. Staging runs the review checkout locally against the isolated staging project, not production.

## Confirmed defects and changes

1. Home Location was removed visually, but restored selectedPlace and broad location still entered CreatePostBody and category signals. Submission now scopes selectedPlace to activity creation, omits broad location/source/visibility for Home, and excludes hidden legacy event/commerce venue payloads. Local draft text/media/location snapshots are not deleted. Venue inputs remain available for activities. Source regression coverage added; an actual upgraded iPhone draft/request capture remains required.
2. Profile picture preview clipped to a circle, while renderer exported the whole square. New exporter clips the graphics context before drawing and saves PNG; outer Edit Profile Save already uploads that PNG. Marker/corner-alpha XCTest added. It has not been executed on iPhone. A newer Photos selection invalidates prior result/error delivery; confirmation is disabled during selection loading. Existing photo changes only after successful profile API save. Second-account review of the newly rendered bytes remains required.
3. Monitoring hid numeric samples. Output now exposes checkedAt, sample window, sample counts and Notes HTTP status separately. Tested freshness evaluator detects missing/older-than-45-minute evidence. It is not an independently scheduled watchdog; detecting a stopped scheduler still needs an external observer. No production logging increased.
4. Five source-contract checks expected retired behavior (Location toolbar, Details cover text, older crop API/picker). Updated to the agreed current behavior; maintained crop/fullscreen/Story constraints. These checks are not visual or runtime proof.
5. Staging spam burst straddled the fixed-minute boundary. Probe now starts early enough and rejects cross-window evidence. The limiter was not weakened or changed.

## Evidence

- Local full suite: 496 passed, 0 failed (including source guards and database tests). Initial result was 490/495 before stale expectations were reconciled.
- Staging run 47220540501: 14 passed. Real disposable accounts verified private DM/media denial, participant-only attachment bytes and revocation, Note edit/admin denial, public 290.1 Saves route compatibility, exact Note/reply reporting, moderator removal, Club block/history/pin protections, Club message report removal, rate limits, password recovery rejecting the old password, all four activity publishes and idempotent replay, deletion reauthentication/immediate hiding/old-session denial. Test accounts cleaned up by the probe.
- Staging does NOT prove permanent scheduled cleanup, external CDN privacy, Stream uploads, physical upgrade, or live payments. Payments remain off.
- Native final compile-only run: 47221125353. Completed successfully (Debug/test-target and optimized Release compilation). No simulator used; XCTest execution and physical acceptance remain open.
- Home route explicitly passes commentsEnabled:false. Detail model guards cache reads/fetches and UI/composer on that flag. Network capture still needed; Notes replies remain separately implemented.

## Production and release blockers

- Production audit table: service_role still has UPDATE, DELETE, TRUNCATE as well as INSERT. No non-internal protection trigger exists. Existing append-only migration passes staging but is not deployed. No independent archive configured; do not use the media bucket as an archive.
- Permanent deletion cleanup is explicitly unverified and the production cleanup gate remains blocked. Immediate hiding is not permanent deletion.
- Private/Only-me video provider playback, expired sessions and exhaustive role revocation matrix not proven on the deployed candidate. Stream subscription inspection returns HTTP 403 10000; sampled public manifests/segments returning 200 do not prove private playback protection or storage billing.
- No physical iPhone available: no audible timings, Wi-Fi/cellular comparison, fresh install/in-place upgrade, marker photo check, carousel transitions, keyboard/layout, delayed-source mixed-feed test, or full day-one UI journey completed. Do not report these as passing.
- Read-only App Store API shows only 1.0 READY_FOR_SALE with build 290.1. No 1.0.1 review version/build selection found. Public name Captroo, subtitle Share real moments, rating 4+. App signup/terms require 16+ attestation; this is not verified age assurance. Questionnaire shows no age override and null sharedLocation/dating/socialMedia entries. Complete accurate questionnaire and privacy reconciliation before submission.
- Store marketing/support point to https://captro.app which failed fetch. Existing https://captro-site.pages.dev/support/, /legal/privacy/, /legal/terms/ returned 200.
- Privacy disclosures currently list coarse location, user content, contact info, identifiers and usage. Messages, diagnostics, precise activity venue/location handling and third-party services need a complete release mapping. No new label was submitted.
- Reviewer account, exact-candidate screenshots, and rights to offer/showcase selected music have not been verified. Audius availability alone is not rights clearance.

## Monitoring evidence

Last scheduled check: December 3 at 2:58:02 PM EST (19:58:02 UTC). Its 15-minute sample contained 0 sign-ins and 0 uploads; Notes HTTP had no browsing-unavailable alert, but the old logger did not expose the exact status. Prior run completed December 2 at 1:36:57 PM EST: about 25h21m between checks despite a 15-minute cron. At this review the last check was already stale.

Read-only 48-hour aggregation in 15-minute buckets observed 3 sign-ins and 9 uploads, 0 recorded errors. Most intervals had no samples. Sparse telemetry cannot demonstrate successful real use throughout the missed periods. No account IDs, message bodies, tokens or coordinates were queried.

## Approved store copy to retain (not submitted)

Name: Captro
Subtitle: Photos, videos & ideas
Description: Share photos and videos, and show people the things you make. In Notes, ask a question, share an idea, or suggest a plan and see who’s interested.

Screenshots remain pending from the final launch candidate: Share photos and videos; Show what you make; See who’s interested; Create Post where useful. Earlier supplied screenshots are references, not proof of the corrected candidate.

## Short physical acceptance checklist

1. Upgrade with a synthetic addressed Home draft: text/media retained; inspect outgoing JSON for zero hidden location/venue fields.
2. Marker photo: circular crop, rapid A/B selection, cancel, failed save, successful save; inspect delivered bytes from another account.
3. Same music post cold/warm on Wi-Fi/cellular: audible onset, selected trim, mute, fast scroll, background and tab changes.
4. Photo/photo, photo/video, video/photo manual and auto-swipes while loading more; no jumps/blank flashes.
5. Reopen loaded Home/Notes/activity details twice; no comment requests for Home; Notes replies and drafts retained.

## Subsequent authorized private delivery

On the user's subsequent request to update TestFlight, uploaded 1.0.1 (908.1) from 7ecde42d, native tree 3876e7009edf0ade4617d78e3d893d3597fc9c2d, through run 47222664684. Status run 47226055292 at December 3, 6:18 PM EST confirms VALID / IN_BETA_TESTING in Captro private and Captro private2. Native validation 47221125353 passed. This delivery does not resolve the production/public-release blockers above; no public submission or production API deployment occurred.

## App Store draft preparation — December 3 evening

User created an unsubmitted iOS draft numbered 1 (ID 2c9fde3d-7976-45ce-b950-656a3eb5a5f6). Through the signed-in App Store Connect browser session:

- Renamed that draft to 1.0.1; retained Prepare for Submission and selected manual release. No review submission, public release, or build selection performed.
- Saved subtitle Photos, videos & ideas and the exact approved description above. Removed obsolete promotional copy. Saved concise release notes about Home, Notes, drafts, media editing, and profile pictures.
- Replaced broken marketing/support URLs with https://captro-site.pages.dev/ and https://captro-site.pages.dev/support/. Existing privacy URL already points to https://captro-site.pages.dev/legal/privacy/.
- Updated missing feature declarations: Social Media yes; Social Media Disabled for Users Under 13 no (Apple explicitly requires Declared Age Range API use, not just signup attestation); Shared Location yes (activities expose intentional real-world venue/location data); Dating and Relationships no. Preserved other existing content answers, which still need final release reconciliation. Applied 16+ override and terms URL. UI reports 16+ in 173 regions and global 17+ on pre-26 systems, with regional exceptions.
- Apple rejected the name Captro as already used. Restored Captroo so the subtitle could save independently; requested an alternative from the owner. No trademark claim filed.
- Checked App Compliance: existing non-trader declaration preserved, not independently certified. Version page shows China mainland security-assessment and AIGC declaration notices; no filings invented or territory availability changed.
- App Accessibility has not been configured; no untested support claims made. Existing free price schedule preserved. No IAP/subscription, server-notification, shared-secret, Game Center, marketing campaign, or platform changes.
- Navigated away and reopened version page to verify exact description, URLs, 1.0.1 number, and disabled Save button. App Information showed 16+ after saving.

API automation could read status but Apple rejected metadata PATCH with HTTP 403 FORBIDDEN_ERROR: the existing key does not allow that request (run 47251417709). No permissions or credentials changed. Browser editing succeeded. The preparatory script is committed for review but must not be rerun with the unavailable Captro name; it cannot submit or release.

Still pending: available app name, final candidate screenshot/build/reviewer review, complete privacy and content-rights verification, applicable compliance decisions, physical accessibility/device checks, and the production safety blockers recorded above. TestFlight 908.1 remains available; this metadata work does not resolve those blockers.
