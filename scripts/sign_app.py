"""Build ad-hoc by default; preserve an explicitly selected signing certificate."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PIN = ROOT / "target/signing-identity.json"
BUNDLE_ID = "io.barbar.Barbar"


def run(*args):
    return subprocess.run(args, check=True, text=True, capture_output=True)


def identities(keychain=None):
    args = ["security", "find-identity", "-v", "-p", "codesigning"]
    if keychain:
        args.append(keychain)
    return dict(re.findall(r'\b([0-9A-F]{40}) "((?:Apple Development|Developer ID Application):[^"\n]+)"', run(*args).stdout))


def select_identity(available, requested, pinned):
    if requested:
        matches = [fingerprint for fingerprint, name in available.items() if requested in (fingerprint, name)]
        if len(matches) != 1:
            raise ValueError("Signing identity is missing or ambiguous. Use a certificate fingerprint from security find-identity -v -p codesigning.")
        return matches[0]
    if pinned:
        if pinned["identity"] not in available:
            raise ValueError("The saved signing certificate is unavailable. Restore it, or explicitly choose BARBAR_SIGNING_IDENTITY. Refusing to change app identity.")
        return pinned["identity"]
    return "-"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--identity", default=os.environ.get("BARBAR_SIGNING_IDENTITY"))
    parser.add_argument("--keychain")
    parser.add_argument("--release", action="store_true")
    parser.add_argument("--team")
    parser.add_argument("--adhoc", action="store_true")
    args = parser.parse_args()
    with (args.app / "Contents/Info.plist").open("rb") as source:
        if plistlib.load(source).get("CFBundleIdentifier") != BUNDLE_ID:
            raise ValueError("Unexpected app bundle identifier")
    if args.adhoc and (args.release or args.identity):
        raise ValueError("Ad-hoc signing cannot be combined with a release or signing identity")
    if args.release and (not args.identity or not args.team):
        raise ValueError("Releases require an explicit Developer ID identity and Team ID")
    pinned = json.loads(PIN.read_text()) if PIN.exists() and not args.release and not args.adhoc else None
    available = identities(args.keychain) if not args.adhoc and (args.identity or pinned) else {}
    identity = "-" if args.adhoc else select_identity(available, args.identity, pinned)
    adhoc = identity == "-"
    if args.release and not available[identity].startswith("Developer ID Application:"):
        raise ValueError("Release signing requires Developer ID Application, not a development certificate")
    command = ["codesign", "--force", "--sign", identity, "--identifier", BUNDLE_ID]
    if args.keychain:
        command += ["--keychain", args.keychain]
    if args.release:
        command += ["--options", "runtime", "--timestamp", "--entitlements", str(ROOT / "native/Barbar.entitlements")]
    else:
        command += ["--timestamp=none"]
    run(*command, str(args.app))
    run("codesign", "--verify", "--strict", str(args.app))
    result = run("codesign", "-d", "-r-", "--verbose=2", str(args.app))
    details = result.stdout + result.stderr
    requirement = next(line.lstrip("# ").removeprefix("designated => ") for line in details.splitlines() if line.lstrip("# ").startswith("designated => "))
    if not adhoc:
        if "cdhash " in requirement or "anchor apple" not in requirement or "TeamIdentifier=not set" in details:
            raise ValueError("The signature does not have a stable certificate-backed identity")
        if args.release and f"TeamIdentifier={args.team}\n" not in details:
            raise ValueError("Signed app Team ID does not match the release Team ID")
        if pinned and not args.identity and pinned["requirement"] != requirement:
            raise ValueError("App identity changed unexpectedly. Refusing to accept the new signature.")
        if not args.release:
            PIN.parent.mkdir(parents=True, exist_ok=True)
            temporary = PIN.with_suffix(".tmp")
            temporary.write_text(json.dumps({"identity": identity, "requirement": requirement}, indent=2) + "\n")
            temporary.replace(PIN)
    print("Verified ad-hoc build (permissions may reset after updates)." if adhoc else f"Verified stable signature: {available[identity]}")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError, StopIteration) as error:
        raise SystemExit(f"Signing failed: {getattr(error, 'stderr', None) or error}")
