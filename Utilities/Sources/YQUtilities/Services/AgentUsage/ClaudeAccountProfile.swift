// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Separate bounded group listing from child profile checks.
// YQ modification 2026-12-20: Separate metadata validation from descriptor checks and prioritise direct profiles.

import Darwin
import Foundation

/// A Claude Code configuration directory, already set up by its owner.
/// An empty path keeps Claude's usual login: explicitly setting its default
/// directory would select a different Keychain entry and .claude.json file.
struct ClaudeAccountProfile: Equatable, Identifiable {
    var directory = ""
    var id: String { directory }
    var isDefault: Bool { directory.isEmpty }

    struct Identity: Equatable {
        let account: String?
        let email: String?
        let organization: String?
    }

    struct Reading: Equatable {
        var identity: Identity?
        var plan: AgentPlan?
        var usageFetched: Date?
        var rejected = false
        fileprivate var version: FileVersion?
    }

    /// Compare the actual file descriptor, including replacements and
    /// permission changes that preserve the content modification date.
    struct FileVersion: Equatable {
        private let device: dev_t
        private let inode: ino_t
        private let modifiedSeconds, modifiedNanoseconds: Int
        private let changedSeconds, changedNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    static func selected(in defaults: UserDefaults = .standard) -> Self {
        Self(directory: defaults.string(forKey: DefaultsKey.notchAgentsClaudeProfile) ?? "")
    }

    func configurationURL(home: URL) -> URL {
        isDefault ? home.appending(path: ".claude", directoryHint: .isDirectory)
            : URL(fileURLWithPath: directory, isDirectory: true)
    }

    func profileURL(home: URL) -> URL {
        (isDefault ? home : configurationURL(home: home)).appending(path: ".claude.json")
    }

    /// Hold the verified directory open so a rename cannot redirect a lookup
    /// or an enumeration through a replacement link.
    private static func openDirectory(_ path: String, in parent: Int32 = AT_FDCWD, listing: Bool = false) -> Int32? {
        let mode = listing ? O_RDONLY : O_EVTONLY
        let fd = openat(parent, path, mode | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// The home itself may have a symlink in its path. Only resolve that
    /// trusted prefix and keep the original spelling for CLAUDE_CONFIG_DIR.
    private static func openGroup(_ name: String, home: URL, listing: Bool) -> Int32? {
        guard let root = openDirectory(home.resolvingSymlinksInPath().path) else { return nil }
        defer { close(root) }
        return openDirectory(name, in: root, listing: listing)
    }

    private func openMetadataDirectory(home: URL) -> Int32? {
        if isDefault { return Self.openDirectory(home.resolvingSymlinksInPath().path) }

        // Reject traversal before URL processing can normalise it away.
        let bytes = directory.utf8
        guard directory.hasPrefix("/"), bytes.count <= 4_096, !bytes.contains(0),
              directory.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }) else { return nil }
        let folder = configurationURL(home: home)
        let parent = folder.deletingLastPathComponent()
        let groupName = parent.lastPathComponent
        let base: Int32
        let name: String
        if groupName.hasPrefix(".claude-"), parent.deletingLastPathComponent().path == home.path {
            // Reopen the group under the trusted home even without picker discovery.
            guard let group = Self.openGroup(groupName, home: home, listing: false) else { return nil }
            base = group
            name = folder.lastPathComponent
        } else {
            guard folder.path != "/" else { return nil }
            base = AT_FDCWD
            name = folder.path
        }
        defer { if base != AT_FDCWD { close(base) } }
        guard let fd = Self.openDirectory(name, in: base) else { return nil }
        if base == AT_FDCWD, folder.resolvingSymlinksInPath() == home.resolvingSymlinksInPath() {
            close(fd)
            return nil
        }
        return fd
    }

    private static func isProfile(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_uid == getuid()
            && info.st_mode & 0o022 == 0 && info.st_nlink == 1
    }

    private static func hasProfile(in folder: Int32) -> Bool {
        var info = stat()
        return fstatat(folder, ".claude.json", &info, AT_SYMLINK_NOFOLLOW) == 0 && isProfile(info)
    }

    /// Never silently fall back to the default account if a chosen folder
    /// disappears. Only metadata is inspected; credentials belong to Claude.
    func isAvailable(home: URL) -> Bool {
        guard !isDefault else { return true }
        guard let folder = openMetadataDirectory(home: home) else { return false }
        defer { close(folder) }
        return Self.hasProfile(in: folder)
    }

    func logURLs(home: URL) -> [URL] {
        guard isAvailable(home: home) else { return [] }
        let folders = isDefault ? [home.appending(path: ".claude"), home.appending(path: ".config/claude")]
            : [configurationURL(home: home)]
        return folders.map { $0.appending(path: "projects", directoryHint: .isDirectory) }
    }

    /// Only account metadata and the usage timestamp survive decoding, in
    /// memory. No email, account identifier or token enters the usage archive.
    func read(home: URL, reusing cached: Reading? = nil) -> Reading {
        let limit = 4 << 20
        let rejected = Reading(rejected: true)
        guard let folder = openMetadataDirectory(home: home) else { return rejected }
        defer { close(folder) }
        var info = stat()
        guard fstatat(folder, ".claude.json", &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            // Desktop can be the only source when the default login is absent.
            return errno == ENOENT && isDefault ? Reading() : rejected
        }
        guard Self.isProfile(info) else { return rejected }
        // The picker reads metadata after discovery. Revalidate the file
        // actually opened instead of following a path that could have changed.
        let fd = openat(folder, ".claude.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return rejected }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, Self.isProfile(info), info.st_size <= limit else { return rejected }
        let version = FileVersion(info)
        if let cached, cached.version == version { return cached }
        guard let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: limit + 1),
              data.count == info.st_size, data.count <= limit else { return rejected }
        return Self.metadata(data, version: version)
    }

    private static func metadata(_ data: Data, version: FileVersion) -> Reading {
        let invalid = Reading(rejected: true, version: version)
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return invalid }
        var reading = Reading(version: version)
        if let usage = fields["cachedUsageUtilization"] as? [String: Any],
           let stamp = usage["fetchedAtMs"] as? NSNumber, CFGetTypeID(stamp) != CFBooleanGetTypeID(),
           stamp.doubleValue.isFinite, stamp.doubleValue > 0 {
            reading.usageFetched = Date(timeIntervalSince1970: stamp.doubleValue / 1000)
        }
        // Missing and null mean signed out. An unrecognised account must
        // invalidate the entire reading, including any usage timestamp.
        guard let value = fields["oauthAccount"], !(value is NSNull) else { return reading }
        guard let account = value as? [String: Any] else { return invalid }
        let tier = account["organizationRateLimitTier"] as? String ?? account["userRateLimitTier"] as? String
        reading.plan = AgentPlans.claude(organizationType: account["organizationType"] as? String, rateLimitTier: tier)
        reading.identity = Identity(account: text(account["accountUuid"]), email: text(account["emailAddress"]),
                                    organization: text(account["organizationUuid"]))
        return reading
    }

    func name(defaultName: String) -> String {
        guard !isDefault else { return defaultName }
        let name = URL(fileURLWithPath: directory).lastPathComponent
        return String((name.hasPrefix(".claude-") ? String(name.dropFirst(8)) : name).prefix(80))
    }

    /// Common profile locations only; arbitrary folders are chosen explicitly.
    static func discover(home: URL) -> [Self] {
        let capacity = 32
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        var candidates = names.filter { $0 == ".claude" || $0.hasPrefix(".claude-") }
        candidates.append(".config/claude")
        var groups: [URL] = []
        var result: [Self] = []
        for name in candidates.sorted().prefix(capacity) {
            let url = home.appending(path: name, directoryHint: .isDirectory)
            let profile = Self(directory: url.path)
            if profile.isAvailable(home: home) { result.append(profile) }
            if name.hasPrefix(".claude-") { groups.append(url) }
        }
        // Direct choices reserve slots before any one group can fill the list.
        for group in groups {
            let available = capacity - result.count
            guard available > 0 else { break }
            result.append(contentsOf: grouped(in: group, home: home, limit: available))
        }
        result.sort { $0.directory < $1.directory }
        return result
    }

    private static func grouped(in folder: URL, home: URL, limit: Int) -> [Self] {
        guard let fd = openGroup(folder.lastPathComponent, home: home, listing: true) else { return [] }
        // Only an absent marker permits a search. A link, invalid profile
        // or lookup error must never turn an account into a group.
        var info = stat()
        guard fstatat(fd, ".claude.json", &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
              let stream = fdopendir(fd) else { close(fd); return [] }
        defer { closedir(stream) }
        guard let names = groupCandidates(stream) else { return [] }
        var profiles: [Self] = []
        for name in names.sorted() {
            guard let fd = openDirectory(name, in: dirfd(stream)) else { continue }
            defer { close(fd) }
            if hasProfile(in: fd) {
                let url = folder.appending(path: name, directoryHint: .isDirectory)
                profiles.append(Self(directory: url.path))
                if profiles.count == limit { break }
            }
        }
        return profiles
    }

    // Include hidden and non-directory entries in the work limit. Never return a partial listing.
    private static func groupCandidates(_ stream: UnsafeMutablePointer<DIR>) -> [String]? {
        var names: [String] = []
        var visited = 0
        repeat {
            errno = 0
            guard let pointer = readdir(stream) else { return errno == 0 ? names : nil }
            var entry = pointer.pointee
            let size = Int(entry.d_namlen)
            let name = withUnsafeBytes(of: &entry.d_name) { String(bytes: $0.prefix(size), encoding: .utf8) }
            if name == "." || name == ".." { continue }
            visited += 1
            guard visited <= 128 else { return nil }
            guard let name, !name.hasPrefix(".") else { continue }
            switch Int32(entry.d_type) {
            case DT_UNKNOWN, DT_DIR: names.append(name)
            default: continue
            }
        } while true
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let clean = value.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : String(clean.prefix(254))
    }
}
