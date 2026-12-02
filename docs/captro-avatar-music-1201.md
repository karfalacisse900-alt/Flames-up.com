# Captro avatar, Home audio and music favorites — 2026-12-01

## Changes
- Exact 20 supplied avatar PNGs bundled unchanged, with separate paper masks and Original/cream/sage/sky/lilac/blush/sand previews.
- Single-photo system picker, circular pan/zoom preview; choices remain local until Edit Profile Save. A single PNG carries the final artwork and background through the existing profile update API.
- Home detail route disables comment presentation and comment reads; shared detail defaults and Notes replies remain intact. Removed the legacy Home card comment action.
- First-page media/audio preparation starts before feed disk persistence. Already-positioned players survive delayed readiness/preroll; the active owner is excluded from duplicate warming.
- Music Favorites use fresh reads, account-scoped durable snapshots and mutation revisions. Refresh failures retain saved tracks and show retry instead of a false empty state.

## Verified
- All 20 source PNGs are byte-identical to the ZIP. Mask alpha excludes transparent corners. Visually reviewed all 20 sage previews. See avatar-artwork-verification-1201.json.
- Staging run 46799444879: actual supplied PNG uploaded, saved, reopened and read by a second ordinary account. Synthetic asset and disposable accounts cleaned up.
- Same staging run: real Audius favorite persisted across a fresh sign-in, was absent from the other account, and was removable.
- Host refresh and actual Tea model checks passed after updating their stale test-only adapters. Debug/test-target and optimized Release compilation passed in run 46799013539. The final picker reset correction also compiled in the signed archive.

## Not claimed
- No simulator was launched. No physical iPhone was connected; first-audible timing on Wi-Fi/cellular, gestures, audible sync, mute and rapid scrolling are not device-verified.
- New iOS regression tests are being compiled, not executed. Staging profile checks verify the API, not the native picker gestures or its rendered recoloring.
- Avatar/background is shared as the rendered PNG. The picker remembers the selected preset/color locally for that saved URL; a second device receives the picture, not editable preset metadata.
- No production backend changes, historical comment deletions, or public App Store submission in this batch.

## Delivered
- TestFlight 1.0.1 (900.1), source 14b15dff, signed upload run 46801802575 succeeded.
- Apple status run 46999205427 confirmed VALID / IN_BETA_TESTING in Captro private and Captro private2 on December 2.
- No simulator executed and no public release submitted. Physical-iPhone checks above remain open.
