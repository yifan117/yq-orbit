#!/usr/bin/env python3
"""Build Finder's drag-to-Applications layout without GUI scripting."""
import argparse
from pathlib import Path
import subprocess
import tempfile

import dmgbuild

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--app", type=Path, required=True)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
app = args.app.resolve()
if app.name != "Orbit.app" or not (app / "Contents/Info.plist").is_file():
    raise ValueError("Expected a packaged Orbit.app")
args.output.parent.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(prefix="orbit-dmg-art-") as artwork:
    subprocess.run(["swift", str(root / "Scripts/dmg-background.swift"), artwork], check=True)
    dmgbuild.build_dmg(str(args.output.resolve()), "Orbit", settings={
        "format": "UDZO", "filesystem": "HFS+", "files": [str(app)],
        "symlinks": {"Applications": "/Applications"},
        "icon": str(root / "Resources/Orbit.icns"),
        "background": str(Path(artwork) / "background.png"),
        "window_rect": ((200, 150), (620, 400)), "default_view": "icon-view",
        "icon_locations": {"Orbit.app": (170, 195), "Applications": (470, 195)},
        "icon_size": 100, "text_size": 14, "show_icon_preview": False,
        "show_toolbar": False, "show_sidebar": False, "show_status_bar": False,
        "show_pathbar": False, "arrange_by": None,
    })
