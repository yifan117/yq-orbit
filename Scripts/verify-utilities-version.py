"""Check the signed companion version before embedding it in Orbit."""
import plistlib
import re
import sys
from pathlib import Path


def verify(host, companion):
    version = host["CFBundleShortVersionString"]
    build = host["CFBundleVersion"]
    label = host["CFBundleGetInfoString"].split(" · ", 1)[0]
    match = re.fullmatch(rf"Orbit {re.escape(version)}(?: Beta (\d+(?:\.\d+)*))? \({re.escape(build)}\)", label)
    if not match:
        raise ValueError("Orbit's version label does not match its version and build")
    if match[1]:
        version += "-beta." + match[1]
    if (companion["CFBundleShortVersionString"], companion["CFBundleVersion"]) != (version, build):
        raise ValueError(f"Rebuild Orbit Utilities for {version} (build {build}) before signing Orbit")


if __name__ == "__main__":
    verify(*(plistlib.loads(Path(path).read_bytes()) for path in sys.argv[1:]))
