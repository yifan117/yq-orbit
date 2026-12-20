// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate candidate selection, staging, verification and image cleanup.

import AppKit
import Darwin
import Foundation
import SwiftUI

final class DiskImageInstallerService {
    static let shared = DiskImageInstallerService()

    private struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
    }

    private struct Candidate {
        let mountURL: URL
        let appURL: URL
        let imageURL: URL
        let imageIdentity: FileIdentity
        let hasDownloadOrigin: Bool
        let displayName: String

        // A choice for an untagged image outside Downloads applies only to
        // this install. Other downloads keep their saved cleanup preference.
        func downloadTrashPreference(_ value: Bool) -> Bool? {
            hasDownloadOrigin ? value : nil
        }
    }

    private enum InstallFailure {
        case alreadyInstalled
        case verification
        case copy
    }

    private enum InstallOutcome {
        case installed(downloadTrashed: Bool)
        case installedKeepingMount
        case installedKeepingDownload
        case failed(InstallFailure)

        var isInstalled: Bool {
            if case .failed = self { return false }
            return true
        }
    }

    private struct InstallResult {
        let outcome: InstallOutcome
        let destinationURL: URL?
    }

    private struct CommandResult {
        let status: Int32
        let output: Data
    }

    private let workQueue = DispatchQueue(label: "com.yqsoftware.utilities.disk-image-installer",
                                          qos: .utility)
    private var mountObserver: NSObjectProtocol?
    private var pending: [Candidate] = []
    private var processingMounts = Set<String>()
    private var promptActive = false
    private var installPrompt: NonModalAlert?
    private var progressPanel: NSPanel?

    private init() {}

    func syncWithPreferences() {
        precondition(Thread.isMainThread)
        AppFeature.diskImageInstaller.isAvailable ? start() : stop()
    }

    private func start() {
        guard mountObserver == nil else { return }
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let mountURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else {
                return
            }
            self?.inspect(mountURL: mountURL)
        }
    }

    private func stop() {
        if let mountObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(mountObserver)
        }
        mountObserver = nil
        pending.removeAll()
        processingMounts.removeAll()
        installPrompt?.dismiss(with: .alertSecondButtonReturn)
    }

    private func inspect(mountURL: URL) {
        guard mountObserver != nil else { return }
        let key = mountURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard processingMounts.insert(key).inserted else { return }

        // Keep the reservation until the main queue accepts the result, even
        // when no candidate was found or monitoring stopped during the scan.
        let finish: (Candidate?) -> Void = { [weak self] result in
            guard let self else { return }
            self.processingMounts.remove(key)
            guard self.mountObserver != nil, let result else { return }
            self.pending.append(result)
            self.presentNextCandidate()
        }
        workQueue.async { [weak self] in
            let result = self?.candidate(mountedAt: mountURL)
            DispatchQueue.main.async { finish(result) }
        }
    }

    /// Only Homebrew's own images are excluded. An unrelated manual mount
    /// must still be offered while a cask installation is running.
    private static func isHomebrewImage(_ imageURL: URL) -> Bool {
        guard let libraryURL = FileManager.default.urls(for: .libraryDirectory,
                                                        in: .userDomainMask).first else { return false }
        let cacheURL = libraryURL.appendingPathComponent("Caches/Homebrew", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let imagePath = imageURL.standardizedFileURL.resolvingSymlinksInPath().path
        let cachePath = cacheURL.path
        return imagePath == cachePath || imagePath.hasPrefix(cachePath + "/")
    }

    private func candidate(mountedAt mountURL: URL) -> Candidate? {
        let files = FileManager.default
        let response = Self.run("/usr/bin/hdiutil", arguments: ["info", "-plist"])
        guard response.status == 0,
              let image = DiskImageInstallerSupport.imageURL(mountedAt: mountURL, hdiutilInfo: response.output),
              !Self.isHomebrewImage(image) else { return nil }
        let visible = try? mountURL.resourceValues(forKeys: [.volumeIsBrowsableKey]).volumeIsBrowsable
        guard DiskImageInstallerSupport.offersInstall(
            volumeIsBrowsable: visible, imageURL: image,
            temporaryDirectories: [files.temporaryDirectory, URL(fileURLWithPath: "/tmp")]),
              let identity = Self.fileIdentity(at: image) else { return nil }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let children = try? files.contentsOfDirectory(
            at: mountURL, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return nil }
        var selected: URL?
        for child in children where child.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
            guard let metadata = try? child.resourceValues(forKeys: keys),
                  metadata.isDirectory == true, metadata.isSymbolicLink != true,
                  Self.validBundle(at: child) else { continue }
            guard selected == nil else { return nil }
            selected = child
        }
        let personal = UserDefaults.standard.bool(forKey: DefaultsKey.diskImageInstallerUseUserApplications)
        guard let app = selected,
              let locations = DiskImageInstallerSupport.collisionURLs(
                for: app, useUserApplications: personal, fileManager: files),
              !locations.contains(where: { files.fileExists(atPath: $0.path) }) else { return nil }
        let title = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        let origin = files.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return Candidate(mountURL: mountURL, appURL: app, imageURL: image, imageIdentity: identity,
                         hasDownloadOrigin: DiskImageInstallerSupport.hasDownloadOrigin(image, downloadsURL: origin),
                         displayName: DiskImageInstallerSupport.displayName(preferred: title, appURL: app))
    }

    private func presentNextCandidate() {
        guard !promptActive, mountObserver != nil, let candidate = pending.first else { return }
        pending.removeFirst()
        promptActive = true

        let strings = FeatureStrings.diskImageInstaller(L10n.shared.language)
        let alert = NSAlert()
        alert.messageText = strings.promptTitle
        alert.icon = NSWorkspace.shared.icon(forFile: candidate.appURL.path)
        alert.addButton(withTitle: strings.installButton)
        alert.addButton(withTitle: L10n.shared.s.uninstallerCancel)

        let defaults = UserDefaults.standard
        let trashDownload = NSButton(checkboxWithTitle: strings.trashDownloadOption, target: nil, action: nil)
        let savedTrash = defaults.bool(forKey: DefaultsKey.diskImageInstallerTrashesDownload)
        trashDownload.state = candidate.downloadTrashPreference(savedTrash) == true ? .on : .off
        let revealApp = NSButton(checkboxWithTitle: strings.revealAppOption, target: nil, action: nil)
        revealApp.state = defaults.bool(forKey: DefaultsKey.diskImageInstallerRevealsApp) ? .on : .off
        let destinationPrompt = DiskImageInstallDestinationPrompt(alert: alert, strings: strings,
                                                                  displayName: candidate.displayName)
        let userApplications = NSButton(checkboxWithTitle: strings.useUserApplications,
                                        target: destinationPrompt,
                                        action: #selector(DiskImageInstallDestinationPrompt.updateDestination(_:)))
        userApplications.state = defaults.bool(forKey: DefaultsKey.diskImageInstallerUseUserApplications) ? .on : .off
        destinationPrompt.updateDestination(userApplications)
        let options = NSStackView(views: [trashDownload, revealApp, userApplications])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 6
        options.frame = NSRect(origin: .zero, size: options.fittingSize)
        alert.accessoryView = options

        // Not runModal: this runs inside a main-queue block (the hop after the
        // mount check), and a modal loop started there holds back later
        // main-queue work, such as shortcut actions, until the alert closes.
        // Its modal panel mode also stops default-mode timers (issue #1665).
        installPrompt = NonModalAlert.present(alert, retaining: [destinationPrompt]) { [weak self] response in
            guard let self else { return }
            self.installPrompt = nil
            guard response == .alertFirstButtonReturn else {
                self.finishCurrentCandidate()
                return
            }
            let trashesDownload = trashDownload.state == .on
            let revealsApp = revealApp.state == .on
            let usesUserApplications = userApplications.state == .on
            if let preference = candidate.downloadTrashPreference(trashesDownload) {
                defaults.set(preference, forKey: DefaultsKey.diskImageInstallerTrashesDownload)
            }
            defaults.set(revealsApp, forKey: DefaultsKey.diskImageInstallerRevealsApp)
            defaults.set(usesUserApplications, forKey: DefaultsKey.diskImageInstallerUseUserApplications)
            self.beginInstall(candidate, strings: strings, trashingDownload: trashesDownload,
                              revealingApp: revealsApp, useUserApplications: usesUserApplications)
        }
    }

    private func beginInstall(_ candidate: Candidate, strings: DiskImageInstallerStrings,
                              trashingDownload trashesDownload: Bool, revealingApp revealsApp: Bool,
                              useUserApplications usesUserApplications: Bool) {
        showProgress(for: candidate, strings: strings)
        workQueue.async { [weak self] in
            let result = self?.install(candidate, trashingDownload: trashesDownload,
                                       useUserApplications: usesUserApplications)
                ?? InstallResult(outcome: .failed(.copy), destinationURL: nil)
            DispatchQueue.main.async { [weak self] in
                self?.showInstallResult(result, for: candidate, revealingApp: revealsApp)
            }
        }
    }

    private func showInstallResult(_ result: InstallResult, for candidate: Candidate, revealingApp: Bool) {
        hideProgress()
        let revealURL = revealingApp && result.outcome.isInstalled ? result.destinationURL : nil
        present(result: result, candidate: candidate) { [weak self] in
            if let revealURL {
                NSWorkspace.shared.activateFileViewerSelecting([revealURL])
            }
            self?.finishCurrentCandidate()
        }
    }

    /// Copying and verifying take a few seconds with nothing else on screen,
    /// which reads as a failure. A quiet floating card keeps the wait honest.
    private func showProgress(for candidate: Candidate, strings: DiskImageInstallerStrings) {
        let host = NSHostingController(rootView: DiskImageInstallProgressView(
            icon: NSWorkspace.shared.icon(forFile: candidate.appURL.path),
            message: String(format: strings.installingFormat, candidate.displayName)))
        host.view.layoutSubtreeIfNeeded()
        let size = host.view.fittingSize

        let panel = progressPanel ?? Self.makeProgressPanel()
        progressPanel = panel
        panel.contentViewController = host
        let screen = NSScreen.pointerVisibleFrame
        panel.setFrame(NSRect(x: (screen.midX - size.width / 2).rounded(),
                              y: (screen.maxY - size.height - 24).rounded(),
                              width: size.width,
                              height: size.height),
                       display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private func hideProgress() {
        progressPanel?.orderOut(nil)
        progressPanel?.contentViewController = nil
    }

    private static func makeProgressPanel() -> NSPanel {
        let panel = OverlayPanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return panel
    }

    private func finishCurrentCandidate() {
        promptActive = false
        presentNextCandidate()
    }

    private func install(_ candidate: Candidate, trashingDownload: Bool,
                         useUserApplications: Bool) -> InstallResult {
        let domain = DiskImageInstallerSupport.applicationsDomain(useUserApplications: useUserApplications)
        guard let directory = try? FileManager.default.url(
            for: .applicationDirectory, in: domain, appropriateFor: nil, create: true),
              let target = DiskImageInstallerSupport.destinationURL(for: candidate.appURL, applicationsURL: directory)
        else { return InstallResult(outcome: .failed(.copy), destinationURL: nil) }

        // Repeat the destination check after verification. The other Applications
        // directory could have gained a copy while the image was being staged.
        func conflict() -> InstallResult? {
            guard let locations = DiskImageInstallerSupport.collisionURLs(
                for: candidate.appURL, useUserApplications: useUserApplications, fileManager: .default),
                  locations.contains(target) else {
                return InstallResult(outcome: .failed(.copy), destinationURL: nil)
            }
            if locations.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                return InstallResult(outcome: .failed(.alreadyInstalled), destinationURL: target)
            }
            return nil
        }
        if let initial = conflict() { return initial }
        let outcome = Self.publish(candidate.appURL, to: target, conflict: { conflict()?.outcome }) {
            Self.finishInstallation(candidate, discardImage: trashingDownload)
        }
        return InstallResult(outcome: outcome, destinationURL: target)
    }

    private static func publish(_ app: URL, to target: URL, conflict: () -> InstallOutcome?,
                                finish: () -> InstallOutcome) -> InstallOutcome {
        let files = FileManager.default
        do {
            let scratch = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: target.deletingLastPathComponent(), create: true)
            defer { try? files.removeItem(at: scratch) }
            let copy = scratch.appendingPathComponent(app.lastPathComponent, isDirectory: true)
            // Avoid translocation of the installed bundle. Assess the staged
            // copy here before it can reach either Applications directory.
            let arguments = ["--rsrc", "--extattr", "--acl", "--noqtn", app.path, copy.path]
            guard run("/usr/bin/ditto", arguments: arguments).status == 0,
                  validBundle(at: copy) else { return .failed(.copy) }
            guard gatekeeperAccepts(copy) else { return .failed(.verification) }
            if let error = conflict() { return error }
            try files.moveItem(at: copy, to: target)
            return finish()
        } catch { return .failed(.copy) }
    }

    private static func finishInstallation(_ candidate: Candidate, discardImage: Bool) -> InstallOutcome {
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: candidate.mountURL) }
        catch { return .installedKeepingMount }
        if !discardImage { return .installed(downloadTrashed: false) }
        let image = candidate.imageURL
        guard fileIdentity(at: image) == candidate.imageIdentity else { return .installedKeepingDownload }
        do {
            try FileManager.default.trashItem(at: image, resultingItemURL: nil)
            return .installed(downloadTrashed: true)
        } catch { return .installedKeepingDownload }
    }

    private func present(result: InstallResult, candidate: Candidate,
                         completion: @escaping () -> Void) {
        let strings = FeatureStrings.diskImageInstaller(L10n.shared.language)
        let alert = NSAlert()
        let folder = result.destinationURL?.deletingLastPathComponent().path == "/Applications"
            ? strings.applicationsFolder : strings.userApplicationsFolder
        alert.icon = NSWorkspace.shared.icon(forFile: result.destinationURL?.path
                                              ?? candidate.appURL.path)
        switch result.outcome {
        case let .installed(downloadTrashed):
            alert.messageText = strings.installedTitle
            alert.informativeText = String(format: downloadTrashed
                                               ? strings.installedBodyFormat
                                               : strings.installedKeptDownloadBodyFormat,
                                           candidate.displayName, folder)
        case .installedKeepingMount:
            alert.alertStyle = .warning
            alert.messageText = strings.installedTitle
            alert.informativeText = String(format: strings.installedKeepingMountBodyFormat,
                                           candidate.displayName, folder)
        case .installedKeepingDownload:
            alert.alertStyle = .warning
            alert.messageText = strings.installedTitle
            alert.informativeText = String(format: strings.installedKeepingDownloadBodyFormat,
                                           candidate.displayName, folder)
        case let .failed(failure):
            alert.alertStyle = .warning
            alert.messageText = strings.failedTitle
            switch failure {
            case .alreadyInstalled:
                alert.informativeText = String(format: strings.alreadyInstalledBodyFormat,
                                               candidate.displayName)
            case .verification:
                alert.informativeText = strings.verificationFailedBody
            case .copy:
                alert.informativeText = strings.failedBody
            }
        }
        // Not runModal either: this runs inside the hop after the install.
        NonModalAlert.present(alert) { _ in completion() }
    }

    private static func validBundle(at appURL: URL) -> Bool {
        guard let bundle = Bundle(url: appURL),
              let executableURL = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executableURL.path)
        else { return false }
        let root = appURL.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let executable = executableURL.standardizedFileURL.resolvingSymlinksInPath().path
        return executable.hasPrefix(root)
    }

    private static func gatekeeperAccepts(_ appURL: URL) -> Bool {
        let signature = run("/usr/bin/codesign",
                            arguments: ["--verify", "--deep", "--strict", appURL.path])
        guard signature.status == 0 else { return false }
        let status = run("/usr/sbin/spctl", arguments: ["--status"])
        if String(data: status.output, encoding: .utf8)?.localizedCaseInsensitiveContains("disabled") == true {
            return true
        }
        return run("/usr/sbin/spctl", arguments: ["-a", "-t", "exec", appURL.path]).status == 0
    }

    private static func fileIdentity(at url: URL) -> FileIdentity? {
        var info = stat()
        guard url.path.withCString({ lstat($0, &info) }) == 0,
              (info.st_mode & S_IFMT) == S_IFREG
        else { return nil }
        return FileIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    private static func run(_ executable: String, arguments: [String]) -> CommandResult {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return CommandResult(status: -1, output: Data())
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CommandResult(status: process.terminationStatus, output: data)
    }
}

private struct DiskImageInstallProgressView: View {
    let icon: NSImage
    let message: String

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                ProgressView()
                    .progressViewStyle(.linear)
                    .controlSize(.small)
            }
            .frame(width: 220, alignment: .leading)
        }
        .padding(14)
        .background(HUDBackdrop(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
    }
}

private final class DiskImageInstallDestinationPrompt: NSObject {
    let alert: NSAlert
    let strings: DiskImageInstallerStrings
    let displayName: String

    init(alert: NSAlert, strings: DiskImageInstallerStrings, displayName: String) {
        self.alert = alert
        self.strings = strings
        self.displayName = displayName
    }

    @objc func updateDestination(_ sender: NSButton) {
        let folder = sender.state == .on ? strings.userApplicationsFolder : strings.applicationsFolder
        alert.informativeText = String(format: strings.promptBodyFormat, displayName, folder)
        // The alert keeps the height it was laid out with, and the home-folder
        // wording can need one more line than the default one, which would cut
        // its last line off. Lay the alert out again for the longer wording,
        // keeping the bottom edge in place so the options stay under the
        // pointer; the shorter wording simply leaves that line blank.
        guard sender.state == .on, alert.window.isVisible else { return }
        let window = alert.window
        let bottom = window.frame.minY
        alert.layout()
        var frame = window.frame
        frame.origin.y = bottom
        window.setFrame(frame, display: true)
    }
}
