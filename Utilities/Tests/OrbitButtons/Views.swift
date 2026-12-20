// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import SwiftUI

// Insert suite
// Insert item
// Insert models
extension NowPlayingOpenContract.Application {
    // Insert players
}
extension RadialFilePickerTests {
    struct Editor {
        let state: ItemState
        var item: RadialMenuItem {
            get { state.item }
            nonmutating set { state.item = newValue }
        }
        // Insert chooser
    }
}

extension RadialMenuItem {
    // Insert file icon
    var effectiveSymbolName: String { symbolName.isEmpty ? "fallback" : symbolName }
}

@MainActor struct Chip {
    enum RadialMenuIconStore {
        static var lookups = [String]()
        static func customIcon(for item: RadialMenuItem) -> NSImage? {
            lookups.append("custom")
            return item.customIconData == nil ? nil : NSImage()
        }
        static func fileIcon(for path: String) -> NSImage {
            lookups.append(path)
            return NSImage()
        }
    }
    let item: RadialMenuItem
    let isHighlighted = false
    // Insert chip

    static func check(_ suite: TestSuite) {
        func resolve(_ item: RadialMenuItem, _ expected: String, _ reads: [String]) {
            RadialMenuIconStore.lookups = []
            let result: String
            switch Chip(item: item).artwork {
            case .symbol(let name): result = name
            case .image: result = "bitmap"
            }
            suite.expect(result == expected && RadialMenuIconStore.lookups == reads,
                         "\(item.kind) resolves \(expected) without unnecessary icon reads")
        }
        resolve(.init(kind: .media, symbolName: "star", payload: "nowPlaying"), "music.note", [])
        resolve(.init(kind: .app, symbolName: "star", payload: "/App"), "star", [])
        resolve(.init(kind: .file, payload: "/A", customIconData: Data([1])), "bitmap", ["custom"])
        resolve(.init(kind: .file, payload: "/B"), "bitmap", ["custom", "/B"])
        resolve(.init(kind: .url), "fallback", ["custom"])
    }
}

// Use real SwiftUI builders and compile their bindings without mounting any views.
@dynamicMemberLookup struct Strings {
    subscript(dynamicMember key: String) -> String { key }
}
@MainActor struct Capture {
    final class Service {
        var running = false, reads = 0
        var isRunning: Bool {
            reads += 1
            return running
        }
        @Published var lastInputSeen: Int64?
    }
    let service: Service, text = Strings()
    let capturing: Bool, captureFeedback: String?
    func startCapture() {}
    func stopCapture() {}
    func handleCapture(_ input: Int64?) {}
    // Insert capture

    static func check(_ suite: TestSuite) {
        let service = Service()
        _ = Capture(service: service, capturing: false, captureFeedback: nil).captureRow
        suite.expect(service.reads == 0, "an idle row never asks for tap status")
        for available in [false, true] {
            service.running = available
            service.reads = 0
            _ = Capture(service: service, capturing: true, captureFeedback: "retry").captureRow
            suite.expect(service.reads == 1, "the prompt and icon share a single tap state")
        }
    }
}

@propertyWrapper final class Box<T> {
    var wrappedValue: T
    init(wrappedValue: T) { self.wrappedValue = wrappedValue }
}
@MainActor struct Payload {
    struct GlobalShortcut {
        let storageValue: String
        static let radialMenuDefault = GlobalShortcut(storageValue: "default")!
        init?(storageValue: String) { self.storageValue = storageValue }
    }
    enum Choice: String, CaseIterable, Identifiable {
        case one
        var id: String { rawValue }
        var feature: Self { self }
        var radialTitle: String { rawValue }
        var symbolName: String { rawValue }
        func hubTitle(_ strings: Strings, hub: Strings) -> String { rawValue }
        func title(_ strings: Strings) -> String { rawValue }
    }
    typealias WindowLayoutAction = Choice
    enum FeatureStrings {
        static func hub(_ language: String) -> Strings { Strings() }
        static func quickToggles(_ language: String) -> Strings { Strings() }
        static func windowLayout(_ language: String) -> Strings { Strings() }
    }
    enum ShortcutRecordingCaption {
        static func text(_ strings: Strings, canClear: Bool) -> String { "hint" }
    }
    struct ShortcutRecorderButton: View {
        let shortcut: GlobalShortcut, isEnabled: Bool, waitingTitle: String, emptyTitle: String?
        let clearAction: () -> Void, notCapturedAction: () -> Void, recordingChanged: (Bool) -> Void
        let invalidAction: () -> Void, captureAction: (GlobalShortcut) -> Void
        var body: some View { EmptyView() }
    }
    let text = Strings(), l10n = (s: Strings(), language: "test")
    let availableTools = Choice.allCases, availableQuickToggles = Choice.allCases
    let chooseTitle = "choose", isFetchingFavicon = false, urlIsInvalid = false
    @Binding var item: RadialMenuItem
    @Box var shortcutMessage: ShortcutMessage? = nil
    @Box var faviconStatus: FaviconFetchStatus? = nil
    func choose(applications: Bool) {}
    func fetchWebsiteFavicon() {}
    init(_ binding: Binding<RadialMenuItem>) { _item = binding }
    // Insert payload

    static func check(_ suite: TestSuite) {
        var item = RadialMenuItem(kind: .shortcut)
        let editor = Payload(Binding(get: { item }, set: { item = $0 }))
        editor.shortcutMessage = .problem("invalid")
        editor.setShortcut(.init(storageValue: "new"))
        suite.expect(item.payload == "new" && editor.shortcutMessage == nil, "recording clears any prior warning")
        editor.shortcutMessage = .hint("listening")
        editor.setShortcut(nil)
        suite.expect(item.payload.isEmpty && editor.shortcutMessage == nil, "clearing removes both shortcut and hint")
        suite.expect(RadialMenuMediaKey.allCases.map(editor.mediaLabel) ==
                     ["mediaPlayPause", "mediaPrevious", "mediaNext", "mediaNowPlaying"],
                     "media choices keep the original order and label keys")
    }
}
