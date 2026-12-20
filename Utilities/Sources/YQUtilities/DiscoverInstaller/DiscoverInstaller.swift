// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

struct DiscoverInstaller: Sendable {
    enum Action: String, Identifiable, Sendable {
        case install = "Install", update = "Update", open = "Open", uninstall = "Uninstall"
        var id: String { rawValue }
    }

    struct Request: Sendable {
        let action: Action
        let app: DiscoverApp
        let installed: DiscoverIdentity?
        let catalogue: DiscoverCatalogue?
        var release: DiscoverRelease? { catalogue?.releases.first { $0.app == app } }
    }

    enum Phase: String, Sendable {
        case checking = "Checking this Mac…", downloading = "Downloading…", verifying = "Verifying…"
        case finishing = "Finishing…", opening = "Opening…", removing = "Moving to Bin…"
        var cancellable: Bool { self == .checking || self == .downloading || self == .verifying }
    }

    let applications: URL
    let catalogueURL: URL?
    let publicKey: Data?
    var fetch: DiscoverFetch
    var signature: @Sendable (URL, DiscoverApp) throws -> Void
    var assess: @Sendable (URL) throws -> Void
    var space: @Sendable (URL) throws -> Int64
    var duplicate: @Sendable (DiscoverApp, URL) -> Bool
    var running: @Sendable (DiscoverApp) -> Bool
    var launch: @Sendable (URL) async throws -> Void
    var trash: @Sendable (URL) throws -> Void

    // On first open macOS may run the exact app through a read-only nullfs
    // mount. Check the mount source and directory identity, not a path pattern.
    static func openedTarget(_ opened: URL?, expected: URL) -> Bool {
        guard let opened, opened.isFileURL, expected.isFileURL else { return false }
        let actual = opened.standardizedFileURL.path
        let target = expected.standardizedFileURL.path
        if actual == target { return true }
        let fd = open(actual, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var mount = statfs()
        var origin = stat()
        var launched = stat()
        guard fstatfs(fd, &mount) == 0, mount.f_flags & UInt32(MNT_RDONLY) != 0,
              fstat(fd, &launched) == 0, lstat(target, &origin) == 0,
              origin.st_mode & S_IFMT == S_IFDIR,
              origin.st_ino == launched.st_ino, origin.st_uid == launched.st_uid else { return false }
        let kind = withUnsafeBytes(of: mount.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let source = withUnsafeBytes(of: mount.f_mntfromname) { Array($0.prefix { $0 != 0 }) }
        guard kind == "nullfs" else { return false }
        return matchesMountSource(source, expected: expected)
    }

    // Foundation can shorten /private/tmp to /tmp when standardising.
    // The mount reports the physical path. Resolve just the parent so a
    // replacement link at the app itself can never qualify.
    static func matchesMountSource(_ source: [UInt8], expected: URL) -> Bool {
        guard let parent = realpath(expected.deletingLastPathComponent().path, nil) else { return false }
        defer { free(parent) }
        let physical = String(cString: parent) + "/" + expected.lastPathComponent
        return source.elementsEqual(physical.utf8)
    }

    static func production() -> Self {
        let info = Bundle.main.infoDictionary ?? [:]
        let team = info["DiscoverDeveloperTeam"] as? String ?? ""
        return Self(
            applications: FileManager.default.homeDirectoryForCurrentUser
                .resolvingSymlinksInPath().appendingPathComponent("Applications", isDirectory: true),
            catalogueURL: (info["DiscoverCatalogueURL"] as? String).flatMap(URL.init(string:)),
            publicKey: team.wholeMatch(of: #/[A-Z0-9]{10}/#) == nil ? nil :
                (info["DiscoverCataloguePublicKey"] as? String).flatMap { Data(base64Encoded: $0) },
            fetch: { try await DiscoverNetwork.fetch($0, limit: $1) },
            signature: { try DiscoverTrust.checkSignature($0, app: $1, team: team) },
            assess: { try DiscoverTrust.gatekeeper($0) },
            space: { url in
                let values = try FileManager.default.attributesOfFileSystem(forPath: url.path)
                return (values[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            },
            duplicate: { app, target in
                let system = URL(fileURLWithPath: "/Applications").appendingPathComponent(app.filename)
                if FileManager.default.fileExists(atPath: system.path) { return true }
                return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: app.bundleID).contains {
                    !Self.openedTarget($0, expected: target) && FileManager.default.fileExists(atPath: $0.path)
                }
            },
            running: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty },
            launch: { url in
                let opened = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                guard Self.openedTarget(opened.bundleURL, expected: url) else { throw DiscoverFailure.launch }
            },
            trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        )
    }

    func catalogue() async throws -> DiscoverCatalogue? {
        guard let catalogueURL, let publicKey else { return nil }
        try DiscoverNetwork.validate(catalogueURL)
        let data = try await fetch(catalogueURL, 65536)
        return try DiscoverCatalogue.read(data, key: publicKey)
    }

    private func checkRoot(create: Bool = false) throws -> ino_t {
        if create && mkdir(applications.path, 0o700) != 0 && errno != EEXIST { throw DiscoverFailure.permission }
        var info = stat()
        guard lstat(applications.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
              applications.resolvingSymlinksInPath().path == applications.path else {
            throw DiscoverFailure.permission
        }
        return info.st_ino
    }

    private func destination(_ app: DiscoverApp) -> URL {
        applications.appendingPathComponent(app.filename, isDirectory: true)
    }

    private func receipt(_ app: DiscoverApp, _ identity: DiscoverIdentity) -> String {
        "\(app.bundleID):\(identity.build):\(identity.inode)"
    }

    func installed(_ app: DiscoverApp) throws -> DiscoverIdentity? {
        _ = try checkRoot()
        let target = destination(app)
        var info = stat()
        if lstat(target.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw DiscoverFailure.permission
        }
        guard let identity = try? DiscoverIdentity.read(target, app: app),
              DiscoverTrust.attribute(target, DiscoverTrust.receipt) == receipt(app, identity) else {
            throw DiscoverFailure.occupied
        }
        try signature(target, app)
        return identity
    }

    func inventory() async -> [DiscoverApp: DiscoverIdentity] {
        var result = [DiscoverApp: DiscoverIdentity]()
        for app in DiscoverApp.allCases { result[app] = try? installed(app) }
        return result
    }

    func perform(_ request: Request, progress: @Sendable (Phase) async -> Void) async throws {
        do {
            try await transact(request, progress: progress)
        } catch let error as DiscoverFailure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch is URLError {
            throw DiscoverFailure.transfer
        } catch {
            let failure = error as NSError
            if (failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteOutOfSpaceError) ||
                (failure.domain == NSPOSIXErrorDomain && failure.code == ENOSPC) { throw DiscoverFailure.space }
            throw DiscoverFailure.permission
        }
    }

    private func transact(_ request: Request, progress: @Sendable (Phase) async -> Void) async throws {
        let app = request.app
        let target = destination(app)
        let fm = FileManager.default
        try Task.checkCancellation()
        guard (request.action == .install) == (request.installed == nil) else { throw DiscoverFailure.changed }
        if request.action == .install || request.action == .update {
            guard let catalogue = request.catalogue, catalogue.current,
                  catalogue.verifiedKey == publicKey, request.release != nil else {
                throw DiscoverFailure.unavailable
            }
        }
        let root = try checkRoot(create: request.action == .install)
        let descriptor = open(applications.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw DiscoverFailure.permission }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_ino == root else { throw DiscoverFailure.changed }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw DiscoverFailure.busy }

        func recheck() throws {
            guard try checkRoot() == root, try installed(app) == request.installed else {
                throw DiscoverFailure.changed
            }
            if request.action != .open && running(app) { throw DiscoverFailure.running }
        }
        try recheck()
        switch request.action {
        case .open:
            await progress(.opening)
            try Task.checkCancellation()
            try assess(target)
            try recheck()
            do { try await launch(target) } catch { throw DiscoverFailure.launch }
            return
        case .uninstall:
            await progress(.removing)
            try Task.checkCancellation()
            try recheck()
            try trash(target)
            return
        case .install, .update:
            break
        }

        guard let release = request.release, request.catalogue?.current == true else {
            throw DiscoverFailure.unavailable
        }
        if let old = request.installed, release.build <= old.build { throw DiscoverFailure.changed }
        try release.checkCompatibility()
        guard !duplicate(app, target) else { throw DiscoverFailure.occupied }
        guard try space(applications) >= Int64(release.bytes) * 2 + 16 * 1024 * 1024 else {
            throw DiscoverFailure.space
        }
        try Task.checkCancellation()
        await progress(.downloading)
        let bytes = try await fetch(release.url, release.bytes)
        try Task.checkCancellation()
        await progress(.verifying)
        try release.verify(bytes)
        try recheck()
        let stageName = ".Orbit-Discover-" + UUID().uuidString
        let stage = applications.appendingPathComponent(stageName, isDirectory: true)
        guard mkdirat(descriptor, stageName, 0o700) == 0 else { throw DiscoverFailure.permission }
        var stageInfo = stat()
        guard fstatat(descriptor, stageName, &stageInfo, AT_SYMLINK_NOFOLLOW) == 0,
              stageInfo.st_mode & S_IFMT == S_IFDIR else { throw DiscoverFailure.changed }
        func stageIntact() -> Bool {
            var current = stat()
            return (try? checkRoot()) == root &&
                fstatat(descriptor, stageName, &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                current.st_ino == stageInfo.st_ino
        }
        var keepBackup = false
        defer {
            if !keepBackup, stageIntact() { try? fm.removeItem(at: stage) }
        }
        guard stageIntact() else { throw DiscoverFailure.changed }
        let staged = stage.appendingPathComponent(app.filename, isDirectory: true)
        try DiscoverPackage.unpack(bytes, into: staged)
        let candidate = try DiscoverIdentity.read(staged, app: app, release: release)
        let quarantine = "0083;" + String(Int(Date().timeIntervalSince1970), radix: 16) + ";Orbit Utilities;" + UUID().uuidString
        try DiscoverTrust.mark(staged, DiscoverTrust.quarantine, quarantine)
        try DiscoverTrust.mark(staged, DiscoverTrust.receipt, receipt(app, candidate))
        try signature(staged, app)
        try Task.checkCancellation()
        try assess(staged)
        try recheck()
        guard request.catalogue?.current == true else { throw DiscoverFailure.unavailable }
        try Task.checkCancellation()
        await progress(.finishing)
        try Task.checkCancellation()

        guard stageIntact() else { throw DiscoverFailure.changed }
        try recheck()
        // Both names are on the same volume. An update swaps the old app
        // into staging in one operation, keeping it until all final checks pass.
        let relative = stageName + "/" + app.filename
        let update = request.installed != nil
        let flags = UInt32(update ? RENAME_SWAP : RENAME_EXCL)
        guard renameatx_np(descriptor, relative, descriptor, app.filename, flags) == 0 else {
            throw errno == EEXIST ? DiscoverFailure.occupied : DiscoverFailure.permission
        }
        do {
            if let old = request.installed {
                guard try DiscoverIdentity.read(staged, app: app) == old else { throw DiscoverFailure.changed }
            }
            guard try installed(app) == candidate,
                  DiscoverTrust.attribute(target, DiscoverTrust.quarantine) == quarantine else {
                throw DiscoverFailure.changed
            }
            try assess(target)
            guard stageIntact() else { throw DiscoverFailure.changed }
        } catch {
            var current = stat()
            guard stageIntact(), fstatat(descriptor, app.filename, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_ino == candidate.inode,
                  renameatx_np(descriptor, app.filename, descriptor, relative, flags) == 0 else {
                keepBackup = true
                throw DiscoverFailure.rollback
            }
            throw error
        }
    }
}
