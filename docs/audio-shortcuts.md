# Packaging audio Shortcuts

A signed Orbit build with Orbit Utilities requires metadata for all 24 audio actions. The Xcode exporter type-checks the shipping module, including the actual action bodies. It passes the generated Swift constants and source path to Apple’s metadata processor. The exporter does not build a separate app.

## Build with Xcode

Select full Xcode and run these commands from the repository root on Apple silicon.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
Utilities/Tools/audio-actions-test.sh
ORBIT_REQUIRE_SHORTCUTS=1 bash Scripts/build-utilities.sh
```

## Use a Mac with Command Line Tools for signing

Run **Verify audio Shortcuts** on the exact release revision in GitHub Actions. Verify the run’s repository, head SHA and successful conclusion. Download only the metadata from that run to a new empty directory. Keep signing credentials on the release Mac.

```sh
set -eu
test "$(gh run view "$RUN_ID" --json headSha --jq .headSha)" = "$(git rev-parse HEAD)"
test "$(gh run view "$RUN_ID" --json conclusion --jq .conclusion)" = success
metadata=$(mktemp -d)
gh run download "$RUN_ID" -n orbit-audio-metadata -D "$metadata"
python3 -B Utilities/Tests/AudioActions/MetadataTests.py "$metadata"
ORBIT_REQUIRE_SHORTCUTS=1 ORBIT_AUDIO_METADATA="$metadata" bash Scripts/build-utilities.sh
```

Only the two expected metadata files enter the app before signing. Keep the normal companion code-signing, host packaging, notarisation and Sparkle checks. The standalone tests call each action with an isolated audio backend. They cannot prove that every physical device accepts a change or that Shortcuts indexed a particular installation. Open the installed companion, enable App volume and check the Shortcuts action library on the release Mac.
