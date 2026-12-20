#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Optional local integration checks. Accept only existing, timestamped Developer ID fixtures.
set -euo pipefail
if [[ $# -lt 1 || ! "${ORBIT_QA_TEAM_ID:-}" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "Supply ORBIT_QA_TEAM_ID and absolute paths to signed fixture DMGs" >&2
    exit 2
fi
requirement="anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$ORBIT_QA_TEAM_ID\""
for image in "$@"; do
    [[ "$image" == /*.dmg && -f "$image" && ! -L "$image" ]] || exit 2
    codesign --verify --strict -R="$requirement" "$image"
    codesign -d --verbose=4 "$image" 2>&1 | grep -E '^Timestamp=.+'
done
cd "$(dirname "$0")/.."
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/clang" MACOSX_DEPLOYMENT_TARGET=14.0

swift build --disable-sandbox --cache-path .build/cache -j 2 -c release --product OrbitStorage
work="$(mktemp -d "${TMPDIR:-/tmp}/storage-volumes.XXXXXXXX")"
work="$(cd "$work" && pwd -P)"
mount="$work/parent/Volume"
cleanup() {
    if [[ -d "$mount" && "$(stat -f %d "$mount")" != "$(stat -f %d "$work")" ]]; then
        diskutil eject "$mount" || return 1
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
swiftc -swift-version 6 -parse-as-library -O -target arm64-apple-macosx14.0 \
    -module-cache-path "$SWIFTPM_MODULECACHE_OVERRIDE" -I .build/release/Modules \
    Tests/VolumeChecks.swift .build/release/StorageCore.build/*.swift.o -o "$work/check"

mkdir "$work/parent"
printf 'abcdef' > "$work/parent/Local"
for image in "$@"; do
    echo "Testing $(basename "$image")"
    hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$mount" "$image"
    test "$(stat -f %d "$mount")" != "$(stat -f %d "$work")"
    "$work/check" "$mount"
    # The child process only loses access to the specified synthetic path.
    profile='(version 1)(allow default)(deny file-read-data (literal (param "TARGET")))'
    target="$mount/Chosen/Hidden.app/Contents/file"
    if sandbox-exec -D "TARGET=$target" -p "$profile" cat "$target" >/dev/null 2>&1; then
        echo "Expected fixture data read to fail" >&2
        exit 1
    fi
    sandbox-exec -D "TARGET=$target" -p "$profile" "$work/check" "$mount"
    sandbox-exec -D "TARGET=$mount/Chosen/Hidden.app" -p "$profile" "$work/check" "$mount" deny-folder
    sandbox-exec -D "TARGET=$mount/Chosen" -p "$profile" "$work/check" "$mount" deny-root
    diskutil eject "$mount"
done
