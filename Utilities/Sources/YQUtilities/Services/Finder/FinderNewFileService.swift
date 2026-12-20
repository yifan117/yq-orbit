// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Recheck configuration when presenting a destination picker.

import AppKit
import FinderSync
import Carbon
import Security

/// No watcher or polling is needed: Finder invokes the feature on demand.
enum FinderNewFileService {
    private static var replayGuard = FinderNewFileReplayGuard()
    private static let io = FinderNewFileIO()
    // Main-thread state: don't accept a queued Finder action while permissions
    // or the app itself are being removed.
    private static var tearingDown = false
    private static var quitting = false
    private static var destinationPanel: NSOpenPanel?

    static var enabled: Bool {
        !tearingDown && AppFeature.finderNewFile.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.finderNewFileEnabled)
    }

    static var items: [FinderNewFileItem] { configuredItems() }

    static func configuredItems(raw: String? = nil, defaults: UserDefaults = .standard) -> [FinderNewFileItem] {
        FinderNewFileItem.items(raw ?? defaults.string(forKey: DefaultsKey.finderNewFileItems) ?? "",
            legacySelection: defaults.string(forKey: DefaultsKey.finderNewFileKinds),
            legacyCustom: defaults.string(forKey: DefaultsKey.finderNewFileCustomItems) ?? "[]")
    }

    static func syncWithPreferences() {
        publish(enabled: enabled)
    }

    static func suspend() {
        publish(enabled: false)
    }

    static func beginSystemTeardown() {
        tearingDown = true
        io.suspend()
        suspend()
    }

    static func endSystemTeardown() {
        tearingDown = false
        io.resume()
        syncWithPreferences()
    }

    /// Called on the teardown worker after admission has stopped. A file
    /// write already in progress may finish before permissions/data are removed.
    static func waitForPendingIO() { io.waitUntilIdle() }

    // Normal quit differs from a permission reset: accepted requests keep
    // their generation and finish, but new work cannot enter. Do not hide
    // the persisted menu: the extension can launch the host again later.
    static func beginTermination() -> Bool {
        quitting = true
        cancelDestinationPanel()
        return !io.isIdle
    }

    static func finishPendingIOBeforeTermination(_ completion: @escaping () -> Void) {
        io.whenIdle(completion)
    }

    static func cancelTermination() { quitting = false }

    static var acceptsTemplateEdits: Bool { io.ticket != nil }
    static var acceptsNewWork: Bool { !quitting && acceptsTemplateEdits }

    static func removeTemplate(_ template: FinderNewFileItem.Template) {
        io.enqueue { FinderNewFileTemplateStore.remove(template) }
    }

    static func importTemplate(_ source: URL,
                               completion: @escaping (Result<FinderNewFileItem.Template, Error>) -> Void) {
        typealias Import = Result<FinderNewFileItem.Template, Error>
        let cancelled = Import.failure(CocoaError(.userCancelled))
        guard acceptsNewWork, let ticket = io.ticket else { return completion(cancelled) }

        func readTemplate() -> Import {
            guard io.isCurrent(ticket) else { return cancelled }
            return Result { try FinderNewFileTemplateStore.importFile(source) }
        }

        // Revocation can race the file operation. Queue cleanup before
        // notifying the caller so the IO group also tracks that cleanup.
        io.enqueue(readTemplate) { result in
            if io.isCurrent(ticket) {
                completion(result)
            } else {
                if case let .success(orphan) = result { removeTemplate(orphan) }
                completion(cancelled)
            }
        }
    }

    /// Finder Sync enablement is a PlugInKit user election, not a TCC grant.
    /// Only an explicit Clear all permissions/uninstall may change it.
    static func clearExtensionPermission() -> Bool {
        #if YQUTILITIES_DEVELOPMENT
        let id = "com.yqsoftware.utilities.dev.finder-new-file"
        #else
        let id = "com.yqsoftware.utilities.finder-new-file"
        #endif
        // Use the exact identifier and verify the system election, rather
        // than relying on a potentially stale FinderSync enablement query.
        let ignored = FinderNewFileExtensionElection.ensureIgnored(identifier: id) { arguments in
            let result = Shell.run("/usr/bin/pluginkit", arguments)
            if result.status != 0 {
                NSLog("YQUtilities Finder extension reset failed (%d): %@", result.status, result.output)
            }
            return result
        }
        NSLog("YQUtilities Finder extension reset for %@: %@", id, ignored ? "confirmed" : "unconfirmed")
        return ignored
    }

    private static func publish(enabled: Bool) {
        if !enabled { cancelDestinationPanel() }
        let language = L10n.shared.language
        let strings = FeatureStrings.finderNewFile(language)
        let snapshot = FinderNewFileSnapshot(enabled: enabled, language: language.rawValue,
            entries: enabled ? items.filter(\.isEnabled).map { $0.menuItem(strings) } : [])
        do { try FinderNewFileExchange.publish(snapshot) }
        catch { NSLog("YQUtilities Finder menu preferences could not be shared: %@", error.localizedDescription) }
    }

    /// Reports the system's enablement state, not whether Finder has launched the extension process.
    static var extensionEnabled: Bool { FIFinderSyncController.isExtensionEnabled }

    static func openExtensionSettings() {
        FIFinderSyncController.showExtensionManagementInterface()
    }

    /// Capture the OS sender synchronously, before leaving the Apple event.
    static func handleOpenURLs(_ urls: [URL]) {
        guard !quitting, enabled else { return }
        let requests = urls.compactMap { FinderNewFileRequest.decode($0) }
        guard !requests.isEmpty else { return }
        guard FinderNewFileSender.isEmbeddedExtension() else {
            NSLog("YQUtilities Finder New File: rejected unauthenticated Apple event")
            return
        }
        // Register authenticated requests before a subsequent quit can close
        // admission. Only the small preflight runs in the Apple event callback.
        for request in requests { handle(request) }
    }

    private static func handle(_ request: FinderNewFileRequest) {
        guard let item = requestedItem(for: request) else { return }
        // Consume a validated request once, even if I/O has just suspended.
        guard replayGuard.accept(request), let ticket = io.ticket else { return }
        switch request.directory {
        case let directory?: enqueueCreation(of: item, in: directory, ticket: ticket)
        case nil: chooseDirectory(for: item, ticket: ticket)
        }
    }

    private static func requestedItem(for request: FinderNewFileRequest) -> FinderNewFileItem? {
        guard !quitting, enabled, extensionEnabled else { return nil }
        guard let id = request.customID ?? request.kind?.itemID else { return nil }
        return items.first { $0.id == id && $0.isEnabled }
    }

    private static func cancelDestinationPanel() {
        let panel = destinationPanel
        destinationPanel = nil
        if panel?.isVisible == true { panel?.cancel(nil) }
    }

    private static func chooseDirectory(for item: FinderNewFileItem, ticket: UUID) {
        cancelDestinationPanel()
        let panel = NSOpenPanel()
        destinationPanel = panel
        let strings = FeatureStrings.finderNewFile(L10n.shared.language)
        panel.title = strings.title
        panel.prompt = strings.create
        panel.message = item.outputName
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        // The front Finder window may have changed since its toolbar was
        // clicked. Use its folder only as a suggestion for the user's choice.
        DispatchQueue.global(qos: .userInitiated).async {
            let suggestedPath = FinderBridge.insertionLocationPath(requestPermission: false)
            FinderNewFileIO.onMain {
                present(panel, for: item, ticket: ticket, suggestion: suggestedPath)
            }
        }
    }

    private static func present(_ panel: NSOpenPanel, for item: FinderNewFileItem,
                                ticket: UUID, suggestion: String?) {
        guard panel === destinationPanel else { return }
        guard !quitting && io.isCurrent(ticket) && configured(item) else {
            cancelDestinationPanel()
            return
        }
        if let suggestion { panel.directoryURL = URL(fileURLWithPath: suggestion, isDirectory: true) }
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak panel] result in
            guard let panel, panel === destinationPanel else { return }
            destinationPanel = nil
            guard result == .OK, let folder = panel.url, !quitting,
                  FinderNewFileRequest.isLocalDirectoryURL(folder) else { return }
            enqueueCreation(of: item, in: folder, ticket: ticket)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private static func configured(_ item: FinderNewFileItem) -> Bool {
        enabled && extensionEnabled && items.contains(item)
    }

    private static func enqueueCreation(of item: FinderNewFileItem, in directory: URL, ticket: UUID) {
        // The immutable request and item travel together. Before starting
        // I/O, recheck the main-thread configuration: a waiting request must
        // not run after disablement, editing or a permission reset.
        io.enqueueCreation(in: directory, ticket: ticket, isConfigured: {
            configured(item)
        }) { directory in
            do {
                _ = try FinderNewFileCreator.create(item, in: directory,
                    templateDirectory: FinderNewFileTemplateStore.directory,
                    bundledTemplates: Bundle.main.resourceURL?.appendingPathComponent("FinderNewFileTemplates", isDirectory: true))
            } catch {
                // Do not open a new modal alert while AppKit is quitting.
                NSLog("YQUtilities Finder New File: creation failed: %@", error.localizedDescription)
                FinderNewFileIO.onMain {
                    guard !quitting, io.isCurrent(ticket), enabled else { return }
                    showCreationError(error, directory: directory)
                }
            }
        }
    }

    private static func showCreationError(_ error: Error, directory: URL) {
        let strings = FeatureStrings.finderNewFile(L10n.shared.language)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = strings.error
        alert.informativeText = directory.path + "\n\n" + error.localizedDescription
        alert.addButton(withTitle: strings.cancel)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

}

/// Authenticate the sender while AppKit is still handling the Apple event.
/// A bundle identifier or a PID supplied in a URL is not proof of identity.
/// The read-only sender audit token is supplied by the OS, and the running
/// code must match the exact signed extension embedded in this installation.
/// This works with stable local, ad-hoc and Developer ID signatures alike.
enum FinderNewFileSender {
    static func isEmbeddedExtension() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let token = event.attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data,
              token.count == 32,
              let plugIns = Bundle.main.builtInPlugInsURL else { return false }
        let extensionURL = plugIns.appendingPathComponent("YQUtilitiesFinderNewFile.appex", isDirectory: true)
        let flags = SecCSFlags(rawValue: 0)
        var expected: SecStaticCode?
        guard SecStaticCodeCreateWithPath(extensionURL as CFURL, flags, &expected) == errSecSuccess,
              let expected,
              SecStaticCodeCheckValidity(expected, flags, nil) == errSecSuccess else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(expected, SecCSFlags(rawValue: kSecCSSigningInformation),
                                             &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              !hash.isEmpty else { return false }
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(("cdhash H\"\(hex)\"" as CFString), flags, &requirement) == errSecSuccess,
              let requirement else { return false }
        var sender: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, flags, &sender) == errSecSuccess,
              let sender else { return false }
        return SecCodeCheckValidity(sender, flags, requirement) == errSecSuccess
    }
}
