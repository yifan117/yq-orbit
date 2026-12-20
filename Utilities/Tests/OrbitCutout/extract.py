# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration
print(declaration("Tests/TestSuite.swift", "final class TestSuite {"))

# Keep the production declaration in the scope of its fake collaborators.
# Single-line properties and case lists use the same unique-prefix contract.
for line in Path("Tests/OrbitCutout/Checks.swift").read_text().splitlines():
    if not line.strip().startswith("// Include "):
        print(line)
        continue
    name, prefix = line.split("// Include ")[1].split(" ", 1)
    path = f"Sources/YQUtilities/Services/Notch/Notch{name}.swift"
    indent = "    " if line.startswith(" ") else ""
    if prefix.startswith(("static let ", "private static let ", "case ", "var isLevel:")):
        match, = [s for s in Path(path).read_text().splitlines() if s.startswith(indent + prefix)]
        print(match)
    else:
        print(declaration(path, indent + prefix))
