# Captro polish regression contract

Keep these behaviors when editing shared media, composer, or detail views:

- Home stamps size to their text and author/music row; no fixed empty card area.
- Cover writing belongs on Home media only. Details must neither overlay it nor reuse it as caption/title, including legacy posts without creationIntent.
- Home Create Post tools: Gallery, Camera, Edit, Music. No Location button. Preserve activity location fields.
- Prepared soundtrack ownership transfers without recreating the player or waiting for optional preroll. Preloading stays silent; only the active post plays.
- Preserve photo loops, saved segment starts, video-length soundtracks, and mute in full media.
- Home details never load comments. Notes replies remain independent.
- Music favorites survive failed refreshes and remain scoped to the account.

December 2 batch: code changes and unit coverage added; native device compilation requested without simulator. Physical iPhone visual checks and first-audible timing remain unverified. Do not substitute player-ready timestamps for audible measurements.

## Private delivery

- TestFlight 1.0.1 (903.1), app source `5da0dee4`, uploaded in run 47002407132.
- Apple status run 47004812034: VALID, IN_BETA_TESTING, Captro private and Captro private2.
- Signed archive/export and upload passed. AVFoundation soundtrack checks and live API/schema prerequisites passed.
- Debug app and regression target compiled without a simulator in run 47002403278; additional optimized Release compilation passed. Run 47002403278 completed successfully.
- `f5a3925d` corrects only the legacy test fixture media attachment; app sources match the uploaded build.
- No physical iPhone timing or visual acceptance was performed. Newly added XCTest cases were not executed; compilation is not runtime proof.
