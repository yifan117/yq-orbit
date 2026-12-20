// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit

/// Labels shown together, with their view's visibility and optional landing place.
struct SettingsSearchTerms {
    let titles: [String]
    let feature: AppFeature?
    let notch: NotchSettingsLocation?
    let shown: Bool

    init(_ titles: [String], feature: AppFeature? = nil, notch: NotchSettingsLocation? = nil,
         when shown: Bool = true) {
        self.titles = titles
        self.feature = feature
        self.notch = notch
        self.shown = shown
    }

    func isVisible(_ isAvailable: (AppFeature) -> Bool) -> Bool {
        shown && (feature.map(isAvailable) ?? true)
    }

    /// A feature can gate a control on another page, such as General's shortcut.
    func item(on parent: SettingsSearchItem) -> SettingsSearchItem {
        let destination = notch.map { FeatureSettingsDestination(notch: $0) }
        if let feature {
            let target = feature.settingsDestination
            let local: Bool
            if let destination {
                local = destination == target
            } else if case .page(let page) = parent.id {
                local = page != .features && page == target.page && parent.feature != feature
            } else {
                local = false
            }
            if local {
                return .init(id: .feature(feature), destination: target, title: parent.title,
                             icon: feature.symbolName, feature: feature)
            }
        }
        guard let notch, let destination else { return parent }
        return .init(id: .notch(notch), destination: destination, title: parent.title,
                     icon: parent.icon, feature: feature)
    }
}

/// One destination-aware Settings search result. Its identity is structural,
/// never derived from localized text or result ordering.
struct SettingsSearchItem: Identifiable {
    enum ID: Hashable {
        case page(SettingsPage)
        case feature(AppFeature)
        case setting(SettingsSectionAnchor)
        case notch(NotchSettingsLocation)
    }

    let id: ID
    let destination: FeatureSettingsDestination
    let title: String
    let icon: String
    var terms: [SettingsSearchTerms]
    var keywords: [String] { terms.filter(\.shown).flatMap(\.titles) }
    /// The hub feature this result represents, when it corresponds to exactly
    /// one `AppFeature` — including a dedicated page result such as Homebrew,
    /// whose `id` stays `.page(...)` for identity stability. `nil` for a
    /// purely generic page (Features itself, General, ...).
    var feature: AppFeature?

    init(id: ID, destination: FeatureSettingsDestination, title: String, icon: String,
         keywords: [String] = [], terms: [SettingsSearchTerms] = [], feature: AppFeature? = nil) {
        self.id = id
        self.destination = destination
        self.title = title
        self.icon = icon
        self.terms = [SettingsSearchTerms(keywords)] + terms
        self.feature = feature
    }
}

/// One selectable row inside a grouped Settings search result. It opens the
/// page that lists it, at its feature's section when that section is on the
/// same page.
struct SettingsSearchSuggestion: Identifiable {
    enum ID: Hashable {
        case page(SettingsPage)
        case item(SettingsPage, SettingsSearchItem.ID)
        case keyword(SettingsSearchItem.ID, Int, Int)
    }

    let id: ID
    let title: String
    let icon: String
    let item: SettingsSearchItem
    /// Features-page keyword rows use this to reveal the exact utility rather
    /// than opening the hub at an unrelated scroll position.
    var featureHubTarget: AppFeature? = nil
}

/// macOS Settings-style search group: the main page is shown once, followed
/// by every matching utility or setting that lives inside it.
struct SettingsSearchGroup: Identifiable {
    let pageItem: SettingsSearchItem
    let parentMatches: Bool
    let suggestions: [SettingsSearchSuggestion]

    var id: SettingsPage { pageItem.destination.page }

    var parentSuggestion: SettingsSearchSuggestion {
        SettingsSearchSuggestion(id: .page(id), title: pageItem.title,
                                 icon: pageItem.icon, item: pageItem)
    }
}

/// Pure filtering for the Settings sidebar search field, so the matching
/// rules (case, accents, word prefixes) are covered by the unit harness.
enum SettingsSearchSupport {
    private enum MatchRank: CaseIterable { case exactTitle, title, keyword }

    /// Fold and expand once per search. An alias can find a title but only the
    /// original spelling can promote it into the exact-match tier.
    private struct Query {
        let literal: String
        let expanded: String?

        init(_ input: String) {
            let text = fold(input)
            literal = text
            let words = text.split(separator: " ").map(String.init)
            if words.contains(where: { synonyms[$0] != nil }) {
                expanded = words.map { synonyms[$0] ?? $0 }.joined(separator: " ")
            } else {
                expanded = nil
            }
        }

        func containsMatch(_ folded: String) -> Bool {
            if folded.contains(literal) { return true }
            guard let expanded else { return false }
            return folded.contains(expanded)
        }

        func rank(_ title: String, keywords: @autoclosure () -> [String]) -> MatchRank? {
            let name = fold(title)
            if name == literal { return .exactTitle }
            if containsMatch(name) { return .title }
            return keywords().contains { containsMatch(fold($0)) } ? .keyword : nil
        }

        func ranked(_ items: [SettingsSearchItem]) -> [SettingsSearchItem] {
            guard !literal.isEmpty else { return items }
            var tiers: [MatchRank: [SettingsSearchItem]] = [:]
            for item in items {
                guard let tier = rank(item.title, keywords: item.keywords) else { continue }
                tiers[tier, default: []].append(item)
            }
            return MatchRank.allCases.flatMap { tiers[$0] ?? [] }
        }
    }

    /// Every feature contributes a localized label and exact Settings
    /// destination. Clipboard History uses its section name so it stays
    /// distinguishable from the containing Clipboard page.
    static func featureItems(language: AppLanguage,
                             title: (AppFeature) -> String) -> [SettingsSearchItem] {
        AppFeature.allCases.map { feature in
            SettingsSearchItem(id: .feature(feature),
                               destination: feature.settingsDestination,
                               title: feature == .clipboardHistory
                                   ? FeatureStrings.commandBar(language).sourceClipboard
                                   : title(feature),
                               icon: feature.symbolName,
                               feature: feature)
        }
    }

    static func qrScanItem(_ strings: Strings) -> SettingsSearchItem {
        SettingsSearchItem(
            id: .setting(.screenQR),
            destination: ScreenCaptureTool.qr.settingsDestination,
            title: strings.qrScanName,
            icon: ScreenCaptureTool.qr.systemImageName,
            keywords: [strings.qrScanCaption],
            feature: .screenOCR)
    }

    static func scrollingScreenshotItem(language: AppLanguage) -> SettingsSearchItem {
        let strings = FeatureStrings.screenshot(language)
        return SettingsSearchItem(
            id: .setting(.screenshotScrolling),
            destination: ScreenCaptureTool.scrolling.settingsDestination,
            title: strings.scrollingCaptureTitle,
            icon: ScreenCaptureTool.scrolling.systemImageName,
            keywords: [strings.scrollingAutoScrollToggle],
            feature: .screenshot)
    }

    static func keyboardBrightnessShortcutItem(language: AppLanguage) -> SettingsSearchItem {
        let brightness = FeatureStrings.brightness(language)
        return SettingsSearchItem(
            id: .setting(.keyboardBrightnessShortcuts),
            destination: FeatureSettingsDestination(
                .shortcuts, sectionAnchor: .keyboardBrightnessShortcuts),
            title: brightness.keyboardBrightnessShortcuts,
            icon: "keyboard",
            keywords: [brightness.keyboardLight, brightness.keyboardBrightnessDecrease,
                       brightness.keyboardBrightnessIncrease],
            feature: .brightness)
    }

    /// A dedicated page row wins over a generated feature row only when their
    /// IDs, full destinations, and the page's one-to-one feature mapping all
    /// agree. The winning page keeps its stable identity and presentation while
    /// carrying the feature identity needed for unavailable-feature routing.
    static func combinedItems(pageItems: [SettingsSearchItem],
                               featureItems: [SettingsSearchItem]) -> [SettingsSearchItem] {
        // Index only well-formed feature identities. A section can share a
        // page without being another owner of its overview.
        var candidates: [FeatureSettingsDestination: Set<AppFeature>] = [:]
        for row in featureItems {
            guard case .feature(let id) = row.id, row.feature == id else { continue }
            candidates[row.destination, default: []].insert(id)
        }

        var absorbed: [FeatureSettingsDestination: AppFeature] = [:]
        let pages = pageItems.map { row -> SettingsSearchItem in
            let target = row.destination
            guard row.id == .page(target.page), let ids = candidates[target] else { return row }
            let owners = FeatureVisibilitySupport.features(for: target.page).filter {
                $0.settingsDestination.page == target.page && $0.settingsDestination.sectionAnchor == nil
            }
            guard owners.count == 1, let owner = owners.first, ids.contains(owner) else { return row }
            absorbed[target] = owner
            var page = row
            page.feature = owner
            return page
        }
        return pages + featureItems.filter { row in
            guard let owner = absorbed[row.destination] else { return true }
            return row.feature != owner || row.id != .feature(owner)
        }
    }

    /// Where a search or command-bar result should route right now. A
    /// feature-backed result that is unavailable, or whose intentional
    /// destination is the Features hub itself, opens Features with an
    /// explicit target feature so the hub can reveal that exact row; every
    /// other result opens its own destination unchanged. Shared by the
    /// Settings sidebar search and the Command Bar so neither duplicates the
    /// other's fallback logic.
    static func route(for item: SettingsSearchItem,
                       isAvailable: (AppFeature) -> Bool = { $0.isAvailable })
        -> (destination: FeatureSettingsDestination, targetFeature: AppFeature?) {
        let target = item.destination
        let reachable: Bool
        if let feature = item.feature {
            reachable = isAvailable(feature) || leadsToVisiblePage(item, isAvailable: isAvailable)
        } else {
            reachable = FeatureVisibilitySupport.isPageVisible(target.page, isAvailable: isAvailable)
        }
        let landing = reachable ? target : FeatureSettingsDestination(.features)
        return (landing, landing.page == .features ? item.feature : nil)
    }

    /// A page row carrying its page's own feature, like Window Layout, still
    /// leads to that page while another feature there keeps it in the
    /// sidebar, like the green button override with Window Layout removed.
    private static func leadsToVisiblePage(_ item: SettingsSearchItem,
                                           isAvailable: (AppFeature) -> Bool) -> Bool {
        guard case .page(let page) = item.id, item.destination.page == page else { return false }
        return FeatureVisibilitySupport.isPageVisible(page, isAvailable: isAvailable)
    }

    static func route(for suggestion: SettingsSearchSuggestion,
                      isAvailable: (AppFeature) -> Bool = { $0.isAvailable })
        -> (destination: FeatureSettingsDestination, targetFeature: AppFeature?) {
        if let feature = suggestion.featureHubTarget {
            return (FeatureSettingsDestination(.features), feature)
        }
        return route(for: suggestion.item, isAvailable: isAvailable)
    }

    /// Case-, diacritic- and width-insensitive containment: "métr" finds
    /// "Metrics", "moni" finds "Monitor". A blank query matches everything.
    /// Keywords let a page match by what lives inside it ("lid" finds
    /// Energy, "quick panel" finds Quick tools), not just by its name.
    static func matches(query: String, title: String, keywords: [String] = []) -> Bool {
        matcher(for: query)(title, keywords)
    }

    static func matcher(for query: String) -> (String, [String]) -> Bool {
        let search = Query(query)
        return { title, keywords in
            search.literal.isEmpty || search.rank(title, keywords: keywords) != nil
        }
    }

    /// Filters and ranks one query in a single stable pass: exact normalized
    /// titles, then title containment, then keyword-only matches.
    static func matchingItems(query: String,
                               items: [SettingsSearchItem]) -> [SettingsSearchItem] {
        Query(query).ranked(items)
    }

    /// Groups ranked matches beneath their main Settings pages. Page keywords
    /// become visible setting rows instead of silently producing only a page
    /// result, and generated feature rows retain their anchored destinations.
    static func groupedMatchingItems(query: String,
                                     items: [SettingsSearchItem],
                                     isAvailable: (AppFeature) -> Bool = { $0.isAvailable })
        -> [SettingsSearchGroup] {
        let search = Query(query)
        guard !search.literal.isEmpty else { return [] }

        var pages: [SettingsPage: SettingsSearchItem] = [:]
        var candidates: [SettingsSearchItem] = []
        for var item in items {
            let page = item.destination.page
            let visible = FeatureVisibilitySupport.isPageVisible(page, isAvailable: isAvailable)
            let parent = item.id == .page(page) && visible
            if let owner = item.feature, !isAvailable(owner), !parent {
                // An uninstalled tool is discoverable by name in Features.
                // Its individual controls are absent until it is installed.
                if case .setting = item.id { continue }
                item.terms.removeAll()
            } else if !visible {
                continue
            }
            if parent { pages[page] = item }
            candidates.append(item)
        }

        // Preserve the first ranked hit for each page even if that hit
        // ultimately contributes only hidden keywords.
        var order: [SettingsPage] = []
        var hits: [SettingsPage: [SettingsSearchItem]] = [:]
        for item in search.ranked(candidates) {
            let page = route(for: item, isAvailable: isAvailable).destination.page
            if hits[page] == nil { order.append(page) }
            hits[page, default: []].append(item)
        }

        return order.compactMap { page in
            guard let parent = pages[page], let matches = hits[page] else { return nil }
            var includeParent = false
            var rows: [SettingsSearchSuggestion] = []
            var titles = Set<String>()
            for hit in matches {
                let title = fold(hit.title)
                if search.containsMatch(title) {
                    if hit.id == parent.id {
                        includeParent = true
                    } else if titles.insert(title).inserted {
                        rows.append(.init(id: .item(page, hit.id), title: hit.title,
                                          icon: hit.icon, item: hit))
                    }
                }
                for (section, terms) in hit.terms.enumerated() where terms.isVisible(isAvailable) {
                    for (offset, label) in terms.titles.enumerated() {
                        let key = fold(label)
                        guard search.containsMatch(key), titles.insert(key).inserted else { continue }
                        rows.append(.init(id: .keyword(hit.id, section, offset), title: label,
                                          icon: hit.icon, item: terms.item(on: hit),
                                          featureHubTarget: page == .features ? terms.feature : nil))
                    }
                }
            }
            guard includeParent || !rows.isEmpty else { return nil }
            return SettingsSearchGroup(pageItem: parent, parentMatches: includeParent, suggestions: rows)
        }
    }

    /// Every former screen-tool page remains discoverable after those settings
    /// move behind the single Screen capture destination.
    static func screenCaptureKeywords(_ strings: Strings,
                                       language: AppLanguage) -> [String] {
        screenCaptureFeatureKeywords(strings, language: language).flatMap(\.titles)
    }

    static func screenCaptureFeatureKeywords(_ strings: Strings,
                                              language: AppLanguage)
        -> [(feature: AppFeature, titles: [String])] {
        let screenshot = FeatureStrings.screenshot(language)
        let recorder = FeatureStrings.recorder(language)
        return [
            (.screenshot, [screenshot.pageTitle, screenshot.freezeToggle,
                           screenshot.highlightWindowsToggle, screenshot.highlightWindowsCaption,
                           screenshot.loupeStartsOnToggle,
                           screenshot.fullScreenShortcutTitle, screenshot.previewPositionLabel,
                           screenshot.previewFocusToggle, screenshot.confirmationPreviewToggle,
                           screenshot.confirmationPreviewDurationLabel,
                           screenshot.copyImageOnlyToggle,
                           screenshot.pinButton, screenshot.toolPixelate, screenshot.toolBlur,
                           screenshot.toolArrow, screenshot.addToShelfToggle]),
            (.screenRecorder, [recorder.pageTitle, recorder.startButton,
                               recorder.systemAudioToggle, recorder.microphoneToggle,
                               recorder.qualityLabel, recorder.frameRateLabel]),
            (.screenOCR, [strings.ocrName, strings.ocrRemoveLineBreaksToggle,
                          strings.ocrShowCopyConfirmationToggle, strings.ocrQRToggle,
                          strings.qrScanName, strings.ocrCaption,
                          "OCR", "Recognize text", "Copy text", "Text recognition"]),
            (.colorPicker, [strings.colorPickerName, strings.colorPickerFormatLabel]),
        ]
    }

    /// Keeps only the sections that still have items for the query, so an
    /// empty section never renders just its header.
    static func filteredIndices(query: String,
                                sections: [[String]]) -> [[Int]] {
        let search = Query(query)
        return sections.map { labels in
            labels.indices.filter { search.literal.isEmpty || search.containsMatch(fold(labels[$0])) }
        }
    }

    private static func fold(_ value: String) -> String {
        // No locale: Turkish folds a dotted I to a dotless one, which would
        // make this page search answer differently there.
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everyday words people type for an option whose label uses another
    /// term: "storage" finds "Low disk space". Keys and values are folded.
    private static let synonyms: [String: String] = [
        "storage": "disk", "drive": "disk", "ssd": "disk",
        "ram": "memory",
        "warn": "alert", "warning": "alert", "notify": "alert", "notification": "alert",
        "jiggle": "pointer slightly", "interval": "update every",
    ]

    /// The command bar ranks its own catalog, including English aliases.
    static func commandKeywords(_ labels: [String]) -> String {
        let names = labels.map(fold)
        let aliases = synonyms.compactMap { alias, term in
            names.contains { $0.contains(term) } ? alias : nil
        }
        return (labels + aliases.sorted()).joined(separator: " ")
    }

    /// Returns the next selection index with deterministic wrapping.
    static func moveSelection(index: Int?, delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let start = clampedSelection(index: index, count: count) ?? (delta < 0 ? 0 : count - 1)
        let step = delta % count
        // Split at the wrap point so the sum cannot overflow.
        if step >= count - start { return step - (count - start) }
        if step < -start { return count + (start + step) }
        return start + step
    }

    static func clampedSelection(index: Int?, count: Int) -> Int? {
        guard count > 0, let index else { return nil }
        return min(max(index, 0), count - 1)
    }

    /// Keeps the same result selected if it moved, otherwise clamps its old
    /// position to the new result count.
    static func reconciledSelection<ID: Equatable>(index: Int?,
                                                    previousIDs: [ID],
                                                    resultIDs: [ID]) -> Int? {
        guard !resultIDs.isEmpty else { return nil }
        guard let index else { return 0 }
        if previousIDs.indices.contains(index),
           let movedIndex = resultIDs.firstIndex(of: previousIDs[index]) {
            return movedIndex
        }
        return clampedSelection(index: index, count: resultIDs.count)
    }
}

/// Content sizing for the resizable Settings window: tall enough by default
/// to show the whole sidebar without scrolling, and a size the user chose is
/// restored as is. Kept pure so the unit harness pins the rules.
enum SettingsWindowSupport {
    /// The layout's design size; the window can only grow from here.
    static let minContentWidth: Double = 772
    static let minContentHeight: Double = 528
    /// Tall default so every sidebar entry is visible on regular screens.
    static let preferredContentHeight: Double = 838
    /// Settings opens on the Space the user is looking at rather than on the
    /// Space it was last shown on. As an auxiliary window it can also join
    /// another app's full-screen Space; without that, opening it from the menu
    /// bar panel there switches to a desktop Space while the window appears
    /// somewhere else. It stays full-screen primary too, so it keeps its own
    /// full-screen mode. The behavior is set once: a window already on screen
    /// does not take a later change to it on the Space it is on.
    static let collectionBehavior: NSWindow.CollectionBehavior =
        [.moveToActiveSpace, .fullScreenPrimary, .fullScreenAuxiliary]

    /// Settings normally makes YQUtilities a regular app (Dock icon, Command
    /// Tab). Over a full-screen app it stays an accessory app instead: macOS
    /// puts a regular app's pop-up menus, and their glass backing window, on
    /// a desktop Space, so every dropdown in Settings opened out of sight.
    static func keepsAppRegular(overFullScreenApp: Bool) -> Bool {
        !overFullScreenApp
    }

    static func isValidContentSize(width: Double, height: Double) -> Bool {
        width >= minContentWidth && height >= minContentHeight
    }

    /// A saved size wins when it is at least the minimum (0 means unset);
    /// otherwise the tall default, capped to the screen's available height.
    static func initialContentSize(savedWidth: Double, savedHeight: Double,
                                   availableHeight: Double) -> (width: Double, height: Double) {
        if isValidContentSize(width: savedWidth, height: savedHeight) {
            return (savedWidth, savedHeight)
        }
        let height = min(preferredContentHeight, max(availableHeight, minContentHeight))
        return (minContentWidth, height)
    }

    /// Keep both full presentations intact. Small displays use a movable cascade
    /// rather than squeezing content or pushing a window outside the work area.
    static func tourPlacement(settingsSize: CGSize, tourSize: CGSize,
                              visibleFrame: CGRect) -> (settings: CGRect, tour: CGRect) {
        let area = visibleFrame.insetBy(dx: 20, dy: 20)
        let a = CGRect(origin: .zero, size: settingsSize)
        let b = CGRect(origin: .zero, size: tourSize)
        let span = CGSize(width: a.width + 16 + b.width, height: a.height + 16 + b.height)
        var first = area.origin
        var second = CGPoint(x: area.maxX - b.width, y: area.maxY - b.height)
        if span.width <= area.width {
            first = CGPoint(x: area.midX - span.width / 2, y: area.midY - a.height / 2)
            second = CGPoint(x: first.x + a.width + 16, y: area.midY - b.height / 2)
        } else if span.height <= area.height {
            first = CGPoint(x: area.midX - a.width / 2, y: area.midY - span.height / 2)
            second = CGPoint(x: area.midX - b.width / 2, y: first.y + a.height + 16)
        }

        func place(_ rect: CGRect, at point: CGPoint) -> CGRect {
            let frame = rect.offsetBy(dx: point.x, dy: point.y)
            // Oversized presentations pin to the left and top edges.
            let x = max(area.minX, min(area.maxX - frame.width, frame.minX))
            let y = min(area.maxY - frame.height, max(area.minY, frame.minY))
            return CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
        }
        return (place(a, at: first), place(b, at: second))
    }

    static func panelPlacement(preferredFrame: CGRect,
                               panelFrame: CGRect,
                               visibleFrame: CGRect) -> (frame: CGRect, closesPanel: Bool) {
        let avoidedFrame = frame(preferredFrame, avoiding: panelFrame, in: visibleFrame)
        let closesPanel = avoidedFrame.intersects(panelFrame)
        return (closesPanel ? clamped(preferredFrame, to: visibleFrame) : avoidedFrame,
                closesPanel)
    }

    private static func frame(_ frame: CGRect, avoiding panelFrame: CGRect,
                              in visibleFrame: CGRect) -> CGRect {
        // Try the side facing the centre of the display before either
        // vertical option. Only move a window as far as the chosen edge.
        let clearance = panelFrame.insetBy(dx: -28, dy: -28)
        let onRight = panelFrame.midX >= visibleFrame.midX
        let side = onRight ? clearance.minX - frame.width : clearance.maxX
        let fits = onRight ? side >= visibleFrame.minX + 20
                           : side + frame.width <= visibleFrame.maxX - 20
        var point = frame.origin
        if fits {
            point.x = onRight ? min(side, point.x) : max(side, point.x)
        } else if clearance.minY - frame.height >= visibleFrame.minY + 20 {
            point.y = min(point.y, clearance.minY - frame.height)
        } else if clearance.maxY + frame.height <= visibleFrame.maxY - 20 {
            point.y = max(point.y, clearance.maxY)
        }
        return clamped(CGRect(origin: point, size: frame.size), to: visibleFrame)
    }

    private static func clamped(_ frame: CGRect, to visibleFrame: CGRect) -> CGRect {
        let margin: CGFloat = 20
        var clamped = frame
        clamped.origin.x = min(max(clamped.origin.x, visibleFrame.minX + margin),
                               visibleFrame.maxX - frame.width - margin)
        clamped.origin.y = min(max(clamped.origin.y, visibleFrame.minY + margin),
                               visibleFrame.maxY - frame.height - margin)
        return clamped
    }
}
