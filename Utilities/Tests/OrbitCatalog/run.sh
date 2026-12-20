#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-catalog.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = Path("Sources/YQUtilities/Services")
bar = root / "CommandBar"
tests = Path("Tests/OrbitCatalog")
support = bar / "CommandBarSupport.swift"
links = bar / "CommandBarLinks.swift"
catalog = bar / "CommandBarCatalog.swift"

def members(path, *names):
    return "".join(declaration(str(path), "    " + name) for name in names)

Path(sys.argv[1]).write_text(
    (tests / "Fixture.swift").read_text()
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(str(catalog), "struct CommandBarEntry:")
    + declaration(str(root / "SystemInfo.swift"), "struct BatteryInfo:")
    + "".join(declaration(str(support), name) for name in [
        "struct CommandBarUse:", "enum CommandBarUsage ", "enum CommandBarQueryHabits ",
        ])
    + "enum CommandBarSearch {\n"
    + members(support, "static func normalized(", "static func strippingInvisibles(", "private static func isInvisible(")
    + "}\nextension Defaults {\n"
    + members(root.parent / "Core/Defaults.swift", "static func sanitizedMonitorMemoryMetric(")
    + "}\nextension MetricFormat {\n"
    + members(root / "Metrics/MetricFormat.swift", "static func selectedMemory<")
    + "}\n"
    + declaration(str(links), "struct CommandBarLink:")
    + declaration(str(links), "enum CommandBarLinkPlaceholder:")
    + "enum CommandBarLinks {\n"
    + members(links, "static func revealPath(")
    + "}\nextension CommandBarCatalog {\n"
    + members(catalog, "static func systemAnswerEntries(", "static func linkEntries(")
    + "}\n" + (tests / "Checks.swift").read_text())
PY

swiftc -swift-version 5 -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" \
    Tests/OrbitCatalogRegressionTests.swift Sources/YQUtilities/Services/Metrics/BatteryPowerSupport.swift \
    -o "$scratch/check"
"$scratch/check"
