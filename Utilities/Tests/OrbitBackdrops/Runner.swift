// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import SwiftUI
import ImageIO

struct TestSuite {
    func expect(_ result: Bool, _ message: String) { precondition(result, message) }
}

enum GlobalShortcutRole { case keepAwake }

extension GlobalShortcut {
    var isValid: Bool { hasPrintableKey && modifiers.hasPrimaryModifier }
    var hasPrintableKey: Bool { hasUsableKeyCode }
    var displayString: String { "9" }

    static func layoutKeyLabel(for keyCode: Int64, usesCommand: Bool,
                               usesShift: Bool, capsLockOn: Bool) -> String? {
        guard keyCode == 17 else { return nil }
        return capsLockOn ? "1" : (usesShift ? "0" : "T")
    }

    static func checkDigits() {
        typealias Tool = ScreenshotSupport.Tool
        let bare = Self(keyCode: 17, modifiers: [])
        precondition(Tool.shortcutDigit(bare) == nil)
        precondition(Tool.shortcutDigit(bare, capsLockOn: true) == 1)
        precondition(Tool.shortcutDigit(Self(keyCode: 17, modifiers: .shift)) == nil)
        let missing = Self(keyCode: 18, modifiers: [])
        precondition(Tool.shortcutDigit(missing) == 9)
        precondition(Tool.shortcutDigit(missing, capsLockOn: true) == nil)
        precondition(Tool.shortcutDigit(Self(keyCode: 18, modifiers: .shift)) == nil)
        func route(_ digit: Int, caps: Bool = false) -> Tool? {
            Tool.shortcutTool(keyCode: 17, modifiers: [], number: digit, orderRaw: "crop,text",
                              bindingsRaw: "text=:17", enabled: true, capsLockOn: caps)
        }
        precondition(route(1) == .crop && route(2) == nil && route(10) == .text)
        precondition(route(2, caps: true) == .text && route(10, caps: true) == nil)
    }
}

final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: Any] = [:]
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func string(forKey key: String) -> String? { values[key] as? String }
    func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    func set(_ value: Int, forKey key: String) { values[key] = value }
}

struct AppFeature {
    static var screenshot = AppFeature()
    var isAvailable = true
}
private var events: [String] = []
enum ScreenshotLastCaptureStore {
    static func clear() { events.append("clear") }
}

struct QuickToolHotkey {
    let name: String
    func sync(enabled: Bool, shortcut: GlobalShortcut, storageKey: String) -> Bool {
        precondition(storageKey == "screenshot\(name)Shortcut")
        events.append("\(name) \(enabled) \(shortcut.storageValue)")
        return name != "Clipboard"
    }
    func unregister() { events.append(name) }
}

final class Capture {
    let fullScreenHotkey = QuickToolHotkey(name: "FullScreen")
    let lastCaptureHotkey = QuickToolHotkey(name: "LastCapture")
    let clipboardHotkey = QuickToolHotkey(name: "Clipboard")
    let uploadHotkey = QuickToolHotkey(name: "Upload")
    var fullScreenShortcutRegistrationFailed = true, lastCaptureShortcutRegistrationFailed = true
    var clipboardShortcutRegistrationFailed = false, uploadShortcutRegistrationFailed = true
    func syncLatestCapture(with defaults: UserDefaults) { events.append("latest") }
    func teardownSurfaces() { events.append("close") }

    func check(_ base: URL) throws {
        let defaults = UserDefaults.standard
        defaults.values = [DefaultsKey.screenshotFullScreenShortcutEnabled: true,
                           DefaultsKey.screenshotClipboardShortcutEnabled: true,
                           DefaultsKey.screenshotClipboardShortcut: "option:17",
                           DefaultsKey.screenshotUploadShortcutEnabled: true]
        syncWithPreferences()
        precondition(events == ["FullScreen true \(GlobalShortcut.screenshotFullScreenDefault.storageValue)",
                                "LastCapture false \(GlobalShortcut.screenshotLastCaptureDefault.storageValue)",
                                "Clipboard true option:17",
                                "Upload false \(GlobalShortcut.screenshotUploadDefault.storageValue)", "latest"])
        precondition(!fullScreenShortcutRegistrationFailed && !lastCaptureShortcutRegistrationFailed
                     && clipboardShortcutRegistrationFailed && !uploadShortcutRegistrationFailed)
        events = []
        AppFeature.screenshot.isAvailable = false
        syncWithPreferences()
        precondition(!clipboardShortcutRegistrationFailed)
        precondition(events == ["FullScreen", "LastCapture", "Clipboard", "Upload", "clear", "close"])

        defaults.values = [DefaultsKey.screenshotSaveFolder: base.path,
                           DefaultsKey.screenshotSaveSubfolder: "one/../two",
                           DefaultsKey.screenshotFileNamePattern: "Shot-%##",
                           DefaultsKey.screenshotFileNumberNext: 7]
        let original = Self.saveDestination(strings: .init(), fileExtension: "jpg")
        precondition(original.url.path == base.path + "/one/two/Shot-07.jpg")
        try Data().write(to: original.url)
        defaults.set(7, forKey: DefaultsKey.screenshotFileNumberNext)
        let duplicate = Self.saveDestination(strings: .init(), fileExtension: "jpg")
        precondition(duplicate.url.lastPathComponent == "Shot-07 2.jpg" && duplicate.consumedNumber == 7)
        defaults.values[DefaultsKey.screenshotSaveSubfolder] = "one/two/Shot-07.jpg/sub"
        let fallback = Self.saveDestination(strings: .init())
        precondition(fallback.url.path == base.path + "/Shot-08.png")
    }
}

enum PrivateFileStore {
    static var writable = true
    static func createDirectory(at directory: URL) -> Bool { true }
    static func write(_ data: Data, to url: URL) -> Bool {
        writable && (try? data.write(to: url)) != nil
    }
}

@MainActor final class Links {
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    var records: [ScreenshotShareRecord] = []
    var removedRecordIDs = Set<String>()
    var storageDirectory: URL?
    var calls = 0, schedules = 0
    func scheduleExpiryRefresh() { schedules += 1 }
    func deleteRemote(_ record: ScreenshotShareRecord) async throws {
        calls += 1
        if calls == 1 { throw ScreenshotShareError.unavailable }
    }

    func check(_ base: URL) async throws {
        storageDirectory = base
        func link(_ id: String, _ date: Date) -> ScreenshotShareRecord {
            .init(id: id, endpoint: URL(string: "https://example.invalid")!, expiresAt: date, deleteToken: id)
        }
        let live = link("live", .distantFuture), expired = link("old", .distantPast)
        let other = link("other", Date(timeIntervalSinceReferenceDate: 10_000_000_000))
        records = [live]
        try saveRecords([live, other])
        do {
            try await delete(live)
            preconditionFailure("remote failure must propagate")
        } catch ScreenshotShareError.unavailable {}
        precondition(records == [live] && schedules == 0 && removedRecordIDs.isEmpty)
        PrivateFileStore.writable = false
        try await delete(live)
        precondition(records == [other] && removedRecordIDs == ["live"] && schedules == 1)
        PrivateFileStore.writable = true
        try await delete(expired)
        let restored = try loadRecords()
        precondition(restored == [other] && removedRecordIDs == ["live"] && calls == 2)
        do {
            try saveRecords([link("invalid", Date(timeIntervalSinceReferenceDate: .nan))])
            preconditionFailure("encoding failure must be a storage error")
        } catch ScreenshotShareError.localStorage {}
        let preserved = try loadRecords()
        precondition(preserved == restored)
        let index = base.appendingPathComponent("records.json")
        let damaged = Data([0xff])
        try damaged.write(to: index)
        try await delete(other)
        let after = try Data(contentsOf: index)
        precondition(after == damaged && records.isEmpty && removedRecordIDs.contains("other"))
    }
}

extension ScreenshotSupport {
    static func checkIndex(_ base: URL) throws {
        let fd = open(base.path, O_RDONLY | O_DIRECTORY)
        precondition(fd >= 0)
        defer { close(fd) }
        var directory = stat()
        precondition(fstat(fd, &directory) == 0)
        let file = base.appendingPathComponent("kept.png")
        try Data([1]).write(to: file)
        let version = CopyVersion(copyInfo("kept.png", in: fd)!)
        var entries = ["kept.png": version]
        for i in 2..<(2 * copiedFileMaximumCount) { entries["missing-\(i)"] = version }
        sessionCopyIndex = (directory.st_dev, directory.st_ino, entries)
        recordCopy("removed.png", version: version, in: fd, directory: directory)
        precondition(copyIndex(in: fd).count == 2 * copiedFileMaximumCount)
        recordCopy("new.png", version: version, in: fd, directory: directory)
        precondition(copyIndex(in: fd) == ["kept.png": version, "new.png": version])

        // An oversized index must survive in memory, without truncating the saved index.
        let longName = String(repeating: "x", count: copyIndexLimit + 1)
        recordCopy(longName, version: version, in: fd, directory: directory)
        precondition(sessionCopyIndex?.files[longName] == version && copyIndex(in: fd).count == 3)
    }
}

struct ScreenshotFeatureStrings {
    let fileNamePrefix = "Shot", backdropCustomLabel = "Custom", backdropDeletePreset = "Delete"
    let defaultActionCaption = "Action", confirmationPreviewToggle = "Show"
    let confirmationPreviewDurationLabel = "Duration", confirmationPreviewCaption = "Preview"
    let confirmationPreviewUntilDismissed = "Keep", delaySecondsFormat = "%d sec"
}

struct ScreenshotDefaultActionPicker: View {
    let strings: ScreenshotFeatureStrings
    @Binding var selection: String
    var body: some View { EmptyView() }
}

@MainActor struct Settings {
    let strings = ScreenshotFeatureStrings()
    @Binding var defaultActionRaw: String
    @Binding var previewEnabled: Bool
    @Binding var previewDuration: Int

    func check() {
        precondition(confirmationDurationTitle(0) == "Keep" && confirmationDurationTitle(3) == "3 sec")
        _ = defaultActionRow
    }
}

@MainActor struct Swatches {
    let strings = ScreenshotFeatureStrings()
    var model: Self { self }
    func removeBackdropPreset(at index: Int) {}
    func swatch<V: View>(for style: ScreenshotSupport.BackdropStyle, accessibility: String,
                         @ViewBuilder content: () -> V) -> some View { content() }

    func check(_ base: URL) throws {
        let url = base.appendingPathComponent("preview.png")
        try Data([1, 2]).write(to: url)
        let preset = ScreenshotSupport.BackdropStyle(kind: .image, imagePath: url.path)
        precondition(BackdropPickerAssets.savedThumbnail(for: preset) == nil)
        _ = savedSwatch(preset, index: 2)
        let canvas = CGContext(data: nil, width: 440, height: 220, bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(output, canvas.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(output))
        let image = BackdropPickerAssets.savedThumbnail(for: preset)!
        precondition(image.size == CGSize(width: 220, height: 110))
        precondition(BackdropPickerAssets.thumbnail(for: url) === image)
        precondition(BackdropPickerAssets.savedThumbnail(for: .init(kind: .solid, imagePath: url.path)) == nil)
        _ = savedSwatch(preset, index: 2)
    }
}

@main enum Runner {
    @MainActor static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        OrbitBackdropsRegressionTests.run(TestSuite())
        GlobalShortcut.checkDigits()
        try Capture().check(base)
        try ScreenshotSupport.checkIndex(base)
        try Swatches().check(base)
        Settings(defaultActionRaw: .constant("save"), previewEnabled: .constant(true),
                 previewDuration: .constant(0)).check()
        try await Links().check(base)
        print("Orbit backdrops checks passed")
    }
}
