"""Developer ID requirements shared by Orbit's Mac disk image builders."""
import argparse
import os
from pathlib import Path
import re
import subprocess

TEAM = "3DGB376AF8"
PRODUCTS = {
    "Orbit.app": "com.yifan117.Orbit",
    "Orbit Utilities.app": "com.yqsoftware.utilities",
    "Orbit Storage.app": "com.yqsoftware.OrbitStorage",
    "Orbit Markup.app": "com.yqsoftware.OrbitMarkup",
}


def product(app):
    if os.environ.get("ORBIT_TEAM_ID", TEAM) != TEAM:
        raise ValueError("Expected the Orbit Apple Developer team.")
    if app.name not in PRODUCTS or app.is_symlink():
        raise ValueError("Expected an Orbit app bundle.")
    return PRODUCTS[app.name]


def signing_identity():
    # Resolve a unique valid key, including after certificate renewal.
    requested = os.environ.get("SIGN_IDENTITY")
    listing = subprocess.check_output(
        ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True)
    found = []
    for digest, name in re.findall(r'([0-9A-Fa-f]{40}) "([^"]+)"', listing):
        if name.startswith("Developer ID Application: ") and name.endswith(f" ({TEAM})"):
            if requested is None or requested == name or requested.upper() == digest.upper():
                found.append(digest)
    if len(set(found)) != 1:
        raise ValueError("Select one valid Orbit Developer ID Application certificate with SIGN_IDENTITY.")
    return found[0]


def verify(item, identifier):
    if item.is_symlink() or not item.exists():
        raise ValueError(f"Missing or linked signing target: {item}")
    requirement = (
        'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
        f' and certificate leaf[subject.OU] = "{TEAM}" and identifier "{identifier}"')
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep",
                    "-R=" + requirement, str(item)], check=True)
    info = subprocess.check_output(["/usr/bin/codesign", "-dvvv", str(item)],
                                   stderr=subprocess.STDOUT, text=True)
    if not re.search(r"^Timestamp=.+$", info, re.MULTILINE):
        raise ValueError(f"Missing secure timestamp: {item}")


def sign_image(image, identifier, identity):
    subprocess.run(["/usr/bin/codesign", "--timestamp", "--identifier", identifier,
                    "--sign", identity, str(image)], check=True)
    verify(image, identifier)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--image", type=Path)
    args = parser.parse_args()
    bundle_id = product(args.app)
    verify(args.app, bundle_id)
    if args.image:
        verify(args.image, bundle_id + ".Installer")
