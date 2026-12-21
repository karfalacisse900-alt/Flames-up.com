#!/bin/bash
# Run the Foundation-only Notes and Story regression tests on a Mac without booting iOS.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=ios_native/MIRA
app="$root/Sources/MIRANative"
target="$work/Sources/MIRANative"
mkdir -p "$target" "$work/Tests/MIRANativeTests"
cat > "$work/Package.swift" <<'EOF'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "NotesChecks", platforms: [.macOS(.v13)], targets: [
  .target(name: "MIRANative"), .testTarget(name: "MIRANativeTests", dependencies: ["MIRANative"])
])
EOF
cp "$app/Models/CaptroNotificationTarget.swift" "$app/Models/CaptroActivityCreation.swift" "$app/Models/CaptroListingInterest.swift" "$target/"
cp "$app/Models/CaptroNotesFilter.swift" "$app/Services/CaptroStoryExpiry.swift" "$target/"
cp "$root/Tests/MIRANativeTests/CaptroActivityCreationTests.swift" "$root/Tests/MIRANativeTests/CaptroNotesNavigationTests.swift" "$work/Tests/MIRANativeTests/"
# Compile the shipping Story declarations without the unrelated iOS model dependencies.
{
  echo 'import Foundation'
  sed -n -E '/^func captroTeaDate\(/,/^}/p' "$app/Models/CaptroTeaConversation.swift"
  sed -n -E '/^struct (CaptroOpenCall|CaptroCallDraft)[ :]/,/^}/p' "$app/Screens/CaptroOpenCall.swift"
  sed -n -E '/^private indirect enum CaptroJSONValue[ :]/,/^}/p' "$app/Models/MIRAModels.swift"
  for name in MIRANotification MIRAMessage FlexibleJSONText MIRAUsernameRules FlexibleBool MIRAStoryLinkedItem MIRAStatusPreview MIRAStoryGroup; do
    sed -n -E "/^public (struct|enum) $name[ :]/,/^}/p" "$app/Models/MIRAModels.swift"
  done
} > "$target/Stories.swift"
swift test --package-path "$work" --filter 'CaptroNotesNavigationTests|CaptroActivityCreationTests'
