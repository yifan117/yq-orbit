#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20: run diagnostics with no system services linked.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/storage.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

folder = "Sources/YQUtilities/Support/"
test = folder + "SelfTest.swift"
notch = folder + "NotchPresentationProbe.swift"
media = folder + "NotchMediaPresentationProbe.swift"
fixtures = Path("Tests/OrbitStorage/Fixtures.swift").read_text()
body = fixtures + "\n" + declaration("Tests/TestSuite.swift", "final class TestSuite")
body += declaration(folder + "Uninstaller.swift", "enum Uninstaller {")
body += declaration(test, "private enum TemperatureFamily")
diagnostics = declaration(test, "enum SelfTest {")
draw = declaration(test, "    private static func inkTouchesEdge(")
draw = draw.split("\n", 1)[1].rsplit("#sourceLocation", 1)[0].rstrip()
assert diagnostics.count(draw) == 1
body += diagnostics.replace(draw, "    private static func inkTouchesEdge(of image: NSImage) -> Bool { false }\n")
body += declaration(test, "enum SensorDump {")
body += declaration("Sources/YQUtilities/Services/Notch/NotchSupport.swift", "enum NotchQuickAccessSide:")
body += "enum Review {\n"
for name in ["struct MotionSamples", "struct Control", "static func matchesNativeFrame(", "static func followsDestination("]:
    body += declaration(notch, "    private " + name)
body += declaration(media, "    private struct Resize")
body += declaration(media, "    private static func first<")
body += Path("Tests/OrbitStorage/Checks.swift").read_text() + "\n}\n"
body += """
switch CommandLine.arguments.dropFirst().first {
case "uninstall": Uninstaller.runAndExit()
case "diagnose": SelfTest.runAndExit()
case "sensors": SensorDump.runAndExit()
default:
    let suite = TestSuite()
    Review.run(suite)
    suite.finish()
}
"""
Path(sys.argv[1]).write_text(body)
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
python3 -B - "$scratch/check" <<'PY'
import subprocess, sys
def check(flags, status, lines):
    result = subprocess.run([sys.argv[1], *flags.split()], capture_output=True, text=True)
    actual = result.stdout.splitlines()
    assert (result.returncode, actual) == (status, lines), (flags, result.returncode, actual, result.stderr)

check("diagnose", 0, ["SELFTEST OK"])
check("diagnose zero batteryOnly offline", 0, [
    "SELFTEST WARNING: memory usage unavailable", "SELFTEST WARNING: no SMC temperature keys",
    "SELFTEST WARNING: network counters unavailable", "SELFTEST OK"])
check("diagnose denied overflow zero swap clock noRead rollback writeError icon", 1, [
    "SELFTEST WARNING: SMC keys found but unreadable",
    "SELFTEST FAILED: power assertion (9), memory bounds, swap memory reading, uptime reading, network counters decreased, UserDefaults, Keep Awake icon active"])
check("diagnose absent noSMC", 1, ["SELFTEST WARNING: AppleSMC unavailable", "SELFTEST FAILED: memory reading"])
check("sensors noSMC", 1, ["AppleSMC unavailable"])
check("sensors noRead", 0, ["component    key   type   °C"])
for option, cpu in [("", ["cpu-aux", "cpu-core"]), ("generic", ["cpu", "cpu"])]:
    rows = subprocess.check_output([sys.argv[1], "sensors", option], text=True).splitlines()
    assert rows[0] == "component    key   type   °C"
    columns = [line.split() for line in rows[1:]]
    assert [row[0] for row in columns] == ["battery", cpu[0], "gpu", cpu[1]]
    assert [row[1] for row in columns] == ["TB0T", "Te00", "Tg01", "Tp01"]
    assert all(row[2] == "flt" and "." in row[3] for row in columns)
check("uninstall missing", 1, ["UNINSTALL: fan helper daemon still registered", "UNINSTALL: login item was not registered"])
for options, ok in [("", True), ("disabled", False), ("unreadable", False),
                    ("disabled restored", True), ("unreadable restored", True)]:
    check("uninstall detached spaces sleep " + options, 0, [
        "UNINSTALL: fan helper daemon unregistered", "probe", "restore",
        "UNINSTALL: normal sleep restored" if ok else "UNINSTALL: sleep is still disabled",
        "UNINSTALL: Space arrangement restoration could not be confirmed", "UNINSTALL: login item unregistered"])
check("uninstall spaces reset", 1, ["UNINSTALL: fan helper daemon still registered",
    "UNINSTALL: Space rearranging restored", "UNINSTALL: login item unregistered"])
print("Storage diagnostic transcripts OK")
PY
