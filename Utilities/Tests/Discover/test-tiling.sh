#!/bin/bash
# From the repo root, pass the path to the integration owner's DiscoverBuiltIn contract.
set -euo pipefail
contract=${1:?Provide the path to Contract.swift}
desktop=Sources/Orbit/Desktop.swift
tools=Sources/Orbit/Tools.swift
tests=Utilities/Tests/Discover
entry=Utilities/Sources/YQUtilities/Discover/DiscoverTiling.swift
mkdir -p .build
work=$(mktemp -d .build/tiling.XXXXXX)
trap 'rm -rf "$work"' EXIT

# Verify the route and default without mounting a panel or touching UserDefaults.
grep -Fq 'case .windows: TileView()' "$tools"
grep -Fq 'case .windows: "rectangle.split.2x1"' "$tools"
grep -Fq '@AppStorage("tileDrag") var drag = false' "$desktop"
grep -Fq 'choice.apply(Tiling.focused(), screen: screen)' "$desktop"
grep -Fq 'state.tool = tool' "$desktop"
if grep -Eq 'AXIsProcessTrustedWithOptions|UserDefaults|AppStorage|NSWorkspace|Tiling\.' "$entry"; then
    echo 'Discover tiling metadata should have no side effects' >&2
    exit 1
fi

# Run the host implementation with in-memory screen, event and AX endpoints.
# Keep native AXValue encoding and the actual notch hit box.
{
    echo 'import Foundation'
    echo 'import ApplicationServices'
    sed -n '/^enum Tiling:/,/^}/p' "$desktop" | sed -E \
        's/(AXIsProcessTrusted|AXUIElement(CreateApplication|SetMessagingTimeout|CopyAttributeValue|SetAttributeValue))\(/WindowFixture.\1(/g'
    sed -e '/^import AppKit/d' -e '/@MainActor init(screen:/,/^  }/d' Sources/Orbit/NotchGeometry.swift
    echo 'extension DragFixture { func handle(_ event: NSEvent) {'
    sed -n '/^    } else if event.type == \.leftMouseDown {/,/^  }/p' Sources/Orbit/Alerts.swift | sed '1s/} else if/if/'
    echo '}'
} > "$work/Host.swift"

swiftc -parse-as-library -module-cache-path .build/tiling-module-cache \
    "$contract" "$entry" "$work/Host.swift" "$tests/DiscoverTilingTests.swift" -o "$work/check"
"$work/check"
