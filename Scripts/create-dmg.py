#!/usr/bin/env python3
"""Create a signed Orbit disk image without publishing or submitting to Apple."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import tempfile

import dmgbuild
from dmg_signing import product, sign_image, signing_identity, verify


def build(app, output):
    bundle_id = product(app)
    verify(app, bundle_id)
    identity = signing_identity()
    app = app.resolve()
    root = Path(__file__).resolve().parents[1]
    if output.is_symlink() or output.suffix.lower() != ".dmg":
        raise ValueError("Expected a regular DMG output path.")
    with (app / "Contents/Info.plist").open("rb") as stream:
        icon = plistlib.load(stream)["CFBundleIconFile"]
    if Path(icon).name != icon:
        raise ValueError("Expected a bundled app icon.")
    if not icon.endswith(".icns"):
        icon += ".icns"
    output.parent.mkdir(parents=True, exist_ok=True)
    # Keep incomplete images private. Preserve the last good image on failure.
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".orbit-image-") as stage:
        image = Path(stage).resolve() / "Install.dmg"
        subprocess.run(["swift", str(root / "Scripts/dmg-background.swift"), stage, app.stem],
                       check=True)
        dmgbuild.build_dmg(str(image), app.stem, settings={
            "format": "UDZO", "filesystem": "HFS+", "files": [str(app)],
            "symlinks": {"Applications": "/Applications"},
            "icon": str(app / "Contents/Resources" / icon),
            "background": str(Path(stage).resolve() / "background.png"),
            "window_rect": ((200, 150), (620, 400)), "default_view": "icon-view",
            "icon_locations": {app.name: (170, 195), "Applications": (470, 195)},
            "icon_size": 100, "text_size": 14, "show_icon_preview": False,
            "show_toolbar": False, "show_sidebar": False, "show_status_bar": False,
            "show_pathbar": False, "arrange_by": None,
        })
        sign_image(image, bundle_id + ".Installer", identity)
        image.replace(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    build(args.app, args.output)
