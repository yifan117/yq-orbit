// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

// File providers may evict an item between stat and open. Suppress automatic
// downloads during synchronous metadata work, even if the app inherited "on".
// Never suspend while overriding a Swift executor thread's I/O policy.
private func withoutDownloads<T>(_ body: () throws -> T) throws -> T {
    let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
    let scope = IOPOL_SCOPE_THREAD
    let previous = getiopolicy_np(policy, scope)
    guard previous >= 0, setiopolicy_np(policy, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
        throw ScanError.policyUnavailable
    }
    defer { _ = setiopolicy_np(policy, scope, previous) }
    return try body()
}

public enum Measure: String, CaseIterable, Sendable {
    case apparent = "File size"
    case allocated = "On disk"
}

public struct Sizes: Equatable, Sendable {
    public fileprivate(set) var apparent: UInt64 = 0
    public fileprivate(set) var allocated: UInt64 = 0
    public fileprivate(set) var overflow = false

    public subscript(_ measure: Measure) -> UInt64 {
        measure == .apparent ? apparent : allocated
    }

    package mutating func add(_ other: Sizes) {
        let a = apparent.addingReportingOverflow(other.apparent)
        let b = allocated.addingReportingOverflow(other.allocated)
        apparent = a.overflow ? .max : a.partialValue
        allocated = b.overflow ? .max : b.partialValue
        overflow = overflow || other.overflow || a.overflow || b.overflow
    }

    static func file(_ info: stat) -> Self {
        let blocks = UInt64(clamping: info.st_blocks).multipliedReportingOverflow(by: 512)
        return Sizes(apparent: UInt64(clamping: info.st_size),
                     allocated: blocks.overflow ? .max : blocks.partialValue,
                     overflow: blocks.overflow)
    }
}

public enum Kind: String, Sendable {
    case folder = "Folder"
    case file = "File"
    case link = "Link skipped"
    case duplicate = "Hard link counted elsewhere"
    case special = "Special item skipped"
    case cloud = "Cloud placeholder skipped"
    case mount = "Other volume skipped"
    case unavailable = "Unavailable"
    case limit = "Scan limit reached"

    var incomplete: Bool {
        switch self {
        case .unavailable, .cloud, .limit, .mount: true
        default: false
        }
    }
}

struct Identity: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

public struct Item: Identifiable, Sendable {
    public let id: Int
    public let parent: Int?
    public let name: String
    public fileprivate(set) var kind: Kind
    public fileprivate(set) var sizes = Sizes()
    public fileprivate(set) var children: [Int] = []
    public fileprivate(set) var omitted = 0
    public fileprivate(set) var duplicates = 0
    public fileprivate(set) var excluded = 0
    fileprivate let identity: Identity?

    public var isPartial: Bool { omitted > 0 || sizes.overflow }
}

public struct Snapshot: Sendable {
    public let root: URL
    public let items: [Item]

    public func trail(to id: Int) -> [Item] {
        var trail: [Item] = []
        var current: Int? = id
        while let index = current {
            trail.append(items[index])
            current = items[index].parent
        }
        return trail.reversed()
    }

    // Finder needs a path. Reject changed ancestors, replaced entries and links.
    public func revealURL(for id: Int) -> URL? {
        try? withoutDownloads { checkedURL(for: id) }
    }

    private func checkedURL(for id: Int) -> URL? {
        guard items.indices.contains(id) else { return nil }
        var url = root
        for item in trail(to: id) {
            guard [.file, .folder, .duplicate].contains(item.kind) else { return nil }
            if item.parent != nil {
                url.appendPathComponent(item.name, isDirectory: item.kind == .folder)
            }
            var info = stat()
            guard lstat(url.path, &info) == 0, Identity(info) == item.identity,
                  info.st_mode & S_IFMT == (item.kind == .folder ? S_IFDIR : S_IFREG),
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        }
        return url
    }

    public func ranked(_ id: Int, by measure: Measure) throws -> [Int] {
        try items[id].children.sorted { a, b in
            try Task.checkCancellation()
            let lhs = items[a].sizes[measure], rhs = items[b].sizes[measure]
            return lhs == rhs ? a < b : lhs > rhs
        }
    }
}

public enum ScanError: LocalizedError {
    case invalidFolder, unavailable, cloud, policyUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidFolder: "Choose a local folder directly. Symbolic links aren’t followed."
        case .unavailable: "This folder couldn’t be read. Check its permissions and try again."
        case .cloud: "This folder is stored online. Choose a downloaded folder to scan."
        case .policyUnavailable: "Orbit Storage couldn’t disable automatic cloud downloads. No scan was started."
        }
    }
}

public struct Scanner: Sendable {
    let maxItems: Int
    let maxDepth: Int
    public init() { self.init(maxItems: 1_000_000, maxDepth: 192) }
    package init(maxItems: Int, maxDepth: Int) {
        self.maxItems = maxItems
        self.maxDepth = maxDepth
    }

    public func scan(_ root: URL, refreshing previous: Snapshot? = nil,
                     progress: @Sendable (Int) -> Void = { _ in }) throws -> Snapshot {
        try Task.checkCancellation()
        return try withoutDownloads { try read(root, previous: previous, progress: progress) }
    }

    private func read(_ root: URL, previous: Snapshot?, progress: @Sendable (Int) -> Void) throws -> Snapshot {
        guard root.isFileURL else { throw ScanError.invalidFolder }
        var info = stat()
        let path = root.path
        guard lstat(path, &info) == 0 else { throw ScanError.unavailable }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw ScanError.invalidFolder }
        guard !Self.placeholder(root.lastPathComponent, flags: info.st_flags) else { throw ScanError.cloud }
        if let previous {
            guard previous.root == root, Identity(info) == previous.items[0].identity else {
                throw ScanError.unavailable
            }
        }
        let fd = open(path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw errno == ELOOP ? ScanError.invalidFolder : ScanError.unavailable }
        let first = Item(id: 0, parent: nil, name: root.lastPathComponent, kind: .folder,
                         identity: Identity(info))
        var walk = Walk(config: self, volume: info.st_dev, items: [first])
        try walk.visit(fd, index: 0, depth: 0, progress: progress)
        try Task.checkCancellation()
        guard walk.items[0].kind == .folder else { throw ScanError.unavailable }
        return Snapshot(root: root, items: walk.items)
    }

    package static func placeholder(_ name: String, flags: UInt32) -> Bool {
        flags & UInt32(SF_DATALESS) != 0 || (name.hasPrefix(".") && name.hasSuffix(".icloud"))
    }
}

// Each directory is opened relative to its parent's live descriptor. No file contents
// are opened. Ownership of fd transfers to visit, including on cancellation.
private struct Walk {
    let config: Scanner
    let volume: dev_t
    var items: [Item]
    var links: Set<Identity> = []
    var directories: Set<Identity> = []
    var reserved = 1

    mutating func skip(_ index: Int, _ kind: Kind) {
        items[index].kind = kind
        if kind.incomplete { items[index].omitted = 1 }
        if kind == .duplicate { items[index].duplicates = 1 }
        if kind == .link || kind == .special { items[index].excluded = 1 }
    }

    mutating func visit(_ fd: Int32, index: Int, depth: Int, progress: @Sendable (Int) -> Void) throws {
        var check = stat()
        guard fd >= 0 else { return skip(index, .unavailable) }
        guard fstat(fd, &check) == 0, Identity(check) == items[index].identity,
              check.st_flags & UInt32(SF_DATALESS) == 0,
              directories.insert(Identity(check)).inserted,
              let directory = fdopendir(fd) else {
            close(fd)
            return skip(index, .unavailable)
        }
        defer { closedir(directory) }

        var names: [String] = []
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { items[index].omitted += 1 }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            guard let name else { items[index].omitted += 1; continue }
            if name == "." || name == ".." { continue }
            guard reserved < config.maxItems else {
                items[index].omitted += 1
                break
            }
            reserved += 1
            if reserved.isMultiple(of: 512) { progress(reserved - 1) }
            names.append(name)
        }
        // The first path in bytewise depth-first order gets the hard link's bytes.
        try names.sort {
            try Task.checkCancellation()
            return $0.utf8.lexicographicallyPrecedes($1.utf8)
        }
        for name in names {
            try Task.checkCancellation()
            var info = stat()
            let ok = fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            let id = items.count
            items.append(Item(id: id, parent: index, name: name, kind: .folder,
                              identity: ok ? Identity(info) : nil))
            items[index].children.append(id)
            if !ok {
                skip(id, .unavailable)
            } else if info.st_mode & S_IFMT == S_IFLNK {
                skip(id, .link)
            } else if info.st_dev != volume {
                skip(id, .mount)
            } else if Scanner.placeholder(name, flags: info.st_flags) {
                skip(id, .cloud)
            } else {
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if depth + 1 >= config.maxDepth {
                        skip(id, .limit)
                    } else {
                        let child = openat(fd, name, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
                        try visit(child, index: id, depth: depth + 1, progress: progress)
                    }
                case S_IFREG:
                    if info.st_nlink > 1 && !links.insert(Identity(info)).inserted {
                        skip(id, .duplicate)
                    } else {
                        items[id].kind = .file
                        items[id].sizes = .file(info)
                    }
                default:
                    skip(id, .special)
                }
            }
            let child = items[id]
            items[index].sizes.add(child.sizes)
            items[index].omitted += child.omitted
            items[index].duplicates += child.duplicates
            items[index].excluded += child.excluded
        }
    }
}
