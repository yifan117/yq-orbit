// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Use synthetic queue, UI and Accessibility boundaries.

import Foundation
import CryptoKit

struct ColorValue { let text: String }
enum ClipboardHistoryImageSupport { static func isImageFileName(_ path: String) -> Bool { false } }
struct L10n {
    static let shared = L10n()
    let language = "en", ocrNoText = "No text"
    var s: Self { self }
}
struct FeatureStrings {
    static func clipboard(_ language: String) -> Self { Self() }
    let imageEntryLabel = "Image", noteTitle = "Note", save = "Save", cancel = "Cancel"
}

class History {
    var entries: [ClipboardHistoryEntry] = []
    var entriesStamp = 0
    func setEntries(_ values: [ClipboardHistoryEntry]) {
        entries = values
        entriesStamp += 1
    }
}
enum ClipboardCaptureRestoreTests {
    final class Service: History {
        // CAPTURE_SOURCE
    }
}
enum ClipboardPreviewContract {
    final class Service: History {
        var filterCache: [ClipboardHistorySearchSurface: ClipboardHistorySearchResults] = [:]
        var searchCache = ClipboardHistorySearchCache()
        var deferredSearchWork: [ClipboardHistorySearchSurface: Task<Void, Never>] = [:]
        func scheduleDeferredSearch(candidates: [ClipboardHistorySearchCandidate], indexedRanking: [Int],
                                    query: String, imageLabel: String, stamp: Int,
                                    surface: ClipboardHistorySearchSurface, onDeferredResults: (() -> Void)?) {
            precondition(filterCache[surface]?.query == query)
        }
        // SEARCH_SOURCE
    }
}

final class DispatchQueue {
    static let main = DispatchQueue()
    var pending: (() -> Void)?
    func async(_ work: @escaping () -> Void) { pending = work }
    func asyncAfter(deadline: DispatchTime, execute: DispatchWorkItem) { pending = execute.perform }
    func drain() {
        let work = pending
        pending = nil
        work?()
    }
}

final class Panel {
    static var events: [String] = []
    typealias NSWindow = Int
    enum NSAlert {
        static var answer: String?
        static func textAboveIsland(_ title: String, initial: String, placeholder: String, action: String,
                                    cancel: String, over window: Int?) -> String? {
            events.append("prompt \(initial) \(window ?? -1)")
            return answer
        }
    }
    enum NSSound { static func beep() { events.append("beep") } }
    func setNote(_ entry: ClipboardHistoryEntry, to draft: String) -> Bool {
        Panel.events.append(draft)
        return false
    }
    enum NotchSupport { static func routesClipboardWindow() -> Bool { true } }
    struct NotchService {
        static let shared = Self()
        func showClipboard() -> Bool { events.append("notch"); return true }
    }
    struct NSWorkspace {
        static var shared = Self()
        var accessibilityDisplayShouldReduceMotion = false
    }
    final class NSAnimationContext {
        var duration = 1
        static func runAnimationGroup(_ work: (NSAnimationContext) -> Void) {
            let context = NSAnimationContext()
            work(context)
            precondition(context.duration == 0)
        }
    }
    class NSPanel {
        var alphaValue = 0
        func orderFrontRegardless() { events.append("show") }
        func makeKey() { events.append("key") }
    }
    final class ClipboardShelfPanel: NSPanel {
        var allowsFrameBelowScreen = true
        let frame = 17
        func animator() -> Self { self }
        func setFrame(_ frame: Int, display: Bool) { events.append("stop") }
    }
    enum Layout { case cards, list }
    let shelf = ClipboardShelfPanel()
    var quickLayout = Layout.cards, quickQuery = "old"
    var shelfSlideGeneration = 0, shelfIsSlidingOut = true
    var shelfDepartureWork: [() -> Void] = [{ fatalError() }]
    func ensurePanel() -> NSPanel { shelf }
    func rememberPasteTarget() { Self.events.append("target") }
    func refreshQuickLayout() { Self.events.append("layout") }
    func clearQuickBatchSelection() { Self.events.append("clear") }
    func resetQuickSelection() { Self.events.append("reset") }
    func position(_ panel: NSPanel) { Self.events.append("place") }
    func installKeyMonitor(for panel: NSPanel) { Self.events.append("monitor") }
    func installDismissMonitors(for panel: NSPanel) { Self.events.append("dismiss") }
    func captureIfChanged() { Self.events.append("capture") }
    func slideShelf(_ panel: NSPanel, in opening: Bool) { Self.events.append("slide") }
    // PANEL_SOURCE

    static func run(_ suite: TestSuite) {
        let host = Panel()
        let row = ClipboardHistoryEntry(text: "text", note: "old")
        var window = 1
        host.promptNote(for: row) { window }
        suite.expect(events.isEmpty, "wait for the menu to close")
        window = 2
        DispatchQueue.main.drain()
        suite.expect(events == ["prompt old 2"], "cancel uses the current window and makes no edit")
        NSAlert.answer = ""
        host.promptNote(for: row) { nil }
        DispatchQueue.main.drain()
        suite.expect(events.suffix(3) == ["prompt old -1", "", "beep"], "failed note removal beeps once")
        events = []
        host.showHistoryWindow()
        suite.expect(events == ["notch"] && host.shelfIsSlidingOut, "successful notch path leaves panel alone")
        host.showHistoryWindow(preferNotch: false)
        suite.expect(events == ["notch", "stop", "target", "layout", "clear", "reset", "place",
                                "monitor", "dismiss", "capture", "slide"] && host.quickQuery.isEmpty
                     && host.shelfSlideGeneration == 1 && !host.shelfIsSlidingOut && host.shelfDepartureWork.isEmpty
                     && !host.shelf.allowsFrameBelowScreen && host.shelf.alphaValue == 1,
                     "reopening cancels departure and captures before presenting")
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion = true
        host.showHistoryWindow(preferNotch: false)
        suite.expect(events.suffix(3) == ["capture", "show", "key"], "reduced motion takes focus without a slide")
    }
}

enum Images {
    final class NSImage {}
    final class Cache {
        var values: [String: NSImage] = [:], costs: [Int] = []
        func value(for key: String) -> NSImage? { values[key] }
        func insert(_ image: NSImage, cost: Int, for key: String) { values[key] = image; costs.append(cost) }
    }
    static let thumbnails = Cache()
    static var attempts = 0
    static func decodeThumbnail(_ source: ThumbnailSource) -> (image: NSImage, cost: Int)? {
        attempts += 1
        return attempts == 1 ? nil : (NSImage(), 192)
    }
    // IMAGE_SOURCE

    static func run(_ suite: TestSuite) {
        let stored = ThumbnailSource.stored(name: "one")
        suite.expect(thumbnail(for: stored) == nil && thumbnails.costs.isEmpty, "a failed decode is retryable")
        let image = thumbnail(for: stored)
        suite.expect(image != nil && thumbnail(for: stored) === image && attempts == 2 && thumbnails.costs == [192],
                     "a hit retains identity without decoding or charging twice")
        suite.expect(thumbnail(for: .file(path: "one")) !== image, "file and stored image keys stay distinct")
    }
}

// NSData gives the fake elements a distinct, real CF type ID.
typealias AXUIElement = NSData
enum AXError { case success, failure }
let kAXFocusedUIElementAttribute = "focus", kAXRoleAttribute = "role", kAXSelectedTextAttribute = "text"
let kAXTextAreaRole = "AXTextArea", kAXComboBoxRole = "AXComboBox", kAXTextFieldRole = "AXTextField"
func AXUIElementGetTypeID() -> CFTypeID { CFDataGetTypeID() }
func AXIsProcessTrusted() -> Bool { Finder.trusted }
func AXUIElementCreateSystemWide() -> AXUIElement { Finder.system }
func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement { precondition(pid == 31); return Finder.app }
func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ limit: Float) {
    precondition(element !== Finder.system)
    Finder.timeouts.append(limit)
}
func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ key: CFString,
                                   _ result: inout CFTypeRef?) -> AXError {
    precondition((key as String == "focus") == (element !== Finder.field))
    Finder.reads.append(key as String)
    result = Finder.answers[key as String]
    return result == nil ? .failure : .success
}
func AXUIElementCopyParameterizedAttributeValue(_ element: AXUIElement, _ key: CFString,
                                                _ parameter: CFTypeRef, _ result: inout CFTypeRef?) -> AXError {
    precondition(parameter as? String == "range")
    return AXUIElementCopyAttributeValue(element, key, &result)
}

final class Finder {
    static let system = NSData(data: Data([1])), app = NSData(data: Data([2])), field = NSData(data: Data([3]))
    static var answers: [String: CFTypeRef] = [:], trusted = false
    static var timeouts: [Float] = [], reads: [String] = []
    // FINDER_SOURCE

    static func run(_ suite: TestSuite) {
        let tap = Finder()
        suite.expect(SelectedTextReader.read(processID: 31) == nil && timeouts.isEmpty, "no probe without trust")
        answers["focus"] = "wrong" as NSString
        suite.expect(!tap.isEditingText() && reads == ["focus"] && timeouts.isEmpty, "ignore malformed focus")
        answers["focus"] = field
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXButton"] {
            answers["role"] = role as NSString
            suite.expect(tap.isEditingText() == (role != "AXButton"), "editing policy for \(role)")
        }
        suite.expect(timeouts.isEmpty && tap.focusedRole(for: 31) == "AXButton" && timeouts == [0.15],
                     "only the app-scoped Finder probe sets a timeout")
        answers["role"] = field
        suite.expect(tap.focusedRole(for: 31) == nil && !tap.isEditingText(), "role must be a string")
        trusted = true
        timeouts = []
        reads = []
        answers["text"] = "" as NSString
        let direct = SelectedTextReader.read(processID: 31)
        suite.expect(direct?.text == "" && direct?.fromTextMarkers == false && reads == ["focus", "text"]
                     && timeouts == [0.35, 0.35], "empty direct selection wins without marker reads")
        answers["text"] = nil
        answers["AXSelectedTextMarkerRange"] = "range" as NSString
        suite.expect(SelectedTextReader.read(processID: 31) == nil, "missing marker text fails closed")
        answers["AXStringForTextMarkerRange"] = " page\n" as NSString
        let web = SelectedTextReader.read(processID: 31)
        suite.expect(web?.fromTextMarkers == true && web?.text == " page\n", "marker text preserves whitespace")
    }
}

enum Imports {
    enum FinderNewFileItem { typealias Template = Int }
    enum FinderNewFileTemplateStore {
        static func importFile(_ url: URL) throws -> Int {
            events.append("read")
            if fails { throw CocoaError(.fileReadCorruptFile) }
            return 17
        }
    }
    final class IO {
        var ticket: Int? = 1
        var worker: (() -> Void)?, deliver: (() -> Void)?
        func isCurrent(_ id: Int) -> Bool { ticket == id }
        func enqueue<T>(_ body: @escaping () -> T, completion: @escaping (T) -> Void) {
            worker = {
                let result = body()
                self.deliver = { completion(result) }
            }
        }
    }
    static let io = IO()
    static var acceptsNewWork = false, fails = false, events: [String] = []
    static func removeTemplate(_ item: Int) { events.append("remove \(item)") }
    // IMPORT_SOURCE

    static func run(_ suite: TestSuite) {
        func start() {
            events = []
            importTemplate(URL(fileURLWithPath: "/fixture")) { result in
                do { events.append("success \(try result.get())") }
                catch { events.append((error as? CocoaError)?.code == .userCancelled ? "cancel" : "error") }
            }
        }
        start()
        suite.expect(events == ["cancel"] && io.worker == nil, "refused imports finish immediately")
        acceptsNewWork = true
        start()
        io.ticket = 2
        io.worker?()
        io.deliver?()
        suite.expect(events == ["cancel"], "revocation before execution skips disk access")
        start()
        io.worker?()
        io.ticket = 3
        io.deliver?()
        suite.expect(events == ["read", "remove 17", "cancel"], "late revocation cleans up before reporting")
        for failure in [true, false] {
            fails = failure
            start()
            io.worker?()
            io.deliver?()
            suite.expect(events == ["read", failure ? "error" : "success 17"], "current ticket preserves result")
        }
    }
}

final class Paste {
    typealias NSPasteboardItem = String
    final class NSPasteboard {
        static let general = NSPasteboard()
        var changeCount = 0, writes: [[String]] = []
        func clearContents() { changeCount += 1 }
        func writeObjects(_ values: [String]) { writes.append(values); changeCount += 1 }
    }
    final class GeneralPasteboardAccess {
        static let shared = GeneralPasteboardAccess()
        var worker: (() -> Void)?
        func async<T>(_ body: @escaping () -> T, then completion: @escaping (T) -> Void) {
            worker = {
                let result = body()
                DispatchQueue.main.async { completion(result) }
            }
        }
    }
    final class ClipboardHistoryService {
        static let shared = ClipboardHistoryService()
        var ignored: [Int] = []
        func ignoreNextChange(upTo count: Int) { ignored.append(count) }
    }
    static let restoreDelay = 0.5
    var restoreWork: DispatchWorkItem?, pendingRestore: Int? = 1
    // RESTORE_SOURCE

    struct AppFeature {
        static var screenOCR = AppFeature()
        var isAvailable = true
    }
    enum ScreenTextService {
        enum Outcome { case text(String), empty, qr(String) }
        static func copyRecognizedText(_ text: String) { messages.append(text) }
    }
    enum QuickToolHUD { static func show(icon: String, message: String) { messages.append(message) } }
    static var messages: [String] = []
    let l10n = L10n.shared
    var recognizingEntryID: UUID?
    // OCR_SOURCE

    static func run(_ suite: TestSuite) {
        let paste = Paste(), board = NSPasteboard.general, history = ClipboardHistoryService.shared
        func restore(_ snapshot: [String], superseded: Bool = false) {
            paste.scheduleRestore(snapshot: snapshot, changeCount: board.changeCount)
            DispatchQueue.main.drain()
            suite.expect(paste.restoreWork == nil && paste.pendingRestore == nil, "release burst state before IO")
            if superseded { board.changeCount += 1 }
            GeneralPasteboardAccess.shared.worker?()
            DispatchQueue.main.drain()
        }
        paste.scheduleRestore(snapshot: ["cancelled"], changeCount: 0)
        paste.restoreWork?.cancel()
        DispatchQueue.main.drain()
        suite.expect(GeneralPasteboardAccess.shared.worker == nil && paste.pendingRestore == 1,
                     "cancelled timer leaves the original snapshot available for a burst")
        restore(["old"], superseded: true)
        suite.expect(board.changeCount == 1 && history.ignored.isEmpty, "a later copy wins on the worker")
        restore([])
        restore(["one", "two"])
        suite.expect(board.writes == [["one", "two"]] && history.ignored == [2, 4],
                     "clear empty snapshots and ignore only the final count of each restore")

        let id = UUID()
        paste.recognizingEntryID = id
        paste.finishCopyText(.text("stale"), entryID: UUID(), pasteboardChangeCount: 4)
        suite.expect(paste.recognizingEntryID == id && messages.isEmpty, "stale OCR leaves successor intact")
        paste.finishCopyText(.text("old"), entryID: id, pasteboardChangeCount: 3)
        suite.expect(paste.recognizingEntryID == nil && messages.isEmpty, "new copy suppresses late OCR")
        AppFeature.screenOCR.isAvailable = false
        paste.recognizingEntryID = id
        paste.finishCopyText(.text("disabled"), entryID: id, pasteboardChangeCount: 4)
        suite.expect(paste.recognizingEntryID == nil && messages.isEmpty, "disabled OCR retires without delivering")
        AppFeature.screenOCR.isAvailable = true
        for result in [ScreenTextService.Outcome.empty, .qr("unused"), .text("recognized")] {
            paste.recognizingEntryID = id
            paste.finishCopyText(result, entryID: id, pasteboardChangeCount: 4)
        }
        suite.expect(messages == ["No text", "No text", "recognized"], "only recognized strings are copied")
    }
}

final class Editor {
    final class NSTextView {
        var string = "🚀\r\n- [tail", marked = false
        var edits: [NSRange] = []
        func hasMarkedText() -> Bool { marked }
        func insertText(_ value: String, replacementRange: NSRange) {
            precondition(value == " ]")
            edits.append(replacementRange)
        }
    }
    var completesTaskBoxes = true
    // EDITOR_SOURCE

    static func run(_ suite: TestSuite) {
        let editor = Editor(), field = NSTextView()
        func accepts(_ offset: Int, _ length: Int = 0, _ text: String? = "]") -> Bool {
            editor.textView(field, shouldChangeTextIn: NSRange(location: offset, length: length), replacementString: text)
        }
        suite.expect(!accepts(7) && field.edits == [NSRange(location: 7, length: 0)], "UTF-16 insertion after CRLF")
        field.marked = true
        suite.expect(accepts(7), "marked input stays under IME control")
        field.marked = false
        suite.expect(accepts(-1) && accepts(NSNotFound) && accepts(7, 1) && accepts(7, 0, nil)
                     && accepts(6) && field.edits.count == 1, "invalid ranges and ordinary edits pass through")
    }
}
