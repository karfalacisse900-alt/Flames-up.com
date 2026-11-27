#!/usr/bin/env bash
set -euo pipefail

device=${1:?Missing simulator device ID}
fixtures="$GITHUB_WORKSPACE/backend-cf/tests/fixtures/photo-framing"
xcrun simctl install "$device" "$RUNNER_TEMP/PolishBuild/Build/Products/Debug-iphonesimulator/Captro.app"
container=$(xcrun simctl get_app_container "$device" com.captro.app data)
mkdir -p "$container/Documents"
cp "$fixtures/portrait.jpg" "$container/Documents/presentation-photo.jpg"
cp "$fixtures/landscape.jpg" "$container/Documents/presentation-photo-2.jpg"
cp "$GITHUB_WORKSPACE/ios_native/MIRA/ValidationMedia/composer-clip.mp4" "$container/Documents/presentation-video.mp4"
