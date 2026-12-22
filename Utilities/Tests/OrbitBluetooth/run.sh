#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -module-cache-path "${SWIFT_MODULECACHE_PATH:-$work/modules}" \
    Sources/YQUtilities/Services/Bluetooth/*.swift Tests/OrbitBluetooth/Simulation.swift -o "$work/radio"
"$work/radio"
