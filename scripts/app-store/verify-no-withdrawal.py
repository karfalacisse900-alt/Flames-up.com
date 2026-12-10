"""Check the shipping Captro IPA for its retired cash withdrawal implementation."""
import plistlib
import sys
from zipfile import ZipFile


def verify(ipa_path):
    app = "Payload/Captro.app/"
    markers = (
        "CaptroWithdrawView",
        "CaptroPayoutOnboardingCoordinator",
        "Withdrawal amount in dollars",
        "/creator/payouts",
        "/commerce/payout-account/session",
        "StripeConnect.bundle",
    )
    # Swift symbols, URL literals, and localization resources can survive independently.
    encoded = {marker: (marker.encode(), marker.encode("utf-16-le"),
                        marker.encode("utf-16-be")) for marker in markers}
    with ZipFile(ipa_path) as ipa:
        info = plistlib.loads(ipa.read(app + "Info.plist"))
        if info["CFBundleIdentifier"] != "com.captro.app":
            raise SystemExit("Expected Captro's application bundle.")
        if not ipa.getinfo(app + info["CFBundleExecutable"]).file_size:
            raise SystemExit("Missing app executable.")
        findings = set()
        for entry in ipa.infolist():
            if entry.is_dir() or not entry.filename.startswith(app):
                continue
            data = ipa.read(entry)
            for marker, variants in encoded.items():
                if marker in entry.filename or any(value in data for value in variants):
                    findings.add((entry.filename, marker))
    if findings:
        for filename, marker in sorted(findings):
            print(f"{filename} contains {marker}", file=sys.stderr)
        raise SystemExit("Captro's release contains retired withdrawal code or resources.")
    print(f"Verified packaged build {info['CFBundleVersion']} has no known cash withdrawal implementation markers.")


if __name__ == "__main__":
    verify(sys.argv[1])
