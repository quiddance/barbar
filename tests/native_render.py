"""Compile the renderer checks against the native bridge produced by cargo test."""
from pathlib import Path
import platform
import subprocess

if platform.system() == "Darwin":
    root = Path(__file__).resolve().parents[1]
    library = max((root / "target/debug/build").glob("barbar-*/out/libbarbar_native.a"), key=lambda p: p.stat().st_mtime)
    output = root / "target/native-render-checks"
    frameworks = "AppKit QuartzCore IOKit CoreAudio SystemConfiguration CoreWLAN ApplicationServices CoreMedia CoreVideo Carbon CoreBluetooth IOBluetooth CoreLocation".split()
    subprocess.run(["clang", "-fobjc-arc", "-Wno-unused-parameter", "-mmacosx-version-min=13.0",
                    str(root / "tests/native_render.m"), str(library),
                    *[arg for name in frameworks for arg in ("-framework", name)], "-o", str(output)], check=True)
    subprocess.run([str(output)], check=True)
