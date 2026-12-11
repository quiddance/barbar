"""Verify two different app versions satisfy the same signing requirement."""
import argparse
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    result = subprocess.run(args, check=True, capture_output=True, text=True)
    return result.stdout + result.stderr


def signature(app):
    details = run("codesign", "-d", "-r-", "--verbose=4", str(app))
    requirement = next(line.removeprefix("designated => ") for line in details.splitlines() if line.startswith("designated => "))
    digest = next(line for line in details.splitlines() if line.startswith("CDHash="))
    return requirement, digest


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path)
args = parser.parse_args()
with tempfile.TemporaryDirectory(prefix="barbar-signing-upgrade-") as directory:
    apps = []
    for version in ("1", "2"):
        app = Path(directory) / version / "Barbar.app"
        shutil.copytree(args.app, app)
        info = app / "Contents/Info.plist"
        data = plistlib.loads(info.read_bytes())
        data["CFBundleVersion"] = version
        info.write_bytes(plistlib.dumps(data))
        run("python3", str(ROOT / "scripts/sign_app.py"), str(app))
        apps.append(app)
    first, second = map(signature, apps)
    assert first[0] == second[0], "Upgrade changed the app identity"
    assert first[1] != second[1], "Test versions must have distinct code-directory hashes"
    for app in apps:
        run("codesign", "--verify", "--strict", "-R", "=" + first[0], str(app))
        run("codesign", "--verify", "--strict", "-R", "=" + first[0], str(app / "Contents/MacOS/barbar"))
    print("Passed: two different versions and their Bluetooth-helper executable satisfy the same certificate-backed requirement.")
