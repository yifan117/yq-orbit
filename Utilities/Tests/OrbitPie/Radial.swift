// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

struct RadialMenuFeatureStrings {
    let mediaNowPlaying = "now", mediaNothingPlaying = "idle", mediaPrevious = "prev", mediaNext = "next"
    let mediaPlayPause = "pause", kindMedia = "media", kindSubmenu = "more", kindTool = "tool"
    let kindShortcut = "shortcut", backButton = "back", addButton = "add"
}
struct GlobalShortcut: Equatable {
    let displayString: String
    init?(storageValue: String) {
        guard !storageValue.isEmpty else { return nil }
        displayString = storageValue
    }
}
struct RadialMenuProfile {
    let id = UUID(), shortcut = "A"
    func displayName(_ text: RadialMenuFeatureStrings) -> String { "other" }
}
enum RadialMenuSupport {
    // Insert urls
}
enum RadialMenuIconStore {
    static func fileName(for path: String) -> String { "file" }
}
struct L10n {
    static let shared = Self()
    let s = "", language = ""
}
struct FeatureStrings {
    let title = "layout", pageTitle = "quick", namedTitle = "bar"
    static func windowLayout(_ language: String) -> Self { Self() }
    static func quickToggles(_ language: String) -> Self { Self() }
    static func commandBar(_ language: String) -> Self { Self() }
    static func hub(_ language: String) -> Self { Self() }
    func title(_ text: Self) -> String { "action" }
    func hubTitle(_ s: String, hub: Self) -> String { "feature" }
    var feature: Self { self }
    var radialTitle: String { "toggle" }
}
// Insert item
extension RadialMenuItem {
    var tool: FeatureStrings? { nil }
    var quickToggle: FeatureStrings? { nil }
    var windowLayoutAction: FeatureStrings? { nil }
    // Insert labels
}
struct GlobalShortcutRole {
    enum Role { case radialMenu }
    static var owner: Self?
    static func conflict(for key: GlobalShortcut, excluding: Role) -> Self? { owner }
    func title(_ s: String) -> String { "global" }
}
struct WindowLayoutService {
    static var shared = Self()
    var conflict: String?
    func shortcutConflictTitle(_ shortcut: GlobalShortcut) -> String? { conflict }
}
struct CommandBarService {
    static var shared = Self()
    var rowShortcuts = [String]()
    func entryTitle(forStableKey: String) -> String? { nil }
}
enum CommandBarRowShortcuts {
    static func key(for key: GlobalShortcut, in rows: [String]) -> String? { rows.first }
}
struct AppFeature {
    static var commandBar = Self(), focusFollowsMouse = Self()
    var isAvailable = true
}
enum PanelSurface {
    static func baseFill(for scheme: ColorScheme) -> Color { .white }
}
struct BrandMark: View {
    let width: CGFloat, tint: Color
    var body: some View { EmptyView() }
}

@MainActor struct Editor {
    var profiles = [RadialMenuProfile()]
    var items = [RadialMenuItem]()
    var targetIndex: Int?, hoveredIndex: Int?, openSubmenu: RadialMenuItem?
    let l10n = L10n.shared, text = RadialMenuFeatureStrings(), profileColor = Color.blue
    var colorScheme = ColorScheme.light, liquidGlassEnabled = true, reduceTransparency = false
    func kindLabel(for item: RadialMenuItem) -> String { item.kind.rawValue }
    // Insert hub
    // Insert disc
    // Insert conflicts

    mutating func check(_ suite: TestSuite) {
        let song = RadialMenuItem(kind: .media, payload: "nowPlaying")
        let site = RadialMenuItem(kind: .url, payload: "example.invalid/path")
        let track = RadialNowPlayingSnapshot(title: "T", artist: "A", album: nil, artworkData: nil,
                                             appBundleIdentifier: nil, appPID: nil)
        suite.expect(song.displayName(text, nowPlayingState: .playing(track)) == "T\nA"
                     && song.displayName(text, nowPlayingState: .nothingPlaying) == "idle"
                     && song.displayName(text, nowPlayingState: .loading) == "now"
                     && song.displayName(text) == "now", "live media labels follow playback")
        suite.expect(site.displayName(text) == "example.invalid"
                     && RadialMenuItem(kind: .media, name: " ", payload: "nextTrack").displayName(text) == " "
                     && RadialMenuItem(kind: .windowLayout).displayName(text) == "layout"
                     && RadialMenuItem(kind: .media).displayName(text) == "media", "custom names and target fallbacks")
        suite.expect(hubMode == .add && glassTintOpacity == 0.35, "root starts empty")
        openSubmenu = site
        colorScheme = .dark
        suite.expect(hubMode == .back && glassTintOpacity == 0.45, "empty submenu offers back")
        items = [song, site]
        hoveredIndex = 0
        targetIndex = 1
        reduceTransparency = true
        suite.expect(hubMode == .swap(site) && glassTintOpacity == nil, "swap wins over preview, transparency vetoes glass")
        targetIndex = 2
        suite.expect(hubMode == .preview(song), "stale drag index falls through to hover")
        hoveredIndex = -1
        openSubmenu = nil
        reduceTransparency = false
        liquidGlassEnabled = false
        suite.expect(hubMode == .brand && glassTintOpacity == nil, "stale hover falls through to branding")

        let current = profiles[0].id
        func conflict(_ editor: Self) -> String? {
            editor.shortcutConflictTitle(GlobalShortcut(storageValue: "A")!, excluding: current)
        }
        CommandBarService.shared.rowShortcuts = ["row"]
        WindowLayoutService.shared.conflict = "layout"
        GlobalShortcutRole.owner = .init()
        profiles.append(.init())
        suite.expect(conflict(self) == "other", "another edited profile takes priority")
        profiles.removeLast()
        suite.expect(conflict(self) == "global", "self excluded before global shortcut lookup")
        GlobalShortcutRole.owner = nil
        suite.expect(conflict(self) == "layout", "layout wins over command bar")
        WindowLayoutService.shared.conflict = nil
        suite.expect(conflict(self) == "bar", "missing row name uses command bar title")
        AppFeature.commandBar.isAvailable = false
        suite.expect(conflict(self) == nil, "disabled bar owns no shortcuts")
    }
}
