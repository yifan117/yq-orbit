// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share bounded command execution and reconcile package results on the main queue.

import AppKit
import Combine
import Darwin
import Foundation

final class HomebrewManager: ObservableObject {
    static let shared = HomebrewManager()

    @Published private(set) var brewPath: String?
    @Published private(set) var installed: [HomebrewPackage] = []
    @Published private(set) var searchResults: [HomebrewPackage] = []
    @Published private(set) var selectedPackage: HomebrewPackage?
    @Published private(set) var isLoadingInstalled = false
    @Published private(set) var isLoadingOutdated = false
    @Published private(set) var isSearching = false
    @Published private(set) var isLoadingPopularity = false
    @Published private(set) var isLoadingDetails = false
    @Published private(set) var operation: HomebrewOperation?
    @Published private(set) var operationStatus: HomebrewOperationStatus?
    @Published private(set) var log = ""
    @Published private(set) var errorMessage: String?
    @Published private(set) var terminalFallbackCommand: String?
    /// A third-party tap Homebrew refused to load until the user trusts it,
    /// with the interrupted work retried right after the one-click trust.
    @Published private(set) var untrustedTap: String?
    @Published private(set) var isTrustingTap = false
    private var untrustedTapRetry: (() -> Void)?
    @Published private(set) var didOpenInstaller = false
    @Published private(set) var isShellConfigured = true
    @Published private(set) var shellConfigProfilePath: String?
    @Published private(set) var didOpenShellConfig = false
    @Published private(set) var outdatedPackagesByID: [String: HomebrewPackageUpdate] = [:]

    private let workQueue = DispatchQueue(label: "com.yqsoftware.utilities.homebrew", qos: .userInitiated)
    private var searchGeneration = 0
    private var detailsGeneration = 0
    private var outdatedGeneration = 0
    private var currentSearchKind: HomebrewPackageKind?
    private var popularityCache: [HomebrewPackageKind: PopularityCacheEntry] = [:]
    private var popularityLoads: Set<HomebrewPackageKind> = []
    private var activeProcess: Process?
    private var cancelRequested = false
    private var ownershipLoads: [String: [(Result<HomebrewPackage?, HomebrewOwnershipError>) -> Void]] = [:]
    private var completedOperationCleanup: DispatchWorkItem?
    private var dismissedStatus: HomebrewOperationStatus?
    private let detectBrewPath: () -> String?
    private let processForCommand: (HomebrewCommand) -> Process
    private let scheduleCleanup: (TimeInterval, DispatchWorkItem) -> Void
    private lazy var analyticsSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        return URLSession(configuration: configuration)
    }()

    var isBusy: Bool {
        isLoadingInstalled || isSearching || isLoadingDetails || operation != nil
    }

    var outdatedCount: Int {
        outdatedPackagesByID.count
    }

    var operationOutput: HomebrewOperationOutput? {
        if let operationStatus { return .status(operationStatus) }
        guard let dismissedStatus, !log.isEmpty else { return nil }
        return .lastLog(dismissedStatus)
    }

    // The checklist already shows a matching status card. Its last run must
    // also be reachable from the completion screen or after changing targets.
    func uninstallerLastLog(showingPackageID: String?) -> HomebrewOperationStatus? {
        guard let status = operationStatus ?? dismissedStatus,
              status.fromUninstaller, !status.isActive,
              operationStatus == nil || status.package?.id != showingPackageID,
              !log.isEmpty || status.result == .failed || status.result == .needsTerminal else { return nil }
        return status
    }

    private convenience init() {
        self.init(detectBrewPath: {
            HomebrewCommandBuilder.candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
        }, processForCommand: HomebrewManager.makeProcess, scheduleCleanup: { delay, item in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        })
    }

    init(detectBrewPath: @escaping () -> String?,
         processForCommand: @escaping (HomebrewCommand) -> Process,
         scheduleCleanup: @escaping (TimeInterval, DispatchWorkItem) -> Void) {
        self.detectBrewPath = detectBrewPath
        self.processForCommand = processForCommand
        self.scheduleCleanup = scheduleCleanup
        brewPath = detectBrewPath()
    }

    /// - Parameter clearingError: pass `false` when refreshing straight after a
    ///   failed operation, so the reason that operation gave is still on screen
    ///   while the fresh state loads.
    func refreshInstalled(clearingError: Bool = true) {
        guard let brewPath = detectBrewPath() else {
            self.brewPath = nil
            installed = []
            searchResults = []
            selectedPackage = nil
            discardUpdates()
            if clearingError { errorMessage = nil }
            isShellConfigured = true
            shellConfigProfilePath = nil
            didOpenShellConfig = false
            return
        }
        self.brewPath = brewPath
        updateShellConfigStatus(brewPath: brewPath)
        isLoadingInstalled = true
        if clearingError { errorMessage = nil }
        clearUntrustedTap()
        read(HomebrewCommandBuilder.installed(brewPath: brewPath)) { manager, status, output in
            manager.isLoadingInstalled = false
            let packages = manager.decodeInfo(status, output: output) { $0.refreshInstalled() }
            guard let packages else {
                manager.discardUpdates()
                return
            }
            manager.installed = packages.map(manager.packageEnriched)
            manager.searchResults = HomebrewSearchResults.reconciled(manager.searchResults, installed: manager.installed)
            manager.didOpenInstaller = false
            if let previous = manager.selectedPackage {
                let current = manager.installed.first { $0.id == previous.id }
                manager.selectedPackage = manager.packageEnriched(current ?? previous)
            }
            manager.refreshOutdated(brewPath: brewPath)
        }
    }

    private func discardUpdates() {
        outdatedGeneration += 1
        outdatedPackagesByID = [:]
        isLoadingOutdated = false
    }

    private func read(_ command: HomebrewCommand,
                      apply: @escaping (HomebrewManager, Int32, String) -> Void) {
        run(command) { [weak self] status, output in
            DispatchQueue.main.async {
                if let self { apply(self, status, output) }
            }
        }
    }

    private func decodeInfo(_ status: Int32, output: String,
                            retry: @escaping (HomebrewManager) -> Void) -> [HomebrewPackage]? {
        if status == 0 {
            do { return try HomebrewParser.parseInfoCommandOutput(output) }
            catch { errorMessage = error.localizedDescription }
        } else if let tap = HomebrewCommandBuilder.untrustedTapName(fromOutput: output) {
            presentUntrustedTap(tap) { [weak self] in
                if let self { retry(self) }
            }
        } else {
            errorMessage = output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    func search(query: String, kind: HomebrewPackageKind) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            return
        }
        guard let brewPath = brewPath ?? detectBrewPath() else {
            self.brewPath = nil
            searchResults = []
            return
        }
        self.brewPath = brewPath
        searchGeneration += 1
        let generation = searchGeneration
        currentSearchKind = kind
        isSearching = true
        errorMessage = nil
        let command = HomebrewCommandBuilder.search(brewPath: brewPath, kind: kind, query: trimmed)
        read(command) { manager, status, output in
            guard manager.searchGeneration == generation else { return }
            manager.isSearching = false
            guard status == 0 else {
                manager.searchResults = []
                if !output.localizedCaseInsensitiveContains("No formulae or casks found") {
                    manager.errorMessage = output.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return
            }
            let matches = HomebrewParser.parseSearchOutput(output, kind: kind, installed: manager.installed)
            manager.searchResults = manager.packagesEnriched(matches, kind: kind)
            if !matches.isEmpty { manager.loadPopularityIfNeeded(kind: kind) }
        }
    }

    func select(_ package: HomebrewPackage) {
        selectedPackage = package
        guard let brewPath = brewPath ?? detectBrewPath() else { return }
        detailsGeneration += 1
        let generation = detailsGeneration
        isLoadingDetails = true
        errorMessage = nil
        let command = HomebrewCommandBuilder.details(brewPath: brewPath, package: package)
        read(command) { manager, status, output in
            guard generation == manager.detailsGeneration else { return }
            manager.isLoadingDetails = false
            let details = manager.decodeInfo(status, output: output) { $0.select(package) }
            if let first = details?.first { manager.selectedPackage = manager.packageEnriched(first) }
        }
    }

    func clearSelection() {
        detailsGeneration += 1
        selectedPackage = nil
        isLoadingDetails = false
    }

    func install(_ package: HomebrewPackage) {
        perform(.install, package: package)
    }

    func uninstall(_ package: HomebrewPackage, fromUninstaller: Bool = false) {
        perform(.uninstall, package: package, fromUninstaller: fromUninstaller)
    }

    /// Removal needs a fresh inventory: an app may have just been installed
    /// outside YQUtilities. Concurrent requests for the same path share one read.
    /// A failed read must never be mistaken for an unmanaged app.
    func packageManagingApplication(at url: URL,
                                    completion: @escaping (Result<HomebrewPackage?, HomebrewOwnershipError>) -> Void) {
        let path = url.standardizedFileURL.path
        ownershipLoads[path, default: []].append(completion)
        guard ownershipLoads[path]?.count == 1 else { return }
        guard let executable = brewPath ?? detectBrewPath() else {
            finishOwnershipLoad(path: path, result: .success(nil))
            return
        }
        brewPath = executable
        let query = HomebrewCommandBuilder.installed(brewPath: executable)
        run(query) { [weak self] code, output in
            DispatchQueue.main.async {
                guard let self else { return }
                let result: Result<HomebrewPackage?, HomebrewOwnershipError>
                if code == 0, let inventory = try? HomebrewParser.parseInstalledCaskRecords(output) {
                    result = HomebrewOwnershipSupport.packageManagingApplication(atPath: path, installed: inventory)
                } else {
                    result = .failure(.unavailable)
                }
                self.finishOwnershipLoad(path: path, result: result)
            }
        }
    }

    func upgrade(_ package: HomebrewPackage) {
        perform(.upgrade, package: package)
    }

    func upgradeAll() {
        perform(.upgradeAll, package: nil)
    }

    /// Upgrades exactly the casks asked for, through the same single
    /// operation lane as every other Homebrew action, so the app never runs
    /// two package commands at once. Used by the app update list, where the
    /// person picks which apps to update.
    func upgradeCasks(_ tokens: [String]) {
        guard operation == nil,
              let brewPath = brewPath ?? detectBrewPath(),
              let command = HomebrewCommandBuilder.upgradeCasks(brewPath: brewPath, tokens: tokens) else {
            return
        }
        perform(.upgradeAll, package: nil, command: command)
    }

    func updateHomebrew() {
        perform(.updateHomebrew, package: nil)
    }

    func cancelOperation() {
        guard operation != nil else { return }
        cancelRequested = true
        if let activeProcess {
            Self.stop(activeProcess)
        }
        appendLog("\nCancelled.\n")
    }

    private func cancelDismissal() {
        completedOperationCleanup?.cancel()
        completedOperationCleanup = nil
    }

    func clearLog() {
        cancelDismissal()
        dismissedStatus = nil
        log = ""
        terminalFallbackCommand = nil
        if operation == nil {
            if operationStatus?.result == .failed, errorMessage == operationStatus?.lastActivity {
                errorMessage = nil
            }
            operationStatus = nil
        }
    }

    func openTerminalFallback() {
        guard let command = terminalFallbackCommand else { return }
        openTerminal(command: command)
    }

    func openHomebrewInstaller() {
        errorMessage = nil
        openTerminal(command: HomebrewCommandBuilder.installerCommand) { [weak self] in
            self?.didOpenInstaller = true
        }
    }

    func openShellConfiguration() {
        guard let brewPath = brewPath ?? detectBrewPath() else { return }
        self.brewPath = brewPath
        errorMessage = nil
        let command = HomebrewCommandBuilder.shellConfigCommand(brewPath: brewPath)
        openTerminal(command: command) { [weak self] in
            self?.didOpenShellConfig = true
        }
    }

    func refreshShellConfigurationStatus() {
        guard let brewPath = brewPath ?? detectBrewPath() else {
            isShellConfigured = true
            shellConfigProfilePath = nil
            didOpenShellConfig = false
            return
        }
        updateShellConfigStatus(brewPath: brewPath)
    }

    /// Opens the command in the person's own terminal (see
    /// `HomebrewTerminalScript`), with no Automation consent involved;
    /// `opened` runs on the main thread once macOS has handed it over.
    private func openTerminal(command: String, opened: (() -> Void)? = nil) {
        do {
            let script = try HomebrewTerminalScript.write(command: command)
            // Cleanup and the caller's callback must survive the manager.
            let finish: (Error?) -> Void = { [weak self] error in
                if let error {
                    // The terminal never took responsibility for deleting it.
                    try? FileManager.default.removeItem(at: script)
                    self?.errorMessage = error.localizedDescription
                } else {
                    opened?()
                }
            }
            NSWorkspace.shared.open(script, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                DispatchQueue.main.async { finish(error) }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func perform(_ action: HomebrewOperation.Action,
                         package: HomebrewPackage?,
                         command commandOverride: HomebrewCommand? = nil,
                         fromUninstaller: Bool = false) {
        guard operation == nil, let path = brewPath ?? detectBrewPath(),
              let command = commandOverride ?? standardCommand(for: action, package: package, brewPath: path)
        else { return }

        let request = HomebrewOperation(action: action, package: package)
        let start = begin(request, fromUninstaller: fromUninstaller)
        let update: (String) -> Void = { [weak self] fragment in
            guard let self, self.operation != nil, self.operationStatus?.startedAt == start else { return }
            self.appendLog(fragment)
            self.updateOperationStatus(from: fragment, action: action)
        }
        runStreaming(command, onOutput: update) { [weak self] code, text in
            DispatchQueue.main.async {
                self?.complete(command, action: action, package: package, status: code, output: text) { [weak self] in
                    self?.perform(action, package: package, command: commandOverride, fromUninstaller: fromUninstaller)
                }
            }
        }
    }

    private func begin(_ request: HomebrewOperation, fromUninstaller: Bool) -> Date {
        dismissedStatus = nil
        operation = request
        let start = Date()
        operationStatus = HomebrewOperationStatus(action: request.action, package: request.package,
                                                  phase: initialPhase(for: request.action), result: .running,
                                                  startedAt: start, fromUninstaller: fromUninstaller)
        terminalFallbackCommand = nil
        errorMessage = nil
        clearUntrustedTap()
        cancelRequested = false
        cancelDismissal()
        log = ""
        return start
    }

    private func complete(_ command: HomebrewCommand, action: HomebrewOperation.Action, package: HomebrewPackage?,
                          status: Int32, output: String, retry: @escaping () -> Void) {
        activeProcess = nil
        operation = nil
        // Reassemble the final log from bytes, including any split UTF-8 scalars.
        log = HomebrewOperationOutput.retainedText(output)
        defer { cancelRequested = false }
        if cancelRequested { appendLog("\nCancelled.\n") }
        if status == 0 {
            markOperationComplete(result: .succeeded, phase: .refreshing, activity: nil)
            if action.clearsSelectionOnSuccess && selectedPackage?.id == package?.id { clearSelection() }
            refreshInstalled()
            if !action.clearsSelectionOnSuccess, let package { select(package) }
            return
        }

        let phase = operationStatus?.phase ?? .finalizing
        if cancelRequested {
            markOperationComplete(result: .cancelled, phase: phase, activity: nil)
        } else if HomebrewCommandBuilder.needsTerminalFallback(output: output) {
            terminalFallbackCommand = HomebrewCommandBuilder.shellCommand(command)
            markOperationComplete(result: .needsTerminal, phase: phase,
                                  activity: HomebrewProgressParser.visibleError(from: output))
        } else if let tap = HomebrewCommandBuilder.untrustedTapName(fromOutput: output) {
            presentUntrustedTap(tap, retry: retry)
            markOperationComplete(result: .failed, phase: phase, activity: nil)
            return // Refreshing would discard the pending trust prompt.
        } else {
            let excerpt = HomebrewProgressParser.visibleError(from: output)
            let reason = excerpt.isEmpty ? output.trimmingCharacters(in: .whitespacesAndNewlines) : excerpt
            errorMessage = HomebrewOperationOutput.retainedText(reason)
            markOperationComplete(result: .failed, phase: phase, activity: errorMessage)
        }
        // Even a failed upgrade may already have changed the inventory.
        refreshInstalled(clearingError: false)
    }

    private func finishOwnershipLoad(path: String, result: Result<HomebrewPackage?, HomebrewOwnershipError>) {
        let completions = ownershipLoads.removeValue(forKey: path) ?? []
        completions.forEach { $0(result) }
    }

    private func standardCommand(for action: HomebrewOperation.Action,
                                 package: HomebrewPackage?,
                                 brewPath: String) -> HomebrewCommand? {
        let build: (String, HomebrewPackage) -> HomebrewCommand
        switch action {
        case .updateHomebrew: return HomebrewCommandBuilder.update(brewPath: brewPath)
        case .upgradeAll: return HomebrewCommandBuilder.upgradeAll(brewPath: brewPath)
        case .install: build = HomebrewCommandBuilder.install
        case .upgrade: build = HomebrewCommandBuilder.upgrade
        case .uninstall: build = HomebrewCommandBuilder.uninstall
        }
        guard let package, HomebrewCommandBuilder.isValidToken(package.name) else { return nil }
        return build(brewPath, package)
    }

    private func updateOperationStatus(from chunk: String, action: HomebrewOperation.Action) {
        guard var current = operationStatus, current.isActive else { return }
        current.phase = HomebrewProgressParser.phase(in: chunk, action: action) ?? current.phase
        current.progressFraction = HomebrewProgressParser.progressFraction(in: chunk) ?? current.progressFraction
        if let line = HomebrewProgressParser.activity(in: chunk) {
            current.lastActivity = HomebrewOperationOutput.retainedText(line)
        }
        operationStatus = current
    }

    private func initialPhase(for action: HomebrewOperation.Action) -> HomebrewOperationPhase {
        switch action {
        case .install, .upgrade, .upgradeAll, .updateHomebrew:
            return .preparing
        case .uninstall:
            return .uninstalling
        }
    }

    private func updateShellConfigStatus(brewPath: String) {
        let expectedLine = HomebrewCommandBuilder.shellEnvLine(brewPath: brewPath)
        let primaryPath = HomebrewCommandBuilder.shellProfilePath()
        let paths = HomebrewCommandBuilder.shellProfilePathsToCheck()
        shellConfigProfilePath = primaryPath
        isShellConfigured = paths.contains { path in
            guard let contents = try? String(contentsOfFile: path) else { return false }
            return contents.contains(expectedLine)
        }
        if isShellConfigured {
            didOpenShellConfig = false
        }
    }

    private func markOperationComplete(result: HomebrewOperationResult,
                                       phase: HomebrewOperationPhase,
                                       activity: String?) {
        guard var status = operationStatus else { return }
        status.result = result
        status.phase = phase
        status.finishedAt = Date()
        if result == .succeeded {
            status.progressFraction = 1
        }
        if let activity, !activity.isEmpty {
            status.lastActivity = HomebrewOperationOutput.retainedText(activity)
        }
        operationStatus = status
        scheduleCompletedOperationCleanup(result: result,
                                          targetID: status.targetID,
                                          finishedAt: status.finishedAt)
    }

    private func loadPopularityIfNeeded(kind: HomebrewPackageKind) {
        if popularityCache[kind]?.isFresh == true {
            applyPopularityToCurrentSearch(kind: kind)
            return
        }
        guard popularityLoads.insert(kind).inserted else { return }
        isLoadingPopularity = true
        let request = analyticsSession.dataTask(with: HomebrewAnalytics.url(kind: kind)) { [weak self] data, _, _ in
            let ranking = data.flatMap { try? HomebrewAnalytics.parse($0, kind: kind) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.popularityLoads.remove(kind)
                self.isLoadingPopularity = !self.popularityLoads.isEmpty
                if let ranking {
                    self.popularityCache[kind] = PopularityCacheEntry(values: ranking, fetchedAt: Date())
                    self.applyPopularityToCurrentSearch(kind: kind)
                }
            }
        }
        request.resume()
    }

    private func applyPopularityToCurrentSearch(kind: HomebrewPackageKind) {
        guard currentSearchKind == kind else { return }
        searchResults = packagesEnriched(searchResults, kind: kind)
        if let selectedPackage, selectedPackage.kind == kind {
            self.selectedPackage = packageEnriched(selectedPackage)
        }
    }

    private func packagesApplyingPopularity(_ packages: [HomebrewPackage],
                                            kind: HomebrewPackageKind) -> [HomebrewPackage] {
        guard let cache = popularityCache[kind], cache.isFresh else {
            return packages
        }
        return HomebrewAnalytics.enrichAndSort(packages, popularity: cache.values)
    }

    private func packageApplyingPopularity(_ package: HomebrewPackage) -> HomebrewPackage {
        guard let popularity = popularityCache[package.kind]?.values[package.name] else {
            return package
        }
        var copy = package
        copy.popularity = popularity
        return copy
    }

    private func refreshOutdated(brewPath: String) {
        outdatedGeneration += 1
        let generation = outdatedGeneration
        isLoadingOutdated = true
        let command = HomebrewCommandBuilder.outdated(brewPath: brewPath)
        read(command) { manager, status, output in
            guard generation == manager.outdatedGeneration else { return }
            manager.isLoadingOutdated = false
            let updates = status == 0 ? try? HomebrewParser.parseOutdatedCommandOutput(output) : nil
            manager.outdatedPackagesByID = updates ?? [:]
            manager.applyOutdatedToCurrentPackages()
        }
    }

    private func applyOutdatedToCurrentPackages() {
        installed = installed.map(packageApplyingOutdated)
        searchResults = searchResults.map(packageApplyingOutdated)
        if let selectedPackage {
            self.selectedPackage = packageApplyingOutdated(selectedPackage)
        }
    }

    private func packagesEnriched(_ packages: [HomebrewPackage],
                                  kind: HomebrewPackageKind) -> [HomebrewPackage] {
        packagesApplyingPopularity(packages, kind: kind).map(packageApplyingOutdated)
    }

    private func packageEnriched(_ package: HomebrewPackage) -> HomebrewPackage {
        packageApplyingOutdated(packageApplyingPopularity(package))
    }

    private func packageApplyingOutdated(_ package: HomebrewPackage) -> HomebrewPackage {
        var copy = package
        copy.update = outdatedPackagesByID[package.id]
        return copy
    }

    private func scheduleCompletedOperationCleanup(result: HomebrewOperationResult,
                                                   targetID: String,
                                                   finishedAt: Date?) {
        cancelDismissal()
        guard let delay = HomebrewCompletedOperationCleanup.cardDismissalDelay(result: result),
              let finishedAt else { return }
        let dismissal = DispatchWorkItem { [weak self] in
            guard let self, self.operation == nil, let card = self.operationStatus,
                  card.targetID == targetID, card.finishedAt == finishedAt else { return }
            // The log still belongs to this card even after the visible status expires.
            self.dismissedStatus = self.log.isEmpty ? nil : card
            self.terminalFallbackCommand = nil
            self.operationStatus = nil
            self.completedOperationCleanup = nil
        }
        completedOperationCleanup = dismissal
        scheduleCleanup(delay, dismissal)
    }

    /// One click on the trust card: marks the tap as trusted for Homebrew
    /// and picks the interrupted work back up.
    func trustTapAndContinue() {
        guard !isTrustingTap, let tap = untrustedTap, HomebrewCommandBuilder.isValidToken(tap),
              let path = brewPath ?? detectBrewPath() else { return }
        isTrustingTap = true
        let retry = untrustedTapRetry
        read(HomebrewCommandBuilder.trustTap(brewPath: path, tap: tap)) { manager, code, response in
            manager.isTrustingTap = false
            if code == 0 {
                manager.clearUntrustedTap()
                retry?()
            } else {
                manager.errorMessage = response.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func presentUntrustedTap(_ tap: String, retry: @escaping () -> Void) {
        untrustedTap = tap
        untrustedTapRetry = retry
        errorMessage = nil
    }

    private func clearUntrustedTap() {
        untrustedTap = nil
        untrustedTapRetry = nil
    }

    /// Timeout for read-only Homebrew commands (info, search, outdated).
    /// These are normally fast, but a hung NFS share or locked database can
    /// make them stall indefinitely.
    private static let brewReadTimeout: TimeInterval = 30
    /// Install/upgrade/uninstall run on the same serial queue as every read, so a
    /// hung one must end eventually. A big download, a source build and a copy into
    /// Applications are all slow but never silent, so the bound is on silence: a cap
    /// on total time would end work that was still going.
    private static let brewSilenceTimeout: TimeInterval = 15 * 60
    private static let processTerminationGrace: TimeInterval = 2

    /// SIGTERM is cooperative. Escalate only when a command ignores it so a
    /// cancelled or timed-out operation cannot keep the serial queue forever.
    private static func stop(_ process: Process, finished: DispatchSemaphore? = nil) {
        guard process.isRunning else { return }
        process.terminate()
        if let finished {
            if finished.wait(timeout: .now() + processTerminationGrace) == .timedOut,
               process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + processTerminationGrace)
            }
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + processTerminationGrace) {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    /// Called on `workQueue` only: the first `HomebrewEnvironment.forBrew` read
    /// waits on the login shell.
    private static func makeProcess(_ command: HomebrewCommand) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = HomebrewEnvironment.forBrew
        return process
    }

    private final class Transcript {
        private let lock = NSLock()
        private var bytes = Data()
        private var lastWrite = Date()

        func append(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            bytes.append(chunk)
            lastWrite = Date()
        }

        var silence: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return Date().timeIntervalSince(lastWrite)
        }

        func text(streaming: Bool) -> String {
            lock.lock()
            defer { lock.unlock() }
            return streaming ? String(decoding: bytes, as: UTF8.self) : (String(data: bytes, encoding: .utf8) ?? "")
        }
    }

    private static func execute(_ process: Process, timeout: TimeInterval,
                                started: (() -> Void)? = nil, output: ((String) -> Void)? = nil,
                                completion: (Int32, String) -> Void) {
        let transcript = Transcript()
        let eof = DispatchSemaphore(value: 0)
        let exit = DispatchSemaphore(value: 0)
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        process.standardOutput = pipe
        process.standardError = pipe
        process.terminationHandler = { _ in exit.signal() }
        reader.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty {
                eof.signal()
                return
            }
            transcript.append(bytes)
            if let output, let text = String(data: bytes, encoding: .utf8) {
                DispatchQueue.main.async { output(text) }
            }
        }
        do {
            try process.run()
        } catch {
            reader.readabilityHandler = nil
            completion(-1, error.localizedDescription)
            return
        }
        started?()
        // Queries have a fixed deadline. Operations may continue while emitting output.
        while exit.wait(timeout: .now() + timeout) == .timedOut {
            if output != nil && transcript.silence < timeout { continue }
            stop(process, finished: exit)
            break
        }
        _ = eof.wait(timeout: .now() + 1)
        reader.readabilityHandler = nil
        try? reader.close()
        let text = transcript.text(streaming: output != nil)
        completion(process.isRunning ? -1 : process.terminationStatus, text)
    }

    private func run(_ command: HomebrewCommand,
                     completion: @escaping (_ status: Int32, _ output: String) -> Void) {
        workQueue.async {
            Self.execute(self.processForCommand(command), timeout: Self.brewReadTimeout, completion: completion)
        }
    }

    private func runStreaming(_ command: HomebrewCommand,
                              onOutput: @escaping (String) -> Void,
                              completion: @escaping (_ status: Int32, _ output: String) -> Void) {
        let make = processForCommand
        workQueue.async { [weak self] in
            let task = make(command)
            Self.execute(task, timeout: Self.brewSilenceTimeout, started: {
                DispatchQueue.main.async { [weak self] in
                    self?.activeProcess = task
                    if self?.cancelRequested == true { Self.stop(task) }
                }
            }, output: onOutput, completion: completion)
        }
    }

    private func appendLog(_ text: String) {
        if log.utf8.count + text.utf8.count <= HomebrewOperationOutput.byteLimit {
            log.append(text)
        } else {
            log = HomebrewOperationOutput.retainedText(log + text)
        }
    }
}

private struct PopularityCacheEntry {
    let values: [String: HomebrewPopularity]
    let fetchedAt: Date

    var isFresh: Bool {
        Date().timeIntervalSince(fetchedAt) < 24 * 60 * 60
    }
}
