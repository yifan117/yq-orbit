// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate release decoding, download staging and stream errors.

import AppKit
import Combine

/// Checks GitHub Releases for a newer version and, when asked, downloads the
/// release DMG and installs it over the running app. Self-update for an app
/// distributed outside the App Store, with no third-party framework.
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String)
        /// nil while the total size is still unknown (indeterminate spinner).
        case downloading(progress: Double?)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?
    /// Markdown release notes for the available update, shown in the pre-install
    /// preview. Set alongside `.available`; cleared otherwise.
    @Published private(set) var availableNotes: String?

    private let repository = "yifan117/yq-orbit"
    private var downloadURL: URL?
    /// Size the release advertises for the asset, used to bound the download.
    private var downloadExpectedBytes: Int64?
    private var refreshTimer: Timer?
    private var notifiedVersion: String?   // last release we posted a notification for
    private var downloadSession: URLSession?

    private init() {}

    var autoCheckEnabled: Bool {
        get { UserDefaults.standard.object(forKey: DefaultsKey.autoCheckUpdates) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.autoCheckUpdates)
            configureAutomaticChecks()
        }
    }

    var includeBetaUpdates: Bool {
        get {
            if let explicit = UserDefaults.standard.object(forKey: DefaultsKey.includeBetaUpdates) as? Bool {
                return explicit
            }
            return AppInfo.isBeta
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.includeBetaUpdates)
        }
    }

    // MARK: - Scheduling

    /// Called at launch: checks shortly after start and then daily, if enabled.
    func startAutomaticChecks() {
        // Bundled YQ companion: only the parent Orbit app installs updates.
        if AppInfo.managedByOrbit { return }
        consumeInstallResult()
        if AppInfo.isBeta && UserDefaults.standard.object(forKey: DefaultsKey.includeBetaUpdates) == nil {
            UserDefaults.standard.set(true, forKey: DefaultsKey.includeBetaUpdates)
        }
        // The local dev build never auto-updates, but can simulate the
        // "update available" UI via the `simulateUpdate` default, for testing.
        if AppInfo.isDeveloperBuild {
            if UserDefaults.standard.bool(forKey: DefaultsKey.simulateUpdate) {
                let simulatedVersion = AppInfo.isBeta ? "9.9.9-beta.1" : "9.9.9"
                state = .available(version: simulatedVersion)
                availableNotes = ReleaseNotes.rawNotes(for: AppInfo.version)
            }
            return
        }
        configureAutomaticChecks()
        if autoCheckEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.check(manual: false)
            }
        }
    }

    private func configureAutomaticChecks() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard !AppInfo.managedByOrbit, autoCheckEnabled else { return }
        // Hourly (was daily). Combined with the activate / panel-open checks, a new
        // release surfaces within the hour instead of up to a day later.
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            self?.check(manual: false)
        }
        timer.tolerance = 60 * 5
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    // MARK: - Check

    func check(manual: Bool) {
        if AppInfo.managedByOrbit {
            state = .failed("Orbit Utilities updates with Orbit. Use Check for Updates in Orbit.")
            return
        }
        if AppInfo.isDeveloperBuild {
            // No real update target; reflect the simulation default so the
            // notification UI can be exercised locally.
            if UserDefaults.standard.bool(forKey: DefaultsKey.simulateUpdate) {
                state = .available(version: "9.9.9")
                availableNotes = ReleaseNotes.rawNotes(for: AppInfo.version)
            } else {
                state = .upToDate
                availableNotes = nil
            }
            lastChecked = Date()
            return
        }
        guard !busy else { return }
        state = .checking

        let endpoint = includeBetaUpdates
            ? "https://api.github.com/repos/\(repository)/releases?per_page=10"
            : "https://api.github.com/repos/\(repository)/releases/latest"

        var request = URLRequest(url: URL(string: endpoint)!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("YQUtilities/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            guard let self else { return }
            DispatchQueue.main.async {
                self.acceptReleaseResponse(data, error: error, manual: manual)
            }
        }.resume()
    }

    private var busy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private func acceptReleaseResponse(_ data: Data?, error: Error?, manual: Bool) {
        lastChecked = Date()
        guard let data, error == nil,
              let releases = try? GitHubRelease.decode(data, multiple: includeBetaUpdates),
              !releases.isEmpty else {
            availableNotes = nil
            state = .failed(error?.localizedDescription ?? "-")
            return
        }
        let offers = releases.map(\.offer)
        guard let next = UpdateServiceSupport.selectUpdate(from: offers, currentVersion: AppInfo.version,
                                                          includeBetas: includeBetaUpdates) else {
            availableNotes = nil
            state = .upToDate
            return
        }
        let version = next.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        downloadURL = next.dmgURL
        downloadExpectedBytes = next.dmgExpectedBytes
        availableNotes = ReleaseNotes.inAppUpdateNotes(from: next.body)
        state = .available(version: version)
        guard !manual && version != notifiedVersion else { return }
        notifiedVersion = version
        let strings = L10n.shared.s
        Notifier.post(title: strings.updateNotifyTitle, body: "\(strings.updateAvailablePrefix) \(version)")
    }

    /// Re-checks only if the last check is stale — called when the app reactivates
    /// or the panel opens, so a new release surfaces promptly without hammering the
    /// API. The hourly timer is the floor; this makes it feel immediate.
    func checkIfStale(maxAge: TimeInterval = 15 * 60) {
        if AppInfo.isDeveloperBuild { return }
        guard !AppInfo.managedByOrbit, autoCheckEnabled else { return }
        guard !busy else { return }
        if let last = lastChecked, Date().timeIntervalSince(last) < maxAge { return }
        check(manual: false)
    }

    // MARK: - Download & install

    func downloadAndInstall() {
        if AppInfo.managedByOrbit { return }
        if AppInfo.isDeveloperBuild { return }  // never replace the local dev build over itself
        guard let downloadURL else { return }
        // Pre-flight BEFORE spending the download: a translocated app or one
        // running from a read-only volume (the mounted DMG) can never be
        // replaced in place, so say so now instead of after the download.
        if UpdateInstallerSupport.runsFromImmutableLocation(appPath: Bundle.main.bundlePath,
                                                            volumeIsReadOnly: Self.volumeIsReadOnly) {
            let s = L10n.shared.s
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = s.updateNeedsApplicationsTitle
            alert.informativeText = s.updateNeedsApplicationsBody
            alert.runModal()
            return
        }
        // Remember the offer so a failed download restores it (the user can retry)
        // instead of dropping to a dead .failed state that hides the update and
        // blocks checkIfStale for 15 min.
        let offered: String?
        if case let .available(version) = state { offered = version } else { offered = nil }
        state = .downloading(progress: nil)

        let expectedBytes = downloadExpectedBytes
        let byteLimit = UpdateInstallerSupport.downloadByteLimit(expectedBytes: expectedBytes)
        do {
            let receiver = try BoundedUpdateDownloadDelegate(
                byteLimit: byteLimit,
                progress: { [weak self] received, advertised in
                    guard let total = expectedBytes ?? advertised, total > 0 else { return }
                    let percent = min(1, Double(received) / Double(total))
                    DispatchQueue.main.async {
                        guard let self, case .downloading(let previous) = self.state,
                              UpdateInstallerSupport.progressStepAdvanced(from: previous, to: percent) else { return }
                        self.state = .downloading(progress: percent)
                    }
                },
                completion: { [weak self] location, response, error in
                    guard let self else { return }
                    self.downloadSession?.finishTasksAndInvalidate()
                    DispatchQueue.main.async { self.downloadSession = nil }
                    guard let location, error == nil else {
                        self.restoreOffer(offered, message: error?.localizedDescription ?? "-")
                        return
                    }
                    self.stageDownload(location, response: response, expected: expectedBytes, offered: offered)
                })
            let session = URLSession(configuration: .default, delegate: receiver, delegateQueue: nil)
            downloadSession = session
            session.dataTask(with: downloadURL).resume()
        } catch { restoreOffer(offered, message: error.localizedDescription) }
    }

    private func restoreOffer(_ version: String?, message: String) {
        DispatchQueue.main.async {
            self.state = version.map { .available(version: $0) } ?? .failed(message)
        }
    }

    private func stageDownload(_ file: URL, response: URLResponse?, expected: Int64?, offered: String?) {
        let files = FileManager.default
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let attributes = try? files.attributesOfItem(atPath: file.path)
        let length = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard UpdateInstallerSupport.downloadIsUsable(status: code, receivedBytes: length, expectedBytes: expected)
        else {
            try? files.removeItem(at: file)
            restoreOffer(offered, message: "HTTP \(code)")
            return
        }
        let target = files.temporaryDirectory.appendingPathComponent("YQUtilities-update.dmg")
        try? files.removeItem(at: target)
        do { try files.moveItem(at: file, to: target) }
        catch {
            restoreOffer(offered, message: error.localizedDescription)
            return
        }
        DispatchQueue.main.async {
            self.state = .installing
            self.launchInstaller(dmgPath: target.path, offered: offered)
        }
    }

    /// Hands the swap to a detached shell script: it waits for this process to
    /// quit, verifies and mounts the DMG, replaces the bundle, clears
    /// quarantine and relaunches. Running it outside the app means the bundle
    /// can be replaced safely while we exit. When the app's folder is not
    /// writable by this user (standard account with the app in /Applications),
    /// the script runs through an admin prompt instead of failing silently.
    private func launchInstaller(dmgPath: String, offered: String?) {
        let appPath = Bundle.main.bundlePath
        let pid = ProcessInfo.processInfo.processIdentifier
        let fm = FileManager.default

        guard let resultURL = Self.installResultURL, let expectedVersion = offered else {
            abortInstall(dmgPath: dmgPath, offered: offered)
            return
        }
        try? fm.createDirectory(at: resultURL.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        try? fm.removeItem(at: resultURL)
        try? fm.removeItem(at: resultURL.appendingPathExtension("progress"))

        let appDirectory = (appPath as NSString).deletingLastPathComponent
        let lastFailure = UserDefaults.standard.string(forKey: DefaultsKey.updateLastInstallFailure)
        if fm.isWritableFile(atPath: appDirectory),
           !UpdateInstallerSupport.shouldForceAdminInstall(afterFailureCode: lastFailure) {
            launchUserInstaller(appPath: appPath, dmgPath: dmgPath, pid: pid,
                                resultPath: resultURL.path, expectedVersion: expectedVersion)
        } else {
            // Either the folder is not writable, or the last attempt died at
            // the copy/swap step: retry with admin rights instead of failing
            // the same way twice.
            launchAdminInstaller(appPath: appPath, dmgPath: dmgPath, pid: pid,
                                 resultPath: resultURL.path, expectedVersion: expectedVersion)
        }
    }

    private func launchUserInstaller(appPath: String, dmgPath: String, pid: Int32,
                                     resultPath: String, expectedVersion: String) {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("yqutilities-update-\(pid)-\(UUID().uuidString).sh")
        do {
            try UpdateInstallerSupport.installerScript()
                .write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            failInstall(dmgPath: dmgPath, message: error.localizedDescription)
            return
        }

        do {
            // Its own session: a plain child would be swept away with this
            // app's session and launchd job, before the swap it is here for.
            try DetachedProcess.spawn("/bin/sh",
                                      [scriptURL.path, appPath, dmgPath, "\(pid)", resultPath,
                                       "\(getuid())", expectedVersion])
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            failInstall(dmgPath: dmgPath, message: error.localizedDescription)
            return
        }
        // Quit so the installer can replace the bundle; it relaunches us.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            AppDelegate.terminateForBundleChange()
        }
    }

    /// Same installer, behind the system admin prompt via AdminShell, which
    /// serializes prompts and brings this menu bar app forward so the dialog
    /// cannot open behind another window. The script goes inline inside the
    /// elevated command (never a user-writable file run as root), started in
    /// its own session so the prompt returns while the installer waits for our
    /// exit — and so it survives that exit.
    private func launchAdminInstaller(appPath: String, dmgPath: String, pid: Int32,
                                      resultPath: String, expectedVersion: String) {
        let command = UpdateInstallerSupport.elevatedInstallCommand(appPath: appPath,
                                                                    dmgPath: dmgPath,
                                                                    pid: pid,
                                                                    resultPath: resultPath,
                                                                    uid: getuid(),
                                                                    expectedVersion: expectedVersion)
        // The in-process authorization holds the main thread until it is
        // answered, and the system dialog never appears while the Extra
        // Brightness overlay is on screen (#1917). Once the request waits,
        // nothing can take the overlay down, not even the menu, so it
        // leaves first and returns if the prompt is declined; an approved
        // install quits.
        ExtraBrightnessService.shared.stop()
        AdminShell.runInProcess(command, prompt: L10n.shared.s.adminPromptUpdate) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                if granted {
                    AppDelegate.terminateForBundleChange()
                } else {
                    ExtraBrightnessService.shared.syncWithPreferences()
                    // The user dismissed the admin prompt: keep the offer so
                    // the button simply works again.
                    self.abortInstall(dmgPath: dmgPath, offered: expectedVersion)
                }
            }
        }
    }

    /// Puts the world back as if the install had not been attempted: the
    /// downloaded DMG is discarded and the offer (or idle state) returns.
    private func abortInstall(dmgPath: String, offered: String?) {
        try? FileManager.default.removeItem(atPath: dmgPath)
        if let offered {
            state = .available(version: offered)
        } else {
            state = .idle
        }
    }

    private func failInstall(dmgPath: String, message: String) {
        try? FileManager.default.removeItem(atPath: dmgPath)
        state = .failed(message)
    }

    /// Whether the volume holding `path` is mounted read-only (the DMG). An
    /// unanswerable query counts as read-only: refusing with a clear message
    /// beats quitting for an install that cannot happen.
    private static func volumeIsReadOnly(_ path: String) -> Bool {
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly ?? true
    }

    // MARK: - Install result

    /// Marker the installer script writes; read on the next launch so a swap
    /// that failed after the app quit is reported instead of looking like the
    /// update was simply ignored.
    private static var installResultURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier
        else { return nil }
        return base
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("update-install-result", isDirectory: false)
    }

    private func consumeInstallResult() {
        guard let url = Self.installResultURL else { return }
        // A leftover progress file means an installer died mid-run (or is
        // still running right now); it is never a finished verdict.
        try? FileManager.default.removeItem(at: url.appendingPathExtension("progress"))
        guard let marker = try? String(contentsOf: url, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: url)
        guard let code = UpdateInstallerSupport.installFailureCode(fromMarker: marker) else {
            // The swap finished: this launch IS the new version, so any
            // remembered failure no longer applies.
            UserDefaults.standard.removeObject(forKey: DefaultsKey.updateLastInstallFailure)
            return
        }
        // Remember the failing step so the next attempt can route around it
        // (copy/swap failures retry through the admin prompt), and check
        // again soon so the update offer comes right back instead of
        // looking silently dropped.
        UserDefaults.standard.set(code, forKey: DefaultsKey.updateLastInstallFailure)
        let s = L10n.shared.s
        Notifier.post(title: s.updateNotifyTitle,
                      body: "\(s.updateInstallFailedBody) (\(code))")
        if !AppInfo.isDeveloperBuild {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.check(manual: false)
            }
        }
    }

    // MARK: - Version compare

    /// True when `latest` is a higher semantic version than `current`.
    static func isNewer(_ latest: String, than current: String) -> Bool {
        UpdateServiceSupport.isNewer(latest, than: current)
    }
}

/// Writes a response to a scratch file and abandons it once it passes
/// `byteLimit`, so a body that never ends cannot fill the disk. Shared by the
/// app update download and the What's New showcase video.
final class BoundedUpdateDownloadDelegate: NSObject, URLSessionDataDelegate {
    private let byteLimit: Int64
    private let progress: (Int64, Int64?) -> Void
    private let completion: (URL?, URLResponse?, Error?) -> Void
    private let fileURL: URL
    private let fileHandle: FileHandle
    private var response: URLResponse?
    private var responseExpectedBytes: Int64?
    private var receivedBytes: Int64 = 0
    private var completed = false
    private var streamFailure: Error?

    init(byteLimit: Int64,
         progress: @escaping (Int64, Int64?) -> Void,
         completion: @escaping (URL?, URLResponse?, Error?) -> Void) throws {
        self.byteLimit = byteLimit
        self.progress = progress
        self.completion = completion
        let temporaryFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("YQUtilities-update-\(UUID().uuidString).download")
        fileURL = temporaryFileURL
        guard FileManager.default.createFile(atPath: temporaryFileURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            fileHandle = try FileHandle(forWritingTo: temporaryFileURL)
        } catch {
            try? FileManager.default.removeItem(at: temporaryFileURL)
            throw error
        }
    }

    deinit {
        try? fileHandle.close()
        try? FileManager.default.removeItem(at: fileURL)
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        responseExpectedBytes = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive data: Data) {
        guard streamFailure == nil else { return }
        do {
            let remaining = byteLimit - receivedBytes
            guard data.count <= remaining else { throw POSIXError(.EFBIG) }
            try fileHandle.write(contentsOf: data)
            receivedBytes += Int64(data.count)
            progress(receivedBytes, responseExpectedBytes)
        } catch {
            streamFailure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        var failure = streamFailure ?? error
        do { try fileHandle.close() }
        catch { if failure == nil { failure = error } }
        guard !completed else { return }
        completed = true
        if failure != nil { try? FileManager.default.removeItem(at: fileURL) }
        completion(failure == nil ? fileURL : nil, response, failure)
    }
}

// MARK: - GitHub API shapes

private struct GitHubRelease: Decodable {
    let tagName: String
    let prerelease: Bool?
    let draft: Bool?
    let assets: [Asset]
    let body: String?

    static func decode(_ metadata: Data, multiple: Bool) throws -> [Self] {
        let decoder = JSONDecoder()
        if multiple { return try decoder.decode([Self].self, from: metadata) }
        return [try decoder.decode(Self.self, from: metadata)]
    }

    var offer: UpdateServiceSupport.ReleaseCandidate {
        let image = assets.first { $0.name.hasSuffix(".dmg") }
        return .init(tagName: tagName, isPrerelease: prerelease ?? false, isDraft: draft ?? false,
                     dmgURL: image?.browserDownloadURL, dmgExpectedBytes: image?.size, body: body)
    }
    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case prerelease
        case draft
        case assets
        case body
    }

    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: URL
        let size: Int64?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }
}
