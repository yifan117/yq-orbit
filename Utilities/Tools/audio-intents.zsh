#!/bin/zsh
# Build on an Xcode Mac. The shipping Swift files are the only input to extraction.
set -euo pipefail
cd "${0:A:h}/.."
dest=${1:A}
bundle=${2:-com.yqsoftware.utilities}
sdk=${3:-$(xcrun --sdk macosx --show-sdk-path)}
processor=$(xcrun --find appintentsmetadataprocessor)
version=$(xcodebuild -version | awk '/^Build version /{print $3}')
[[ -n "$version" ]] || { echo "Cannot determine Xcode build" >&2; exit 1; }
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
target=arm64-apple-macosx14.0
primary=Sources/YQUtilities/Services/Audio/OrbitAudioAutomation.swift
sources=(Sources/YQUtilities/**/*.swift)
flags=()
[[ "$bundle" != com.yqsoftware.utilities.dev ]] || flags+=(-D YQUTILITIES_DEVELOPMENT)
echo '["AppIntent","AppEnum","AppEntity","AppShortcutsProvider","EntityQuery"]' > "$scratch/protocols.json"
# Use a primary file so the frontend can type-check the real action bodies
# without emitting a second executable or collecting unrelated constants.
swiftc -frontend -typecheck -primary-file "$primary" "${sources[@]:#$primary}" \
    -module-name YQUtilities -target "$target" -sdk "$sdk" "${flags[@]}" \
    -I Sources/VMStatisticsCompat -I Sources/HIDEventSystem -I Sources/CoreAudioTapCompat -I Sources/RecorderGIFCodec \
    -const-gather-protocols-file "$scratch/protocols.json" -emit-const-values-path "$scratch/audio.swiftconstvalues"
print -r -- "$scratch/audio.swiftconstvalues" > "$scratch/const-list"
"$processor" --module-name YQUtilities --bundle-identifier "$bundle" \
    --toolchain-dir "${processor:h:h:h}" --xcode-version "$version" \
    --platform-family macOS --sdk-root "$sdk" --deployment-target 14.0 \
    --target-triple "$target" --source-files "$PWD/$primary" \
    --swift-const-vals-list "$scratch/const-list" --compile-time-extraction \
    --force --output "$scratch"
python3 Tools/audio_metadata.py export "$scratch/Metadata.appintents" "$dest" "$bundle"
