// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main struct DiscoverIntegrationTests {
    static func main() throws {
        let suite = "DiscoverTests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(["Notes"], forKey: "myTools")
        prefs.set(["tab:music"], forKey: "quickActionIDs")
        prefs.set(["untouched"], forKey: "shelfPaths")
        var shortcuts = DiscoverShortcuts(defaults: prefs)
        let sources = DiscoverEntry.catalogue.map(\.sourceURL)
        precondition(Set(sources).count == 8)
        for url in sources {
            precondition(url.scheme == "https" && url.host == "github.com")
            let parts = url.pathComponents
            precondition(parts[1...2] == ["yifan117", "yq-orbit"] && parts[4] == DiscoverEntry.revision)
            precondition(FileManager.default.fileExists(atPath: parts.dropFirst(5).joined(separator: "/")))
        }
        precondition(DiscoverEntry.storage.sourceURL.path.hasSuffix("/Standalone/OrbitStorage"))
        precondition(DiscoverEntry.markup.sourceURL.path.hasSuffix("/Standalone/OrbitMarkup"))
        let all = DiscoverEntry.results(query: "", filter: .all) { _ in false }
        precondition(all.map(\.id) == DiscoverRoute.allCases.map(\.rawValue))
        precondition(shortcuts.mine { _ in false }.isEmpty)
        for item in all {
            guard case .feature(let tool) = item else { fatalError("Ungated app") }
            precondition(FileManager.default.fileExists(atPath: tool.sourcePath))
            precondition(item.matches("  " + item.alternative.uppercased() + " "))
            for keyword in tool.keywords { precondition(item.matches(keyword)) }
        }
        precondition(DiscoverEntry.results(query: "disk", filter: .all) { _ in false }.isEmpty)
        precondition(DiscoverEntry.results(query: "", filter: .standalone) { $0 == "storage" } == [.storage])
        precondition(DiscoverEntry.results(query: "cleanSHOT", filter: .all) { _ in true }.map(\.id) == ["markup", "capture"])
        precondition(DiscoverEntry.results(query: "finder files", filter: .builtIn) { _ in true }.map(\.id) == ["shelf"])
        precondition(DiscoverEntry.results(query: "nonsense", filter: .all) { _ in true }.isEmpty)
        print("PASS catalogue, source paths, feature and app filters, multiword search and availability")

        for route in DiscoverRoute.allCases.reversed() {
            shortcuts.set(route, enabled: true)
            shortcuts.set(route, enabled: true)
        }
        let reloaded = DiscoverShortcuts(defaults: prefs)
        precondition(reloaded.ids == DiscoverRoute.allCases.reversed().map(\.rawValue))
        precondition(reloaded.mine { $0 == "markup" }.map(\.id) == reloaded.ids + ["markup"])
        precondition(reloaded.mine { _ in false }.map(\.id) == reloaded.ids)
        for route in DiscoverRoute.allCases { shortcuts.set(route, enabled: false) }
        precondition(DiscoverShortcuts(defaults: prefs).ids.isEmpty)
        prefs.set(["unknown", "shelf", "shelf", "storage", "bar?run"], forKey: "discoverShortcutIDs")
        precondition(DiscoverShortcuts(defaults: prefs).ids == ["shelf"])
        precondition(prefs.stringArray(forKey: "myTools") == ["Notes"])
        precondition(prefs.stringArray(forKey: "shelfPaths") == ["untouched"])
        precondition(prefs.stringArray(forKey: "quickActionIDs") == ["tab:music"])
        precondition(prefs.object(forKey: "history") == nil && prefs.object(forKey: "tileDrag") == nil)
        print("PASS enable, relaunch, installed-only inclusion, removal, duplicate and unknown IDs, preserved preferences")

        let url = URL(string: "yqutilities://discover")!
        precondition(OrbitAudioRequest.acceptsDiscover(url))
        for value in ["yqutilities://tools", "yqutilities://audio", "yqutilities://user@discover",
                      "yqutilities://discover/", "yqutilities://discover?install", "yqutilities://discover#capture"] {
            precondition(!OrbitAudioRequest.acceptsDiscover(URL(string: value)!))
        }
        precondition(OrbitAudioRequest.acceptsTools(URL(string: "yqutilities://tools")!))
        precondition(OrbitAudioRequest.accepts(URL(string: "yqutilities://audio")!))
        for route in DiscoverRoute.allCases {
            let host = Host()
            host.application(NSApplication(), open: [route.url])
            precondition(host.actions.isEmpty && host.pendingDestination?.rawValue == route.rawValue)
            host.finishSetup()
            host.application(NSApplication(), open: [route.url])
            let action = ["clipboard": "clipboard", "tiling": "windows", "bar": "editor",
                          "shelf": "shelf", "capture": "capture", "audio": "sound"][route.rawValue]!
            precondition(host.actions == [action, action])
            host.application(NSApplication(), open: [route.url, route.url])
            for suffix in ["/", "?run=1", "#start", "/extra", "%2F"] {
                host.application(NSApplication(), open: [URL(string: route.url.absoluteString + suffix)!])
            }
            precondition(host.actions == [action, action])
        }
        print("PASS companion dispatch, deferred and repeated host navigation, exact URLs, multi-URL rejection")
    }
}
