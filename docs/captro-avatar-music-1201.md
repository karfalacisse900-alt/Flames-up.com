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
- Host refresh and actual Tea model checks passed after updating their stale test-only adapters. iOS compile still pending at this checkpoint.

## Not claimed
- No simulator was launched. No physical iPhone was connected; first-audible timing on Wi-Fi/cellular, gestures, audible sync, mute and rapid scrolling are not device-verified.
- New iOS regression tests are being compiled, not executed. Staging profile checks verify the API, not the native picker gestures or its rendered recoloring.
- Avatar/background is shared as the rendered PNG. The picker remembers the selected preset/color locally for that saved URL; a second device receives the picture, not editable preset metadata.
- No production backend changes, historical comment deletions, or public App Store submission in this batch.
