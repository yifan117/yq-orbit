// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate export protection checks and group local settings reconciliation.

import AppKit
import Darwin
import UniformTypeIdentifiers

/// Settings backup: writes the exportable preferences to a plist and brings
/// one back in. Importing replaces the current preferences and relaunches, so
/// every service, panel and status item comes back from a clean state instead
/// of chasing 25 live re-syncs.
enum SettingsBackup {
    /// Shows the save panel and writes the file. nil = user cancelled.
    @discardableResult
    static func runExportPanel() -> Bool? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Orbit Utilities Settings.plist"
        panel.allowedContentTypes = [.propertyList]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        ScratchpadService.shared.prepareForSettingsBackup()
        return write(to: url)
    }

    /// Writes the backup file; false when it could not be saved.
    static func write(to url: URL, from defaults: UserDefaults = .standard,
                      requiresOwnerRead: Bool = false) -> Bool {
        // object(forKey:) sees through to registered defaults, so the file is
        // a complete snapshot: importing it reproduces this exact setup even
        // where the user never touched a control.
        let payload = SettingsBackupSupport.payload(appVersion: AppInfo.version) {
            defaults.object(forKey: $0)
        }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: payload,
                                                          format: .xml,
                                                          options: 0)
            let manager = FileManager.default
            let target = url.resolvingSymlinksInPath()
            // attributesOfItem sees a dangling link, too. Never replace the link
            // itself, a read-only Nix target, or a non-regular destination.
            func destination() throws -> (replace: Bool, mode: mode_t)? {
                do {
                    _ = try manager.attributesOfItem(atPath: url.path)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    return (false, 0o600)
                }
                let fields = try manager.attributesOfItem(atPath: target.path)
                guard fields[.type] as? FileAttributeType == .typeRegular,
                      let mode = fields[.posixPermissions] as? NSNumber,
                      manager.isWritableFile(atPath: target.path) else { return nil }
                return (true, mode.uint16Value & 0o600)
            }
            guard let plan = try destination() else { return false }
            let directory = target.deletingLastPathComponent()
            try manager.createDirectory(at: directory,
                                        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Stage on the same volume, outside the dotfiles folder's inherited ACLs.
            let stagingDirectory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                   appropriateFor: directory, create: true)
            defer { try? manager.removeItem(at: stagingDirectory) }
            let staged = stagingDirectory.appendingPathComponent("settings.plist")
            let descriptor = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, plan.mode)
            guard descriptor >= 0 else { return false }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            // Check the effective protection before writing any preferences.
            func isPrivate(_ fd: Int32) -> Bool {
                guard let security = filesec_init() else { return false }
                defer { filesec_free(security) }
                var attributes = stat()
                guard fstatx_np(fd, &attributes, security) == 0, attributes.st_uid == geteuid() else { return false }
                let effective = attributes.st_mode & 0o7777
                guard effective & plan.mode == effective,
                      !requiresOwnerRead || effective & 0o400 != 0 else { return false }

                var acl: Int32 = 0
                var volume = statfs()
                return filesec_query_property(security, FILESEC_ACL, &acl) == 0 && acl == 0
                    && fstatfs(fd, &volume) == 0 && volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0
            }
            guard isPrivate(descriptor) else { return false }
            try file.write(contentsOf: data)
            try file.close()
            try MediaSupport.installStagedOutput(staged, at: target, replacingExisting: plan.replace)
            return true
        } catch {
            return false
        }
    }

    /// Shows the open panel; nil = user cancelled.
    static func runImportPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList, .xml]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Reads and validates a backup; nil when the file is not one of ours.
    static func readSettings(at url: URL) -> [String: Any]? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        func read(_ item: URL) -> Data? {
            let target = item.resolvingSymlinksInPath()
            guard (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return try? Data(contentsOf: target)
        }
        var coordinatedData: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) {
            coordinatedData = read($0)
        }
        guard let bytes = coordinatedData ?? read(url) else { return nil }
        do {
            let root = try PropertyListSerialization.propertyList(from: bytes, options: [], format: nil)
            guard let settings = root as? [String: Any] else { return nil }
            return SettingsBackupSupport.sanitizedSettings(from: settings)
        } catch {
            return nil
        }
    }

    /// Applies the file's values and relaunches.
    static func applyAndRelaunch(settings: [String: Any]) {
        // A declined restart would leave an open scratchpad unable to save edits.
        guard !ScreenRecorderService.shared.shouldCancelTerminationForVideo() else { return }
        ScratchpadService.shared.prepareForSettingsRestore()
        apply(settings: settings)
        FeatureRuntime.shared.relaunchApp()
    }

    /// A backup replaces exportable preferences. A declarative file only
    /// changes the keys it supplies.
    static func apply(settings: [String: Any], replacingMissing: Bool = true,
                      in defaults: Foundation.UserDefaults = UserDefaults.standard) {
        let localRecorderPresets = defaults.data(forKey: DefaultsKey.recorderEditorPresets)
        let localWatermark = defaults.string(forKey: DefaultsKey.screenshotWatermarkStyle)
        let localWatermarkPresets = defaults.string(forKey: DefaultsKey.screenshotWatermarkPresets)
        // A backup carries only the portable half of an exception list: the
        // path of a program that is not an app is authority on one Mac and is
        // filtered out on export (issue #1009). The clear below covers every
        // exported key, so without carrying that half across by hand, applying
        // a backup would delete those entries outright -- including on the Mac
        // the file was written on, where nothing about them was ever wrong.
        // The thumbnail pause lists take such paths too (issue #3033).
        var carried = [String: [String]]()
        let lists = MouseExceptionScope.allCases.map(\.defaultsKey) + SettingsBackupSupport.thumbnailPauseListKeys
        for key in lists {
            let paths = SettingsBackupSupport.pathIdentities(in: defaults.stringArray(forKey: key) ?? [])
            if !paths.isEmpty { carried[key] = paths }
        }
        let windowLayoutPaths = SettingsBackupSupport.pathIdentities(
            in: defaults.stringArray(forKey: DefaultsKey.windowLayoutIgnoredApps) ?? [])
        // Never split existing levels from their units while clearing a
        // backup. Convert the incoming map before replacing the local one.
        let mixerKeys: Set<String> = [DefaultsKey.appVolumes, DefaultsKey.appVolumesArePositions]
        if replacingMissing {
            for key in SettingsBackupSupport.keysToClear(whenImporting: settings).subtracting(mixerKeys) {
                defaults.removeObject(forKey: key)
            }
        }
        if let positions = SettingsBackupSupport.importedAppVolumePositions(settings) {
            defaults.set(true, forKey: DefaultsKey.appVolumesArePositions)
            defaults.set(true, forKey: DefaultsKey.appVolumeBoostFollowsCurve)
            defaults.set(positions, forKey: DefaultsKey.appVolumes)
        } else if replacingMissing {
            defaults.removeObject(forKey: DefaultsKey.appVolumes)
        }
        for (key, value) in settings where !mixerKeys.contains(key) {
            defaults.set(value, forKey: key)
        }
        if replacingMissing, let shared = SettingsBackupSupport.sharedSwitcherPauseList(in: settings) {
            defaults.set(shared, forKey: DefaultsKey.switcherPreviewExcludedApps)
        }
        if let restored = settings[DefaultsKey.recorderEditorPresets] as? Data {
            defaults.set(SettingsBackupSupport.preservingLocalPresetImages(
                restored: restored, local: localRecorderPresets), forKey: DefaultsKey.recorderEditorPresets)
        }
        func restoreWatermark(_ key: String, local: String?,
                              merge: (String?, String?) -> String) {
            guard replacingMissing || settings[key] != nil else { return }
            defaults.set(merge(settings[key] as? String, local), forKey: key)
        }
        restoreWatermark(DefaultsKey.screenshotWatermarkStyle, local: localWatermark,
                         merge: SettingsBackupSupport.restoredScreenshotWatermark)
        restoreWatermark(DefaultsKey.screenshotWatermarkPresets, local: localWatermarkPresets,
                         merge: SettingsBackupSupport.restoredScreenshotWatermarkPresets)
        for (key, paths) in carried where replacingMissing || settings[key] != nil {
            defaults.set(SettingsBackupSupport.restoredExceptionList(
                restored: defaults.stringArray(forKey: key) ?? [],
                carried: paths), forKey: key)
        }
        if !windowLayoutPaths.isEmpty && (replacingMissing || settings[DefaultsKey.windowLayoutIgnoredApps] != nil) {
            defaults.set(SettingsBackupSupport.restoredExceptionList(
                restored: defaults.stringArray(forKey: DefaultsKey.windowLayoutIgnoredApps) ?? [],
                carried: windowLayoutPaths), forKey: DefaultsKey.windowLayoutIgnoredApps)
        }
    }

    /// `--export-settings FILE` and `--import-settings FILE`, for scripts and
    /// dotfiles. Runs before the app starts, so no menu bar item or window
    /// appears.
    static func runCommandAndExit(_ command: SettingsBackupSupport.Command) -> Never {
        switch command {
        case .conflictingFlags:
            failCommand("use exactly one settings backup flag")
        case .missingFile(let flag):
            failCommand("\(flag) needs a file path")
        case .export(let path):
            Defaults.register()
            guard write(to: URL(fileURLWithPath: path)) else { failCommand("could not save \(path)") }
            print("SETTINGS: exported to \(path)")
        case .import(let path):
            // A running app keeps the settings it already loaded and saves some
            // of them again, over the imported ones. The Import button
            // relaunches for the same reason.
            if anotherInstanceIsRunning(Bundle.main.bundleIdentifier ?? "") {
                failCommand("quit the app before importing settings")
            }
            guard let settings = readSettings(at: URL(fileURLWithPath: path)) else {
                failCommand("\(path) is not a valid Orbit Utilities backup")
            }
            Defaults.register()
            apply(settings: settings)
            // The process exits next; make sure the writes reach the store.
            UserDefaults.standard.synchronize()
            print("SETTINGS: imported from \(path)")
        }
        exit(EXIT_SUCCESS)
    }

    private static func failCommand(_ message: String) -> Never {
        FileHandle.standardError.write(Data("SETTINGS: \(message)\n".utf8))
        exit(EXIT_FAILURE)
    }

    /// The optional settings file (issue #497).
    static var configFileURL: URL {
        SettingsBackupSupport.configFileURL(
            environment: ProcessInfo.processInfo.environment,
            home: FileManager.default.homeDirectoryForCurrentUser,
            isDeveloperBuild: AppInfo.isDeveloperBuild)
    }

    /// The Advanced page's explicit save to the settings file. The app never
    /// writes it on its own. The next launch must be able to read the snapshot.
    static func writeConfigFile(to url: URL = configFileURL, from defaults: UserDefaults = .standard) -> Bool {
        write(to: url, from: defaults, requiresOwnerRead: true)
    }

    /// A normal app launch overlays the declared keys after migrating local
    /// settings, so a migration cannot copy a declaration into an omitted key.
    /// The plist is owned by the user or their dotfiles manager.
    static func applyConfigFileAtLaunch(arguments: [String] = CommandLine.arguments,
                                        bundleID: String? = Bundle.main.bundleIdentifier,
                                        url: URL = configFileURL,
                                        defaults: UserDefaults = .standard,
                                        running: (String) -> Bool = anotherInstanceIsRunning) -> Set<String> {
        guard let bundleID, SettingsBackupSupport.appliesConfigFile(arguments: arguments),
              FileManager.default.fileExists(atPath: url.path), !running(bundleID),
              let imported = readSettings(at: url) else { return [] }
        let settings = SettingsBackupSupport.configOverrides(from: imported)
        guard !settings.isEmpty else { return [] }
        let managedFeatures = Set(settings.keys).intersection(AppFeature.availabilityDefaults.keys)
        let levels = DefaultsKey.appVolumes
        let units = DefaultsKey.appVolumesArePositions
        var keys = Set(settings.keys)
        if keys.contains(levels) { keys.insert(units) }
        if keys.contains(DefaultsKey.mediaImageWatermarkKind) { keys.insert(DefaultsKey.mediaImageWatermarkText) }
        var local: [String: Any] = [:]
        for key in keys { local[key] = defaults.object(forKey: key) }

        let portable = SettingsBackupSupport.portableSettings(local)
        var changed: [String: Any] = [:]
        for (key, value) in settings {
            if !SettingsBackupSupport.matchesPortableValue(value, local: portable[key], key: key) {
                changed[key] = value
            }
        }
        // Compare the mixer in a common unit, then apply both keys together.
        if let positions = SettingsBackupSupport.importedAppVolumePositions(settings) {
            let unchanged = positions == local[levels] as? [String: Double]
                || (settings[units] as? Bool != true && changed[levels] == nil)
            for key in [levels, units] { changed[key] = unchanged ? nil : settings[key] }
        }
        if !changed.isEmpty {
            let incoming = SettingsBackupSupport.keepingLocalMediaLogos(changed, local: local)
            apply(settings: incoming, replacingMissing: false, in: defaults)
        }
        return managedFeatures
    }

    static func anotherInstanceIsRunning(_ bundleID: String) -> Bool {
        let pid = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != pid }
    }
}
