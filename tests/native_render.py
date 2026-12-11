"""Compile the renderer checks against the native bridge produced by cargo test."""
from pathlib import Path
import platform
import subprocess

if platform.system() == "Darwin":
    root = Path(__file__).resolve().parents[1]
    library = max((root / "target/debug/build").glob("barbar-*/out/libbarbar_native.a"), key=lambda p: p.stat().st_mtime)
    frameworks = "AppKit EventKit QuartzCore IOKit CoreAudio SystemConfiguration CoreWLAN ApplicationServices CoreMedia CoreVideo CoreText Carbon CoreBluetooth IOBluetooth CoreLocation".split()
    for name in ("native_render", "native_autosave", "native_utilities", "native_thermal", "native_popover", "native_wm", "native_wm_close", "native_wm_rules"):
        output = root / "target" / (name + "-checks")
        subprocess.run(["clang", "-fobjc-arc", "-Wno-unused-parameter", "-mmacosx-version-min=13.0",
                        str(root / "tests" / (name + ".m")), str(library),
                        *[arg for framework in frameworks for arg in ("-framework", framework)], "-o", str(output)], check=True)
        subprocess.run([str(output)], check=True)
