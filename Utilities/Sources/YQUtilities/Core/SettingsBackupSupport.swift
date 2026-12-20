// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Share portable backup transformations and validate related settings together.

import Foundation

/// The portable part of the app's settings: what a backup file carries and
/// how an incoming file is validated. Pure logic so the harness can pin down
/// exactly which keys travel (and, more importantly, which never do).
enum SettingsBackupSupport {
    static let formatVersionKey = "yqutilitiesBackupVersion"
    static let appVersionKey = "yqutilitiesBackupAppVersion"
    static let settingsKey = "settings"
    static let formatVersion = 1

    /// `YQUtilities --export-settings FILE` and `YQUtilities --import-settings FILE`
    /// write and apply the same file as the buttons in Advanced settings.
    enum Command: Equatable {
        case export(path: String)
        case `import`(path: String)
        case missingFile(flag: String)
        case conflictingFlags
    }

    static let exportFlag = "--export-settings"
    static let importFlag = "--import-settings"

    /// nil when neither flag is given. A flag followed by another option or by
    /// nothing has no file to work on.
    static func command(in arguments: [String]) -> Command? {
        var request: Command?
        for index in arguments.indices {
            let flag = arguments[index]
            guard flag == importFlag || flag == exportFlag else { continue }
            guard request == nil else { return .conflictingFlags }
            let next = index + 1
            if next == arguments.endIndex || arguments[next].hasPrefix("-") {
                request = .missingFile(flag: flag)
            } else {
                let path = arguments[next]
                request = flag == importFlag ? .import(path: path) : .export(path: path)
            }
        }
        return request
    }

    /// Keys the backup carries: every registered preference, the availability
    /// layer, and the deliberately unregistered selection/layout keys — minus
    /// state that belongs to one machine or one moment.
    static func exportKeys() -> Set<String> {
        var keys = Set(Defaults.registeredDefaults.keys)
        keys.formUnion(AppFeature.availabilityDefaults.keys)
        keys.formUnion(unregisteredPreferenceKeys)
        keys.subtract(machineStateKeys)
        return keys
    }

    /// Backups written before Dynamic Island existed have no island keys.
    /// Importing one must not erase the receiving Mac's island preferences.
    static func omitsDynamicIslandSettings(_ settings: [String: Any]) -> Bool {
        dynamicIslandKeys(in: exportKeys()).isDisjoint(with: settings.keys)
    }

    static func keysToClear(whenImporting settings: [String: Any]) -> Set<String> {
        let all = exportKeys()
        let island = dynamicIslandKeys(in: all)
        return island.isDisjoint(with: settings.keys) ? all.subtracting(island) : all
    }

    private static func dynamicIslandKeys(in keys: Set<String>) -> Set<String> {
        let availability = Set(AppFeature.features(in: .dynamicIsland).map(\.availabilityKey))
        return keys.filter {
            $0.hasPrefix("notch") || $0 == DefaultsKey.panelControlNotch
                || availability.contains($0)
        }
    }

    /// Preferences stored without a registered default (absence means "use
    /// the built-in behavior"), still part of how the user set the app up.
    static let unregisteredPreferenceKeys: Set<String> = [
        DefaultsKey.autoQuitEnabled,
        DefaultsKey.shelfEnabled,
        DefaultsKey.finderCutPasteEnabled,
        DefaultsKey.textSnippets,
        DefaultsKey.radialMenuItems,
        DefaultsKey.radialMenuProfiles,
        DefaultsKey.commandBarLinks,
        DefaultsKey.commandBarRowShortcuts,
        DefaultsKey.language,
        DefaultsKey.appVolumes,
        DefaultsKey.appVolumesArePositions,
        DefaultsKey.appOutputDevices,
        DefaultsKey.mixerCallAppVolumeEnabled,
        DefaultsKey.mixerHiddenApps,
        DefaultsKey.preferredInputDevice,
        DefaultsKey.soundOutputSwitcherDeviceUIDs,
        DefaultsKey.menuBarCPU,
        DefaultsKey.menuBarGPU,
        DefaultsKey.menuBarMemory,
        DefaultsKey.menuBarNetwork,
        DefaultsKey.menuBarBattery,
        DefaultsKey.menuBarPower,
        DefaultsKey.panelSectionOrder,
        DefaultsKey.panelUtilityOrder,
        DefaultsKey.panelControlOrder,
        DefaultsKey.panelToggleOrder,
        DefaultsKey.panelSystemOrder,
        DefaultsKey.panelNetworkOrder,
        DefaultsKey.panelDiskOrder,
        DefaultsKey.panelPowerOrder,
        DefaultsKey.panelCollapsedSections,
        DefaultsKey.quickLauncherItemOrder,
        // Legacy island layouts stay restorable; absence selects the new layout.
        DefaultsKey.notchQuickAccessSide,
        DefaultsKey.notchQuickAccessSecond,
        DefaultsKey.notchQuickAccessThird,
        DefaultsKey.systemShortcutTakeOverKeys,
        // Experience flags: a restored Mac must not replay onboarding or the
        // feature intros the user has already been through.
        DefaultsKey.hasOnboarded,
        DefaultsKey.onboardingStep,
        DefaultsKey.featuresOnboardingVersion,
        DefaultsKey.lastUpdateIntroVersion,
        DefaultsKey.supportUpdateIntroVersion,
        DefaultsKey.updateHighlightsSeenVersion,
        DefaultsKey.featureHubKeptFeatures,
        DefaultsKey.brightnessUpdatePromptState,
        DefaultsKey.panelCollapsedResetVersion,
    ]

    /// Never exported: live state, per-machine placement, private content and
    /// anything an update flow owns. Clipboard entries and shelf items stay
    /// out by construction (they are not preference keys), listed here only
    /// when they would otherwise slip in through the registered set.
    static let machineStateKeys: Set<String> = [
        DefaultsKey.displaysSwitchedOff,
        DefaultsKey.displaysSwitchedOffFingerprints,
        // Agent profiles are folders on this Mac whose sign-in the cards use,
        // never settings to bring to another one.
        DefaultsKey.notchAgentsCodexProfiles,
        DefaultsKey.notchAgentsClaudeProfile,
        DefaultsKey.dockPreviewRestoreAutohide,
        // The Space arrangement setting to put back, and a Dock restart still
        // owed, belong to this Mac's Dock.
        DefaultsKey.spacesOrderRestore,
        DefaultsKey.spacesOrderRestartPending,
        // A Bluetooth restore owed by one sleeping Mac means nothing on another.
        DefaultsKey.bluetoothSleepRestorePending,
        DefaultsKey.micMuteActive,
        DefaultsKey.micMuteReleasePending,
        DefaultsKey.micMuteReleasedUIDs,
        DefaultsKey.micMuteSavedVolume,
        // Levels and device ids belong to the microphones of one Mac.
        DefaultsKey.micMuteSavedVolumes,
        DefaultsKey.micMuteSavedChannelVolumes,
        DefaultsKey.micMuteSavedControls,
        DefaultsKey.micMuteProtectedChannels,
        DefaultsKey.micMutePendingLegacyControls,
        DefaultsKey.micMuteMixerHandoffUID,
        DefaultsKey.micMuteManualCheckNeeded,
        DefaultsKey.micMuteMutedDevices,
        DefaultsKey.cleanerLastAutoRun,
        // When the last check ran and what it found belong to one Mac.
        DefaultsKey.appUpdatesLastCheck,
        DefaultsKey.appUpdatesLastCount,
        DefaultsKey.appUpdatesNotifiedIDs,
        DefaultsKey.cleanerLastAutoFreed,
        DefaultsKey.cleanerLastAutoFailed,
        DefaultsKey.whatsAppDownloadsAutomaticStartDate,
        DefaultsKey.whatsAppDownloadsLastAutoRun,
        DefaultsKey.whatsAppDownloadsLastCleanup,
        DefaultsKey.whatsAppDownloadsLastCleanupCount,
        DefaultsKey.whatsAppDownloadsLastCleanupBytes,
        DefaultsKey.whatsAppDownloadsLastCleanupFailed,
        DefaultsKey.whatsAppDownloadsLastCleanupAutomatic,
        DefaultsKey.whatsAppDownloadsExclusions,
        DefaultsKey.whatsAppDownloadsAccessConfirmed,
        DefaultsKey.whatsAppOrganizerDestinationPath,
        DefaultsKey.whatsAppOrganizerRecords,
        DefaultsKey.whatsAppOrganizerUndoTransaction,
        DefaultsKey.whatsAppOrganizerLastRun,
        DefaultsKey.whatsAppOrganizerLastMoved,
        DefaultsKey.whatsAppOrganizerLastDuplicates,
        DefaultsKey.whatsAppOrganizerLastFailed,
        // What one person runs most is habit, not configuration.
        DefaultsKey.commandBarUsage,
        DefaultsKey.commandBarQueryHabits,
        DefaultsKey.commandBarQueryHabitKey,
        // A chosen folder is authority on one Mac, not portable configuration.
        // Restoring it elsewhere could search a different volume or trigger a
        // protected-folder prompt without a fresh choice.
        DefaultsKey.commandBarFileScopes,
        DefaultsKey.notchDownloadsFolderBookmark,
        DefaultsKey.wallpaperOwnBookmarks,
        DefaultsKey.wallpaperExcludedOwnPaths,
        DefaultsKey.recorderSaveFolder,
        DefaultsKey.screenshotSaveFolder,
        DefaultsKey.musicBlockReplacementPath,
        // A local watermark file is authority on this Mac, not portable data.
        DefaultsKey.mediaImageWatermarkLogoPath,
        DefaultsKey.simulateUpdate,
        DefaultsKey.updateShowcaseIntroVersion,
        DefaultsKey.updateShowcaseMediaOverride,
        DefaultsKey.unifiedScreenCaptureShortcutMigrated,
        DefaultsKey.restoredScreenCaptureShortcutsMigrated,
        DefaultsKey.orphanedCaptureShortcutMigrated,
        DefaultsKey.notchAgentsOptInMigrated,
        DefaultsKey.settingsWindowWidth,
        DefaultsKey.settingsWindowHeight,
        DefaultsKey.clipboardHistoryWindowWidth,
        DefaultsKey.clipboardHistoryWindowHeight,
        DefaultsKey.clipboardHistoryWindowX,
        DefaultsKey.clipboardHistoryWindowY,
        // The last magnifier level is session history; its remembered/default
        // policy remains portable, but another Mac need not inherit the value.
        DefaultsKey.screenshotLoupeLastZoom,
        DefaultsKey.screenshotSharingDeveloperEndpoint,
        // Whether the audio system let a recording hear the Mac's sound is a
        // grant this Mac gave, not a setting.
        DefaultsKey.recorderSystemAudioTapVerified,
        DefaultsKey.fanControlRecoveryNeeded,
        DefaultsKey.fanControlUnregisterPending,
        DefaultsKey.fanControlInterruptedStop,
        DefaultsKey.fanControlDismissedStop,
        DefaultsKey.fanControlHelperVersion,
        // Control left running on one Mac must not start fans on another.
        DefaultsKey.fanControlResumeConfiguration,
        DefaultsKey.switcherNativeHotkeysSuppressed,
        DefaultsKey.systemShortcutsSuppressed,
        // DDC capability belongs to one physical monitor on one Mac port.
        DefaultsKey.brightnessDDCWriteOnlyPaths,
        // Speaker probe verdicts: the same stated reason as the write-only paths.
        DefaultsKey.displayAudioSilentPaths,
        // Restoring it would skip the one-time recheck of the cache above on
        // a Mac that still holds its own stale verdicts.
        DefaultsKey.brightnessDDCWriteOnlyPathsRechecked,
        DefaultsKey.brightnessDDCReadChecksumRechecked,
        DefaultsKey.brightnessDDCHDMIConverterRechecked,
        DefaultsKey.brightnessForcedSoftwarePaths,
        DefaultsKey.brightnessExtendedDimmingPaths,
        // A fit measured against one Mac's camera housing would misfit another's.
        DefaultsKey.notchCameraFitWidth,
        DefaultsKey.notchCameraFitHeight,
    ]

    /// The file's content: an envelope with the format version, the app
    /// version that wrote it, and the filtered settings.
    static func payload(appVersion: String,
                        valueFor: (String) -> Any?) -> [String: Any] {
        var settings: [String: Any] = [:]
        for key in exportKeys() {
            if let value = valueFor(key) {
                settings[key] = value
            }
        }
        return [
            formatVersionKey: formatVersion,
            appVersionKey: appVersion,
            settingsKey: portableSettings(settings),
        ]
    }

    static func portableSettings(_ settings: [String: Any]) -> [String: Any] {
        let exceptions = portablePreferences(settings)
        return exportedAppVolumes(portableThumbnailPauseLists(exceptions))
    }

    private static func portablePreferences(_ source: [String: Any]) -> [String: Any] {
        let media = portableMediaSettings(portableNotchDisplay(source))
        let keys = Set(MouseExceptionScope.allCases.map(\.defaultsKey)).union([DefaultsKey.windowLayoutIgnoredApps])
        return removingPaths(from: portableDockPreviewRules(media), keys: keys)
    }

    /// Validates an incoming file and returns only the keys this build knows
    /// and exports — unknown, renamed or never-exported keys are dropped, so
    /// a tampered or future file can never write outside the allowed set.
    static func sanitizedSettings(from payload: [String: Any]) -> [String: Any]? {
        guard let version = formatVersion(from: payload), (1...formatVersion).contains(version),
              let content = payload[settingsKey] as? [String: Any] else { return nil }
        let allowed = exportKeys()
        let accepted = content.filter { allowed.contains($0.key) && valueLooksRight($0.key, $0.value) }
        return portableThumbnailPauseLists(portablePreferences(accepted))
    }

    private static func portableDockPreviewRules(_ source: [String: Any]) -> [String: Any] {
        var settings = source
        let scope = DefaultsKey.dockPreviewAppScope
        let apps = DefaultsKey.dockPreviewSelectedApps
        if (settings[scope] as? String).flatMap(DockPreviewAppFilter.Scope.init(rawValue:)) == nil {
            settings.removeValue(forKey: scope)
        }
        if let stored = settings[apps] {
            settings[apps] = (stored as? [String]).map(DockPreviewAppFilter.sanitizedSelection)
        }
        return settings
    }

    /// An explicit position in an older or hand-written file used a linear
    /// boost. Unmarked values are gains, including exports above 2x.
    static func importedAppVolumePositions(_ settings: [String: Any]) -> [String: Double]? {
        guard let format = backupVolumeFormat(settings),
              let levels = settings[DefaultsKey.appVolumes] as? [String: Any] else { return nil }
        return Defaults.appVolumePositions(levels, from: format)
    }

    private static func backupVolumeFormat(_ settings: [String: Any]) -> Defaults.AppVolumeFormat? {
        guard let unit = settings[DefaultsKey.appVolumesArePositions] else { return .gain }
        guard isBoolean(unit) else { return nil }
        return unit as? Bool == true ? .linearBoostPosition : .gain
    }

    /// Official backups carry gains, without either installation marker.
    /// Also validate here so a damaged preference cannot overflow on export.
    private static func exportedAppVolumes(_ settings: [String: Any]) -> [String: Any] {
        let volumeKey = DefaultsKey.appVolumes
        let marker = DefaultsKey.appVolumesArePositions
        var portable = settings
        portable[marker] = nil
        let levels = settings[volumeKey] as? [String: Any]
        let valid = levels?.compactMapValues { Defaults.validAppLevel($0, maximum: 2) }
        if settings[marker] as? Bool == true {
            portable[volumeKey] = valid?.mapValues { Double(MixerRoutingSupport.gain(forVolume: $0)) }
        } else {
            portable[volumeKey] = valid
        }
        return portable
    }

    /// A display mode this version does not offer, such as one kept by an
    /// earlier development build, restores as the automatic choice.
    private static func portableNotchDisplay(_ settings: [String: Any]) -> [String: Any] {
        var result = settings
        if let mode = result[DefaultsKey.notchDisplay] as? String, NotchDisplay(rawValue: mode) == nil {
            result[DefaultsKey.notchDisplay] = NotchDisplay.automatic.rawValue
        }
        return result
    }

    /// An optional settings file the app reads at launch (issue #497): `$XDG_CONFIG_HOME/yqutilities/settings.plist`, or
    /// `~/.config` in its place when the variable is unset, empty or relative,
    /// as the XDG spec asks. The Developer build reads its own folder.
    static func configFileURL(environment: [String: String],
                              home: URL,
                              isDeveloperBuild: Bool) -> URL {
        var base = home.appendingPathComponent(".config", isDirectory: true)
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            base = URL(fileURLWithPath: xdg, isDirectory: true)
        }
        var folder = "yqutilities"
        if isDeveloperBuild {
            folder += "-dev"
        }
        return base
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("settings.plist")
    }

    /// Every cleanup, diagnostic and backup mode is a `--` flag, and none of
    /// them should take on the file's settings; only a plain launch does.
    static func appliesConfigFile(arguments: [String]) -> Bool {
        !arguments.dropFirst().contains { $0.hasPrefix("--") }
    }

    /// These portable values contain JSON re-encoded by both export and import.
    /// Object key order can change even when the user has changed no setting.
    static func matchesPortableValue(_ value: Any, local: Any?, key: String) -> Bool {
        if value as? NSObject == local as? NSObject { return true }
        func object(_ raw: Any?) -> NSObject? {
            let bytes: Data
            switch key {
            case DefaultsKey.screenshotWatermarkStyle, DefaultsKey.screenshotWatermarkPresets,
                 DefaultsKey.mediaImageProfiles:
                guard let text = raw as? String else { return nil }
                bytes = Data(text.utf8)
            case DefaultsKey.recorderEditorPresets:
                guard let data = raw as? Data else { return nil }
                bytes = data
            default: return nil
            }
            return try? JSONSerialization.jsonObject(with: bytes) as? NSObject
        }
        guard let expected = object(value), let actual = object(local) else { return false }
        return expected == actual
    }

    /// These keys have no registered type for the ordinary backup validator
    /// to inspect. A damaged declaration must leave the local choice intact.
    static func configOverrides(from settings: [String: Any]) -> [String: Any] {
        var switches = Set(AppFeature.availabilityDefaults.keys)
        switches.formUnion([DefaultsKey.autoQuitEnabled, DefaultsKey.shelfEnabled,
                            DefaultsKey.finderCutPasteEnabled, DefaultsKey.hasOnboarded])
        var values = settings
        for (key, value) in settings where switches.contains(key) && !isBoolean(value) {
            values[key] = nil
        }
        if let step = settings[DefaultsKey.onboardingStep], !isInteger(step) {
            values[DefaultsKey.onboardingStep] = nil
        }
        func checkArray<T: Decodable>(_ key: String, of type: T.Type, allowingEmptyData: Bool = false) {
            guard let raw = settings[key] else { return }
            if let data = raw as? Data {
                if allowingEmptyData && data.isEmpty { return }
                if (try? JSONDecoder().decode([T].self, from: data)) != nil { return }
            }
            values[key] = nil
        }
        checkArray(DefaultsKey.textSnippets, of: TextSnippet.self)
        checkArray(DefaultsKey.recorderEditorPresets, of: RecorderEditPreset.self, allowingEmptyData: true)

        // Treat the levels and the unit as one override. Reject the whole group on partial conversion.
        if let levels = settings[DefaultsKey.appVolumes] as? [String: Any],
           let format = backupVolumeFormat(settings) {
            let ceiling = format == .gain ? Double(MixerRoutingSupport.maximumGain) : 2
            if levels.values.contains(where: { Defaults.validAppLevel($0, maximum: ceiling) == nil }) {
                values[DefaultsKey.appVolumes] = nil
            }
        } else {
            values[DefaultsKey.appVolumes] = nil
        }
        if values[DefaultsKey.appVolumes] == nil { values[DefaultsKey.appVolumesArePositions] = nil }
        // These retired switches name choices in the current pickers. Resolve
        // them in the file so they cannot retrigger a Mac migration next time.
        if values.removeValue(forKey: DefaultsKey.switcherShowWindowlessFinder) as? Bool == false,
           values[DefaultsKey.switcherWindowlessApps] == nil {
            values[DefaultsKey.switcherWindowlessApps] = SwitcherWindowlessApps.migrated(showsWindowlessFinder: false).rawValue
        }
        if values.removeValue(forKey: DefaultsKey.screenshotOpenEditorDirectly) as? Bool == true,
           (values[DefaultsKey.screenshotDefaultAction] as? String ?? "").isEmpty {
            values[DefaultsKey.screenshotDefaultAction] = ScreenshotDefaultAction.edit.rawValue
        }
        return values
    }

    /// The portable form leaves out media logos, which name files on one Mac.
    /// Where the file holds exactly that form of this Mac's value, this Mac's
    /// value stays, so applying the file where it was exported keeps the logo.
    static func keepingLocalMediaLogos(_ settings: [String: Any],
                                       local: [String: Any]) -> [String: Any] {
        var result = settings
        let kindKey = DefaultsKey.mediaImageWatermarkKind
        let text = local[DefaultsKey.mediaImageWatermarkText] as? String ?? ""
        if let raw = local[kindKey] as? String, let kind = MediaImageWatermarkKind(rawValue: raw),
           settings[kindKey] as? String == kind.withoutLogo(text: text).rawValue {
            result[kindKey] = raw
        }
        let profilesKey = DefaultsKey.mediaImageProfiles
        if let portable = settings[profilesKey] as? String, let saved = local[profilesKey] as? String {
            result[profilesKey] = MediaSupport.restoringProfileLogos(portable, local: saved)
        }
        return result
    }

    static func formatVersion(from payload: [String: Any]) -> Int? {
        switch payload[formatVersionKey] {
        case let version as Int: return version
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    /// The half of an exception list a backup file never carries, because
    /// `removingPaths` filters it out on the way out.
    static func pathIdentities(in list: [String]) -> [String] {
        list.filter(MouseAppExceptionSupport.isExecutablePathIdentity)
    }

    /// What an exception list should hold once a backup has been applied.
    /// Restoring clears every exported key before writing the file's values,
    /// and the file only has the portable half -- so without carrying the
    /// paths across, applying a backup would delete the entries for programs
    /// that are not apps, including on the Mac the backup was written on. The
    /// restored order wins and a carried path already present is not doubled,
    /// so applying the same backup twice lands on the same list. All five keys
    /// register `[String]()`, so after the clear the read is `[]` rather than
    /// the pre-restore list -- which is what makes this safe on a backup
    /// written before these keys existed, and not only on one that carries an
    /// empty array. (Reasoning from @PathGao's review.)
    static func restoredExceptionList(restored: [String], carried: [String]) -> [String] {
        let supplied = Set(restored)
        return restored + carried.filter { !supplied.contains($0) }
    }

    /// A mouse exception list holds two kinds of identity at once: a bundle
    /// identifier, which names the same app on any Mac, and the resolved path
    /// of a program that has no identifier to be named by (issue #1009). The
    /// never-exported list above already refuses the second kind wherever it
    /// has a key to itself -- `commandBarFileScopes`,
    /// `mediaImageWatermarkLogoPath`, `brightnessDDCWriteOnlyPaths`, all for
    /// the same stated reason: authority on one Mac, not portable
    /// configuration. Here the two kinds share one array, so the refusal has
    /// to be per value rather than per key. Left in, a backup would carry the
    /// short username inside the path, and restoring it on another Mac would
    /// leave a row pointing at a file that is not there -- which
    /// `valueLooksRight` cannot catch, since the value is a perfectly good
    /// `[String]`.
    ///
    /// Driven from `MouseExceptionScope.allCases` rather than a list of keys
    /// spelled here, so a scope that renames its key, or two scopes that come
    /// to share one, are covered without this file being edited.
    private static func removingPaths(from source: [String: Any], keys: Set<String>) -> [String: Any] {
        var portable = source
        for key in keys {
            guard var ids = source[key] as? [String] else { continue }
            ids.removeAll(where: MouseAppExceptionSupport.isExecutablePathIdentity)
            portable[key] = ids // An explicit empty selection must survive.
        }
        return portable
    }

    /// The lists of apps where Dock Preview and the switcher stop capturing
    /// thumbnails. They take a program that is not an app by its path, too
    /// (issue #3033).
    static let thumbnailPauseListKeys = [DefaultsKey.windowPreviewExcludedApps,
                                         DefaultsKey.switcherPreviewExcludedApps]

    private static func portableThumbnailPauseLists(_ source: [String: Any]) -> [String: Any] {
        removingPaths(from: source, keys: Set(thumbnailPauseListKeys))
    }

    /// The switcher's paused apps for a backup written before the switcher
    /// kept its own list, which carries only Dock Preview's. The launch
    /// migration copies that list only while the switcher's key is unset, and
    /// putting this Mac's paths back sets it first, so a restore copies it.
    /// Nil when the backup has the switcher's own list.
    static func sharedSwitcherPauseList(in settings: [String: Any]) -> [String]? {
        guard settings[DefaultsKey.switcherPreviewExcludedApps] == nil else { return nil }
        return settings[DefaultsKey.windowPreviewExcludedApps] as? [String]
    }

    private static func portableMediaSettings(_ source: [String: Any]) -> [String: Any] {
        var copy = source
        let style = DefaultsKey.screenshotWatermarkStyle
        let presets = DefaultsKey.screenshotWatermarkPresets
        let editor = DefaultsKey.recorderEditorPresets
        let profiles = DefaultsKey.mediaImageProfiles
        let kind = DefaultsKey.mediaImageWatermarkKind
        if let raw = source[style] as? String {
            copy[style] = watermark(raw, imagePath: nil).encoded()
        }
        if let raw = source[presets] as? String {
            let portable = portableStyles(raw) { $0.kind != .image }
            copy[presets] = ScreenshotSupport.encodedWatermarkPresets(portable)
        }
        // Recorder images point to private files. An exported preset may carry an empty list only.
        if let data = source[editor] as? Data {
            copy[editor] = rewritingPresets(data) { preset in
                if preset.images?.isEmpty == false { preset.images = nil }
            }
        }
        if let raw = source[profiles] as? String {
            copy[profiles] = MediaSupport.portableImageProfiles(raw)
        }
        if let raw = source[kind] as? String, let mode = MediaImageWatermarkKind(rawValue: raw) {
            copy[kind] = mode.withoutLogo(text: source[DefaultsKey.mediaImageWatermarkText] as? String ?? "").rawValue
        }
        return copy
    }

    private typealias Style = ScreenshotSupport.WatermarkStyle

    private static func watermark(_ raw: String?, imagePath: String?) -> Style {
        var value = raw.flatMap { try? JSONDecoder().decode(Style.self, from: Data($0.utf8)) } ?? Style()
        value.imagePath = imagePath
        return value
    }

    private static func portableStyles(_ raw: String?, including accept: (Style) -> Bool) -> [Style] {
        ScreenshotSupport.decodedWatermarkPresets(raw).compactMap { original in
            guard accept(original) else { return nil }
            var copy = original
            copy.imagePath = nil
            return copy
        }
    }

    private static func rewritingPresets(_ data: Data, edit: (inout RecorderEditPreset) -> Void) -> Data? {
        guard var presets = try? JSONDecoder().decode([RecorderEditPreset].self, from: data) else { return data }
        for index in presets.indices { edit(&presets[index]) }
        return try? JSONEncoder().encode(presets)
    }

    /// Only a choice already made on this Mac can supply an image. A portable
    /// image style keeps its appearance, but cannot select a file on another Mac.
    static func restoredScreenshotWatermark(restored: String?, local: String?) -> String {
        let image = Style.decoded(local).imagePath
        return watermark(restored, imagePath: image).sanitized().encoded()
    }

    /// Image presets stay on their original Mac. Reserve their places before
    /// taking portable text presets, so a restore never discards a local image.
    static func restoredScreenshotWatermarkPresets(restored: String?, local: String?) -> String {
        let pictures = ScreenshotSupport.decodedWatermarkPresets(local).filter { $0.kind == .image }
        let text = portableStyles(restored) { $0.kind == .text }
        return ScreenshotSupport.encodedWatermarkPresets(
            Array(text.suffix(ScreenshotSupport.backdropPresetLimit - pictures.count)) + pictures)
    }

    /// Restoring settings on the same Mac keeps the pictures already owned by
    /// matching presets, just as mouse exceptions keep their local paths.
    static func preservingLocalPresetImages(restored: Data, local: Data?) -> Data {
        guard let local, let saved = try? JSONDecoder().decode([RecorderEditPreset].self, from: local)
        else { return restored }
        let byID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rewritingPresets(restored) { preset in
            if preset.images == nil { preset.images = byID[preset.id]?.images }
        } ?? restored
    }

    /// A backup is a file the user can hand around and edit, so a value has to
    /// look like the setting it claims to be before it is written back. The
    /// registered defaults already say what each setting is, and a value of
    /// the wrong shape is dropped rather than restored: a number where a
    /// switch belongs, or text where a number belongs, would otherwise reach
    /// code that trusts its own settings.
    static func valueLooksRight(_ key: String, _ value: Any) -> Bool {
        switch key {
        case DefaultsKey.notchQuickAccessSide, DefaultsKey.notchQuickAccessSecond, DefaultsKey.notchQuickAccessThird:
            return value is String
        default: break
        }
        guard let expected = Defaults.registeredDefaults[key] else {
            // Not a registered setting, so there is nothing to compare
            // against; the allowed list is the only gate for these.
            return true
        }
        switch expected {
        case is Bool: return isBoolean(value)
        case is Int: return isInteger(value)
        case is Double: return isNumber(value)
        case is String: return value is String
        case is [String]: return value is [String]
        case is [String: String]: return value is [String: String]
        case is [Any]: return value is [Any]
        case is [String: Any]: return value is [String: Any]
        default: return true
        }
    }

    private enum Scalar {
        case boolean, integer, real

        init?(_ value: Any) {
            guard let number = value as? NSNumber else { return nil }
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .boolean
            } else if CFNumberIsFloatType(number) {
                self = .real
            } else {
                self = .integer
            }
        }
    }

    private static func isBoolean(_ value: Any) -> Bool { Scalar(value) == .boolean }
    private static func isInteger(_ value: Any) -> Bool { Scalar(value) == .integer }
    private static func isNumber(_ value: Any) -> Bool {
        guard let scalar = Scalar(value), scalar != .boolean else { return false }
        return (value as? NSNumber)?.doubleValue.isFinite == true
    }
}
