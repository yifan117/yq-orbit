// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rework version ordering, package ownership and store and catalog matching.
// Modified by YQ Software Solutions on 2026-12-20: Index package owners and consolidate store and catalog lookups.

import Foundation

/// Everything the app update check decides, with no file system, no network
/// and no processes: version comparison, which findings are real, how the
/// the sources are merged and when the next background check is due. Kept
/// pure so `./build.sh --test` can pin the rules that matter.
enum AppUpdatesSupport {

    // MARK: - Model

    /// Where a pending update comes from, which is also what the app can do
    /// about it: the package manager can install it right here, the store
    /// can only be opened, and an online finding opens the installed app.
    enum Source: String, Hashable {
        case packageManager
        case appStore
        case onlineCatalog

        fileprivate var sortOrder: Int {
            switch self {
            case .packageManager: return 0
            case .appStore: return 1
            case .onlineCatalog: return 2
            }
        }
    }

    struct Item: Identifiable, Hashable {
        let id: String
        let source: Source
        /// Name as the person knows it, from the app bundle when there is one.
        let name: String
        let installedVersion: String
        let latestVersion: String
        /// Package token, present only for package-manager rows.
        let token: String?
        /// Path of the app bundle this row stands for, when one was matched.
        let bundlePath: String?
        /// Store page for this app, present only for store rows.
        let storePage: String?
        /// Stable across sources, app renames and settings restores on another Mac.
        var bundleID: String? = nil

        var canInstallInPlace: Bool { source == .packageManager && token != nil }
        var isSelectable: Bool { source != .onlineCatalog }
        var versionSummary: String { "\(installedVersion) → \(latestVersion)" }
    }

    /// An installed app as the scanner sees it.
    struct InstalledApp: Hashable {
        let name: String
        let bundleID: String
        let path: String
        let version: String
        let isFromAppStore: Bool
        var buildVersion: String = ""
        var storeID: String? = nil
        var updateFeed: AppUpdateFeedSupport.Feed? = nil
        var isExcluded = false

        // Excluded and incomplete copies still count when identifying a package.
        var isUpdateCandidate: Bool {
            !isExcluded
                && !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// One app's current version in the store.
    struct StoreEntry: Hashable {
        let bundleID: String
        let version: String
        let minimumOSVersion: String?
        let page: String?
    }

    /// The small, stable subset of one public catalog entry needed to match
    /// an installed bundle without treating that catalog as installation
    /// ownership.
    struct CatalogEntry: Hashable {
        let token: String
        let version: String
        let appNames: [String]
        let bundleIDs: [String]
        let minimumOSVersions: [String]
        let exactOSVersions: [String]
        let hasUnsupportedOSConstraint: Bool
    }

    // MARK: - Update rules

    /// One choice per app: skip exactly this release, or stop checking until removed.
    /// Names are display metadata; neither a path nor a source-specific row ID is portable.
    struct UpdateRule: Codable, Identifiable, Equatable {
        let bundleID: String
        let name: String
        let version: String?

        var id: String { bundleID }

        func hides(_ item: Item) -> Bool {
            guard item.bundleID == bundleID else { return false }
            guard let version else { return true }
            return versionCore(version) == versionCore(item.latestVersion)
        }
    }

    static func decodedRules(_ raw: String?) -> [UpdateRule] {
        guard let data = raw?.data(using: .utf8),
              let rules = try? JSONDecoder().decode([UpdateRule].self, from: data) else { return [] }
        var accepted = Set<String>()
        var result = [UpdateRule]()
        for rule in rules {
            let id = rule.bundleID
            guard !id.isEmpty, !id.contains("/"), id.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  !rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let pinned = rule.version, isUncomparable(pinned) { continue }
            if accepted.insert(id).inserted { result.append(rule) }
        }
        return result
    }

    static func encodedRules(_ rules: [UpdateRule]) -> String? {
        (try? JSONEncoder().encode(rules)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func excludedBundleIDs(in rules: [UpdateRule]) -> Set<String> {
        Set(rules.filter { $0.version == nil }.map(\.bundleID))
    }

    /// Compare the saved values before starting more work, including retries
    /// queued before a settings restore. No rule decoding is needed per request.
    struct CheckPreferences: Equatable {
        let rules: String?
        let packages: Bool
        let store: Bool
        let online: Bool

        init(_ defaults: Foundation.UserDefaults) {
            rules = defaults.string(forKey: DefaultsKey.appUpdatesRules)
            packages = defaults.bool(forKey: DefaultsKey.appUpdatesIncludeHomebrewApps)
            store = defaults.bool(forKey: DefaultsKey.appUpdatesIncludeAppStore)
            online = defaults.bool(forKey: DefaultsKey.appUpdatesIncludeOnlineCatalog)
        }

        // Called on the serial work queue, then once on main after the group
        // finishes. Even a temporary change leaves the old scan incomplete.
        func requestGuard(in defaults: Foundation.UserDefaults, enabled: @escaping () -> Bool) -> () -> Bool {
            var current = true
            return {
                current = current && enabled() && self == CheckPreferences(defaults)
                return current
            }
        }
    }

    static func visibleItems(_ items: [Item], rules: [UpdateRule]) -> [Item] {
        guard !rules.isEmpty else { return items }
        let byBundle = Dictionary(grouping: rules, by: \.bundleID)
        return items.filter { item in
            guard let id = item.bundleID, let choices = byBundle[id] else { return true }
            return !choices.contains { $0.hides(item) }
        }
    }

    // MARK: - Version comparison

    /// Package versions carry a revision after a comma ("3.5.262,260717d");
    /// only the part in front of it lines up with what an app bundle reports.
    static func versionCore(_ version: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        var comparable = trimmed
        if (comparable.first == "v" || comparable.first == "V"),
           comparable.dropFirst().first?.isNumber == true {
            comparable.removeFirst()
        }
        guard let comma = comparable.firstIndex(of: ",") else { return comparable }
        return String(comparable[comparable.startIndex..<comma])
    }

    /// Versions that carry no version at all. A package pinned to "latest"
    /// has no number to compare, so it can never be reported honestly as an
    /// update and is left out instead of nagging forever.
    static func isUncomparable(_ version: String) -> Bool {
        let value = versionCore(version).lowercased()
        return value.isEmpty || value == "latest"
    }

    /// Numeric-aware comparison: each dot-separated part is compared as a
    /// number when both sides are digits, so 130 beats 129 and leading zeros
    /// do not lie. A shorter version only loses when the extra parts are not
    /// all zero, so "1.2" and "1.2.0" are the same release.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        var left = parts(of: lhs).makeIterator()
        var right = parts(of: rhs).makeIterator()
        while true {
            let a = left.next(), b = right.next()
            if a == nil && b == nil { return .orderedSame }
            let order = comparePart(a ?? "", b ?? "")
            if order != .orderedSame { return order }
        }
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        compare(versionCore(candidate), versionCore(installed)) == .orderedDescending
    }

    private static func parts(of version: String) -> [String] {
        version
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { String($0) }
    }

    private static func comparePart(_ lhs: String, _ rhs: String) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        if lhs.isEmpty || rhs.isEmpty {
            let extra = lhs.isEmpty ? rhs : lhs
            if extra.allSatisfy({ $0 == "0" }) { return .orderedSame }
            return lhs.isEmpty ? .orderedAscending : .orderedDescending
        }

        let a = lhs.prefix(while: \.isNumber)
        let b = rhs.prefix(while: \.isNumber)
        if a.isEmpty != b.isEmpty { return a.isEmpty ? .orderedAscending : .orderedDescending }
        if !a.isEmpty {
            let numeric = compareDigits(String(a), String(b))
            if numeric != .orderedSame { return numeric }
            // A bare release outranks its own suffixed previews.
            let bareLeft = a.endIndex == lhs.endIndex
            let bareRight = b.endIndex == rhs.endIndex
            if bareLeft && bareRight { return .orderedSame }
            if bareLeft != bareRight { return bareLeft ? .orderedDescending : .orderedAscending }
        }

        // Consume adjacent letters and digits separately. Stop at the first
        // difference, without constructing arrays of all runs on either side.
        var left = lhs[a.endIndex...].lowercased()[...]
        var right = rhs[b.endIndex...].lowercased()[...]
        while let lc = left.first, let rc = right.first {
            let l = left.prefix { $0.isNumber == lc.isNumber }
            let r = right.prefix { $0.isNumber == rc.isNumber }
            if lc.isNumber && rc.isNumber {
                let order = compareDigits(String(l), String(r))
                if order != .orderedSame { return order }
            } else if l != r {
                return l < r ? .orderedAscending : .orderedDescending
            }
            left = left[l.endIndex...]
            right = right[r.endIndex...]
        }
        if left.isEmpty == right.isEmpty { return .orderedSame }
        return left.isEmpty ? .orderedAscending : .orderedDescending
    }

    /// Compared as text after dropping leading zeros, so versions with more
    /// digits than an integer can hold still sort correctly.
    private static func compareDigits(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = stripLeadingZeros(lhs)
        let b = stripLeadingZeros(rhs)
        if a.count != b.count { return a.count < b.count ? .orderedAscending : .orderedDescending }
        if a == b { return .orderedSame }
        return a < b ? .orderedAscending : .orderedDescending
    }

    private static func stripLeadingZeros(_ value: String) -> String {
        let trimmed = value.drop(while: { $0 == "0" })
        return String(trimmed)
    }

    /// Positron's bundle shows the version of the editor it is built on
    /// (Code - OSS "1.134.0"). Its own release and build are in the product
    /// file beside its code, the numbers the catalog lists as "2026.10.0-297".
    static func productRelease(_ product: Data?) -> (version: String, build: String)? {
        guard let product,
              let fields = try? JSONSerialization.jsonObject(with: product) as? [String: Any],
              let version = fields["positronVersion"] as? String,
              version.contains(where: \.isNumber) else { return nil }
        return (version, fields["positronBuildNumber"].map { "\($0)" } ?? "")
    }

    // MARK: - Package manager source

    /// Coverage and update rows must match against the same bundles. A copy
    /// without a version can still make a package match ambiguous.
    struct PackageInventory {
        let installed: [HomebrewCaskRecord]
        let apps: [InstalledApp]

        var coveredPaths: Set<String> {
            Set(installed.compactMap { packageBundle(for: $0, apps: apps)?.path })
        }

        func updates(outdated: [HomebrewPackageUpdate], ignoredTokens: Set<String> = []) -> [Item] {
            packageUpdates(outdated: outdated, installed: installed, ignoredTokens: ignoredTokens, apps: apps)
        }
    }

    /// Turns what the package manager reports into rows a person can act on.
    ///
    /// Package receipts can outlive an app that was removed by hand, and
    /// plenty of apps update themselves without refreshing that receipt.
    /// A row therefore only survives when its app bundle is still on disk,
    /// and the version from that bundle is the truth.
    static func packageUpdates(outdated: [HomebrewPackageUpdate],
                               installed: [HomebrewCaskRecord],
                               ignoredTokens: Set<String> = [],
                               apps: [InstalledApp])
        -> [Item] {
        guard !outdated.isEmpty else { return [] }
        let ownership = PackageClaims(installed)
        let byToken = Dictionary(grouping: installed, by: \.token)
        var owners = [String: InstalledApp]()
        var resolved = Set<String>()
        var updates = [Item]()
        for offer in outdated where offer.kind == .cask && !offer.isPinned {
            let token = offer.name
            guard !ignoredTokens.contains(token), !isUncomparable(offer.currentVersion) else { continue }
            if resolved.insert(token).inserted,
               let records = byToken[token], records.count == 1,
               let app = packageBundle(for: records[0], apps: apps),
               !app.isFromAppStore, app.isUpdateCandidate, ownership.uniqueOwner(of: app) == token {
                owners[token] = app
            }
            guard let app = owners[token], isNewer(offer.currentVersion, than: app.version) else { continue }
            updates.append(Item(id: "\(Source.packageManager.rawValue):\(token)", source: .packageManager,
                                name: app.name, installedVersion: app.version, latestVersion: versionCore(offer.currentVersion),
                                token: token, bundlePath: app.path, storePage: nil, bundleID: app.bundleID))
        }
        return updates
    }

    static func packageBundle(for record: HomebrewCaskRecord,
                              apps: [InstalledApp],
                              homeDirectory: String = NSHomeDirectory()) -> InstalledApp? {
        let paths = Set(record.appPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let names = candidateBundleNames(for: record)
        let userApps = URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Applications", isDirectory: true).standardizedFileURL.path
        var match: InstalledApp?
        for app in apps {
            let location = URL(fileURLWithPath: app.path).standardizedFileURL
            if paths.isEmpty {
                let folder = location.deletingLastPathComponent().path
                guard folder == "/Applications" || folder == userApps,
                      names.contains(location.lastPathComponent) else { continue }
            } else if !paths.contains(location.path) {
                continue
            }
            // Check identity only after eliminating ambiguous copies.
            if match != nil { return nil }
            match = app
        }
        guard isKarabinerInstaller(record) else { return match }
        guard let match, match.bundleID == "org.pqrs.Karabiner-Elements.Settings", !match.isFromAppStore,
              URL(fileURLWithPath: match.path).standardizedFileURL.deletingLastPathComponent().path == "/Applications"
        else { return nil }
        return match
    }

    // The Karabiner package installs the Settings bundle in /Applications.
    // A display name alone cannot establish the identity of a hyphenated app.
    private static func isKarabinerInstaller(_ record: HomebrewCaskRecord) -> Bool {
        record.token == "karabiner-elements" && record.displayName == "Karabiner Elements"
            && record.appPaths.isEmpty && record.appFileNames.isEmpty
    }

    private static func candidateBundleNames(for record: HomebrewCaskRecord) -> Set<String> {
        guard record.appFileNames.isEmpty else { return Set(record.appFileNames) }
        guard !record.displayName.isEmpty else { return [] }
        var names: Set<String> = ["\(record.displayName).app"]
        if isKarabinerInstaller(record) { names.insert("Karabiner-Elements.app") }
        return names
    }

    // Index every receipt, including current casks. An exact path takes precedence
    // over a declared filename, which in turn beats a display-name guess.
    private struct PackageClaims {
        private enum Evidence: Hashable {
            case path(String), filename(String), inferred(String)
        }
        private var owners: [Evidence: Set<String>] = [:]

        init(_ installed: [HomebrewCaskRecord]) {
            for record in installed {
                let paths = record.appPaths.map { URL(fileURLWithPath: $0).standardizedFileURL }
                let unmatched = Set(record.appFileNames).subtracting(paths.map(\.lastPathComponent))
                for path in paths { owners[.path(path.path), default: []].insert(record.token) }
                for name in unmatched { owners[.filename(name), default: []].insert(record.token) }
                if paths.isEmpty && record.appFileNames.isEmpty {
                    for name in candidateBundleNames(for: record) {
                        owners[.inferred(name), default: []].insert(record.token)
                    }
                }
            }
        }

        func uniqueOwner(of bundle: InstalledApp) -> String? {
            let url = URL(fileURLWithPath: bundle.path).standardizedFileURL
            let file = url.lastPathComponent
            let priority: [Evidence] = [.path(url.path), .filename(file), .inferred(file)]
            for key in priority {
                if let claims = owners[key] { return claims.count == 1 ? claims.first : nil }
            }
            return nil
        }
    }

    // MARK: - App Store source

    /// Bundle identifiers worth asking the store about: store-installed apps
    /// only, minus anything the package manager already answers for, so no
    /// app can show up twice and no identifier leaves the Mac needlessly.
    static func appStoreCandidates(apps: [InstalledApp],
                                   coveredPaths: Set<String>) -> [InstalledApp] {
        var seen = Set<String>()
        return apps.filter { app in
            app.isFromAppStore
                && app.isUpdateCandidate
                && !coveredPaths.contains(app.path)
                && seen.insert(app.bundleID).inserted
        }
    }

    /// The public store lookup takes several identifiers at once, so a whole
    /// Mac is a couple of requests instead of one per app.
    static let storeLookupBatchSize = 20

    static func storeLookupURL(bundleIDs: [String], country: String?) -> URL? {
        guard !bundleIDs.isEmpty else { return nil }
        return lookup("https://itunes.apple.com/lookup",
                      [("bundleId", bundleIDs.joined(separator: ",")), ("entity", "macSoftware")],
                      country: country, key: "country")
    }

    static func storeIDLookupURL(ids: [String], country: String?) -> URL? {
        guard !ids.isEmpty, ids.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        return lookup("https://uclient-api.itunes.apple.com/WebObjects/MZStorePlatform.woa/wa/lookup",
                      [("id", ids.joined(separator: ",")), ("version", "2"), ("p", "mdm-lockup"),
                       ("caller", "MDM"), ("platform", "macappstore")], country: country, key: "cc")
    }

    private static func lookup(_ endpoint: String, _ fields: [(String, String)],
                               country: String?, key: String) -> URL? {
        var url = URLComponents(string: endpoint)
        var items = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        if let country, !country.isEmpty { items.append(URLQueryItem(name: key, value: country)) }
        url?.queryItems = items
        return url?.url
    }

    /// The platform-specific lookup supplies the Mac build and Mac minimum
    /// OS even for a universal listing whose generic result describes mobile.
    static func storeMetadataResponse(_ data: Data?, statusCode: Int?) -> [String: StoreEntry] {
        guard let data, let statusCode, (200..<300).contains(statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: [String: Any]] else { return [:] }
        return storeIndex(results.values.compactMap(macOffer))
    }

    private static func macOffer(_ listing: [String: Any]) -> StoreEntry? {
        guard let id = listing["bundleId"] as? String, !id.isEmpty,
              let minimum = listing["minimumOSVersion"] as? String, !minimum.isEmpty,
              (listing["deviceFamilies"] as? [String])?.contains("mac") == true,
              let offers = listing["offers"] as? [[String: Any]] else { return nil }
        var newest: String?
        for offer in offers {
            guard let version = offer["version"] as? [String: Any],
                  let display = version["display"] as? String, !display.isEmpty,
                  let assets = offer["assets"] as? [[String: Any]],
                  assets.contains(where: { $0["flavor"] as? String == "macSoftware" }) else { continue }
            if let newest, compare(newest, display) != .orderedAscending { continue }
            newest = display
        }
        guard let newest else { return nil }
        return StoreEntry(bundleID: id, version: newest, minimumOSVersion: minimum, page: listing["url"] as? String)
    }

    private static func storeIndex(_ entries: [StoreEntry]) -> [String: StoreEntry] {
        Dictionary(entries.map { ($0.bundleID, $0) }, uniquingKeysWith: { _, last in last })
    }

    static func parseStoreLookup(_ data: Data) -> [String: StoreEntry] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["results"] as? [[String: Any]] else { return [:] }
        // A bundle-ID query can also return the mobile listing.
        return storeIndex(rows.compactMap { row in
            guard row["kind"] as? String == "mac-software", let id = row["bundleId"] as? String,
                  let display = row["version"] as? String, !display.isEmpty else { return nil }
            return StoreEntry(bundleID: id, version: display, minimumOSVersion: row["minimumOsVersion"] as? String,
                              page: row["trackViewUrl"] as? String)
        })
    }

    static func storeLookupResponse(_ data: Data?, statusCode: Int?) -> [String: StoreEntry] {
        guard let data, let statusCode, (200..<300).contains(statusCode) else {
            return [:]
        }
        return parseStoreLookup(data)
    }

    /// A successful request can still omit apps unavailable in this catalog
    /// or region. Only the combined answer can establish complete coverage.
    static func hasStoreCoverage(bundleIDs: [String], entries: [String: StoreEntry]) -> Bool {
        bundleIDs.allSatisfy { entries[$0] != nil }
    }

    /// Keep partial source failures visible without listing apps whose own
    /// publisher already answered, or repeating one app for several sources.
    static func uncheckedAppNames(_ apps: [InstalledApp], checkedPaths: Set<String>) -> [String] {
        Set(apps.filter { !checkedPaths.contains($0.path) }.map(\.name))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Keep the identities behind each displayed name so a new exclusion
    /// cannot hide a namesake or leave the excluded app in a warning.
    struct ReportedApps {
        private var idsByName: [String: Set<String>] = [:]

        init(_ apps: [InstalledApp] = [], checkedPaths: Set<String> = []) {
            for app in apps where !checkedPaths.contains(app.path) {
                idsByName[app.name, default: []].insert(app.bundleID)
            }
        }

        func visible(_ names: [String], excluding ids: Set<String>) -> [String] {
            names.filter { idsByName[$0]?.isSubset(of: ids) != true }
        }
    }

    static func appStoreUpdates(apps: [InstalledApp],
                                storeVersions: [String: StoreEntry],
                                operatingSystemVersion: String) -> [Item] {
        apps.compactMap { app in
            guard let entry = storeVersions[app.bundleID] else { return nil }
            if let minimum = entry.minimumOSVersion,
               compare(operatingSystemVersion, minimum) == .orderedAscending { return nil }
            guard isNewer(entry.version, than: app.version) else { return nil }
            return Item(id: "\(Source.appStore.rawValue):\(app.bundleID)",
                        source: .appStore,
                        name: app.name,
                        installedVersion: app.version,
                        latestVersion: entry.version,
                        token: nil,
                        bundlePath: app.path,
                        storePage: entry.page,
                        bundleID: app.bundleID)
        }
    }

    // MARK: - Online catalog source

    static let onlineCatalogURL = URL(string: "https://formulae.brew.sh/api/cask.json")!

    /// Decodes only catalog fields that can prove an exact app-bundle match,
    /// a comparable version and macOS compatibility. Unknown fields remain
    /// ignored, while an unknown macOS constraint makes that entry ineligible.
    static func parseOnlineCatalog(_ data: Data) -> [CatalogEntry]? {
        guard let records = try? JSONDecoder().decode([RawCatalogEntry].self, from: data) else { return nil }
        var catalog = [CatalogEntry]()
        for record in records {
            var names = [String]()
            var ids = [String]()
            for artifact in record.artifacts {
                names += artifact.installedNames
                for action in artifact.uninstall ?? [] { ids += action.quit }
            }
            let apps = uniqueNonempty(names)
            let identifiers = uniqueNonempty(ids)
            guard !apps.isEmpty || !identifiers.isEmpty else { continue }
            let constraints = record.dependsOn?.macOS ?? [:]
            catalog.append(.init(token: record.token, version: record.version, appNames: apps,
                                 bundleIDs: identifiers, minimumOSVersions: constraints[">="] ?? [],
                                 exactOSVersions: constraints["=="] ?? [],
                                 hasUnsupportedOSConstraint: !Set(constraints.keys).isSubset(of: [">=", "=="])))
        }
        return catalog
    }

    /// A missing body, failed HTTP response or malformed document all mean
    /// incomplete coverage, never an empty-but-successful catalog.
    static func parseOnlineCatalogResponse(_ data: Data?, statusCode: Int?) -> [CatalogEntry]? {
        guard let data, let statusCode, (200..<300).contains(statusCode) else { return nil }
        return parseOnlineCatalog(data)
    }

    /// Apps the online catalog may answer for. Store receipts and anything
    /// already owned by the package source never cross into this source.
    static func onlineCatalogCandidates(apps: [InstalledApp],
                                        coveredPaths: Set<String>) -> [InstalledApp] {
        apps.filter {
            !$0.isFromAppStore
                && $0.isUpdateCandidate
                && !coveredPaths.contains($0.path)
        }
    }

    /// Some catalog versions end in a build after a dash ("3.8-08539"), the
    /// way others carry one after a comma. A bundle that reports only its
    /// release ("3.8.0") lines up with the part in front of the dash, unless
    /// its own build is numbered like the catalog's and is older: that is a
    /// newer build of the same release ("4.0.4" build 4900 before "4.0.4-4926").
    ///
    /// Everything else is compared whole: a bundle with a dash of its own or
    /// a further number of its own may be reporting that part, a short number
    /// can be a fix release ("4.10-8" after "4.10-7"), and a dated version
    /// ("2024-01-15") has no dotted release in front of its last dash.
    static func catalogRelease(_ catalogVersion: String, installedVersion: String,
                               installedBuild: String = "") -> String {
        let catalogVersion = withoutBuildLabel(catalogVersion)
        let installed = versionCore(installedVersion)
        let fields = catalogVersion.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 2, !installed.contains("-") else { return catalogVersion }
        let releaseParts = fields[0].split(separator: ".", omittingEmptySubsequences: false)
        let build = fields[1]
        guard build.count >= 3, isNumber(build),
              releaseParts.count > 1, releaseParts.allSatisfy(isNumber),
              parts(of: installed).dropFirst(releaseParts.count).allSatisfy({
                  $0.allSatisfy(\.isNumber) && stripLeadingZeros($0).isEmpty
              }) else { return catalogVersion }

        if let ownBuild = buildCounter(installedBuild, for: releaseParts),
           stripLeadingZeros(ownBuild).count == stripLeadingZeros(String(build)).count,
           compareDigits(String(build), ownBuild) == .orderedDescending {
            return catalogVersion
        }
        return String(fields[0])
    }

    private static func isNumber(_ part: Substring) -> Bool {
        !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // A dotted bundle build must repeat the release. For either form, compare
    // only counters with matching significant widths (timestamps are common).
    private static func buildCounter(_ installedBuild: String, for releaseParts: [Substring]) -> String? {
        let trimmed = installedBuild.trimmingCharacters(in: .whitespacesAndNewlines)
        let ownParts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        if ownParts.count == releaseParts.count + 1, ownParts.allSatisfy(isNumber),
           zip(releaseParts, ownParts).allSatisfy({ compareDigits(String($0), String($1)) == .orderedSame }) {
            return String(ownParts[releaseParts.count])
        }
        return isNumber(trimmed[...]) ? trimmed : nil
    }

    /// A commit hash after the last dash ("3.6.7-dbc92f97") or build metadata
    /// after a plus ("3.11.1108+next.727501f") names a build without placing
    /// it, the way the part after a comma does, so only the version in front
    /// of it counts. A plain number after a plus ("3.22.3+105") is a build and
    /// is compared like one after a dash.
    private static func withoutBuildLabel(_ version: String) -> String {
        let release = normalizingPlusBuild(version)
        guard let dash = release.lastIndex(of: "-") else { return release }
        let label = release[release.index(after: dash)...]
        let isHash = label.count >= 7 && label.allSatisfy { "0123456789abcdef".contains($0) }
            && label.contains(where: \.isLetter) && label.contains(where: \.isNumber)
        return isHash ? String(release[..<dash]) : release
    }

    private static func normalizingPlusBuild(_ version: String) -> String {
        guard let plus = version.firstIndex(of: "+"),
              version[..<plus].contains(where: \.isNumber) else { return version }
        let metadata = version[version.index(after: plus)...]
        return isNumber(metadata) ? String(version[..<plus]) + "-" + metadata : String(version[..<plus])
    }

    /// The version and build a new project starts with, or a version of only
    /// zeros ("0.0.0") that was never set. A bundle that still carries them
    /// says nothing about which release it holds, so only a catalog at that
    /// same version can vouch for it. The build must be exactly 1: one that
    /// repeats the version ("1.0.0" twice, as Electron apps are built) belongs
    /// to a real first release.
    static func reportsPlaceholderVersion(_ app: InstalledApp) -> Bool {
        compare(versionCore(app.version), "0") == .orderedSame
            || (compare(versionCore(app.version), "1") == .orderedSame
            && app.buildVersion.trimmingCharacters(in: .whitespacesAndNewlines) == "1")
    }

    /// A bundle whose build is the catalog's own number holds that release,
    /// whatever version it shows: Sonos shows 17.2.5 and builds 90.0.82050 for
    /// "90.0-82050", 4K Video Downloader+ shows 26.3 and builds 26.3.5. Only an
    /// exact match counts, of three or more parts or of one number with five or
    /// more digits (a date or a build count), or with three or more that the
    /// bundle also shows ("Build 4215"). A build counter ("2", "183") or a short
    /// pair ("1.5") never stands in for a release by chance, and a newer catalog
    /// number is still compared with the version the bundle shows.
    static func buildMatchesCatalog(_ app: InstalledApp, catalogVersion: String) -> Bool {
        let shown = parts(of: versionCore(app.version))
        func isSpecific(_ version: String) -> Bool {
            let numbers = parts(of: version)
            guard numbers.count == 1 else { return numbers.count >= 3 }
            let digits = stripLeadingZeros(numbers[0]).count
            return numbers[0].allSatisfy(\.isNumber)
                && (digits >= 5 || (digits >= 3 && shown.contains(numbers[0])))
        }
        let build = versionCore(app.buildVersion)
        return isSpecific(build) && isSpecific(catalogVersion)
            && compare(build, catalogVersion) == .orderedSame
    }

    /// Complete the public version only when the release adds one numeric field
    /// and the bundle has evidence for that field.
    static func installedNumber(_ app: InstalledApp, against release: String,
                                allowCatalogHeuristics: Bool = true) -> String {
        let shown = versionCore(app.version)
        guard let fields = numericParts(shown) else { return app.version }
        let normalized = fields.map(stripLeadingZeros)
        func extendsShownVersion(_ parts: [String]) -> Bool {
            parts.dropLast().elementsEqual(normalized) { stripLeadingZeros($0) == $1 }
        }

        guard let releaseParts = numericParts(release, maxSplits: fields.count),
              extendsShownVersion(releaseParts) else { return app.version }
        let build = app.buildVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let buildParts = numericParts(build) else { return app.version }

        // A packed build like 26084.504.6 encodes 26.084.504 plus a counter.
        // Expand it before matching so the same numeric rules apply to manifests.
        if fields.count == 3, buildParts.count == 3 {
            let packed = stripLeadingZeros(buildParts[0])
            if packed.count == 5 {
                let expanded = [String(packed.prefix(2)), String(packed.suffix(3))] + buildParts.dropFirst()
                if extendsShownVersion(expanded) { return "\(shown).\(buildParts[2])" }
            }
        }

        // Only catalogs can infer a counter from its significant digit count.
        guard let catalogBuild = releaseParts.last, stripLeadingZeros(catalogBuild).count >= 3,
              allowCatalogHeuristics else { return app.version }
        if buildParts.count == releaseParts.count,
           extendsShownVersion(buildParts), let counter = buildParts.last,
           stripLeadingZeros(counter).count == stripLeadingZeros(catalogBuild).count {
            return build
        }
        guard buildParts.count == 1,
              stripLeadingZeros(build).count == stripLeadingZeros(catalogBuild).count else { return app.version }
        return "\(shown).\(build)"
    }

    /// Whether a catalog number goes past the bundle's only in parts the
    /// bundle never reports, so the bundle cannot say which of those releases
    /// it holds: "2026.1" stands for every "2026.1.x.y" an app numbered that
    /// way ships, "2026.5.1" for every build "2026.5.1.N" whose N has three or
    /// more digits, and "5.17" for every "5.17-N". One more short dotted part
    /// ("1.2" before "1.2.1") is the usual next release and still counts, and
    /// so does a bundle that reports a dash of its own.
    static func catalogOnlyAddsUnreportedParts(_ catalogVersion: String, installedVersion: String) -> Bool {
        let installed = versionCore(installedVersion)
        let fields = catalogVersion.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let release = String(fields[0])
        guard let installedParts = numericParts(installed),
              let catalogParts = numericParts(release) else { return false }

        // A dash revision belongs to a whole release, where trailing zeros are equivalent.
        if fields.count == 2 {
            let suffix = fields[1]
            guard catalogParts.count > 1 else { return false }
            return (1...2).contains(suffix.count) && suffix.allSatisfy { $0.isASCII && $0.isNumber }
                && compare(release, installed) == .orderedSame
        }

        // For a dotted extension, every reported component must match in place.
        let addsBuild = catalogParts.count == installedParts.count + 1
            && stripLeadingZeros(catalogParts[installedParts.count]).count >= 3
        return (catalogParts.count >= installedParts.count + 2 || addsBuild)
            && zip(installedParts, catalogParts).allSatisfy { compareDigits($0, $1) == .orderedSame }
    }

    /// A catalog number the bundle cannot be placed against: a version with
    /// no number in it ("??.??", "lazer"), a template bundle that does not
    /// match it, or a newer number that only adds parts the bundle never reports.
    static func cannotCompare(_ app: InstalledApp, with release: String) -> Bool {
        guard versionCore(app.version).contains(where: \.isNumber) else { return true }
        if reportsPlaceholderVersion(app) {
            return compare(release, versionCore(app.version)) != .orderedSame
        }
        let installed = installedNumber(app, against: release)
        return isNewer(release, than: installed)
            && catalogOnlyAddsUnreportedParts(release, installedVersion: installed)
    }

    /// "2026.1.4" as its numbers, or nil when any part is not a plain number.
    private static func numericParts(_ version: String, maxSplits: Int = .max) -> [String]? {
        let parts = version.split(separator: ".", maxSplits: maxSplits, omittingEmptySubsequences: false).map(String.init)
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } } ? parts : nil
    }

    /// Exact names take priority; a single identity also finds renamed apps
    /// and installer packages without confusing companion apps with the owner.
    /// Apps whose version cannot be compared come back on their own, so they
    /// are named instead of reported as updates or as current.
    static func onlineCatalogFindings(apps: [InstalledApp],
                                      catalog: [CatalogEntry],
                                      operatingSystemVersion: String,
                                      ignoredTokens: Set<String> = [])
        -> (items: [Item], checkedPaths: Set<String>, uncomparableApps: [InstalledApp]) {
        enum Key: Hashable { case filename(String), identity(String) }
        var index: [Key: [Int]] = [:]
        for (offset, entry) in catalog.enumerated() where !ignoredTokens.contains(entry.token) {
            for file in entry.appNames { index[.filename(file), default: []].append(offset) }
            // A multi-app quit list does not identify the owner of a renamed bundle.
            if entry.bundleIDs.count == 1 {
                index[.identity(entry.bundleIDs[0]), default: []].append(offset)
            }
        }

        var checkedPaths = Set<String>()
        var uncomparableApps: [InstalledApp] = []
        let items = apps.compactMap { app -> Item? in
            let matches: [CatalogEntry]
            if let named = index[.filename(bundleName(app.path))] {
                matches = named.map { catalog[$0] }.filter {
                    $0.bundleIDs.isEmpty || $0.bundleIDs.contains(app.bundleID)
                }
            } else {
                matches = (index[.identity(app.bundleID)] ?? []).map { catalog[$0] }
            }
            guard matches.count == 1, let entry = matches.first else { return nil }
            guard !isUncomparable(entry.version),
                  isCompatible(entry,
                               operatingSystemVersion: operatingSystemVersion) else { return nil }
            let latest = versionCore(entry.version)
            if buildMatchesCatalog(app, catalogVersion: latest) {
                checkedPaths.insert(app.path)
                return nil
            }
            let release = catalogRelease(latest, installedVersion: app.version, installedBuild: app.buildVersion)
            if cannotCompare(app, with: release) {
                uncomparableApps.append(app)
                return nil
            }
            // Current versions are covered too; absence of a row alone proves nothing.
            if !isUncomparable(app.version) { checkedPaths.insert(app.path) }
            guard isNewer(release, than: installedNumber(app, against: release)) else { return nil }
            return Item(id: "\(Source.onlineCatalog.rawValue):\(app.path)",
                        source: .onlineCatalog,
                        name: app.name,
                        installedVersion: app.version,
                        latestVersion: latest,
                        token: nil,
                        bundlePath: app.path,
                        storePage: nil,
                        bundleID: app.bundleID)
        }
        return (items, checkedPaths, uncomparableApps)
    }

    private static func isCompatible(_ entry: CatalogEntry,
                                     operatingSystemVersion: String) -> Bool {
        guard !entry.hasUnsupportedOSConstraint else { return false }
        // Every minimum applies, while exact releases are alternatives.
        for floor in entry.minimumOSVersions where compare(operatingSystemVersion, floor) == .orderedAscending {
            return false
        }
        let releases = entry.exactOSVersions
        return releases.isEmpty || releases.contains { release in
            operatingSystemVersion.hasPrefix(release + ".")
                || compare(operatingSystemVersion, release) == .orderedSame
        }
    }

    private static func bundleName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private static func uniqueNonempty(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private struct RawCatalogEntry: Decodable {
        let token: String
        let version: String
        let artifacts: [RawCatalogArtifact]
        let dependsOn: RawCatalogDependencies?

        enum CodingKeys: String, CodingKey {
            case token, version, artifacts
            case dependsOn = "depends_on"
        }
    }

    private struct RawCatalogDependencies: Decodable {
        let macOS: [String: [String]]?

        enum CodingKeys: String, CodingKey {
            case macOS = "macos"
        }
    }

    private struct RawCatalogArtifact: Decodable {
        let app: [RawCatalogApp]?
        let target: String?
        let uninstall: [RawCatalogUninstall]?

        var installedNames: [String] {
            let removed = uninstall?.flatMap(\.appNames) ?? []
            guard let app else { return removed }
            if let target, target.hasSuffix(".app") { return [bundleName(target)] + removed }
            let renamed = app.compactMap(\.target)
            let paths = renamed.isEmpty ? app.compactMap(\.source) : renamed
            return paths.map(bundleName) + removed
        }
    }

    private struct RawCatalogApp: Decodable {
        let source: String?
        let target: String?

        enum CodingKeys: String, CodingKey { case target }

        init(from decoder: Decoder) throws {
            if let value = try? decoder.singleValueContainer().decode(String.self) {
                source = value
                target = nil
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            source = nil
            target = try container.decode(String.self, forKey: .target)
        }
    }

    private struct RawCatalogUninstall: Decodable {
        let quit: [String]
        let appNames: [String]

        enum CodingKeys: String, CodingKey { case quit, delete }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            quit = Self.values(.quit, in: fields)
            appNames = Self.values(.delete, in: fields).compactMap(Self.applicationName)
        }

        private static func values(_ key: CodingKeys, in fields: KeyedDecodingContainer<CodingKeys>) -> [String] {
            if let single = try? fields.decode(String.self, forKey: key) { return [single] }
            return (try? fields.decode([String].self, forKey: key)) ?? []
        }

        // A package can identify its app solely through a literal deletion
        // path. Patterns and nested paths do not identify a specific bundle.
        private static func applicationName(_ path: String) -> String? {
            guard path.hasSuffix(".app"), !path.contains(where: { "*?[]".contains($0) }) else { return nil }
            let file = path as NSString
            switch file.deletingLastPathComponent {
            case "/Applications", "~/Applications": return file.lastPathComponent
            default: return nil
            }
        }
    }

    /// One list for the panel: apps that can be updated on the spot first,
    /// then store and online findings, each group alphabetical.
    static func merged(_ groups: [Item]...) -> [Item] {
        var seen = Set<String>()
        let all = groups.flatMap { $0 }.filter { seen.insert($0.id).inserted }
        return all.sorted { lhs, rhs in
            if lhs.source.sortOrder != rhs.source.sortOrder {
                return lhs.source.sortOrder < rhs.source.sortOrder
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Package tokens for the rows the person ticked, in list order.
    static func tokens(in items: [Item], selection: Set<String>) -> [String] {
        items.filter { selection.contains($0.id) }.compactMap(\.token)
    }

    static func hasStoreSelection(in items: [Item], selection: Set<String>) -> Bool {
        items.contains { selection.contains($0.id) && $0.source == .appStore }
    }

    /// The page a store hand-off can land on. With one store row ticked that is
    /// its product page, the same place the row's own button goes; the store
    /// shows one product at a time, so several rows have no such page and the
    /// hand-off falls back to the updates page.
    static func singleStorePage(in items: [Item], selection: Set<String>) -> String? {
        let store = items.filter { selection.contains($0.id) && $0.source == .appStore }
        guard store.count == 1 else { return nil }
        return store[0].storePage
    }

    /// Selection kept honest against a list that just changed: rows that are
    /// gone drop out, and rows that appeared arrive already ticked, which is
    /// what "update everything" expects without any extra click.
    static func reconciledSelection(previous: Set<String>,
                                    knownIDs: Set<String>,
                                    items: [Item]) -> Set<String> {
        Set(items.compactMap { item in
            guard item.isSelectable, previous.contains(item.id) || !knownIDs.contains(item.id) else { return nil }
            return item.id
        })
    }

    // MARK: - Background schedule

    enum CheckFrequency: String, CaseIterable, Identifiable {
        case off, daily, weekly

        var id: String { rawValue }

        static func sanitized(_ raw: String?) -> CheckFrequency {
            CheckFrequency(rawValue: raw ?? "") ?? .off
        }

        var interval: TimeInterval {
            switch self {
            case .off: return 0
            case .daily: return 24 * 60 * 60
            case .weekly: return 7 * 24 * 60 * 60
            }
        }
    }

    /// A check that came due while the Mac was asleep or off runs shortly
    /// after launch instead of the instant the app comes up, so starting the
    /// app never waits on the package manager.
    static let catchUpDelay: TimeInterval = 180

    /// How old a finished check can be before a surface opening again is
    /// worth a fresh scan. Short enough that coming back from the store shows
    /// the truth, long enough that flipping between panel and Settings does
    /// not run the package manager over and over.
    static let staleAfter: TimeInterval = 10 * 60

    /// Whether opening a surface should scan again. The list is a claim about
    /// the Mac right now, so it re-reads after an update was installed
    /// somewhere else (the store), after nothing has been scanned in this
    /// process, and once the last answer is simply old.
    static func shouldRecheck(hasCheckedThisSession: Bool,
                              handoffPending: Bool,
                              lastCheck: Date?,
                              now: Date) -> Bool {
        if handoffPending { return true }
        guard hasCheckedThisSession, let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= staleAfter
    }

    static func nextCheckDate(lastCheck: Date?,
                              frequency: CheckFrequency,
                              now: Date) -> Date? {
        guard frequency != .off else { return nil }
        guard let lastCheck else { return now.addingTimeInterval(catchUpDelay) }
        let due = lastCheck.addingTimeInterval(frequency.interval)
        return due <= now ? now.addingTimeInterval(catchUpDelay) : due
    }
}
