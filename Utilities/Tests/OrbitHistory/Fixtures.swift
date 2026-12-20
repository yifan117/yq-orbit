// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Record hotkey ownership and replace app dependencies in isolation.

import AppKit
import Carbon.HIToolbox
import Combine
import UniformTypeIdentifiers

struct ColorValue { let text: String }
struct L10n { static let shared = L10n(); let language = "en" }
struct FeatureStrings {
    let imageEntryLabel = "Image"
    static func clipboard(_ language: String) -> Self { Self() }
}
enum DefaultsKey {
    static let clipboardHistoryEnabled = "enabled"
    static let clipboardHistoryFilterSensitiveText = "filter"
    static let clipboardHistoryIncludeImagesFiles = "images"
    static let clipboardHistoryShortcut = "shortcut"
}
enum Defaults { static let registeredDefaults: [String: Any] = [:] }
enum MediaImageFormat { case png }
enum ScreenshotImageImport { static func fileURL(from board: NSPasteboard) -> URL? { nil } }

struct GlobalShortcut: Equatable {
    let carbonKeyCode: UInt32
    let carbonModifiers: UInt32
    static let clipboardDefault = Self(carbonKeyCode: 9, carbonModifiers: 768)
    static var selected = clipboardDefault
    static func saved(for key: String, fallback: Self) -> Self { selected }
}

enum SystemShortcutTakeover {
    static func claim(_ key: String, shortcut: GlobalShortcut) { Recorder.events.append("claim \(key)") }
    static func release(_ key: String) { Recorder.events.append("release \(key)") }
}

enum Recorder {
    static var events: [String] = []
    static var callback: EventHandlerUPP?
    static var owner: UnsafeMutableRawPointer?
    static var incoming = EventHotKeyID()
    static var result = noErr
    static var provideRef = true
    static func GetEventDispatcherTarget() -> EventTargetRef? { nil }
    static func InstallEventHandler(_ target: EventTargetRef?, _ handler: EventHandlerUPP?, _ count: Int,
                                    _ spec: UnsafePointer<EventTypeSpec>, _ context: UnsafeMutableRawPointer?,
                                    _ output: inout EventHandlerRef?) {
        precondition(count == 1 && spec.pointee.eventClass == kEventClassKeyboard
                     && spec.pointee.eventKind == kEventHotKeyPressed)
        callback = handler
        owner = context
        output = EventHandlerRef(bitPattern: 1)
        events.append("install")
    }
    static func GetEventParameter(_ event: EventRef?, _ name: EventParamName, _ type: EventParamType,
                                  _ actual: UnsafeMutablePointer<EventParamType>?, _ size: Int,
                                  _ length: UnsafeMutablePointer<Int>?, _ output: inout EventHotKeyID) -> OSStatus {
        precondition(name == kEventParamDirectObject && type == typeEventHotKeyID
                     && size == MemoryLayout<EventHotKeyID>.size)
        output = incoming
        return noErr
    }
    static func RegisterEventHotKey(_ code: UInt32, _ flags: UInt32, _ id: EventHotKeyID,
                                    _ target: EventTargetRef?, _ options: OptionBits,
                                    _ output: inout EventHotKeyRef?) -> OSStatus {
        precondition(id.signature == 0x5655_434C && id.id == 3 && options == 0)
        events.append("register \(code) \(flags)")
        if provideRef { output = EventHotKeyRef(bitPattern: 2) }
        return OSStatus(result)
    }
    static func UnregisterEventHotKey(_ key: EventHotKeyRef?) { events.append("unregister") }
}

final class ClipboardHistoryService {
    var hotKeyRef: EventHotKeyRef?
    var hotKeyHandler: EventHandlerRef?
    var registeredShortcut: GlobalShortcut?
    var shortcutRegistrationFailed = false
    var toggles = 0
    func toggleHistoryWindow() { toggles += 1 }

    func check(_ suite: TestSuite) {
        registerHotkey()
        registerHotkey()
        suite.expect(Recorder.events == ["install", "register 9 768", "claim shortcut"],
                     "unchanged active binding is idempotent")
        Recorder.events = []
        GlobalShortcut.selected = GlobalShortcut(carbonKeyCode: 12, carbonModifiers: 256)
        Recorder.result = -1
        registerHotkey()
        suite.expect(Recorder.events == ["unregister", "release shortcut", "register 12 256"]
                     && shortcutRegistrationFailed && hotKeyRef == nil && registeredShortcut == nil,
                     "a conflict drops the prior claim and ignores any returned reference")
        Recorder.result = noErr
        Recorder.provideRef = false
        registerHotkey()
        suite.expect(shortcutRegistrationFailed && hotKeyRef == nil, "no claim without a Carbon reference")
        Recorder.provideRef = true
        registerHotkey()
        suite.expect(!shortcutRegistrationFailed && registeredShortcut == GlobalShortcut.selected
                     && Recorder.events.suffix(3) == ["register 12 256", "register 12 256", "claim shortcut"],
                     "retry reuses the installed listener and claims only a valid binding")

        let event = EventRef(bitPattern: 3)
        let ignored = OSStatus(eventNotHandledErr)
        for (signature, number) in [(0, 3), (0x5655_434C, 4)] {
            Recorder.incoming = EventHotKeyID(signature: UInt32(signature), id: UInt32(number))
            suite.expect(Recorder.callback?(nil, event, Recorder.owner) == ignored, "ignore another hotkey")
        }
        Recorder.incoming = EventHotKeyID(signature: 0x5655_434C, id: 3)
        suite.expect(Recorder.callback?(nil, nil, Recorder.owner) == ignored
                     && Recorder.callback?(nil, event, nil) == ignored, "reject incomplete dispatch")
        suite.expect(Recorder.callback?(nil, event, Recorder.owner) == noErr && toggles == 0,
                     "matching dispatch defers UI work")
        let deadline = Date(timeIntervalSinceNow: 2)
        while toggles == 0 && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
        suite.expect(toggles == 1, "one matching press toggles history once")
    }
}

// Keep successful editor presentation independent of a running NSApplication.
extension ClipboardHistoryImageEditorTests.Host {
    struct Application { var delegate: AnyObject? { nil } }
    var NSApp: Application { Application() }
}

func checkImageRoutes(_ suite: TestSuite, directory: URL) throws {
    typealias Editor = ClipboardHistoryImageEditorTests
    let editor = Editor.ScreenshotService.shared
    let file = directory.appendingPathComponent("sample.png")
    let copiedFile = ClipboardHistoryEntry(text: "", kind: .files, filePaths: [file.path])
    let imported = Editor.Host()
    imported.editImage(copiedFile)
    suite.expect(imported.hidden && editor.editedFile == file && editor.capture == nil,
                 "a copied image path is handed to file import without a history store")

    let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 13, pixelsHigh: 7,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    guard let png = pixels?.representation(using: .png, properties: [:]) else {
        suite.expect(false, "encode synthetic image")
        return
    }
    try png.write(to: file)
    Editor.ClipboardImageStore.directory = directory
    let stored = Editor.Host()
    stored.editImage(ClipboardHistoryEntry(text: "", kind: .image, imageFile: file.lastPathComponent))
    let deadline = Date(timeIntervalSinceNow: 3)
    while editor.capture == nil && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    suite.expect(stored.hidden && editor.openedOnMain && editor.capture?.image.width == 13
                 && editor.capture?.image.height == 7, "stored pixels arrive in the main-thread editor")
}
