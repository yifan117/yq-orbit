// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: rebuild dependency grouping, command construction and output decoding.

import Darwin
import Foundation

enum HomebrewPackageKind: String, CaseIterable, Identifiable {
    case cask
    case formula

    var id: String { rawValue }
}

struct HomebrewPackage: Identifiable, Hashable {
    let kind: HomebrewPackageKind
    let name: String
    var displayName: String
    var desc: String?
    var installedVersion: String?
    var stableVersion: String?
    var homepage: String?
    var popularity: HomebrewPopularity?
    var update: HomebrewPackageUpdate?
    /// nil when brew does not report it (older brew, casks, search results).
    var installedOnRequest: Bool?
    /// Installed formulae this package needs, as brew names them: the runtime
    /// closure for a formula, the declared formulae for a cask.
    var requires: [String] = []

    var id: String { "\(kind.rawValue):\(name)" }
    var isInstalled: Bool { installedVersion != nil }
    var hasUpdateAvailable: Bool { update != nil }
    var versionText: String? { installedVersion ?? stableVersion }
}

enum HomebrewSearchResults {
    static func reconciled(_ results: [HomebrewPackage],
                           installed: [HomebrewPackage]) -> [HomebrewPackage] {
        let inventory = Dictionary(uniqueKeysWithValues: installed.map { ($0.id, $0) })
        return results.map { hit in
            let local = inventory[hit.id]
            var package = local ?? hit
            if local == nil {
                package.installedVersion = nil
                package.update = nil
            }
            if let rank = hit.popularity { package.popularity = rank }
            return package
        }
    }
}

struct HomebrewPackageUpdate: Hashable {
    let kind: HomebrewPackageKind
    let name: String
    let installedVersions: [String]
    let currentVersion: String
    let isPinned: Bool

    var id: String { "\(kind.rawValue):\(name)" }

    var installedText: String {
        installedVersions.joined(separator: ", ")
    }

    var versionSummary: String {
        let installed = installedText
        return installed.isEmpty ? currentVersion : "\(installed) -> \(currentVersion)"
    }
}

/// An installed cask as the catalog describes it, including which app
/// bundles it drops into the Applications folder. The app update check needs
/// that link to read the version the app itself reports.
struct HomebrewCaskRecord: Hashable {
    let token: String
    let displayName: String
    let installedVersion: String?
    let appFileNames: [String]
    let appPaths: [String]

    init(token: String,
         displayName: String,
         installedVersion: String?,
         appFileNames: [String],
         appPaths: [String] = []) {
        self.token = token
        self.displayName = displayName
        self.installedVersion = installedVersion
        self.appFileNames = appFileNames
        self.appPaths = appPaths
    }
}

enum HomebrewOwnershipError: Error {
    case unavailable
}

enum HomebrewOwnershipSupport {
    /// Resolves a package only when its catalog points at this exact app. A
    /// same-named copy elsewhere must never make an unrelated package eligible
    /// for a destructive command.
    static func packageManagingApplication(atPath rawPath: String,
                                           installed: [HomebrewCaskRecord]) -> Result<HomebrewPackage?, HomebrewOwnershipError> {
        let app = URL(fileURLWithPath: rawPath).standardizedFileURL
        var owner: HomebrewCaskRecord?
        var unresolved = false
        for record in installed {
            if record.appPaths.isEmpty {
                unresolved = unresolved || record.appFileNames.contains(app.lastPathComponent)
            } else if record.appPaths.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.path == app.path }) {
                guard owner == nil else { return .failure(.unavailable) }
                owner = record
            }
        }
        if let owner { return .success(package(from: owner)) }
        return unresolved ? .failure(.unavailable) : .success(nil)
    }

    private static func package(from record: HomebrewCaskRecord) -> HomebrewPackage {
        HomebrewPackage(kind: .cask,
                        name: record.token,
                        displayName: record.displayName,
                        desc: nil,
                        installedVersion: record.installedVersion,
                        stableVersion: nil,
                        homepage: nil)
    }
}

enum HomebrewDependencyGraph {
    static func display(_ visible: [HomebrewPackage],
                        installed: [HomebrewPackage],
                        groupDependencies: Bool) -> (rows: [HomebrewPackage],
                                                     dependencies: [String: [HomebrewPackage]],
                                                     orphans: [HomebrewPackage]) {
        if groupDependencies { return fold(visible, installed: installed) }
        return (visible, [:], [])
    }

    /// Splits installed packages into rows the person asked for and, under
    /// each, the installed dependencies it reaches. Only packages in `visible`
    /// become rows, so a filter never hides a dependency whose parent it hid.
    /// A dependency nothing visible reaches stays a row of its own. One with a
    /// pending update stays under its parents, and those parents move up with
    /// the packages that have updates. A dependency no installed package needs
    /// any more is an orphan, listed apart with its update if it has one.
    static func fold(_ visible: [HomebrewPackage],
                     installed: [HomebrewPackage]) -> (rows: [HomebrewPackage],
                                                       dependencies: [String: [HomebrewPackage]],
                                                       orphans: [HomebrewPackage]) {
        if installed.allSatisfy({ $0.installedOnRequest == nil }) { return (visible, [:], []) }

        // Exact names take precedence over the first matching tap alias.
        var aliases: [String: Int] = [:]
        for (index, package) in installed.enumerated() where package.kind == .formula {
            let short = (package.name as NSString).lastPathComponent
            if aliases[short] == nil { aliases[short] = index }
            aliases[package.name] = index
        }
        let links = installed.map { package in package.requires.compactMap { aliases[$0] } }
        let shown = Set(visible.map(\.id))
        var children: [String: [HomebrewPackage]] = [:]
        var referenced = Set<String>()
        var grouped = Set<String>()
        for (index, root) in installed.enumerated() where root.installedOnRequest != false {
            var stack = links[index]
            var visited: Set<String> = [root.id]
            var members = [HomebrewPackage]()
            let expanded = shown.contains(root.id)
            while let child = stack.popLast() {
                let dependency = installed[child]
                guard visited.insert(dependency.id).inserted else { continue }
                stack.append(contentsOf: links[child])
                referenced.insert(dependency.id)
                if expanded {
                    grouped.insert(dependency.id)
                    members.append(dependency)
                }
            }
            if !members.isEmpty {
                children[root.id] = members.sorted {
                    $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                }
            }
        }

        var priority = [HomebrewPackage]()
        var other = [HomebrewPackage]()
        var unused = [HomebrewPackage]()
        for package in visible {
            if package.installedOnRequest == false {
                if !referenced.contains(package.id) {
                    unused.append(package)
                    continue
                }
                if grouped.contains(package.id) { continue }
            }
            if package.hasUpdateAvailable || children[package.id]?.contains(where: \.hasUpdateAvailable) == true {
                priority.append(package)
            } else {
                other.append(package)
            }
        }
        return (priority + other, children, unused)
    }
}

enum HomebrewPackageOrdering {
    static func updatesFirst(_ packages: [HomebrewPackage]) -> [HomebrewPackage] {
        packages.filter(\.hasUpdateAvailable) + packages.filter { !$0.hasUpdateAvailable }
    }
}

struct HomebrewPopularity: Hashable {
    let count: Int
    let rank: Int?
    let days: Int

    var compactCount: String {
        HomebrewAnalytics.compactCount(count)
    }

    var decimalCount: String {
        HomebrewAnalytics.decimalCount(count)
    }
}

struct HomebrewCommand: Equatable {
    let executable: String
    let arguments: [String]
}

struct HomebrewOperation {
    enum Action {
        case install
        case uninstall
        case upgrade
        case upgradeAll
        case updateHomebrew

        var clearsSelectionOnSuccess: Bool {
            switch self {
            case .uninstall:
                return true
            case .install, .upgrade, .upgradeAll, .updateHomebrew:
                return false
            }
        }

        var runningSystemImage: String {
            switch self {
            case .install:
                return "arrow.down.circle.fill"
            case .uninstall:
                return "trash.circle.fill"
            case .upgrade, .upgradeAll:
                return "arrow.up.circle.fill"
            case .updateHomebrew:
                return "arrow.triangle.2.circlepath"
            }
        }
    }

    let action: Action
    let package: HomebrewPackage?
}

enum HomebrewOperationPhase: Equatable {
    case preparing
    case downloading
    case installing
    case uninstalling
    case upgrading
    case finalizing
    case refreshing
}

enum HomebrewOperationResult: Equatable {
    case running
    case succeeded
    case failed
    case cancelled
    case needsTerminal
}

/// Dismissal policy for a finished operation's status card. Issue #566: the
/// card's timer used to wipe the technical log with it after 6 – 20 seconds;
/// the log now stays until the next operation or an explicit Clear log, and
/// only success and cancel cards dismiss themselves on a timer. A failure or
/// terminal fallback card keeps its reason (and the open-in-terminal action)
/// visible until then.
enum HomebrewCompletedOperationCleanup {
    static func cardDismissalDelay(result: HomebrewOperationResult) -> TimeInterval? {
        switch result {
        case .running: return nil
        case .succeeded: return 8
        case .cancelled: return 6
        case .failed, .needsTerminal: return nil
        }
    }
}

enum HomebrewOperationOutput: Equatable {
    case status(HomebrewOperationStatus)
    case lastLog(HomebrewOperationStatus)

    // Keep the tail, where brew prints its final result. A cut must not split
    // a UTF-8 scalar, and the omission mark counts towards the same limit.
    static let byteLimit = 256 * 1024

    static func retainedText(_ text: String) -> String {
        let bytes = text.utf8
        guard bytes.count > byteLimit else { return text }
        let mark = "…\n"
        let tail = bytes.suffix(byteLimit - mark.utf8.count)
            .drop(while: { $0 & 0xc0 == 0x80 })
        return mark + String(decoding: tail, as: UTF8.self)
    }
}

struct HomebrewOperationStatus: Equatable {
    var action: HomebrewOperation.Action
    var package: HomebrewPackage?
    var phase: HomebrewOperationPhase
    var result: HomebrewOperationResult
    var progressFraction: Double?
    var startedAt: Date
    var finishedAt: Date?
    var lastActivity: String?
    var fromUninstaller = false

    var isActive: Bool {
        result == .running
    }

    var targetID: String {
        package?.id ?? "homebrew:\(action)"
    }
}

struct HomebrewPendingAction {
    let action: HomebrewOperation.Action
    let package: HomebrewPackage?

    init(action: HomebrewOperation.Action, package: HomebrewPackage? = nil) {
        self.action = action
        self.package = package
    }
}

/// A command handed to the person's own terminal, never a named app: an
/// executable file with no extension, which macOS types as a Unix executable
/// and opens with the app the person chose to run those. A `.command` file
/// would not do, because Terminal keeps that type even on a Mac where another
/// terminal runs every other script. The file deletes itself as it starts,
/// then passes the command to the login shell, which reads it in its own
/// syntax, as it did when Terminal typed it in.
enum HomebrewTerminalScript {
    static func contents(command: String, shellPath: String) -> String {
        let shell = shellPath.isEmpty ? "/bin/sh" : shellPath
        // csh and tcsh accept -l only as their sole argument. Their interactive
        // command mode still reads the shell's startup configuration.
        let name = URL(fileURLWithPath: shell).lastPathComponent
        let arguments = ["csh", "tcsh"].contains(name) ? "-i -c" : "-l -i -c"
        return """
        #!/bin/sh
        rm -f -- "$0"
        exec \(HomebrewCommandBuilder.shellQuote(shell)) \(arguments) \(HomebrewCommandBuilder.shellQuote(command))

        """
    }

    /// Readable and runnable by the person alone, in their own temporary folder.
    static func write(command: String,
                      shellPath: String = HomebrewCommandBuilder.currentShellPath,
                      directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let url = directory.appendingPathComponent("yqutilities-homebrew-\(UUID().uuidString)")
        let data = Data(contents(command: command, shellPath: shellPath).utf8)
        guard FileManager.default.createFile(atPath: url.path, contents: data,
                                             attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return url
    }
}

enum HomebrewCommandBuilder {
    static let candidatePaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    static let installerCommand = #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#
    static var currentShellPath: String {
        if let shell = getpwuid(getuid())?.pointee.pw_shell {
            return String(cString: shell)
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? ""
    }

    static func installed(brewPath: String) -> HomebrewCommand {
        HomebrewCommand(executable: brewPath, arguments: ["info", "--json=v2", "--installed"])
    }

    static func outdated(brewPath: String) -> HomebrewCommand {
        HomebrewCommand(executable: brewPath, arguments: ["outdated", "--json=v2"])
    }

    /// Casks the plain listing hides because they carry their own updater.
    /// Those are exactly the apps the update check is for, so it asks for
    /// them explicitly and then checks each app bundle before believing the
    /// answer (see `AppUpdatesSupport.packageUpdates`).
    static func outdatedCasksIncludingSelfUpdating(brewPath: String) -> HomebrewCommand {
        HomebrewCommand(executable: brewPath,
                        arguments: ["outdated", "--cask", "--greedy", "--json=v2"])
    }

    static func upgradeCasks(brewPath: String, tokens: [String]) -> HomebrewCommand? {
        let valid = tokens.filter(isValidToken)
        guard !valid.isEmpty else { return nil }
        return HomebrewCommand(executable: brewPath,
                               arguments: ["upgrade", "--cask", "--greedy"] + valid)
    }

    static func update(brewPath: String) -> HomebrewCommand {
        HomebrewCommand(executable: brewPath, arguments: ["update"])
    }

    static func search(brewPath: String, kind: HomebrewPackageKind, query: String) -> HomebrewCommand {
        let flag = kind == .formula ? "--formula" : "--cask"
        return HomebrewCommand(executable: brewPath, arguments: ["search", flag, query])
    }

    static func details(brewPath: String, package: HomebrewPackage) -> HomebrewCommand {
        let flag = package.kind == .formula ? "--formula" : "--cask"
        return HomebrewCommand(executable: brewPath, arguments: ["info", "--json=v2", flag, package.name])
    }

    private static func packageCommand(_ verb: String, path: String, package: HomebrewPackage) -> HomebrewCommand {
        let operands = package.kind == .cask ? ["--cask", package.name] : [package.name]
        return HomebrewCommand(executable: path, arguments: [verb] + operands)
    }

    static func install(brewPath: String, package: HomebrewPackage) -> HomebrewCommand {
        packageCommand("install", path: brewPath, package: package)
    }

    static func uninstall(brewPath: String, package: HomebrewPackage) -> HomebrewCommand {
        packageCommand("uninstall", path: brewPath, package: package)
    }

    static func upgrade(brewPath: String, package: HomebrewPackage) -> HomebrewCommand {
        packageCommand("upgrade", path: brewPath, package: package)
    }

    static func upgradeAll(brewPath: String) -> HomebrewCommand {
        HomebrewCommand(executable: brewPath, arguments: ["upgrade"])
    }

    static func isValidToken(_ token: String) -> Bool {
        guard !token.isEmpty,
              !token.hasPrefix("-"),
              !token.contains(".."),
              !token.contains("//") else { return false }
        return token.range(of: #"^[A-Za-z0-9][A-Za-z0-9._+@/-]*$"#,
                           options: .regularExpression) != nil
    }

    static func shellCommand(_ command: HomebrewCommand) -> String {
        ([command.executable] + command.arguments).map(shellQuote).joined(separator: " ")
    }

    /// Homebrew 6 refuses to load packages from taps the user never
    /// confirmed ("Refusing to load formula x from untrusted tap owner/repo")
    /// and only offers an interactive prompt in a terminal. The tap name is
    /// extracted here so the app can offer the trust step as one click.
    static func untrustedTapName(fromOutput output: String) -> String? {
        guard let range = output.range(of: #"from untrusted tap ([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)"#,
                                       options: .regularExpression) else { return nil }
        let name = String(output[range])
            .replacingOccurrences(of: "from untrusted tap ", with: "")
            // The refusal ends the sentence right after the name.
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return isValidToken(name) ? name : nil
    }

    static func trustTap(brewPath: String, tap: String) -> HomebrewCommand {
        HomebrewCommand(executable: brewPath, arguments: ["trust", "--tap", tap])
    }

    static func needsTerminalFallback(output: String) -> Bool {
        let message = output.lowercased()
        return ["sudo:", "a terminal is required", "password is required", "password:", "administrator privileges"]
            .contains { message.contains($0) }
    }

    static func shellQuote(_ value: String) -> String {
        if value.range(of: #"^[A-Za-z0-9._+@%/=:,-]+$"#, options: .regularExpression) != nil {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func shellEnvLine(brewPath: String,
                             shellPath: String = HomebrewCommandBuilder.currentShellPath) -> String {
        if URL(fileURLWithPath: shellPath).lastPathComponent == "fish" {
            return "eval (\(shellQuote(brewPath)) shellenv fish)"
        }
        return #"eval "$(\#(shellQuote(brewPath)) shellenv)""#
    }

    static func shellProfilePath(homeDirectory: String = NSHomeDirectory(),
                                 shellPath: String = HomebrewCommandBuilder.currentShellPath) -> String {
        switch URL(fileURLWithPath: shellPath).lastPathComponent {
        case "bash":
            return "\(homeDirectory)/.bash_profile"
        case "fish":
            return "\(homeDirectory)/.config/fish/config.fish"
        case "zsh":
            return "\(homeDirectory)/.zprofile"
        default:
            return "\(homeDirectory)/.profile"
        }
    }

    static func shellProfilePathsToCheck(homeDirectory: String = NSHomeDirectory(),
                                         shellPath: String = HomebrewCommandBuilder.currentShellPath) -> [String] {
        let primary = shellProfilePath(homeDirectory: homeDirectory, shellPath: shellPath)
        let profiles = [".config/fish/config.fish", ".zprofile", ".zshrc", ".bash_profile", ".bashrc", ".profile"]
        return [primary] + profiles.map { homeDirectory + "/" + $0 }.filter { $0 != primary }
    }

    static func shellConfigCommand(brewPath: String,
                                   homeDirectory: String = NSHomeDirectory(),
                                   shellPath: String = HomebrewCommandBuilder.currentShellPath) -> String {
        let profile = shellProfilePath(homeDirectory: homeDirectory, shellPath: shellPath)
        let profileDirectory = URL(fileURLWithPath: profile).deletingLastPathComponent().path
        let line = shellEnvLine(brewPath: brewPath, shellPath: shellPath)
        let setup = [
            "PROFILE=\(shellQuote(profile))",
            "LINE=\(shellQuote(line))",
            "/bin/mkdir -p \(shellQuote(profileDirectory))",
            #"/usr/bin/touch "$PROFILE""#,
            #"if /usr/bin/grep -qxF "$LINE" "$PROFILE" 2>/dev/null; then echo "Homebrew shell setup already exists in $PROFILE"; else { echo; echo "$LINE"; } >> "$PROFILE"; echo "Added Homebrew shell setup to $PROFILE"; fi"#,
        ].joined(separator: "; ")
        return [
            "/bin/sh -c \(shellQuote(setup))",
            line,
            "brew --version",
        ].joined(separator: "; ")
    }
}

enum HomebrewAnalytics {
    static let defaultDays = 30

    static func url(kind: HomebrewPackageKind, days: Int = defaultDays) -> URL {
        let category = kind == .formula ? "install-on-request/homebrew-core" : "cask-install/homebrew-cask"
        return URL(string: "https://formulae.brew.sh/api/analytics/\(category)/\(days)d.json")!
    }

    static func parse(_ data: Data,
                      kind: HomebrewPackageKind,
                      days: Int = defaultDays) throws -> [String: HomebrewPopularity] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        let totals = counts(from: object, kind: kind)
        let ordered = totals.sorted { a, b in
            if a.value == b.value { return a.key.localizedCaseInsensitiveCompare(b.key) == .orderedAscending }
            return a.value > b.value
        }
        var table = [String: HomebrewPopularity]()
        for (token, downloads) in ordered {
            table[token] = HomebrewPopularity(count: downloads, rank: table.count + 1, days: days)
        }
        return table
    }

    static func enrichAndSort(_ packages: [HomebrewPackage],
                              popularity: [String: HomebrewPopularity]) -> [HomebrewPackage] {
        var ranked = packages
        for index in ranked.indices {
            ranked[index].popularity = popularity[ranked[index].name]
        }
        ranked.sort { left, right in
            let a = left.popularity?.count
            let b = right.popularity?.count
            if a == b {
                return left.displayName.localizedCaseInsensitiveCompare(right.displayName) == .orderedAscending
            }
            guard let a else { return false }
            guard let b else { return true }
            return a > b
        }
        return ranked
    }

    static func compactCount(_ count: Int) -> String {
        guard count >= 1_000 else { return String(max(0, count)) }
        let millions = count >= 1_000_000
        let amount = Double(count) / (millions ? 1_000_000 : 1_000)
        let number = amount < 10 ? String(format: "%.1f", locale: MetricFormat.locale, amount) : String(Int(amount.rounded()))
        return number + (millions ? "M" : "K")
    }

    static func decimalCount(_ count: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: max(count, 0)), number: .decimal)
    }

    private static func counts(from root: [String: Any],
                               kind: HomebrewPackageKind) -> [String: Int] {
        let key = kind.rawValue
        var totals = [String: Int]()
        if let groups = root["formulae"] as? [String: [[String: Any]]] {
            for (token, rows) in groups where HomebrewCommandBuilder.isValidToken(token) {
                let exact = rows.first { $0[key] as? String == token }
                let total = intCount(exact?["count"]) ?? rows.compactMap { intCount($0["count"]) }.reduce(0, +)
                if total > 0 { totals[token] = total }
            }
        } else if let rows = root["items"] as? [[String: Any]] {
            for row in rows {
                guard let token = row[key] as? String, HomebrewCommandBuilder.isValidToken(token),
                      let count = intCount(row["count"]) else { continue }
                totals[token, default: 0] += count
            }
        }
        return totals
    }

    private static func intCount(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        guard let string = value as? String else { return nil }
        let digits = string.filter(\.isNumber)
        return digits.isEmpty ? nil : Int(digits)
    }
}

enum HomebrewProgressParser {
    private static let percentageRegex = try? NSRegularExpression(pattern: #"([0-9]{1,3}(?:\.[0-9]+)?)%"#)
    private static let ansiRegex = try? NSRegularExpression(pattern: #"\u001B\[[0-9;?]*[ -/]*[@-~]"#)

    static func progressFraction(in output: String) -> Double? {
        let range = NSRange(location: 0, length: output.utf16.count)
        guard let matches = percentageRegex?.matches(in: output, range: range) else { return nil }
        for match in matches.reversed() {
            if let digits = Range(match.range(at: 1), in: output), let percent = Double(output[digits]) {
                return min(1, percent / 100)
            }
        }
        return nil
    }

    static func phase(in output: String,
                      action: HomebrewOperation.Action) -> HomebrewOperationPhase? {
        let message = stripANSI(output).lowercased()
        func mentions(_ terms: String...) -> Bool { terms.contains { message.contains($0) } }
        if mentions("downloading", "fetching", "downloaded") { return .downloading }
        if mentions("uninstalling", "zap", "purging") { return .uninstalling }
        if mentions("upgrading", "upgraded") { return .upgrading }
        if action == .updateHomebrew && mentions("updating", "updated", "already up-to-date", "already up to date") {
            return .refreshing
        }
        if mentions("installing", "pouring", "moving app", "linking") {
            switch action {
            case .install: return .installing
            case .uninstall: return .uninstalling
            case .upgrade, .upgradeAll: return .upgrading
            case .updateHomebrew: return .refreshing
            }
        }
        return mentions("cleanup", "cleaning", "caveats", "summary", "installed!", "uninstalled") ? .finalizing : nil
    }

    static func activity(in output: String) -> String? {
        lines(in: output).last
    }

    static func visibleError(from output: String) -> String {
        lines(in: output).suffix(3).joined(separator: "\n")
    }

    private static func lines(in output: String) -> [String] {
        stripANSI(output).split(whereSeparator: \.isNewline).compactMap { raw in
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["==>", "->"] {
                while line.hasPrefix(prefix) {
                    line = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if line.hasPrefix("$ ") || isMostlyProgressSymbols(line) { return nil }
            return line
        }
    }

    private static func stripANSI(_ value: String) -> String {
        guard let regex = ansiRegex else {
            return value
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.stringByReplacingMatches(in: value, range: range, withTemplate: "")
    }

    private static func isMostlyProgressSymbols(_ value: String) -> Bool {
        let symbols = CharacterSet(charactersIn: "#=-> .:%0123456789")
        var total = 0
        var matched = 0
        for scalar in value.unicodeScalars where !scalar.properties.isWhitespace {
            total += 1
            if symbols.contains(scalar) { matched += 1 }
        }
        return total == 0 || Double(matched) / Double(total) > 0.85
    }
}

enum HomebrewParser {
    private static func decodeOutput<T>(_ output: String, accepts: (Data) -> Bool,
                                        decode: (Data) throws -> T) throws -> T {
        do {
            return try decode(Data(output.utf8))
        } catch {
            for candidate in balancedJSONObjects(in: output) where accepts(candidate) {
                if let decoded = try? decode(candidate) { return decoded }
            }
            throw error
        }
    }

    static func parseInfoJSON(_ data: Data) throws -> [HomebrewPackage] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        func section(_ key: String, parse: ([String: Any]) -> HomebrewPackage?) -> [HomebrewPackage] {
            let values = object[key] as? [[String: Any]] ?? []
            return values.compactMap(parse).sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        }
        return section("casks", parse: parseCask) + section("formulae", parse: parseFormula)
    }

    static func parseInfoCommandOutput(_ output: String) throws -> [HomebrewPackage] {
        try decodeOutput(output, accepts: isInfoJSONObject, decode: parseInfoJSON)
    }

    static func parseSearchOutput(_ output: String,
                                  kind: HomebrewPackageKind,
                                  installed: [HomebrewPackage]) -> [HomebrewPackage] {
        let local = Dictionary(uniqueKeysWithValues: installed.map { ($0.id, $0) })
        var tokens = Set<String>()
        var matches = [HomebrewPackage]()
        for line in output.split(whereSeparator: \.isNewline) {
            let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard HomebrewCommandBuilder.isValidToken(name), tokens.insert(name).inserted else { continue }
            matches.append(local["\(kind.rawValue):\(name)"] ?? HomebrewPackage(kind: kind, name: name, displayName: name))
        }
        return matches
    }

    /// Installed casks with the app bundles they install, so a package token
    /// can be traced back to the app on disk.
    static func parseInstalledCaskRecords(_ output: String) throws -> [HomebrewCaskRecord] {
        func caskRows(_ data: Data) -> [[String: Any]]? {
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return object?["casks"] as? [[String: Any]]
        }
        guard let rows = caskRows(Data(output.utf8)) ?? balancedJSONObjects(in: output).lazy.compactMap(caskRows).first else {
            throw HomebrewOwnershipError.unavailable
        }
        return try rows.map { row in
            guard let record = parseCaskRecord(row) else { throw HomebrewOwnershipError.unavailable }
            return record
        }
    }

    private static func parseCaskRecord(_ item: [String: Any]) -> HomebrewCaskRecord? {
        guard let token = item["token"] as? String, HomebrewCommandBuilder.isValidToken(token),
              let version = item["installed"] as? String, !version.isEmpty,
              let artifacts = item["artifacts"] as? [[String: Any]] else { return nil }
        let title = (item["name"] as? [String])?.first { !$0.isEmpty }
        var names = [String]()
        var paths = [String]()
        var knownNames = Set<String>()
        var knownPaths = Set<String>()
        for entry in artifacts {
            guard let values = entry["app"] as? [Any] else { continue }
            let sources = values.compactMap { $0 as? String }
            let targets = [entry["target"] as? String].compactMap { $0 } + values.compactMap {
                ($0 as? [String: Any])?["target"] as? String
            }
            // A renamed app has a single display filename but either absolute path can prove ownership.
            for source in targets.isEmpty ? sources : targets {
                let name = URL(fileURLWithPath: source).lastPathComponent
                if name.hasSuffix(".app") && knownNames.insert(name).inserted { names.append(name) }
            }
            for absolute in (targets + sources) where absolute.first == "/" {
                let path = URL(fileURLWithPath: absolute).standardizedFileURL.path
                if path.hasSuffix(".app") && knownPaths.insert(path).inserted { paths.append(path) }
            }
        }
        return HomebrewCaskRecord(token: token, displayName: title ?? token, installedVersion: version,
                                  appFileNames: names, appPaths: paths)
    }

    static func parseOutdatedJSON(_ data: Data) throws -> [String: HomebrewPackageUpdate] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        let updates = HomebrewPackageKind.allCases.flatMap { kind -> [HomebrewPackageUpdate] in
            let section = kind == .formula ? "formulae" : "casks"
            let rows = object[section] as? [[String: Any]] ?? []
            return rows.compactMap { parseOutdatedItem($0, kind: kind) }
        }
        return Dictionary(uniqueKeysWithValues: updates.map { ($0.id, $0) })
    }

    static func parseOutdatedCommandOutput(_ output: String) throws -> [String: HomebrewPackageUpdate] {
        try decodeOutput(output, accepts: isOutdatedJSONObject, decode: parseOutdatedJSON)
    }

    private static func parseFormula(_ item: [String: Any]) -> HomebrewPackage? {
        guard let short = item["name"] as? String, HomebrewCommandBuilder.isValidToken(short) else { return nil }
        let title = item["full_name"] as? String ?? short
        var package = HomebrewPackage(kind: .formula,
                                      name: HomebrewCommandBuilder.isValidToken(title) ? title : short,
                                      displayName: title, desc: item["desc"] as? String,
                                      stableVersion: (item["versions"] as? [String: Any])?["stable"] as? String,
                                      homepage: item["homepage"] as? String)
        var versions = [String]()
        for receipt in item["installed"] as? [[String: Any]] ?? [] {
            if let version = receipt["version"] as? String { versions.append(version) }
            if let flag = receipt["installed_on_request"] as? Bool {
                package.installedOnRequest = flag || package.installedOnRequest == true
            }
            if let runtime = receipt["runtime_dependencies"] as? [[String: Any]] {
                package.requires.append(contentsOf: runtime.compactMap { $0["full_name"] as? String })
            }
        }
        if !versions.isEmpty { package.installedVersion = versions.joined(separator: ", ") }
        return package
    }

    private static func parseCask(_ item: [String: Any]) -> HomebrewPackage? {
        guard let token = item["token"] as? String, HomebrewCommandBuilder.isValidToken(token) else { return nil }
        let title = (item["name"] as? [String])?.first ?? ""
        var cask = HomebrewPackage(kind: .cask, name: token, displayName: title.isEmpty ? token : title,
                                   desc: item["desc"] as? String, stableVersion: item["version"] as? String,
                                   homepage: item["homepage"] as? String)
        if let version = item["installed"] as? String, !version.isEmpty { cask.installedVersion = version }
        if let dependencies = item["depends_on"] as? [String: Any] {
            cask.requires = dependencies["formula"] as? [String] ?? []
        }
        return cask
    }

    private static func parseOutdatedItem(_ item: [String: Any],
                                          kind: HomebrewPackageKind) -> HomebrewPackageUpdate? {
        guard let name = (item["name"] as? String) ?? (item["token"] as? String),
              HomebrewCommandBuilder.isValidToken(name),
              let currentVersion = item["current_version"] as? String,
              !currentVersion.isEmpty else { return nil }
        let installedVersions = (item["installed_versions"] as? [String]) ?? []
        return HomebrewPackageUpdate(kind: kind,
                                     name: name,
                                     installedVersions: installedVersions,
                                     currentVersion: currentVersion,
                                     isPinned: item["pinned"] as? Bool ?? false)
    }

    private static func isInfoJSONObject(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return root["formulae"] != nil || root["casks"] != nil
    }

    private static func isOutdatedJSONObject(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        let formulae = root["formulae"] as? [[String: Any]]
        let casks = root["casks"] as? [[String: Any]]
        guard formulae != nil || casks != nil else { return false }
        let items = (formulae ?? []) + (casks ?? [])
        return items.isEmpty || items.contains { item in
            item["current_version"] != nil || item["installed_versions"] != nil
        }
    }

    private static func balancedJSONObjects(in output: String) -> [Data] {
        enum State { case outside, object, string, escaped }
        var state = State.outside
        var start = output.startIndex
        var nesting = 0
        var result = [Data]()
        for index in output.indices {
            let char = output[index]
            switch state {
            case .outside:
                guard char == "{" else { continue }
                state = .object
                start = index
                nesting = 1
            case .escaped:
                state = .string
            case .string:
                if char == "\\" { state = .escaped }
                if char == "\"" { state = .object }
            case .object:
                switch char {
                case "\"": state = .string
                case "{": nesting += 1
                case "}":
                    nesting -= 1
                    if nesting == 0 {
                        result.append(Data(output[start...index].utf8))
                        state = .outside
                    }
                default: break
                }
            }
        }
        return result
    }
}
