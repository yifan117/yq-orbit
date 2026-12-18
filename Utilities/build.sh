#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vorssaint

# Builds Orbit Utilities, assembles the .app bundle, signs it and (with --install)
# installs it into /Applications.
#
# The bundle is staged in a temporary directory outside ~/Documents: folders synced
# by File Provider gain xattrs (com.apple.provenance etc.) that invalidate codesign.
set -euo pipefail
cd "$(dirname "$0")"

# The icon catalog and the bundle are staged in temp dirs; sweep both however
# the script ends.
ICON_TMP=""
STAGE_TMP=""

cleanup() {
    [[ -n "$ICON_TMP" ]] && rm -rf "$ICON_TMP"
    [[ -n "$STAGE_TMP" ]] && rm -rf "$STAGE_TMP"
    return 0
}
trap cleanup EXIT
# zsh runs the EXIT trap when the script is hung up, but not when it is
# interrupted or terminated; route those through exit so a Ctrl-C partway
# into the build sweeps like any other ending.
trap 'exit 1' INT TERM HUP

# Flags: --dev builds the local-only "Orbit Utilities (Developer)" variant (its own
# bundle id, so it coexists with the official app); --install puts it in /Applications.
DEV=0
INSTALL=0
TEST=0
TEST_ARGS=()
for arg in "$@"; do
    case "$arg" in
        --dev)     DEV=1 ;;
        --install) INSTALL=1 ;;
        --test)    TEST=1 ;;
        --test-suite=*) TEST=1; TEST_ARGS+=("--suite=${arg#*=}") ;;
        --list-tests) TEST=1; TEST_ARGS+=(--list) ;;
    esac
done

if (( DEV )); then
    APP_NAME="Orbit Utilities (Developer)"
    EXECUTABLE="OrbitUtilitiesDeveloper"
    APP_BUNDLE_ID="com.yqsoftware.utilities.dev"
    BUILD_VARIANT_FLAGS=(-D YQUTILITIES_DEVELOPMENT)
    APP_OPTIMIZATION_FLAGS=(-Onone)
    BUILD_CONFIGURATION="debug"
else
    APP_NAME="Orbit Utilities"
    EXECUTABLE="OrbitUtilities"
    APP_BUNDLE_ID="com.yqsoftware.utilities"
    BUILD_VARIANT_FLAGS=()
    APP_OPTIMIZATION_FLAGS=(-O)
    BUILD_CONFIGURATION="release"
fi
FAN_HELPER_ID="$APP_BUNDLE_ID.fan-control"
# Now Playing is read through /usr/bin/perl loading this library; see
# Sources/NowPlayingAdapter. Staged under Contents/Frameworks, signed on its own.
NOW_PLAYING_ADAPTER_ID="$APP_BUNDLE_ID.now-playing"
NOW_PLAYING_ADAPTER="libYQUtilitiesNowPlaying.dylib"
TARGET="arm64-apple-macosx14.0"
ENTITLEMENTS="Resources/YQUtilities.entitlements"
LEGACY_IDENTITY="YQUtilities Utils Signing"

developer_id_identity() {
    security find-identity -v -p codesigning 2>/dev/null \
        | grep 'Developer ID Application' \
        | head -1 \
        | sed -E 's/.*"(.*)".*/\1/' || true
}

# A find-identity listing also names certificates codesign then rejects (an
# expired one fails the build with errSecInternalComponent), and -v excludes
# every self-signed one; ask codesign itself with a throwaway copy of /bin/echo.
legacy_identity_installed() {
    local probe signed=1
    # A locked keychain still lists its identities but cannot sign with them,
    # and this one is locked after every reboot; unlock it before asking.
    security unlock-keychain -p yqutilities-signing \
        "$HOME/Library/Keychains/yqutilities-signing.keychain-db" 2>/dev/null || true
    probe="$(mktemp)"
    cp /bin/echo "$probe"
    /usr/bin/codesign --force --strip-disallowed-xattrs --sign "$LEGACY_IDENTITY" "$probe" \
        >/dev/null 2>&1 && signed=0
    rm -f "$probe"
    return $signed
}

# Any build that lands in /Applications needs a stable signature, not just the
# Developer one: macOS ties Accessibility and Screen Recording grants to the
# exact binary hash, so an ad-hoc rebuild orphans them while System Settings
# keeps showing them as granted, and no new prompt ever appears. A plain
# --install strands them under the released bundle id, on the app the user
# actually relies on. When no identity is installed, create the stable local one
# up front instead of falling through to ad-hoc — setup-signing.sh is free,
# offline and idempotent. Gating on the install rather than the variant keeps
# this off CI, where neither ci.yml nor release.yml passes --install.
if (( DEV || INSTALL )) && [[ -z "$(developer_id_identity)" ]] \
    && ! legacy_identity_installed; then
    echo "▸ No signing identity installed; creating the stable local one…"
    if ! ./Tools/setup-signing.sh; then
        echo "  ⚠ Tools/setup-signing.sh failed; signing ad-hoc instead." >&2
        echo "    Accessibility and Screen Recording grants will not survive rebuilds:" >&2
        echo "    System Settings will show them as granted while the app is not trusted." >&2
        echo "    After fixing the identity, clear the stale grant once with:" >&2
        echo "      tccutil reset Accessibility $APP_BUNDLE_ID" >&2
    fi
fi

codesign_with_timestamp_retry() {
    local attempt
    for attempt in 1 2 3; do
        if /usr/bin/codesign "$@"; then
            return 0
        fi
        if (( attempt < 3 )); then
            echo "  Developer ID signing failed; retrying ($((attempt + 1))/3)"
            sleep "$attempt"
        fi
    done
    return 1
}

write_swift_output_file_map() {
    local output_file="$1"
    local object_dir="$2"
    shift 2
    local source artifact

    {
        print -r -- "{"
        print -r -- "  \"\": {"
        print -r -- "    \"swift-dependencies\": \"$object_dir/master.swiftdeps\""
        print -r -- "  }"
        for source in "$@"; do
            artifact="${source//\//__}"
            artifact="${artifact%.swift}"
            print -r -- ","
            print -r -- "  \"$source\": {"
            print -r -- "    \"object\": \"$object_dir/$artifact.o\","
            print -r -- "    \"swift-dependencies\": \"$object_dir/$artifact.swiftdeps\""
            print -r -- "  }"
        done
        print -r -- "}"
    } > "$output_file"
}

sign_finder_new_file_extension() {
    local extension="$1/Contents/PlugIns/YQUtilitiesFinderNewFile.appex"
    local identity="$2"
    [[ -d "$extension" ]] || return 0
    local options=(--force --strip-disallowed-xattrs
        --entitlements "$extension/Contents/Resources/Signing.entitlements" --sign "$identity")
    if [[ "${3:-0}" == "1" ]]; then
        codesign_with_timestamp_retry "${options[@]}" --options runtime --timestamp "$extension"
    else
        /usr/bin/codesign "${options[@]}" "$extension"
    fi
    /usr/bin/codesign --verify --strict "$extension"
}

finalize_installed_bundle_after_child() {
    local bundle="$1"
    local helper="$bundle/Contents/Library/LaunchServices/$FAN_HELPER_ID"
    local adapter="$bundle/Contents/Frameworks/$NOW_PLAYING_ADAPTER"
    local devid
    devid="$(developer_id_identity)"

    echo "▸ Finalizing installed signature…"
    sleep 3
    if [[ -n "$devid" ]]; then
        sign_finder_new_file_extension "$bundle" "$devid" 1
        [[ -f "$helper" ]] && codesign_with_timestamp_retry --force --strip-disallowed-xattrs \
            --options runtime --timestamp --identifier "$FAN_HELPER_ID" --sign "$devid" "$helper"
        [[ -f "$adapter" ]] && codesign_with_timestamp_retry --force --strip-disallowed-xattrs \
            --options runtime --timestamp --identifier "$NOW_PLAYING_ADAPTER_ID" --sign "$devid" "$adapter"
        codesign_with_timestamp_retry --force --strip-disallowed-xattrs --options runtime --timestamp \
            --entitlements "$bundle/Contents/Resources/Signing.entitlements" --sign "$devid" "$bundle"
    elif legacy_identity_installed; then
        sign_finder_new_file_extension "$bundle" "$LEGACY_IDENTITY"
        [[ -f "$helper" ]] && /usr/bin/codesign --force --strip-disallowed-xattrs \
            --identifier "$FAN_HELPER_ID" --sign "$LEGACY_IDENTITY" "$helper"
        [[ -f "$adapter" ]] && /usr/bin/codesign --force --strip-disallowed-xattrs \
            --identifier "$NOW_PLAYING_ADAPTER_ID" --sign "$LEGACY_IDENTITY" "$adapter"
        /usr/bin/codesign --force --strip-disallowed-xattrs --sign "$LEGACY_IDENTITY" "$bundle"
    else
        sign_finder_new_file_extension "$bundle" -
        [[ -f "$helper" ]] && /usr/bin/codesign --force --strip-disallowed-xattrs \
            --identifier "$FAN_HELPER_ID" --sign - "$helper"
        [[ -f "$adapter" ]] && /usr/bin/codesign --force --strip-disallowed-xattrs \
            --identifier "$NOW_PLAYING_ADAPTER_ID" --sign - "$adapter"
        /usr/bin/codesign --force --strip-disallowed-xattrs --sign - "$bundle"
    fi
    [[ -f "$helper" ]] && /usr/bin/codesign --verify --strict "$helper"
    [[ -f "$adapter" ]] && /usr/bin/codesign --verify --strict "$adapter"
    /usr/bin/codesign --verify --deep --strict "$bundle"
    echo "✓ Signature ready: $bundle"
}

if (( INSTALL && ! TEST )) && [[ "${YQUTILITIES_INSTALL_CHILD:-0}" != "1" ]]; then
    YQUTILITIES_INSTALL_CHILD=1 "$0" "$@"
    child_status=$?
    if (( child_status != 0 )); then
        exit "$child_status"
    fi
    finalize_installed_bundle_after_child "/Applications/$APP_NAME.app"
    exit 0
fi

# Prefer the macOS 26 SDK when present: the 27 SDK turns SwiftUI property wrappers
# into macros (SwiftUIMacros plugin) that the Command Line Tools cannot load yet.
PINNED_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
if [[ -n "${DEVELOPER_DIR:-}" ]]; then
    SDK="$(xcrun --show-sdk-path)"
elif [[ -d "$PINNED_SDK" ]]; then
    SDK="$PINNED_SDK"
else
    SDK="$(xcrun --show-sdk-path)"
fi
SDK_COMPAT_FLAGS=()
VM_STATISTICS_COMPAT_FLAGS=(-I Sources/VMStatisticsCompat)
HID_EVENT_SYSTEM_FLAGS=(-I Sources/HIDEventSystem)
CORE_AUDIO_TAP_FLAGS=(-I Sources/CoreAudioTapCompat)
GIF_CODEC_FLAGS=(-I Sources/RecorderGIFCodec)
GIF_CODEC_OBJECTS=(build/objects/recorder-gif-codec/RecorderGIFCodec.o
                   build/objects/recorder-gif-codec/cgif_raw.o)
if [[ "$SDK" == "$PINNED_SDK" ]]; then
    # Swift 6.4 can read the SDK 26 interfaces when given their compiler version.
    SDK_COMPAT_FLAGS=(-Xfrontend -interface-compiler-version -Xfrontend 6.3.2)
fi

# The defaults migrations under test need a real UserDefaults suite, and every
# suite leaves an empty plist in ~/Library/Preferences. The tests already clear
# the domains, but cfprefsd writes the emptied file back out around the time the
# process that owned it exits, so only a caller that outlives the run can remove
# them. `PreferenceNamespaceTests` scans every compiled Swift test file against
# these namespaces, which keeps this sweep complete without a second list.
discard_test_preferences() {
    local preferences="${1:-$HOME/Library/Preferences}" name attempt
    local survivors=0 quiet_passes=0
    # cfprefsd can recreate an emptied domain after the first removal. Require
    # two quiet checks, but keep a hard limit so persistent failures still fail CI.
    for attempt in {1..10}; do
        for name in "yqlegacyutilities.tests." "com.yqsoftware.utilities.tests."; do
            rm -f "$preferences"/$name*.plist(N)
        done
        rm -f "$preferences/metrics-tests.plist"
        sleep 0.2
        survivors=$(find "$preferences" -maxdepth 1 \
            \( -name "yqlegacyutilities.tests.*.plist" -o -name "com.yqsoftware.utilities.tests.*.plist" \
               -o -name "metrics-tests.plist" \) 2>/dev/null | wc -l | tr -d ' ')
        if [[ "$survivors" == "0" ]]; then
            quiet_passes=$((quiet_passes + 1))
            if (( quiet_passes == 2 )); then return 0; fi
        else
            quiet_passes=0
        fi
    done
    echo "✗ test preferences did not settle in $preferences ($survivors remaining)" >&2
    return 1
}

# Standalone automated tests: pure contracts plus isolated disk, subprocess,
# keyboard-data and media fixtures. No application windows or device capture.
mkdir -p build/objects/recorder-gif-codec
xcrun clang -O3 -std=c99 -target "$TARGET" -isysroot "$SDK" \
    -c Sources/RecorderGIFCodec/RecorderGIFCodec.c -o "$GIF_CODEC_OBJECTS[1]"
xcrun clang -O3 -std=c99 -target "$TARGET" -isysroot "$SDK" \
    -c Sources/RecorderGIFCodec/vendor/cgif/cgif_raw.c -o "$GIF_CODEC_OBJECTS[2]"

if (( TEST )); then
    python3 Tests/generate_sources.py
    TEST_OBJECT_DIR="build/objects/tests"
    mkdir -p "$TEST_OBJECT_DIR"
    TEST_SOURCES=(
        Sources/YQUtilities/Core/OrbitAudioRequest.swift
        Sources/YQUtilities/Core/OrbitSoftwareVolumeKeys.swift
        Sources/YQUtilities/Services/Media/MediaSupport.swift
        Sources/YQUtilities/Services/EventTapSupport.swift
        Sources/YQUtilities/Services/MainThreadGate.swift
        Sources/YQUtilities/Services/MainHandledTap.swift
        Sources/YQUtilities/Services/EventTap.swift
        Sources/YQUtilities/Core/QuitProtectionSupport.swift
        Sources/YQUtilities/Core/QuitProtectionStrings.swift
        Sources/YQUtilities/Core/CalendarPermissionReader.swift
        Sources/YQUtilities/Core/Defaults.swift
        Sources/YQUtilities/Core/DefaultsChangeObserver.swift
        Sources/YQUtilities/Core/NotchStrings.swift
        Sources/YQUtilities/Core/NotchTourStrings.swift
        Sources/YQUtilities/Core/NotchEditorStrings.swift
        Sources/YQUtilities/UI/Settings/NotchSettingsTabRow.swift
        Sources/YQUtilities/Core/NotchActivityStrings.swift
        Sources/YQUtilities/Services/Notch/NotchTimerSupport.swift
        Sources/YQUtilities/Services/Notch/NotchAppFullscreen.swift
        Sources/YQUtilities/Services/Notch/NotchTimerAlert.swift
        Sources/YQUtilities/UI/Notch/NotchIslandAlert.swift
        Sources/YQUtilities/Services/Notch/NotchAccessorySupport.swift
        Sources/YQUtilities/Services/Notch/NotchAccessoryConnectionMonitor.swift
        Sources/YQUtilities/Services/QuickTools/CameraPreviewSupport.swift
        Sources/YQUtilities/Core/NotchMusicExtrasStrings.swift
        Sources/YQUtilities/Core/NotchClipboardSizeStrings.swift
        Sources/YQUtilities/Services/Notch/NotchLyricsSupport.swift
        Sources/YQUtilities/Services/Notch/NotchQueueSupport.swift
        Sources/YQUtilities/Services/Notch/NotchPreferredPlayer.swift
        Sources/YQUtilities/Core/NotchFilesStrings.swift
        Sources/YQUtilities/Core/NotchWatchStrings.swift
        Sources/YQUtilities/Services/Notch/NotchWatchSupport.swift
        Sources/YQUtilities/Core/NotchMascotStrings.swift
        Sources/YQUtilities/Services/Notch/NotchMascotSupport.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarDropletMotion.swift
        Sources/YQUtilities/Services/Notch/NotchFileToolsSupport.swift
        Sources/YQUtilities/Services/Notch/NotchDownloadSupport.swift
        Sources/YQUtilities/Services/Notch/NotchDownloadProgressObserver.swift
        Sources/YQUtilities/Core/NotchCalendarStrings.swift
        Sources/YQUtilities/Core/NotchNotificationStrings.swift
        Sources/YQUtilities/Core/NotchGestureStrings.swift
        Sources/YQUtilities/Core/NotchAgentStrings.swift
        Sources/YQUtilities/Core/CodexAccountStrings.swift
        Sources/YQUtilities/Core/ClaudeAccountStrings.swift
        Sources/YQUtilities/Services/Notch/NotchAgentSupport.swift
        Sources/YQUtilities/Core/NotchLockScreenStrings.swift
        Sources/YQUtilities/Services/Notch/NotchLockScreenSupport.swift
        Sources/YQUtilities/Services/AgentUsage/AgentUsageModels.swift
        Sources/YQUtilities/Services/AgentUsage/AgentPricing.swift
        Sources/YQUtilities/Services/AgentUsage/AgentLogObject.swift
        Sources/YQUtilities/Services/AgentUsage/AgentLogParser.swift
        Sources/YQUtilities/Services/AgentUsage/Harness/AgentHarnessReader.swift
        Sources/YQUtilities/Services/AgentUsage/Harness/ClaudeReader.swift
        Sources/YQUtilities/Services/AgentUsage/Harness/CodexReader.swift
        Sources/YQUtilities/Services/AgentUsage/Harness/OpenCodeReader.swift
        Sources/YQUtilities/Services/AgentUsage/Harness/CopilotReader.swift
        Sources/YQUtilities/Services/AgentUsage/Harness/CursorReader.swift
        Sources/YQUtilities/Services/AgentUsage/Harness/CursorTranscriptAccess.swift
        Sources/YQUtilities/Services/AgentUsage/AgentUsageSummary.swift
        Sources/YQUtilities/Services/AgentUsage/AgentUsageStore.swift
        Sources/YQUtilities/Services/AgentUsage/AgentUsageArchive.swift
        Sources/YQUtilities/Services/AgentUsage/AgentClaudeAppUsage.swift
        Sources/YQUtilities/Services/AgentUsage/AgentCLIConversation.swift
        Sources/YQUtilities/Services/AgentUsage/AgentClaudeServer.swift
        Sources/YQUtilities/Services/AgentUsage/ClaudeAccountProfile.swift
        Sources/YQUtilities/Services/AgentUsage/AgentCodexServer.swift
        Sources/YQUtilities/Services/AgentUsage/CodexAccountLimits.swift
        Sources/YQUtilities/Services/AgentUsage/CodexProfileLimitsService.swift
        Sources/YQUtilities/Services/AgentUsage/AgentOpenCodeReader.swift
        Sources/YQUtilities/Services/Notch/NotchGestureSupport.swift
        Sources/YQUtilities/Services/Notch/NotchSectionPaging.swift
        Sources/YQUtilities/Services/Notch/NotchSliderEditing.swift
        Sources/YQUtilities/Services/Notch/NotchNotificationSupport.swift
        Sources/YQUtilities/Services/Notch/NotchNotificationReaderCore.swift
        Sources/YQUtilities/Services/Notch/NotchCalendarSupport.swift
        Sources/YQUtilities/Services/Notch/NotchKeepAwakeSupport.swift
        Sources/YQUtilities/Services/Notch/NotchSupport.swift
        Sources/YQUtilities/Services/Notch/NotchMenuBarSpace.swift
        Sources/YQUtilities/Services/Notch/NotchAudioLevelSupport.swift
        Sources/YQUtilities/Services/Notch/NotchVolumeKeyGate.swift
        Sources/YQUtilities/Services/Notch/NotchMusicSupport.swift
        Sources/YQUtilities/UI/Notch/NotchDecorativeClock.swift
        Sources/YQUtilities/Services/Notch/NotchBrowserArtworkSupport.swift
        Sources/YQUtilities/UI/Notch/NotchEqualizerBars.swift
        Sources/YQUtilities/UI/Notch/NotchScrollEdgeFade.swift
        Sources/YQUtilities/UI/Notch/NotchAgentComponents.swift
        Sources/YQUtilities/UI/Notch/NotchAgentAnimationView.swift
        Sources/YQUtilities/UI/WindowVisibilityReader.swift
        Sources/YQUtilities/Services/Notch/NotchMusicAutomationSupport.swift
        Sources/YQUtilities/Services/Notch/NotchMusicAutomation.swift
        Sources/YQUtilities/Services/Notch/NotchPlaybackSource.swift
        Sources/YQUtilities/Services/Notch/NotchPlaybackCommand.swift
        Sources/YQUtilities/Services/Notch/NotchMusicCommandWriter.swift
        Sources/YQUtilities/Core/FeatureCatalog.swift
        Sources/YQUtilities/Core/FeaturePresets.swift
        Sources/YQUtilities/Core/FeatureHubStrings.swift
        Sources/YQUtilities/Core/MixerScreenSharingStrings.swift
        Sources/YQUtilities/Core/ShortcutSettingsStrings.swift
        Sources/YQUtilities/Core/SwitcherShortcutStrings.swift
        Sources/YQUtilities/Core/SettingsBackupSupport.swift
        Sources/YQUtilities/Core/BackupStrings.swift
        Sources/YQUtilities/Core/SnippetStrings.swift
        Sources/YQUtilities/Core/AlertSoundStrings.swift
        Sources/YQUtilities/Core/BrightnessStrings.swift
        Sources/YQUtilities/Core/MediaImageStrings.swift
        Sources/YQUtilities/Core/QuickToggleStrings.swift
        Sources/YQUtilities/Core/ScreenshotStrings.swift
        Sources/YQUtilities/Core/RecentCaptureStrings.swift
        Sources/YQUtilities/Core/RecorderStrings.swift
        Sources/YQUtilities/Core/RecorderShareStrings.swift
        Sources/YQUtilities/Core/CameraPreviewStrings.swift
        Sources/YQUtilities/Core/WallpaperStrings.swift
        Sources/YQUtilities/Services/Wallpaper/WallpaperSupport.swift
        Sources/YQUtilities/UI/MenuPanel/WallpaperThumbnailView.swift
        Sources/YQUtilities/Core/ScratchpadStrings.swift
        Sources/YQUtilities/Core/FinderRenameStrings.swift
        Sources/YQUtilities/Core/FinderNewFileStrings.swift
        Sources/YQUtilities/Core/FinderNewFileSupport.swift
        Sources/FinderNewFileExtension/FinderNewFileExtension.swift
        Sources/YQUtilities/Services/Finder/FinderNewFileCreator.swift
        Sources/YQUtilities/Core/CommandBarStrings.swift
        Sources/YQUtilities/Core/FeedbackStrings.swift
        Sources/YQUtilities/Core/RadialMenuStrings.swift
        Sources/YQUtilities/Core/MenuBarAppearanceStrings.swift
        Sources/YQUtilities/Core/AppAppearance.swift
        Sources/YQUtilities/Core/AppearanceStrings.swift
        Sources/YQUtilities/Core/GeneralSettingsStrings.swift
        Sources/YQUtilities/Core/SettingsPageStrings.swift
        Sources/YQUtilities/Core/BatteryTimeStrings.swift
        Sources/YQUtilities/Core/CPUCoreStrings.swift
        Sources/YQUtilities/Core/MonitorLayoutStrings.swift
        Sources/YQUtilities/Core/KeepAwakeStrings.swift
        Sources/YQUtilities/Core/BluetoothSleepStrings.swift
        Sources/YQUtilities/Core/PermissionGuideStrings.swift
        Sources/YQUtilities/Core/FanControlStrings.swift
        Sources/YQUtilities/Core/ConnectedDevicesStrings.swift
        Sources/YQUtilities/Services/FanControl/FanControlSupport.swift
        Sources/YQUtilities/Services/FanControl/FanControlResumeSupport.swift
        Sources/YQUtilities/Services/Snippets/TextSnippetSupport.swift
        Sources/YQUtilities/Services/RadialMenu/RadialMenuSupport.swift
        Sources/YQUtilities/Services/QuickTools/ScratchpadSupport.swift
        Sources/YQUtilities/Services/QuickTools/ScratchpadStore.swift
        Sources/YQUtilities/Services/KillProcess/KillProcessSupport.swift
        Sources/YQUtilities/Services/Recorder/RecorderSupport.swift
        Sources/YQUtilities/Services/Recorder/RecorderSampleTiming.swift
        Sources/YQUtilities/Services/Recorder/RecorderWriter.swift
        Sources/YQUtilities/Services/Recorder/RecorderCaptureEngine.swift
        Sources/YQUtilities/Core/RecorderExportStrings.swift
        Sources/YQUtilities/Core/RecorderExportFormatStrings.swift
        Sources/YQUtilities/Services/Recorder/RecorderComposer.swift
        Sources/YQUtilities/Services/Recorder/RecorderComposerPlan.swift
        Sources/YQUtilities/Services/Recorder/RecorderCursorSprite.swift
        Sources/YQUtilities/Services/Recorder/RecorderTextRenderer.swift
        Sources/YQUtilities/Services/Recorder/RecorderImageRenderer.swift
        Sources/YQUtilities/Services/Recorder/RecorderExporter.swift
        Sources/YQUtilities/Services/Recorder/RecorderGIFClipboard.swift
        Sources/YQUtilities/Services/Recorder/RecorderGIFWriter.swift
        Sources/YQUtilities/Services/Recorder/RecorderFastGIFWriter.swift
        Sources/YQUtilities/Services/Recorder/RecorderGIFWorkspace.swift
        Sources/YQUtilities/Services/Recorder/RecorderComposition.swift
        Sources/YQUtilities/Services/Recorder/RecordingSharingSupport.swift
        Sources/YQUtilities/Services/PrivateFileStore.swift
        Sources/YQUtilities/Services/Recorder/RecorderTakeStore.swift
        Sources/YQUtilities/Services/Recorder/RecorderPresetImageStore.swift
        Sources/YQUtilities/Services/Recorder/RecorderMotion.swift
        Sources/YQUtilities/Services/Recorder/RecorderPointerTrack.swift
        Sources/YQUtilities/Services/Recorder/RecorderTypingTrack.swift
        Sources/YQUtilities/Services/Recorder/RecorderTimeline.swift
        Sources/YQUtilities/Services/Recorder/RecorderTextOverlay.swift
        Sources/YQUtilities/Services/Recorder/RecorderImageOverlay.swift
        Sources/YQUtilities/Services/Recorder/RecorderBlurRegion.swift
        Sources/YQUtilities/Services/Recorder/RecorderEditDocument.swift
        Sources/YQUtilities/Core/AppInfo.swift
        Sources/YQUtilities/Core/GlobalShortcut.swift
        Sources/YQUtilities/Core/SymbolicHotKeys.swift
        Sources/YQUtilities/Services/SystemShortcutTakeoverSupport.swift
        Sources/YQUtilities/Core/Localization.swift
        Sources/YQUtilities/Core/Localizations/Strings+*.swift
        Sources/YQUtilities/Core/FeatureStrings.swift
        Sources/YQUtilities/Core/KillProcessStrings.swift
        Sources/YQUtilities/Core/PortManagerStrings.swift
        Sources/YQUtilities/Core/WhatsAppDownloadStrings.swift
        Sources/YQUtilities/Core/WhatsAppOrganizerStrings.swift
        Sources/YQUtilities/Core/ReleaseNotes.swift
        Sources/YQUtilities/Core/ReleaseDigest.swift
        Sources/YQUtilities/Core/ReleaseChangeAliases.swift
        Sources/YQUtilities/Core/WhatsNewStrings.swift
        Sources/YQUtilities/Core/URLCleaning.swift
        Sources/YQUtilities/Services/URLCleanerLinkMetadata.swift
        Sources/YQUtilities/Services/GeneralPasteboardAccess.swift
        Sources/YQUtilities/Services/Clipboard/ClipboardHistoryWrite.swift
        Sources/YQUtilities/Services/Audio/AirPlayRouteManager.swift
        Sources/YQUtilities/Services/Audio/MixerRoutingSupport.swift
        Sources/YQUtilities/Services/Audio/SoundSourceHandoff.swift
        Sources/YQUtilities/Services/Audio/MusicLaunchSupport.swift
        Sources/YQUtilities/Services/Bluetooth/BluetoothSleepSupport.swift
        Sources/YQUtilities/UI/MenuPanel/MixerPercentNativeTextField.swift
        Sources/YQUtilities/UI/MenuPanel/MixerAppDragSource.swift
        Sources/YQUtilities/Services/Audio/BoostLimiter.swift
        Sources/YQUtilities/Services/Audio/MixerRender.swift
        Sources/YQUtilities/Services/Audio/PreciseVolumeRollerSupport.swift
        Sources/YQUtilities/Services/DockPreview/DockPreviewSupport.swift
        Sources/YQUtilities/Services/DockPreview/DockAutohideHold.swift
        Sources/YQUtilities/Services/SpacesOrder/SpacesOrderHold.swift
        Sources/YQUtilities/Services/Homebrew/HomebrewSupport.swift
        Sources/YQUtilities/Services/Homebrew/HomebrewEnvironment.swift
        Sources/YQUtilities/Services/Homebrew/HomebrewManager.swift
        Sources/YQUtilities/UI/MenuPanel/PanelHomebrewFilterPicker.swift
        Sources/YQUtilities/UI/HomebrewOperationStatusView.swift
        Sources/YQUtilities/Services/AppUpdates/AppUpdatesSupport.swift
        Sources/YQUtilities/Services/AppUpdates/AppUpdateFeedSupport.swift
        Sources/YQUtilities/Core/AppUpdateStrings.swift
        Sources/YQUtilities/Core/DiskImageInstallerStrings.swift
        Sources/YQUtilities/Services/DiskImageInstaller/DiskImageInstallerSupport.swift
        Sources/YQUtilities/UI/NonModalAlert.swift
        Sources/YQUtilities/Services/Clipboard/ClipboardHistorySupport.swift
        Sources/YQUtilities/Services/ThumbnailCache.swift
        Sources/YQUtilities/Core/ColorValue.swift
        Sources/YQUtilities/Services/Clipboard/ClipboardAutoClearSupport.swift
        Sources/YQUtilities/Services/AutoQuit/AutoQuitSupport.swift
        Sources/YQUtilities/Core/AutoQuitDockAppsStrings.swift
        Sources/YQUtilities/Services/Shelf/ShelfSupport.swift
        Sources/YQUtilities/Services/Shelf/ShelfFilePromiseTransfer.swift
        Sources/YQUtilities/Core/ShelfPromiseDeliveryStrings.swift
        Sources/YQUtilities/Services/Finder/FinderRenameSupport.swift
        Sources/YQUtilities/Services/Update/UpdateInstallerSupport.swift
        Sources/YQUtilities/Services/Update/UpdateServiceSupport.swift
        Sources/YQUtilities/Services/InstalledApps.swift
        Sources/YQUtilities/Services/LaunchAtLoginSupport.swift
        Sources/YQUtilities/UI/Settings/SettingsSearchSupport.swift
        Sources/YQUtilities/UI/Settings/SettingsSidebarSupport.swift
        Sources/YQUtilities/UI/Settings/FeatureVisibilitySupport.swift
        Sources/YQUtilities/UI/Onboarding/WhatsNewSupport.swift
        Sources/YQUtilities/UI/Settings/SettingsWindow.swift
        Sources/YQUtilities/Core/SettingsNavigationStrings.swift
        Sources/YQUtilities/App/MenuBarSpacingSupport.swift
        Sources/YQUtilities/App/MenuBarAllowanceSupport.swift
        Sources/YQUtilities/App/ReopenRequestSupport.swift
        Sources/YQUtilities/App/StatusItemAnchorSupport.swift
        Sources/YQUtilities/Services/DockClick/DockClickSupport.swift
        Sources/YQUtilities/Services/Finder/CutPasteProgressSupport.swift
        Sources/YQUtilities/Services/Finder/CutPastePrivilegeSupport.swift
        Sources/YQUtilities/Services/Finder/FinderCutPasteKeySupport.swift
        Sources/YQUtilities/Services/Finder/FinderPasteImageSupport.swift
        Sources/YQUtilities/Services/MiddleClick/MiddleClickSupport.swift
        Sources/YQUtilities/Services/MouseNavigation/MouseNavigationSupport.swift
        Sources/YQUtilities/Services/MouseNavigation/MouseNavigationKeys.swift
        Sources/YQUtilities/Services/MouseButtons/MouseButtonShortcutSupport.swift
        Sources/YQUtilities/Services/MouseButtons/MouseSpacesGestureSupport.swift
        Sources/YQUtilities/Services/MouseClickDebounce/MouseClickDebounceSupport.swift
        Sources/YQUtilities/Services/MouseExceptions/MouseAppExceptionSupport.swift
        Sources/YQUtilities/Services/MouseExceptions/MouseAppExceptions.swift
        Sources/YQUtilities/Services/WindowServerSupport.swift
        Sources/YQUtilities/Services/WindowMaximizerSupport.swift
        Sources/YQUtilities/Core/MouseButtonStrings.swift
        Sources/YQUtilities/Core/MouseClickDebounceStrings.swift
        Sources/YQUtilities/Core/MouseExceptionStrings.swift
        Sources/YQUtilities/Core/ClipboardIgnoredAppsStrings.swift
        Sources/YQUtilities/Core/ClipboardRetentionStrings.swift
        Sources/YQUtilities/Core/WindowLayoutIgnoredAppsStrings.swift
        Sources/YQUtilities/Services/WindowLayout/WindowLayoutIgnoredApps.swift
        Sources/YQUtilities/Core/WindowPreviewExclusionStrings.swift
        Sources/YQUtilities/Core/WindowMaximizerExclusionStrings.swift
        Sources/YQUtilities/Core/DiskExclusionStrings.swift
        Sources/YQUtilities/Core/SwitcherAppRulesStrings.swift
        Sources/YQUtilities/Services/QuickTools/QuickToolsSupport.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarSupport.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarPreferences.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarUnitCatalog.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarExpressions.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarCalculator.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarColors.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarEmoji.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarLinks.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarDates.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarRowShortcuts.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarSystemSettingsSupport.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarFileSearchSupport.swift
        Sources/YQUtilities/Services/CommandBar/CommandBarQueryMemory.swift
        Sources/YQUtilities/Services/SpotlightNamesSupport.swift
        Sources/YQUtilities/Services/QuickTools/MicMuteSupport.swift
        Sources/YQUtilities/Services/QuickTools/QuickTogglesSupport.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotCapturePolicy.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotSupport.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotCanvasSupport.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotImageImport.swift
        Sources/YQUtilities/Services/Media/MediaImageProcessing.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotImageFile.swift
        Sources/YQUtilities/UI/Settings/ScreenCaptureToolPicker.swift
        Sources/YQUtilities/UI/Settings/MonitorToken.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotRenderer.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotImageLayerRendering.swift
        Sources/YQUtilities/Services/QuickTools/RecentCaptureStore.swift
        Sources/YQUtilities/Services/QuickTools/ScreenshotSharingSupport.swift
        Sources/YQUtilities/Services/QuickTools/WindowActivationPolicy.swift
        Sources/YQUtilities/Services/KeyboardDebounce/KeyboardDebounceSupport.swift
        Sources/YQUtilities/Services/SuperKey/SuperKeySupport.swift
        Sources/YQUtilities/Services/SuperKey/SuperKeyMappingGuard.swift
        Sources/YQUtilities/Core/SuperKeyStrings.swift
        Sources/YQUtilities/Core/InputSourceSelection.swift
        Sources/YQUtilities/Services/SessionActivity.swift
        Sources/YQUtilities/Services/SessionActivitySupport.swift
        Sources/YQUtilities/Services/EventTimestamp.swift
        Sources/YQUtilities/Services/OwnKeyEvent.swift
        Sources/YQUtilities/Services/ScrollWheelSupport.swift
        Sources/YQUtilities/Services/HorizontalWheelScrolling.swift
        Sources/YQUtilities/UI/DragSelectionWheel.swift
        Sources/YQUtilities/Services/SmoothScrollSupport.swift
        Sources/YQUtilities/Services/MouseAcceleration/MouseAccelerationSupport.swift
        Sources/YQUtilities/Services/FocusFollowsMouse/FocusFollowsMouseSupport.swift
        Sources/YQUtilities/Services/AssistiveKeyboard.swift
        Sources/YQUtilities/Services/Switcher/SwitcherModels.swift
        Sources/YQUtilities/Services/Switcher/WindowServerCaptureQueue.swift
        Sources/YQUtilities/Services/Switcher/SwitcherSupport.swift
        Sources/YQUtilities/Services/Switcher/SwitcherExclusiveFullscreenWatch.swift
        Sources/YQUtilities/Services/Switcher/SpaceHopSupport.swift
        Sources/YQUtilities/Services/Switcher/WindowUseOrder.swift
        Sources/YQUtilities/Services/Switcher/SwitcherFocusBurst.swift
        Sources/YQUtilities/Services/Switcher/WindowEnumeratorAccessibilityPrefetch.swift
        Sources/YQUtilities/Services/Metrics/MetricFormat.swift
        Sources/YQUtilities/Services/Metrics/VMStatisticsDecoder.swift
        Sources/YQUtilities/Services/KeepAwakeAutomationSupport.swift
        Sources/YQUtilities/Services/SudoersSupport.swift
        Sources/YQUtilities/Services/Metrics/BatteryTimeSupport.swift
        Sources/YQUtilities/Services/Metrics/BatteryPowerSupport.swift
        Sources/YQUtilities/Services/BoundedProcessRunner.swift
        Sources/YQUtilities/Services/DetachedProcess.swift
        Sources/YQUtilities/Services/ShellSupport.swift
        Sources/YQUtilities/Services/PortManager/PortManagerSupport.swift
        Sources/YQUtilities/Services/Metrics/NetworkProcessSupport.swift
        Sources/YQUtilities/Services/Metrics/NetworkSampler.swift
        Sources/YQUtilities/Services/Metrics/NetworkAddressService.swift
        Sources/YQUtilities/Services/Metrics/SpeedTest.swift
        Sources/YQUtilities/Services/Metrics/PeripheralBatterySampler.swift
        Sources/YQUtilities/Services/Metrics/PeripheralBatterySupport.swift
        Sources/YQUtilities/Services/Metrics/DiskSupport.swift
        Sources/YQUtilities/Services/Metrics/MonitorSamplingPolicy.swift
        Sources/YQUtilities/Services/Metrics/USBDeviceSampler.swift
        Sources/YQUtilities/Services/Metrics/CPUCoreSampler.swift
        Sources/YQUtilities/Services/Metrics/MaxCapacityProbe.swift
        Sources/YQUtilities/Services/Metrics/TemperatureSensorSelector.swift
        Sources/YQUtilities/Services/Metrics/SustainedAlertGate.swift
        Sources/YQUtilities/Services/WindowLayout/WindowLayoutSupport.swift
        Sources/YQUtilities/Services/WindowLayout/WindowStageManagerSupport.swift
        Sources/YQUtilities/Core/WindowStageManagerStrings.swift
        Sources/YQUtilities/Core/WindowEdgeSnapRestoreStrings.swift
        Sources/YQUtilities/Services/WindowLayout/WindowGestureSupport.swift
        Sources/YQUtilities/Core/WindowDirectionalStrings.swift
        Sources/YQUtilities/Core/PointerDisplayStrings.swift
        Sources/YQUtilities/Core/GraphScaleStrings.swift
        Sources/YQUtilities/Core/NotchLowBatteryStrings.swift
        Sources/YQUtilities/Services/CleaningMode/CleaningUnlockCounter.swift
        Sources/YQUtilities/Services/CleaningMode/CleaningMouseReleaseGate.swift
        Sources/YQUtilities/Services/Display/ExtraBrightnessSupport.swift
        Sources/YQUtilities/Services/Display/BrightnessSupport.swift
        Sources/YQUtilities/Services/Display/MonitorVolumeKeySettings.swift
        Sources/YQUtilities/Services/Display/LidDimmingSupport.swift
        Sources/YQUtilities/Services/Cleaner/CleanerSupport.swift
        Sources/YQUtilities/Services/Cleaner/CleanerPolicy.swift
        Sources/YQUtilities/Services/Cleaner/CleanerSchedule.swift
        Sources/YQUtilities/Services/Uninstall/UninstallerSupport.swift
        Sources/YQUtilities/Services/ManagedDownloads/WhatsAppDownloadSupport.swift
        Sources/YQUtilities/Core/SecureInputSupport.swift
        Tests/*.swift
        build/generated-tests/*.swift
    )
    TEST_OUTPUT_FILE_MAP="$TEST_OBJECT_DIR/output-file-map.json"
    write_swift_output_file_map "$TEST_OUTPUT_FILE_MAP" "$TEST_OBJECT_DIR" "${TEST_SOURCES[@]}"
    echo "▸ Building & running tests against $(basename "$SDK")…"
    swiftc -Onone -incremental -enable-batch-mode -j "${YQ_BUILD_JOBS:-4}" \
        -module-name YQUtilitiesTests -output-file-map "$TEST_OUTPUT_FILE_MAP" \
        -target "$TARGET" -sdk "$SDK" "${SDK_COMPAT_FLAGS[@]}" \
        "${VM_STATISTICS_COMPAT_FLAGS[@]}" "${HID_EVENT_SYSTEM_FLAGS[@]}" \
        "${CORE_AUDIO_TAP_FLAGS[@]}" "${GIF_CODEC_FLAGS[@]}" \
        "${TEST_SOURCES[@]}" "${GIF_CODEC_OBJECTS[@]}" -o build/metrics-tests
    test_status=0
    ./build/metrics-tests "${TEST_ARGS[@]}" || test_status=$?
    if (( ${#TEST_ARGS} == 0 )); then
        ./Tests/PreferenceCleanupTests.sh || test_status=1
        ./Tests/UninstallSpacesTests.sh || test_status=1
        ./Tests/FinderExtensionUninstallTests.sh || test_status=1
        ./Tests/DeveloperInstallIsolationTests.sh || test_status=1
    fi
    discard_test_preferences || test_status=1
    exit $test_status
fi

echo "▸ Compiling ($BUILD_CONFIGURATION) against $(basename "$SDK")…"
APP_SOURCES=(Sources/YQUtilities/**/*.swift)
if (( ! DEV )); then
    # Assemble each release in a fresh temporary bundle. Keep compiler records
    # and existing staged previews so a new build does not disturb an open app.
    find build -mindepth 1 -maxdepth 1 ! -name objects ! -name stage ! -name stage.noindex -exec rm -rf {} + 2>/dev/null || true
fi
APP_OBJECT_DIR="build/objects/$EXECUTABLE"
mkdir -p build "$APP_OBJECT_DIR"
APP_OUTPUT_FILE_MAP="$APP_OBJECT_DIR/output-file-map.json"
write_swift_output_file_map "$APP_OUTPUT_FILE_MAP" "$APP_OBJECT_DIR" "${APP_SOURCES[@]}"
# Without -j the driver compiles one file at a time, and without batch mode
# each file's compiler parses the whole module again: a clean release took a
# quarter of an hour. Batches share that work and run on every core, and the
# optimization stays per file, as before.
swiftc "${APP_OPTIMIZATION_FLAGS[@]}" -incremental -enable-batch-mode -j "${YQ_BUILD_JOBS:-4}" \
    -output-file-map "$APP_OUTPUT_FILE_MAP" \
    -target "$TARGET" -sdk "$SDK" "${SDK_COMPAT_FLAGS[@]}" "${VM_STATISTICS_COMPAT_FLAGS[@]}" "${HID_EVENT_SYSTEM_FLAGS[@]}" \
    "${CORE_AUDIO_TAP_FLAGS[@]}" "${GIF_CODEC_FLAGS[@]}" \
    -module-name YQUtilities "${BUILD_VARIANT_FLAGS[@]}" \
    "${APP_SOURCES[@]}" "${GIF_CODEC_OBJECTS[@]}" -o "build/$EXECUTABLE"
xcrun dyld_info -imports "build/$EXECUTABLE" | awk -f Tests/AudioTapImports.awk

echo "▸ Compiling isolated Audio Unit host…"
swiftc -O -parse-as-library -DORBIT_AUDIO_UNIT_WORKER "${BUILD_VARIANT_FLAGS[@]}" -target "$TARGET" -sdk "$SDK" "${SDK_COMPAT_FLAGS[@]}" \
    Sources/YQUtilities/Services/Audio/OrbitAudioUnitHost.swift \
    Sources/YQUtilities/Services/Audio/OrbitAudioUnitWorker.swift \
    Sources/YQUtilities/Services/Audio/OrbitAudioWorkerTrust.swift -o build/OrbitAudioUnitHost

echo "▸ Compiling Finder New File extension…"
swiftc -O -parse-as-library -application-extension -emit-executable \
    -target "$TARGET" -sdk "$SDK" "${SDK_COMPAT_FLAGS[@]}" "${BUILD_VARIANT_FLAGS[@]}" \
    Sources/FinderNewFileExtension/FinderNewFileExtension.swift \
    Sources/YQUtilities/Core/FinderNewFileSupport.swift \
    Sources/YQUtilities/Core/FinderNewFileStrings.swift \
    -framework AppKit -framework FinderSync -Xlinker -e -Xlinker _NSExtensionMain \
    -o build/YQUtilitiesFinderNewFile

echo "▸ Compiling protected fan helper…"
swiftc -O -target "$TARGET" -sdk "$SDK" "${SDK_COMPAT_FLAGS[@]}" "${BUILD_VARIANT_FLAGS[@]}" \
    Sources/YQUtilities/Services/FanControl/FanControlSupport.swift \
    Sources/YQUtilities/Services/FanControl/FanControlXPC.swift \
    Sources/YQUtilities/Services/SystemMonitor/SMCClient.swift \
    Sources/YQUtilities/Services/Metrics/TemperatureSensorSelector.swift \
    Sources/YQUtilities/Services/FanControl/FanControlHardware.swift \
    Sources/FanControlHelper/main.swift \
    -o "build/$FAN_HELPER_ID"
"build/$FAN_HELPER_ID" --selftest

echo "▸ Compiling Now Playing adapter…"
swiftc -O -target "$TARGET" -sdk "$SDK" "${SDK_COMPAT_FLAGS[@]}" -emit-library \
    -module-name YQUtilitiesNowPlaying \
    Sources/NowPlayingAdapter/NowPlayingAdapter.swift \
    Sources/NowPlayingAdapter/NowPlayingQueue.swift \
    Sources/NowPlayingAdapter/NowPlayingSelection.swift \
    Sources/YQUtilities/Services/Notch/NotchPlaybackSource.swift \
    Sources/YQUtilities/Services/Notch/NotchPlaybackCommand.swift \
    -o "build/$NOW_PLAYING_ADAPTER"

echo "▸ Generating app icon…"
# Use the same pinned SDK as the app build: the default MacOSX.sdk may be 27,
# whose Command Line Tools copy is missing Foundation headers MakeIcon needs.
swift -sdk "$SDK" Tools/MakeIcon.swift build/AppIcon.iconset
xattr -c -r build/AppIcon.iconset build/AppIcon.icns build/MenuBarIcon.png build/MenuBarIcon@2x.png build/BrandMark.png 2>/dev/null || true
# YQ uses its own icon, not the upstream adaptive brand catalog.
echo "▸ Assembling and signing bundle…"
STAGE_TMP="$(mktemp -d)"
STAGE="$STAGE_TMP/$APP_NAME.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources" \
    "$STAGE/Contents/Library/LaunchDaemons" "$STAGE/Contents/Library/LaunchServices"
cp "build/$EXECUTABLE" "$STAGE/Contents/MacOS/$EXECUTABLE"
cp "build/$FAN_HELPER_ID" "$STAGE/Contents/Library/LaunchServices/$FAN_HELPER_ID"
mkdir -p "$STAGE/Contents/Frameworks"
cp "build/$NOW_PLAYING_ADAPTER" "$STAGE/Contents/Frameworks/$NOW_PLAYING_ADAPTER"
cp Resources/now-playing.pl "$STAGE/Contents/Resources/now-playing.pl"
cp Resources/agent-prices.json "$STAGE/Contents/Resources/agent-prices.json"
cp Resources/com.yqsoftware.utilities.fan-control.plist \
    "$STAGE/Contents/Library/LaunchDaemons/$FAN_HELPER_ID.plist"
cp Resources/Info.plist "$STAGE/Contents/Info.plist"
AU_HOST="$STAGE/Contents/Helpers/Orbit Audio Unit Host.app"
mkdir -p "$AU_HOST/Contents/MacOS" "$AU_HOST/Contents/Resources"
cp build/OrbitAudioUnitHost "$AU_HOST/Contents/MacOS/OrbitAudioUnitHost"
cp Resources/OrbitAudioUnitHost-Info.plist "$AU_HOST/Contents/Info.plist"
cp Resources/OrbitAudioUnitHost.entitlements "$AU_HOST/Contents/Resources/Signing.entitlements"
# App Intents extraction requires full Xcode, not the standalone CLT.
# Keep local builds possible; customer release checks must require metadata.
if INTENTS_PROCESSOR="$(xcrun --find appintentsmetadataprocessor 2>/dev/null)"; then
    "$INTENTS_PROCESSOR" --binary-file "build/$EXECUTABLE" --module-name YQUtilities \
        --sdk-root "$SDK" --target-triple "$TARGET" --deployment-target 14.0 \
        --output "$STAGE/Contents/Resources" --compile-time-extraction
else
    echo "⚠ Full Xcode is required to package Shortcuts metadata; actions are not registered in this local build."
fi
FINDER_EXTENSION="$STAGE/Contents/PlugIns/YQUtilitiesFinderNewFile.appex"
mkdir -p "$FINDER_EXTENSION/Contents/MacOS" "$FINDER_EXTENSION/Contents/Resources"
cp build/YQUtilitiesFinderNewFile "$FINDER_EXTENSION/Contents/MacOS/"
cp Resources/FinderNewFileExtension/Info.plist "$FINDER_EXTENSION/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_BUNDLE_ID.finder-new-file" "$FINDER_EXTENSION/Contents/Info.plist"
for lproj in Resources/FinderNewFileExtension/*.lproj(N); do
    cp -R "$lproj" "$FINDER_EXTENSION/Contents/Resources/"
done
cp -R Resources/FinderNewFileTemplates "$STAGE/Contents/Resources/"
cp CHANGELOG.md "$STAGE/Contents/Resources/CHANGELOG.md"
cp LICENSE "$STAGE/Contents/Resources/Orbit-Utilities-LICENSE.txt"
cp Resources/AutoEq-LICENSE.txt "$STAGE/Contents/Resources/AutoEq-LICENSE.txt"
cp UPSTREAM.md "$STAGE/Contents/Resources/Orbit-Utilities-UPSTREAM.md"
for lproj in Resources/*.lproj(N); do
    cp -R "$lproj" "$STAGE/Contents/Resources/"
done
if (( DEV )); then
    # A distinct identity so the Developer build installs and runs next to the
    # official app, with its own permissions, preferences and login item.
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_BUNDLE_ID" "$STAGE/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLName $APP_BUNDLE_ID.finder-new-file" "$STAGE/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 yqutilities-dev-new-file" "$STAGE/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName $APP_NAME" "$STAGE/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$STAGE/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable $EXECUTABLE" "$STAGE/Contents/Info.plist"
    FAN_PLIST="$STAGE/Contents/Library/LaunchDaemons/$FAN_HELPER_ID.plist"
    /usr/libexec/PlistBuddy -c "Set :Label $FAN_HELPER_ID" "$FAN_PLIST"
    /usr/libexec/PlistBuddy -c "Set :BundleProgram Contents/Library/LaunchServices/$FAN_HELPER_ID" "$FAN_PLIST"
    /usr/libexec/PlistBuddy -c "Delete :MachServices:com.yqsoftware.utilities.fan-control" "$FAN_PLIST"
    /usr/libexec/PlistBuddy -c "Add :MachServices:$FAN_HELPER_ID bool true" "$FAN_PLIST"
    # Stamp the source commit + build time so the running dev app shows (in About)
    # exactly which code it was compiled from. Lets you verify it matches HEAD before
    # testing, instead of unknowingly running a stale build. Dev-only; never shipped.
    SHA="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
    [[ -n "$(git status --porcelain 2>/dev/null)" ]] && SHA="$SHA-dirty"
    /usr/libexec/PlistBuddy -c "Add :YQUtilitiesBuildCommit string '$SHA · $(date '+%Y-%m-%d %H:%M')'" "$STAGE/Contents/Info.plist"
    echo "  stamped dev build: $SHA"
fi
FAN_HELPER_VERSION="$(
    export LC_ALL=C
    /usr/bin/shasum -a 256 \
        "$STAGE/Contents/Library/LaunchServices/$FAN_HELPER_ID" \
        "$STAGE/Contents/Library/LaunchDaemons/$FAN_HELPER_ID.plist" \
        | /usr/bin/awk '{print $1}' | /usr/bin/shasum -a 256 \
        | /usr/bin/awk '{print $1}'
)"
/usr/libexec/PlistBuddy -c "Add :YQUtilitiesFanControlHelperVersion string '$FAN_HELPER_VERSION'" \
    "$STAGE/Contents/Info.plist"
printf 'APPL????' > "$STAGE/Contents/PkgInfo"
cp build/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
cp Sources/RecorderGIFCodec/vendor/cgif/LICENSE "$STAGE/Contents/Resources/cgif-LICENSE.txt"
cp build/MenuBarIcon.png build/MenuBarIcon@2x.png build/BrandMark.png "$STAGE/Contents/Resources/"
if [[ -f build/Assets.car ]]; then
    cp build/Assets.car "$STAGE/Contents/Resources/Assets.car"
fi
if [[ -d Resources/Gifs ]]; then
    mkdir -p "$STAGE/Contents/Resources/Gifs"
    cp Resources/Gifs/*.gif "$STAGE/Contents/Resources/Gifs/"
fi
if ! cmp -s Resources/Gifs/highlights-notch.gif "$STAGE/Contents/Resources/Gifs/highlights-notch.gif"; then
    echo "Dynamic Island tour GIF is missing or differs from the bundled copy" >&2
    exit 1
fi
if [[ -d Resources/Images ]]; then
    mkdir -p "$STAGE/Contents/Resources/Images"
    cp Resources/Images/* "$STAGE/Contents/Resources/Images/"
fi
xattr -c -r "$STAGE" 2>/dev/null || true

# Signing, in order of preference:
#   1. Developer ID Application — the real, Apple-issued identity used for
#      notarized releases. Signed with the hardened runtime (required for
#      notarization), the app's entitlements and a secure timestamp. Gives a
#      stable, team-based designated requirement, so permissions persist across
#      updates AND Gatekeeper shows no "unverified developer" warning.
#   2. "YQUtilities Utils Signing" — the legacy stable self-signed identity, kept
#      as a fallback so contributors without a Developer ID still get a constant
#      designated requirement across their local builds.
#   3. Ad-hoc — fresh clone with no identity at all.
DEVID="$(developer_id_identity)"
# Both builds use the same read-only domain for menu presentation; only
# the bundle identifier differs. File requests are authenticated separately.
cp "$ENTITLEMENTS" "$STAGE/Contents/Resources/Signing.entitlements"
FINDER_MENU_ENTITLEMENTS="$FINDER_EXTENSION/Contents/Resources/Signing.entitlements"
cp Resources/FinderNewFileExtension/Entitlements.plist "$FINDER_MENU_ENTITLEMENTS"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.temporary-exception.shared-preference.read-only array' "$FINDER_MENU_ENTITLEMENTS"
/usr/libexec/PlistBuddy -c "Add :com.apple.security.temporary-exception.shared-preference.read-only:0 string $APP_BUNDLE_ID.finder-new-file-menu" "$FINDER_MENU_ENTITLEMENTS"
codesign_app() {
    local target="$1"
    if [[ -n "$DEVID" ]]; then
        sign_finder_new_file_extension "$target" "$DEVID" 1
        codesign_with_timestamp_retry --force --strip-disallowed-xattrs --options runtime --timestamp \
            --entitlements "$target/Contents/Resources/Signing.entitlements" --sign "$DEVID" "$target"
    elif legacy_identity_installed; then
        sign_finder_new_file_extension "$target" "$LEGACY_IDENTITY"
        codesign --force --strip-disallowed-xattrs --sign "$LEGACY_IDENTITY" "$target"
    else
        sign_finder_new_file_extension "$target" -
        codesign --force --strip-disallowed-xattrs --sign - "$target"
    fi
}

codesign_fan_helper() {
    local target="$1"
    if [[ -n "$DEVID" ]]; then
        codesign_with_timestamp_retry --force --strip-disallowed-xattrs --options runtime --timestamp \
            --identifier "$FAN_HELPER_ID" --sign "$DEVID" "$target"
    elif legacy_identity_installed; then
        codesign --force --strip-disallowed-xattrs --identifier "$FAN_HELPER_ID" \
            --sign "$LEGACY_IDENTITY" "$target"
    else
        codesign --force --strip-disallowed-xattrs --identifier "$FAN_HELPER_ID" --sign - "$target"
    fi
}

codesign_now_playing_adapter() {
    local target="$1"
    if [[ -n "$DEVID" ]]; then
        codesign_with_timestamp_retry --force --strip-disallowed-xattrs --options runtime --timestamp \
            --identifier "$NOW_PLAYING_ADAPTER_ID" --sign "$DEVID" "$target"
    elif legacy_identity_installed; then
        codesign --force --strip-disallowed-xattrs --identifier "$NOW_PLAYING_ADAPTER_ID" \
            --sign "$LEGACY_IDENTITY" "$target"
    else
        codesign --force --strip-disallowed-xattrs --identifier "$NOW_PLAYING_ADAPTER_ID" --sign - "$target"
    fi
}

sign_bundle() {
    local bundle="$1"
    local executable="$bundle/Contents/MacOS/$EXECUTABLE"
    local helper="$bundle/Contents/Library/LaunchServices/$FAN_HELPER_ID"
    local adapter="$bundle/Contents/Frameworks/$NOW_PLAYING_ADAPTER"

    if [[ -n "$DEVID" ]]; then
        echo "  signing with Developer ID (hardened runtime): $DEVID"
    elif legacy_identity_installed; then
        echo "  signing with legacy self-signed identity: $LEGACY_IDENTITY"
    else
        echo "  signing ad-hoc (no identity installed — run Tools/setup-signing.sh)"
    fi
    local audio_host="$bundle/Contents/Helpers/Orbit Audio Unit Host.app"
    if [[ -d "$audio_host" ]]; then
        local audio_identity="${DEVID:-$LEGACY_IDENTITY}"
        [[ -n "$DEVID" ]] || legacy_identity_installed || audio_identity="-"
        if [[ -n "$DEVID" ]]; then
            codesign_with_timestamp_retry --force --strip-disallowed-xattrs --options runtime --timestamp \
                --entitlements "$audio_host/Contents/Resources/Signing.entitlements" --sign "$audio_identity" "$audio_host"
        else
            codesign --force --strip-disallowed-xattrs --entitlements "$audio_host/Contents/Resources/Signing.entitlements" --sign "$audio_identity" "$audio_host"
        fi
        codesign --verify --strict "$audio_host"
    fi
    [[ -f "$helper" ]] && codesign_fan_helper "$helper"
    [[ -f "$adapter" ]] && codesign_now_playing_adapter "$adapter"
    codesign_app "$bundle"

    # If local filesystem metadata invalidates the first signature, sign once
    # more. The installed Developer bundle is signed again after the final copy.
    if ! codesign --verify --deep --strict "$bundle" >/dev/null 2>&1; then
        echo "  re-signing after filesystem metadata settled"
        xattr -c -r "$bundle" 2>/dev/null || true
        [[ -f "$helper" ]] && codesign_fan_helper "$helper"
        [[ -f "$adapter" ]] && codesign_now_playing_adapter "$adapter"
        codesign_app "$bundle"
    fi
    [[ -f "$executable" ]] && codesign --verify --strict "$executable"
    [[ -f "$helper" ]] && codesign --verify --strict "$helper"
    [[ -f "$adapter" ]] && codesign --verify --strict "$adapter"
    codesign --verify --deep --strict "$bundle"
}

sign_installed_bundle() {
    local bundle="$1"
    wait_for_install_metadata "$bundle"
    sign_bundle "$bundle"
}

sign_bundle "$STAGE"

process_is_running() {
    local proc="$1"
    if (( ${#proc} > 15 )); then
        pgrep -f "/Contents/MacOS/$proc" >/dev/null 2>&1
    else
        pgrep -x "$proc" >/dev/null 2>&1
    fi
}

stop_process() {
    local proc="$1"
    if (( ${#proc} > 15 )); then
        pkill -f "/Contents/MacOS/$proc" 2>/dev/null || true
    else
        pkill -x "$proc" 2>/dev/null || true
    fi
    for _ in {1..50}; do
        if ! process_is_running "$proc"; then
            return 0
        fi
        sleep 0.1
    done
    echo "✗ $proc is still running — quit it and retry" >&2
    return 1
}

wait_for_install_metadata() {
    local bundle="$1"
    local missing
    for _ in {1..50}; do
        missing=0
        while IFS= read -r file; do
            if ! xattr -p com.apple.provenance "$file" >/dev/null 2>&1; then
                missing=1
                break
            fi
        done < <(find "$bundle/Contents" -type f ! -path "*/_CodeSignature/*")
        if (( missing == 0 )); then
            return 0
        fi
        sleep 0.1
    done
}

# Installed development builds only need the copy in /Applications. Retaining
# another app in each checkout pollutes application search with stale builds.
if (( DEV )); then
    for old_bundle in "build/stage/$APP_NAME.app" "build/stage.noindex/$APP_NAME.app"; do
        if [[ -d "$old_bundle" ]]; then
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
                -u "$PWD/$old_bundle" >/dev/null 2>&1 || true
            rm -rf "$old_bundle"
        fi
    done
fi

if (( !DEV || !INSTALL )); then
    STAGE_DIRECTORY="${YQ_STAGE_DIR:-build/stage}"
    (( DEV )) && STAGE_DIRECTORY="build/stage.noindex"
    mkdir -p "$STAGE_DIRECTORY"
    BUILD_STAGE="$STAGE_DIRECTORY/$APP_NAME.app"
    rm -rf "$BUILD_STAGE"
    ditto --noextattr --noqtn "$STAGE" "$BUILD_STAGE"
    xattr -c -r "$BUILD_STAGE" 2>/dev/null || true
    if ! codesign --verify --deep --strict "$BUILD_STAGE" >/dev/null 2>&1; then
        if xattr -lr "$BUILD_STAGE" 2>/dev/null | grep -Eq 'com\.apple\.(FinderInfo|ResourceFork|provenance|fileprovider)'; then
            echo "  staging copy has local filesystem metadata; temp bundle was verified"
        else
            codesign --verify --deep --strict "$BUILD_STAGE"
        fi
    fi
    echo "✓ Bundle ready: $BUILD_STAGE"
fi

if (( INSTALL )); then
    echo "▸ Installing into /Applications…"
    stop_process "$EXECUTABLE"
    # Only an official install replaces the pre-rename official apps. The
    # Developer variant must coexist with them just as it does with YQUtilities.
    if (( ! DEV )); then
        for legacy in "YQLegacyUtilities:YQLegacyUtilities" "YQUtilities Utils:YQUtilitiesUtils"; do
            name="${legacy%%:*}"; proc="${legacy##*:}"
            if [[ -d "/Applications/$name.app" ]]; then
                stop_process "$proc"
                rm -rf "/Applications/$name.app"
                echo "  (legacy $name.app removed)"
            fi
        done
    fi
    INSTALL_DEST="/Applications/$APP_NAME.app"
    rm -rf "$INSTALL_DEST"
    ditto --noextattr --noqtn "$STAGE" "$INSTALL_DEST"
    sign_installed_bundle "$INSTALL_DEST"
    echo "✓ Installed: $INSTALL_DEST"
fi
