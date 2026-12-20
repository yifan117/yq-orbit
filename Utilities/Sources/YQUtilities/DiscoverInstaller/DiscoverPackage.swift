// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import MachO

// A small, flat package for these two single-executable apps. There are no
// archive links, permission bits, installer scripts or extraction commands.
struct DiscoverPackage: Codable {
    struct File: Codable {
        let path: String
        let contents: Data
    }

    let files: [File]

    static func unpack(_ bytes: Data, into app: URL) throws {
        guard let package = try? JSONDecoder().decode(Self.self, from: bytes),
              (1...2048).contains(package.files.count) else { throw DiscoverFailure.archive }
        let fm = FileManager.default
        try fm.createDirectory(at: app, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for file in package.files {
            try Task.checkCancellation()
            let parts = file.path.components(separatedBy: "/")
            guard parts.first == "Contents", (2...16).contains(parts.count),
                  parts.allSatisfy({ part in
                      !part.isEmpty && part != "." && part != ".." && part.utf8.count <= 255 &&
                      part.rangeOfCharacter(from: .controlCharacters) == nil &&
                      !part.contains("\\") && !part.contains(":")
                  }) else { throw DiscoverFailure.archive }
            var directory = app
            for part in parts.dropLast() {
                directory.appendPathComponent(part, isDirectory: true)
                if mkdir(directory.path, 0o700) != 0 {
                    var info = stat()
                    guard errno == EEXIST, lstat(directory.path, &info) == 0,
                          info.st_mode & S_IFMT == S_IFDIR else { throw DiscoverFailure.archive }
                }
            }
            let output = directory.appendingPathComponent(parts.last!)
            guard access(output.path, F_OK) != 0 else { throw DiscoverFailure.archive }
            try file.contents.write(to: output, options: .withoutOverwriting)
            let executable = parts.count == 3 && parts[1] == "MacOS"
            try fm.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: output.path)
        }
    }
}

struct DiscoverIdentity: Equatable, Sendable {
    let version: String
    let build: Int
    let inode: ino_t

    static func read(_ url: URL, app: DiscoverApp, release: DiscoverRelease? = nil) throws -> Self {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw DiscoverFailure.occupied }
        let contents = url.appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Info.plist")
        guard plist.resolvingSymlinksInPath().path == plist.path,
              let data = try? Data(contentsOf: plist),
              let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              fields["CFBundleIdentifier"] as? String == app.bundleID,
              fields["CFBundlePackageType"] as? String == "APPL",
              let executable = fields["CFBundleExecutable"] as? String,
              executable.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9 ._-]*/#) != nil,
              let version = fields["CFBundleShortVersionString"] as? String,
              let buildString = fields["CFBundleVersion"] as? String,
              let build = Int(buildString), build > 0, String(build) == buildString,
              let minimum = fields["LSMinimumSystemVersion"] as? String else { throw DiscoverFailure.identity }
        _ = try DiscoverRelease.components(version)
        if let release {
            guard release.app == app, version == release.version, build == release.build,
                  minimum == release.minimumOS else { throw DiscoverFailure.identity }
        }
        let binary = contents.appendingPathComponent("MacOS").appendingPathComponent(executable)
        guard binary.resolvingSymlinksInPath().path == binary.path,
              FileManager.default.isExecutableFile(atPath: binary.path),
              ProcessInfo.processInfo.isOperatingSystemAtLeast(try DiscoverRelease.components(minimum)) else {
            throw DiscoverFailure.incompatible
        }
        try checkBinary(binary)
        return Self(version: version, build: build, inode: info.st_ino)
    }

    // Only thin arm64 macOS executables are part of this package format.
    private static func checkBinary(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
        try data.withUnsafeBytes { bytes in
            guard bytes.count >= MemoryLayout<mach_header_64>.size else { throw DiscoverFailure.incompatible }
            let header = bytes.loadUnaligned(as: mach_header_64.self)
            guard header.magic == MH_MAGIC_64, header.filetype == MH_EXECUTE,
                  header.cputype == CPU_TYPE_ARM64 else { throw DiscoverFailure.incompatible }
            var offset = MemoryLayout<mach_header_64>.size
            for _ in 0..<header.ncmds {
                guard offset + MemoryLayout<load_command>.size <= bytes.count else { break }
                let cmd = bytes.loadUnaligned(fromByteOffset: offset, as: load_command.self)
                guard cmd.cmdsize >= MemoryLayout<load_command>.size,
                      offset + Int(cmd.cmdsize) <= bytes.count else { break }
                if cmd.cmd == LC_BUILD_VERSION, cmd.cmdsize >= MemoryLayout<build_version_command>.size {
                    let version = bytes.loadUnaligned(fromByteOffset: offset, as: build_version_command.self)
                    let minOS = OperatingSystemVersion(majorVersion: Int(version.minos >> 16),
                                                       minorVersion: Int(version.minos >> 8 & 255),
                                                       patchVersion: Int(version.minos & 255))
                    guard version.platform == PLATFORM_MACOS,
                          ProcessInfo.processInfo.isOperatingSystemAtLeast(minOS) else { break }
                    return
                }
                offset += Int(cmd.cmdsize)
            }
            throw DiscoverFailure.incompatible
        }
    }
}

enum DiscoverTrust {
    static func checkSignature(_ url: URL, app: DiscoverApp, team: String) throws {
        guard team.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil else { throw DiscoverFailure.publisher }
        let requirement = """
        anchor apple generic and identifier "\(app.bundleID)" and certificate leaf[subject.OU] = "\(team)" \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and notarized
        """
        try verifyCode(url, requirements: ["-R=" + requirement])
    }

    // Launch Services can set kHasBundle on a launched app. Accept only that
    // exact Finder flag at the root of a managed bundle. Never change the app,
    // its quarantine, or the developer and notarisation requirements.
    static func verifyCode(_ url: URL, requirements: [String]) throws {
        var strict = "--strict"
        var finder = [UInt8](repeating: 0, count: 32)
        let length = getxattr(url.path, "com.apple.FinderInfo", &finder, finder.count, 0, XATTR_NOFOLLOW)
        var launched = [UInt8](repeating: 0, count: 32)
        launched[8] = 0x20
        if length == launched.count, finder == launched, attribute(url, receipt) != nil {
            try checkSideband(url, depth: 0)
            strict = "--strict=symlinks"
        }
        try run("/usr/bin/codesign", ["--verify", strict, "--deep", "--all-architectures"]
                + requirements + [url.path], failure: .publisher)
    }

    // Keep rejecting resource forks and nested Finder data even for a launched
    // app. Discover packages contain only regular files and directories.
    private static func checkSideband(_ url: URL, depth: Int) throws {
        var info = stat()
        guard depth <= 16, lstat(url.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG || info.st_mode & S_IFMT == S_IFDIR else {
            throw DiscoverFailure.publisher
        }
        for name in depth == 0 ? ["com.apple.ResourceFork"] : ["com.apple.ResourceFork", "com.apple.FinderInfo"] {
            guard getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW) < 0, errno == ENOATTR else {
                throw DiscoverFailure.publisher
            }
        }
        if info.st_mode & S_IFMT == S_IFDIR {
            guard let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            else { throw DiscoverFailure.publisher }
            for child in children { try checkSideband(child, depth: depth + 1) }
        }
    }

    static func gatekeeper(_ url: URL) throws {
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", url.path], failure: .policy)
    }

    static func run(_ path: String, _ arguments: [String], failure: DiscoverFailure) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw failure }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw failure }
    }

    static let receipt = "com.yqsoftware.discover.install"
    static let quarantine = "com.apple.quarantine"

    static func mark(_ url: URL, _ key: String, _ value: String) throws {
        let result = value.utf8CString.withUnsafeBufferPointer {
            setxattr(url.path, key, $0.baseAddress, $0.count - 1, 0, XATTR_NOFOLLOW)
        }
        guard result == 0, attribute(url, key) == value else { throw DiscoverFailure.quarantine }
    }

    static func attribute(_ url: URL, _ key: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 512)
        let count = getxattr(url.path, key, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        return count > 0 ? String(bytes: buffer.prefix(count), encoding: .utf8) : nil
    }
}
