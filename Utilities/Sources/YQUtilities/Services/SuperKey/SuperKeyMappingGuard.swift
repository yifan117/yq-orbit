// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate journal transactions from keyboard cleanup.
// YQ Software Solutions, 2026-12-20. Separate recovery enumeration from primary keyboard discovery and bound guard shutdown.

import Darwin
import Foundation
import HIDEventSystem
import IOKit
import IOKit.hidsystem

/// Keeps the selected key recoverable if the app is killed before normal
/// termination can remove its HID mapping. A tiny shell waits on a pipe owned
/// by the app, then replaces itself with this executable's cleanup mode when
/// the pipe closes. The kernel closes it on both ordinary exit and SIGKILL.
enum SuperKeyMappingGuard {
    static let cleanupArgument = "--super-key-mapping-cleanup"
    private static let commandTimeout: TimeInterval = 5

    final class Handle {
        let source: SuperKeySource
        let token = UUID()

        private let process: Process
        private let input: FileHandle
        private let finished: DispatchSemaphore

        fileprivate init?(source: SuperKeySource) {
            guard let executable = Bundle.main.executableURL?.path else { return nil }
            let pipe = Pipe()
            self.source = source
            input = pipe.fileHandleForWriting
            finished = DispatchSemaphore(value: 0)
            process = Self.cleanupProcess(executable: executable, source: source, token: token)
            process.standardInput = pipe
            process.terminationHandler = { [finished] _ in finished.signal() }

            do {
                try process.run()
            } catch {
                try? input.close()
                return nil
            }
        }

        private static func cleanupProcess(executable: String, source: SuperKeySource, token: UUID) -> Process {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            // Pass the complete command as positional arguments, including paths with spaces.
            child.arguments = ["-c", #"IFS= read -r _; exec "$@""#, "sh",
                               executable, cleanupArgument, source.rawValue, token.uuidString]
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            return child
        }

        /// Closing the pipe asks the guard to clean now. The app has already
        /// attempted the same clear; this bounded second pass covers a failed
        /// command without ever holding termination indefinitely.
        func stop() -> Bool {
            try? input.close()
            // A forced exit cannot confirm cleanup, even if the child exits successfully in the race.
            let deadline = DispatchTime.now() + SuperKeyMappingGuard.commandTimeout + 1
            if finished.wait(timeout: deadline) == .timedOut {
                process.terminate()
                if finished.wait(timeout: .now() + 0.5) == .timedOut {
                    kill(process.processIdentifier, SIGKILL)
                    _ = finished.wait(timeout: .now() + 0.5)
                    return false
                }
            }
            return process.terminationStatus == EXIT_SUCCESS
        }
    }

    static func start(source: SuperKeySource) -> Handle? {
        Handle(source: source)
    }

    /// Registry entry IDs identify service instances across processes only
    /// within one boot. Never match by model, serial number or table contents.
    struct Ownership: Codable {
        let boot: UUID
        let token: UUID
        let source: SuperKeySource
        var ids: Set<UInt64>
    }

    /// Confined to the mapping queue, or to the standalone cleanup process.
    final class Store {
        let directory: URL?
        let boot: UUID?
        private var lease: Int32?

        deinit { endActivation() }

        func endActivation() {
            if let lease { close(lease) }
            lease = nil
        }

        init(directory: URL? = PrivateFileStore.containerURL?.appendingPathComponent("SuperKey", isDirectory: true),
             boot: UUID? = bootSession()) {
            self.directory = directory
            self.boot = boot
        }

        private static func bootSession() -> UUID? {
            var bytes = [CChar](repeating: 0, count: 37)
            var size = bytes.count
            guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0,
                  size == bytes.count, bytes.last == 0 else { return nil }
            return UUID(uuidString: String(cString: bytes))
        }

        // A malformed or inaccessible journal must never disable a later boot.
        private var name: String? { boot.map { "SuperKeyMapping-\($0.uuidString).json" } }
        private static let limit = 16 * 1024

        var url: URL? {
            guard let directory, let name else { return nil }
            return directory.appendingPathComponent(name, isDirectory: false)
        }

        var hasPending: Bool {
            guard let url else { return false }
            var info = stat()
            return lstat(url.path, &info) == 0 || errno != ENOENT
        }

        struct Save {
            let commit: (Ownership, () -> Bool) -> Bool

            func callAsFunction(_ value: Ownership, after confirm: () -> Bool = { true }) -> Bool {
                commit(value, confirm)
            }
        }

        /// Keep the directory lease throughout an activation. A second app
        /// instance must not mistake a live mapping for an orphan. The kernel
        /// releases the lease on exit, including when the guard takes over.
        func withLock<T>(forActivation: Bool = false,
                         _ body: (UUID, Ownership?, Save) -> T) -> T? {
            guard let directory, let boot, let name else { return nil }
            if !FileManager.default.fileExists(atPath: directory.path),
               !PrivateFileStore.createDirectory(at: directory, container: directory) { return nil }
            let folder = lease ?? open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else { return nil }
            defer { if lease == nil { close(folder) } }
            var info = stat()
            guard fstat(folder, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0,
                  lease != nil || flock(folder, LOCK_EX | LOCK_NB) == 0 else { return nil }
            if forActivation { lease = folder }

            guard let journal = Journal(folder: folder, name: name, boot: boot) else { return nil }
            defer { journal.finish() }
            return body(boot, journal.current, Save(commit: journal.save))
        }

        // A transaction owns the verified file descriptor until it is
        // superseded or the caller leaves the directory lock.
        private final class Journal {
            let folder: Int32
            let name: String
            let boot: UUID
            private var descriptor: Int32?
            private(set) var current: Ownership?
            private var closed = false

            init?(folder: Int32, name: String, boot: UUID) {
                self.folder = folder
                self.name = name
                self.boot = boot
                let fd = openat(folder, name, O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_RDWR)
                if fd < 0 {
                    guard errno == ENOENT else { return nil }
                    return
                }
                guard let value = Self.read(fd), value.boot == boot else {
                    close(fd)
                    return nil
                }
                descriptor = fd
                if value.ids.isEmpty {
                    _ = unlinkat(folder, name, 0)
                } else {
                    current = value
                }
            }

            private static func read(_ fd: Int32) -> Ownership? {
                var metadata = stat()
                guard fstat(fd, &metadata) == 0,
                      (metadata.st_mode & S_IFMT) == S_IFREG,
                      metadata.st_uid == getuid(), metadata.st_nlink == 1,
                      metadata.st_mode & 0o077 == 0,
                      (1...Store.limit).contains(Int(metadata.st_size)) else { return nil }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                guard let bytes = try? handle.read(upToCount: Store.limit + 1),
                      bytes.count == metadata.st_size,
                      let value = try? JSONDecoder().decode(Ownership.self, from: bytes),
                      value.ids.isDisjoint(with: [0, UInt64.max]) else { return nil }
                return value
            }

            func finish() {
                closed = true
                if let descriptor { close(descriptor) }
                descriptor = nil
            }

            func save(_ value: Ownership, confirm: () -> Bool) -> Bool {
                guard !closed, value.boot == boot,
                      let bytes = try? JSONEncoder().encode(value), bytes.count <= Store.limit else { return false }

                if value.ids.isEmpty {
                    if unlinkat(folder, name, 0) == 0 || errno == ENOENT {
                        if let descriptor { close(descriptor) }
                        descriptor = nil
                        current = nil
                        return true
                    }
                } else if let replacement = publish(bytes, confirm: confirm) {
                    if let descriptor { close(descriptor) }
                    descriptor = replacement
                    current = value
                    return true
                }

                // If directory permissions changed, only retire IDs. Truncating
                // first prevents a partial write from restoring old authority.
                guard let descriptor, let current, value.ids.isStrictSubset(of: current.ids) else { return false }
                var metadata = stat()
                guard fstat(descriptor, &metadata) == 0, metadata.st_nlink == 1,
                      ftruncate(descriptor, 0) == 0,
                      bytes.withUnsafeBytes({ pwrite(descriptor, $0.baseAddress, $0.count, 0) }) == bytes.count
                else { return false }
                self.current = value
                return true
            }

            private func publish(_ bytes: Data, confirm: () -> Bool) -> Int32? {
                let temporary = UUID().uuidString
                let candidate = openat(folder, temporary, O_EXCL | O_CREAT | O_CLOEXEC | O_RDWR, 0o600)
                guard candidate >= 0 else { return nil }
                let count = bytes.withUnsafeBytes { write(candidate, $0.baseAddress, $0.count) }
                guard count == bytes.count, confirm(), renameat(folder, temporary, folder, name) == 0 else {
                    if unlinkat(folder, temporary, 0) != 0 { _ = ftruncate(candidate, 0) }
                    close(candidate)
                    return nil
                }
                return candidate
            }
        }
    }

    /// Runs before NSApplication is created when the waiting guard observes
    /// that its parent disappeared. Older guards only supplied a source, which
    /// cannot authorize a write to any particular keyboard.
    static func runIfRequestedAndExit() {
        let arguments = CommandLine.arguments
        guard arguments.contains(cleanupArgument) else { return }
        guard let request = cleanupRequest(in: arguments) else { exit(EXIT_FAILURE) }
        exit(clear(store: Store(), token: request.token, source: request.source,
                   access: systemKeyboards) ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    static func cleanupRequest(in arguments: [String]) -> (source: SuperKeySource, token: UUID)? {
        guard let index = arguments.firstIndex(of: cleanupArgument),
              arguments.indices.contains(index + 2),
              let source = SuperKeySource(rawValue: arguments[index + 1]),
              let token = UUID(uuidString: arguments[index + 2]) else { return nil }
        return (source, token)
    }

    static func clear<Keyboard>(store: Store, token: UUID?, source: SuperKeySource?,
                                access: (Set<UInt64>?) -> KeyboardAccess<Keyboard>) -> Bool {
        guard store.hasPending else { return true }
        return store.withLock { _, saved, save in
            guard var saved, token == nil || saved.token == token,
                  source == nil || saved.source == source else { return true }
            func attempt() -> Set<UInt64>? {
                clearPerKeyboard(source: saved.source, ownedIDs: saved.ids, using: access(saved.ids),
                                 refresh: { access([$0]) }) { ids in
                    saved.ids = ids
                    return save(saved)
                }
            }
            return (attempt() ?? attempt())?.isEmpty == true
        } ?? false
    }

    /// A missing property is normal on an unmapped keyboard. It is not
    /// positive evidence that an earlier confirmed mapping disappeared.
    enum Table {
        case absent
        case value([SuperKeyMapping])

        var mappings: [SuperKeyMapping] {
            if case .value(let table) = self { return table }
            return []
        }

        static func read(_ property: Any?) -> Table? {
            guard let property else { return .absent }
            return SuperKeySupport.parseMappings(property: property).map(Table.value)
        }
    }

    struct KeyboardAccess<Keyboard> {
        let keyboards: () -> [(keyboard: Keyboard, id: UInt64)]?
        let table: (Keyboard) -> Table?
        let write: (Keyboard, [SuperKeyMapping]) -> Bool
        let departed: (UInt64) -> Bool
        var isKeyboard: (Keyboard) -> Bool = { _ in false }

        func confirmedTable(_ keyboard: Keyboard, afterWrite: Bool = false) -> Table? {
            let current = table(keyboard)
            switch current {
            case .absent: return table(keyboard)
            case nil where afterWrite: return table(keyboard)
            default: return current
            }
        }

        // A second enumeration replaces the entire snapshot. It may
        // contain a conflict or omit a service from the first list.
        func listed(confirming ownedIDs: Set<UInt64>) -> [(keyboard: Keyboard, id: UInt64)]? {
            guard let first = snapshot() else { return nil }
            return ownedIDs.isSubset(of: first.map(\.id)) ? first : snapshot()
        }

        fileprivate func snapshot() -> [(keyboard: Keyboard, id: UInt64)]? {
            guard let entries = keyboards() else { return nil }
            var seen = Set<UInt64>()
            for entry in entries {
                guard entry.id != 0, entry.id != UInt64.max, seen.insert(entry.id).inserted else { return nil }
            }
            return entries
        }
    }

    static func systemKeyboards(_ ownedIDs: Set<UInt64>?) -> KeyboardAccess<IOHIDServiceClient> {
        // The services read and write properties through their client's
        // connection, so the closures keep it alive.
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        return KeyboardAccess(
            keyboards: { keyboardServices(using: client, ownedIDs: ownedIDs) },
            table: { keyboard in
                Table.read(IOHIDServiceClientCopyProperty(keyboard, SuperKeySupport.userMappingProperty as CFString))
            },
            write: { keyboard, mappings in
                IOHIDServiceClientSetProperty(
                    keyboard,
                    SuperKeySupport.userMappingProperty as CFString,
                    SuperKeySupport.mappingProperty(mappings) as CFArray
                )
            },
            departed: serviceDeparted,
            isKeyboard: { primaryKeyboard($0) == true }
        )
    }

    /// An incomplete HID snapshot is not a disconnect. Only retire a
    /// missing service when its registry entry has also disappeared.
    private static func serviceDeparted(_ id: UInt64) -> Bool {
        var iterator: io_iterator_t = 0
        guard let match = IORegistryEntryIDMatching(id),
              IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        let service = IOIteratorNext(iterator)
        if service == 0 { return IOIteratorIsValid(iterator) != 0 }
        IOObjectRelease(service)
        return false
    }

    private static func primaryKeyboard(_ service: IOHIDServiceClient) -> Bool? {
        guard IOHIDServiceClientConformsTo(
            service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)
        ) != 0 else { return false }
        guard let page = IOHIDServiceClientCopyProperty(service, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber,
              let usage = IOHIDServiceClientCopyProperty(service, kIOHIDPrimaryUsageKey as CFString) as? NSNumber
        else { return nil }
        return page.uint32Value == UInt32(kHIDPage_GenericDesktop) && usage.uint32Value == UInt32(kHIDUsage_GD_Keyboard)
    }

    static func validatedRegistryID(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let id = UInt64(exactly: number), id != 0, id != UInt64.max else { return nil }
        return id
    }

    private static func keyboardServices(
        using client: IOHIDEventSystemClient, ownedIDs: Set<UInt64>?
    ) -> [(keyboard: IOHIDServiceClient, id: UInt64)]? {
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else {
            return nil
        }
        // Recovery targets known IDs even if primary usage is no longer readable.
        if let ownedIDs {
            return services.compactMap { service in
                guard let id = validatedRegistryID(IOHIDServiceClientGetRegistryID(service)),
                      ownedIDs.contains(id) else { return nil }
                return (service, id)
            }
        }
        var result: [(keyboard: IOHIDServiceClient, id: UInt64)] = []
        for service in services {
            switch primaryKeyboard(service) {
            case false?: continue
            case nil: return nil
            case true?:
                guard let id = validatedRegistryID(IOHIDServiceClientGetRegistryID(service)) else { return nil }
                result.append((service, id))
            }
        }
        return result
    }

    /// Retire each claim as soon as a valid table shows it is gone,
    /// even when a different keyboard refuses the clear.
    static func clearPerKeyboard<Keyboard>(source: SuperKeySource, ownedIDs: Set<UInt64>,
                                           using access: KeyboardAccess<Keyboard>,
                                           refresh: (UInt64) -> KeyboardAccess<Keyboard>? = { _ in nil },
                                           save: (Set<UInt64>) -> Bool = { _ in true }) -> Set<UInt64>? {
        guard let keyboards = access.listed(confirming: ownedIDs) else { return nil }
        let pair = SuperKeyMapping(source: source.usage, destination: SuperKeySupport.triggerUsage)

        func verify(_ keyboard: Keyboard, table: Table, client: KeyboardAccess<Keyboard>) -> Bool {
            guard table.mappings.contains(pair) else { return true }
            // Re-read immediately before editing to retain concurrent foreign changes.
            guard case .value(let latest) = client.table(keyboard) else { return false }
            let remaining = latest.filter { $0 != pair }
            if latest.count == remaining.count { return true }
            let wrote = client.write(keyboard, remaining)
            switch client.confirmedTable(keyboard) {
            case .value(let readback): return !readback.contains(pair)
            case .absent: return wrote && remaining.isEmpty
            case nil: return false
            }
        }

        func confirmedClient(_ keyboard: Keyboard, id: UInt64) -> KeyboardAccess<Keyboard>? {
            guard let table = access.confirmedTable(keyboard) else { return nil }
            if case .value = table {
                return verify(keyboard, table: table, client: access) ? access : nil
            }
            // An absent property needs an independent view of this exact keyboard.
            guard let client = refresh(id),
                  let entry = client.snapshot()?.first(where: { $0.id == id }),
                  client.isKeyboard(entry.keyboard),
                  let observed = client.confirmedTable(entry.keyboard),
                  verify(entry.keyboard, table: observed, client: client) else { return nil }
            return client
        }

        var pending = ownedIDs
        var missing = ownedIDs
        for (keyboard, id) in keyboards {
            guard missing.remove(id) != nil, let client = confirmedClient(keyboard, id: id) else { continue }
            pending.remove(id)
            guard withExtendedLifetime(client, { save(pending) }) else { return ownedIDs }
        }
        let departed = missing.filter(access.departed)
        if !departed.isEmpty {
            pending.subtract(departed)
            guard save(pending) else { return ownedIDs }
        }
        return pending
    }
}
