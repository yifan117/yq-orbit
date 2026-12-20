// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit

/// The Mac's own Settings panes, as rows.
///
/// System Settings is a dozen clicks deep and its search is its own; a person
/// who wants Displays should be able to type "displays" into the bar they
/// already have open. Every pane on this Mac is read once, from the extensions
/// macOS ships them as, so a new pane in a new macOS appears without the app
/// being told about it.
///
/// Nothing here runs while the bar is closed, and the scan happens once per
/// launch, off the main thread, behind the same background load as the apps.
enum CommandBarSystemSettings {
    struct Pane: Equatable {
        let bundleID: String
        let name: String
        /// The words this pane answers to, in the app's language.
        let keywords: String
    }

    /// Where macOS keeps them. A pane that lives anywhere else is not a pane
    /// System Settings would show either.
    private static let extensionsPath = "/System/Library/ExtensionKit/Extensions"

    /// The older preference panes several of them still keep their translated
    /// index words in.
    private static let legacyPanesRoot = URL(fileURLWithPath: "/System/Library/PreferencePanes",
                                             isDirectory: true)

    private static let lock = NSLock()
    private static var cached: (language: AppLanguage, panes: [Pane])?

    /// Every pane, read from disk the first time and reused after. Panes only
    /// change when macOS itself does, so a second scan in one launch would buy
    /// nothing; a change of language rereads, because the words a pane answers
    /// to are the part that is translated.
    static func panes(language: AppLanguage) -> [Pane] {
        if let cached = lock.withLock({ cached }), cached.language == language {
            return cached.panes
        }
        let found = scan(language: language)
        lock.withLock { cached = (language, found) }
        return found
    }

    /// Forgets the scan, for the uninstall path: a switched-off feature holds
    /// nothing in memory.
    static func clearCache() {
        lock.withLock { cached = nil }
    }

    /// The address that opens one pane. It is the same scheme the app already
    /// uses to send people to a specific privacy or notifications page.
    static func url(for bundleID: String) -> URL? {
        URL(string: "x-apple.systempreferences:\(bundleID)")
    }

    private static func scan(language: AppLanguage) -> [Pane] {
        let root = URL(fileURLWithPath: extensionsPath, isDirectory: true)
        let locale = CommandBarSystemSettingsSupport.resourceFolder(for: language)
        var included = Set<String>()
        let rows = children(of: root, extension: "appex").compactMap { url -> Pane? in
            guard let bundle = Bundle(url: url), let metadata = bundle.infoDictionary,
                  CommandBarSystemSettingsSupport.isOpenablePane(info: metadata),
                  let identifier = bundle.bundleIdentifier, included.insert(identifier).inserted else { return nil }
            let title = CommandBarSystemSettingsSupport.paneName(
                localizedDisplayName: bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String,
                displayName: metadata["CFBundleDisplayName"] as? String,
                bundleName: metadata["CFBundleName"] as? String,
                fileName: url.lastPathComponent)
            var sources = [url]
            if let file = CommandBarSystemSettingsSupport.legacyPaneName(info: metadata) {
                sources.append(legacyPanesRoot.appendingPathComponent(file))
            }
            return Pane(bundleID: identifier, name: title, keywords: terms(sources, locale: locale))
        }
        return rows.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func children(of directory: URL, extension suffix: String) -> [URL] {
        let items = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return items?.filter { $0.pathExtension == suffix } ?? []
    }

    // Exhaust the extension's own translations before trying a legacy pane.
    private static func terms(_ sources: [URL], locale: String) -> String {
        let languages = locale == "en" ? ["en"] : [locale, "en"]
        for bundle in sources {
            for language in languages {
                let folder = bundle.appendingPathComponent("Contents/Resources/\(language).lproj", isDirectory: true)
                for file in children(of: folder, extension: "searchTerms") {
                    guard let data = NSDictionary(contentsOf: file) as? [String: Any] else { continue }
                    let index = CommandBarSystemSettingsSupport.keywords(fromSearchTerms: data)
                    if !index.isEmpty { return index }
                }
            }
        }
        return ""
    }
}
