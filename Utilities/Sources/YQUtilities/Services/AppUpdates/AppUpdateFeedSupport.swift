// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate feed discovery, parsing and compatible release selection.
// Modified by YQ Software Solutions on 2026-12-20: Separate manifest checks from XML feed decoding.

import Foundation

/// Reads update metadata only. Installation stays with the app that owns
/// the feed, including its signature, license and rollout checks.
enum AppUpdateFeedSupport {
    enum Format: Hashable { case appcast, manifest }
    enum LoadResult {
        case data(Data), absent, failed
    }
    struct Feed: Hashable {
        let url: URL
        let format: Format
    }
    struct Findings {
        var items: [AppUpdatesSupport.Item] = []
        var checkedPaths = Set<String>()
        var uncheckedPaths = Set<String>()
        var catalogFallbackPaths = Set<String>()
        var complete = true
    }
    struct Release {
        var version = ""
        var displayVersion = ""
        var minimumOS = ""
        var maximumOS = ""
        var minimumInstalledVersion = ""
        var channel = ""
        var hardware = ""
        var platform = ""
        var hasDownload = false
    }

    static let byteLimit = 2 * 1_024 * 1_024

    /// A missing feed can defer to the catalog only if it can check that app.
    /// Other refusals and errors still leave the check incomplete.
    static func feedIsAbsent(statusCode: Int?) -> Bool {
        statusCode == 404 || statusCode == 410
    }

    static func publicURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.fragment == nil,
              let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host.contains(where: \.isLetter) else { return nil }
        for label in host.split(separator: ".") where !validComponent(label, punctuation: "-") {
            return nil
        }
        return url
    }

    private static func validComponent(_ value: Substring, punctuation: String) -> Bool {
        !value.isEmpty && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || punctuation.contains($0))
        }
    }

    static func feed(info: [String: Any], configuration: String?) -> Feed? {
        if let url = (info["SUFeedURL"] as? String).flatMap(publicURL) {
            return Feed(url: url, format: .appcast)
        }
        guard let configuration, configuration.utf8.count <= 65_536,
              let fields = scalars(configuration), fields["channel", default: "latest"] == "latest",
              fields["private"] != "true", fields["token"] == nil, fields["requestHeaders"] == nil,
              let url = manifestURL(fields) else { return nil }
        return Feed(url: url, format: .manifest)
    }

    private static func manifestURL(_ fields: [String: String]) -> URL? {
        let file = "latest-mac.yml"
        switch fields["provider"] {
        case "github":
            guard fields["host", default: "github.com"] == "github.com",
                  let owner = fields["owner"], let repo = fields["repo"] else { return nil }
            for part in [owner, repo] {
                guard part != ".", part != "..", validComponent(part[...], punctuation: "-_.") else { return nil }
            }
            return publicURL("https://github.com/\(owner)/\(repo)/releases/latest/download/\(file)")
        case "generic":
            guard let base = fields["url"].flatMap(publicURL), base.query == nil else { return nil }
            return base.appendingPathComponent(file)
        default: return nil
        }
    }

    /// Only the flat scalar fields this metadata format defines are read.
    /// Nested configuration, tags and aliases never become request options.
    static func scalars(_ text: String) -> [String: String]? {
        var result = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let first = line.first, first != "#", !first.isWhitespace else { continue }
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let key = String(pair[0])
            guard result[key] == nil else { return nil }
            let raw = pair[1].trimmingCharacters(in: .whitespaces)
            switch raw.first {
            case "\"":
                guard let string = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) else { return nil }
                result[key] = string
            case "'":
                guard raw.count > 1, raw.last == "'" else { return nil }
                result[key] = raw.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
            case let marker? where "&*!{|>[".contains(marker):
                continue
            default:
                let end = raw.range(of: " #")?.lowerBound ?? raw.endIndex
                result[key] = String(raw[..<end])
            }
        }
        return result
    }

    static func releases(data: Data, format: Format) -> [Release]? {
        guard data.count <= byteLimit else { return nil }
        if format == .manifest {
            guard let source = String(data: data, encoding: .utf8), let fields = scalars(source),
                  let version = fields["version"], fields.keys.contains(where: { $0 == "files" || $0 == "path" })
            else { return nil }
            let minimum = fields["minimumSystemVersion"] ?? ""
            return [.init(version: version, displayVersion: version, minimumOS: minimum, hasDownload: true)]
        }
        let reader = AppcastReader()
        let document = XMLParser(data: data)
        document.delegate = reader
        document.shouldResolveExternalEntities = false
        document.shouldProcessNamespaces = true
        guard document.parse() && reader.isFeed else { return nil }
        return reader.releases.isEmpty ? nil : reader.releases
    }

    static func update(app: AppUpdatesSupport.InstalledApp, releases: [Release],
                       format: Format, operatingSystemVersion: String,
                       kernelVersion: String, architecture: String) -> AppUpdatesSupport.Item? {
        guard let installed = comparableInstalledVersion(app, format: format) else { return nil }
        let system = format == .manifest ? kernelVersion : operatingSystemVersion
        var choice: Release?
        for candidate in releases {
            guard candidate.supports(system: system, installed: installed, architecture: architecture),
                  stableVersion(candidate.version), stableVersion(candidate.label) else { continue }
            let local = format == .appcast ? installed : AppUpdatesSupport.installedNumber(
                app, against: candidate.version, allowCatalogHeuristics: false)
            guard AppUpdatesSupport.isNewer(candidate.version, than: local) else { continue }
            if let choice, AppUpdatesSupport.compare(choice.version, candidate.version) != .orderedAscending {
                continue
            }
            choice = candidate
        }
        guard let latest = choice else { return nil }
        let display = latest.label
        let sameDisplay = AppUpdatesSupport.compare(display, app.version) == .orderedSame
        return AppUpdatesSupport.Item(
            id: "\(AppUpdatesSupport.Source.onlineCatalog.rawValue):\(app.path)",
            source: .onlineCatalog, name: app.name,
            installedVersion: sameDisplay ? "\(app.version) (\(installed))" : app.version,
            latestVersion: sameDisplay ? "\(display) (\(latest.version))" : display,
            token: nil, bundlePath: app.path, storePage: nil, bundleID: app.bundleID)
    }

    static func findings(loadResult: LoadResult, format: Format,
                         apps: [AppUpdatesSupport.InstalledApp],
                         operatingSystemVersion: String, kernelVersion: String,
                         architecture: String) -> Findings {
        if case .absent = loadResult {
            return Findings(catalogFallbackPaths: Set(apps.map(\.path)))
        }
        guard case let .data(data) = loadResult, let parsed = releases(data: data, format: format) else {
            return Findings(uncheckedPaths: Set(apps.map(\.path)), complete: false)
        }
        var report = Findings()
        for app in apps {
            if comparableInstalledVersion(app, format: format) == nil {
                report.uncheckedPaths.insert(app.path)
            } else {
                report.checkedPaths.insert(app.path)
                if let row = update(app: app, releases: parsed, format: format,
                                    operatingSystemVersion: operatingSystemVersion,
                                    kernelVersion: kernelVersion, architecture: architecture) {
                    report.items.append(row)
                }
            }
        }
        report.complete = report.uncheckedPaths.isEmpty
        return report
    }

    static func comparableInstalledVersion(_ app: AppUpdatesSupport.InstalledApp, format: Format) -> String? {
        let version = format == .appcast && !app.buildVersion.isEmpty ? app.buildVersion : app.version
        return stableVersion(version) ? version : nil
    }

    private static func stableVersion(_ value: String) -> Bool {
        !value.isEmpty && value.first?.isNumber == true
            && value.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") }
    }
}

private extension AppUpdateFeedSupport.Release {
    var label: String { displayVersion.isEmpty ? version : displayVersion }

    func supports(system: String, installed: String, architecture: String) -> Bool {
        guard hasDownload, channel.isEmpty, platform.isEmpty || platform == "macos",
              hardware.isEmpty || hardware == architecture else { return false }
        if !minimumOS.isEmpty && AppUpdatesSupport.compare(system, minimumOS) == .orderedAscending { return false }
        if !maximumOS.isEmpty && AppUpdatesSupport.compare(system, maximumOS) == .orderedDescending { return false }
        return minimumInstalledVersion.isEmpty ||
            AppUpdatesSupport.compare(installed, minimumInstalledVersion) != .orderedAscending
    }

    mutating func readEnclosure(_ attributes: [String: String]) {
        func metadata(_ field: String) -> String? {
            if let exact = attributes["sparkle:\(field)"] { return exact }
            return attributes.first { $0.key.hasSuffix(":\(field)") }?.value
        }
        let os = metadata("os")
        platform = os ?? ""
        guard metadata("deltaFrom") == nil, os == nil || os == "macos",
              attributes["url"].flatMap(AppUpdateFeedSupport.publicURL) != nil else { return }
        hasDownload = true
        if version.isEmpty { version = metadata("version") ?? "" }
        if displayVersion.isEmpty { displayVersion = metadata("shortVersionString") ?? "" }
    }
}

private final class AppcastReader: NSObject, XMLParserDelegate {
    private typealias Release = AppUpdateFeedSupport.Release
    private static let fields: [String: WritableKeyPath<Release, String>] = [
        "version": \.version, "shortVersionString": \.displayVersion,
        "minimumSystemVersion": \.minimumOS, "maximumSystemVersion": \.maximumOS,
        "minimumUpdateVersion": \.minimumInstalledVersion, "channel": \.channel,
        "hardwareRequirements": \.hardware
    ]
    private static let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    private(set) var releases: [AppUpdateFeedSupport.Release] = []
    private(set) var isFeed = false
    private var item: Release?
    private var path = [String]()
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard path.count < 32, releases.count < 4_096 else { return parser.abortParsing() }
        path.append(element)
        text = ""
        switch path {
        case ["rss", "channel"]: isFeed = true
        case ["rss", "channel", "item"]: item = Release()
        case ["rss", "channel", "item", "enclosure"]: item?.readEnclosure(attributes)
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard path.count == 4, let key = path.last, key == "link" || Self.fields[key] != nil else { return }
        guard string.utf8.count <= 65_536 - text.utf8.count else { return parser.abortParsing() }
        text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let value = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: value) }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        defer {
            path.removeLast()
            text = ""
        }
        guard item != nil else { return }
        if path.count == 3, let finished = item {
            item = nil
            if !finished.version.isEmpty { releases.append(finished) }
            return
        }
        guard path.count == 4 else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if namespaceURI == Self.sparkle {
            if let field = Self.fields[element] { item?[keyPath: field] = value }
        } else if element == "link", AppUpdateFeedSupport.publicURL(value) != nil {
            item?.hasDownload = true
        }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        parser.abortParsing()
    }
}
