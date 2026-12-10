"""Check the selected toolchain or Captro's actual built Info.plist before upload."""
import plistlib
import re
import subprocess
import sys
import zipfile
from pathlib import Path


def verify_toolchain():
    version = subprocess.check_output(["xcodebuild", "-version"], text=True).strip()
    sdk = subprocess.check_output(
        ["xcrun", "--sdk", "iphoneos", "--show-sdk-version"], text=True
    ).strip()
    print(f"{version}\niPhoneOS SDK {sdk}")
    xcode = re.match(r"^Xcode (\d+)", version)
    if not xcode or int(xcode[1]) < 27 or int(sdk.split(".")[0]) < 27:
        raise SystemExit("Select Xcode 27 or later with the iOS 27 SDK or later.")


def verify_product(path):
    if path.suffix == ".ipa":
        with zipfile.ZipFile(path) as ipa:
            info = plistlib.loads(ipa.read("Payload/Captro.app/Info.plist"))
    else:
        with path.open("rb") as file:
            info = plistlib.load(file)
    if info.get("CFBundleIdentifier") != "com.captro.app":
        raise SystemExit("Expected Captro's iPhone application.")
    sdk = str(info.get("DTSDKName", ""))
    xcode = str(info.get("DTXcode", ""))
    minimum = info.get("MinimumOSVersion")
    print(f"{path.name}: {sdk} ({info.get('DTSDKBuild')}), DTXcode {xcode}, minimum iOS {minimum}")
    if minimum != "17.0":
        raise SystemExit("The SDK migration must preserve Captro's minimum iOS version of 17.0.")
    version = re.fullmatch(r"iphoneos(\d+)(?:\.\d+)*", sdk)
    if not version or int(version[1]) < 27 or not xcode.isdecimal() or int(xcode) < 2700:
        raise SystemExit("Built product requires Xcode 27+ and the iPhoneOS 27+ SDK.")


if __name__ == "__main__":
    if len(sys.argv) == 1:
        verify_toolchain()
    else:
        for argument in sys.argv[1:]:
            verify_product(Path(argument))
