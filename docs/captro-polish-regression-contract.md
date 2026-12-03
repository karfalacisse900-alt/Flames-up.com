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
