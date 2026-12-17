#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
developer=$(xcode-select -p)
if [[ "$developer" == */CommandLineTools ]]; then
  frameworks="$developer/Library/Developer/Frameworks"
  plugins="$developer/usr/lib/swift/host/plugins/testing"
  swift test --disable-xctest --enable-swift-testing \
    -Xswiftc "-F$frameworks" -Xswiftc -plugin-path -Xswiftc "$plugins" \
    -Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
    -Xlinker -rpath -Xlinker "$developer/Library/Developer/usr/lib"
else
  swift test
fi
