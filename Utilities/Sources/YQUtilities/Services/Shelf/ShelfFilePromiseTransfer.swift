// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Collect promise receipts by receiver and consume duplicate names in delivery order.

import AppKit

/// Copies each file inside AppKit's coordinated reader, before exposing it to
/// the shelf. Cancellation stops our copies, not the sending application's
/// write; its eventual completion still cleans the private incoming directory.
final class ShelfFilePromiseTransfer {
    struct Result {
        let urls: [URL]
        /// The receiver each URL came from, in the same order.
        let receiverIndices: [Int]
        let failed: Bool
    }

    private let incomingDirectory: URL
    private let storeDirectory: URL
    private let maximumFiles: Int
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private var expectedCount: Int?
    private var expectedNames: [[String]] = []
    private var receivedCount = 0
    private var failed = false
    private var copies: [(receiver: Int, url: URL)] = []
    private let completion: (Result) -> Void

    init?(temporaryDirectory: URL, storeDirectory: URL, maximumFiles: Int = Int.max,
          completion: @escaping (Result) -> Void) {
        let incoming = temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard PrivateFileStore.createDirectory(at: incoming, container: temporaryDirectory),
              PrivateFileStore.createDirectory(at: storeDirectory) else {
            try? FileManager.default.removeItem(at: incoming)
            return nil
        }
        self.incomingDirectory = incoming
        self.storeDirectory = storeDirectory
        self.maximumFiles = maximumFiles
        self.completion = completion
        queue.name = "com.yqsoftware.utilities.shelf-file-promises"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
    }

    /// Must run within the drag destination callback. In particular, fileTypes
    /// is not a file count: legacy sources may list a type only once for a batch.
    @discardableResult
    func receive(_ receivers: [NSFilePromiseReceiver], promisedItems: [NSPasteboardItem] = [],
                 imageName: String = "Image", inlineBudget: DispatchTimeInterval = .milliseconds(40)) -> Bool {
        let deadline = DispatchTime.now() + inlineBudget
        var budget = 32 * 1024 * 1024
        let paired = receivers.count == promisedItems.count
        let manifest = receivers.indices.map { index -> [String] in
            let receiver = receivers[index]
            if paired, let image = Self.inlineImage(promisedItems[index], receiver: receiver,
                                                    fallback: imageName, limit: budget, deadline: deadline) {
                budget -= image.data.count
                queue.addOperation { [self] in
                    let stored = isActive ? ShelfPersistenceSupport.writeGeneratedFile(
                        image.data, named: image.name, in: storeDirectory) : nil
                    record(stored, receiver: index)
                }
                return [image.name]
            }
            return request(receiver, index: index)
        }
        // Even a nameless receiver owes a callback. Receipts may already
        // have arrived, so publish the complete manifest in one step.
        let total = manifest.reduce(0) { $0 + max($1.count, 1) }
        let accepted = total <= maximumFiles
        if !accepted { cancel() }
        lock.withLock {
            expectedNames = manifest
            expectedCount = total
        }
        finishIfReady()
        return accepted
    }

    private func request(_ receiver: NSFilePromiseReceiver, index: Int) -> [String] {
        receiver.receivePromisedFiles(atDestination: incomingDirectory, options: [:],
                                      operationQueue: queue) { [self] url, error in
            guard error == nil, isActive else {
                record(nil, receiver: index)
                return
            }
            record(try? copyReceivedFile(url), receiver: index)
        }
        return receiver.fileNames
    }

    // AppKit needs the fallback request before the drop callback returns.
    // Bound the wait across the whole drop. Leave room for a new drop
    // while a previous provider stalls, without queuing work behind it.
    private static let available = DispatchSemaphore(value: 2)

    private static func inlineImage(_ item: NSPasteboardItem, receiver: NSFilePromiseReceiver,
                                    fallback: String, limit: Int, deadline: DispatchTime) -> (data: Data, name: String)? {
        guard limit > 0, DispatchTime.now() < deadline,
              item.types.contains(.init("org.chromium.chromium-initiated-drag")),
              let type = ShelfPasteboardSupport.chromiumInlineImageType(
                itemTypes: item.types.map(\.rawValue), promisedTypes: receiver.fileTypes),
              available.wait(timeout: .now()) == .success else { return nil }
        var result: (Data, String)?
        let read = DispatchWorkItem {
            defer { available.signal() }
            result = readImage(item, type: type, fallback: fallback, limit: limit, deadline: deadline)
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: read)
        return read.wait(timeout: deadline) == .success ? result : nil
    }

    private static func declares(_ type: String, metadata: Data) -> Bool {
        if metadata.count > 1024 { return false }
        if metadata.elementsEqual(type.utf8) { return true }
        guard metadata.starts(with: "bplist00".utf8),
              let decoded = try? PropertyListSerialization.propertyList(from: metadata, format: nil) else { return false }
        return decoded as? String == type
    }

    private static func readImage(_ item: NSPasteboardItem, type: String, fallback: String,
                                  limit: Int, deadline: DispatchTime) -> (Data, String)? {
        func bytes(_ identifier: String) -> Data? {
            DispatchTime.now() < deadline ? item.data(forType: .init(identifier)) : nil
        }
        guard let declaration = bytes("com.apple.pasteboard.promised-file-content-type"),
              declares(type, metadata: declaration), let image = bytes(type), image.count <= limit else { return nil }
        guard DispatchTime.now() < deadline, ShelfPasteboardSupport.matchesInlineImage(image, type: type),
              DispatchTime.now() < deadline else { return nil }
        var source: URL?
        if let raw = item.string(forType: .URL), raw.utf8.count <= 8192 { source = URL(string: raw) }
        return ShelfPasteboardSupport.inlineImageFileName(sourceURL: source, type: type, fallbackBase: fallback)
            .map { (image, $0) }
    }

    func cancel() {
        let pending = lock.withLock {
            cancelled = true
            defer { copies.removeAll() }
            return copies
        }
        queue.addOperation { [storeDirectory] in
            Self.discard(pending.map(\.url), in: storeDirectory)
        }
    }

    private var isActive: Bool {
        lock.withLock { !cancelled && !finished }
    }

    private func record(_ url: URL?, receiver: Int) {
        let surplus: URL? = lock.withLock {
            receivedCount += 1
            guard let url else {
                failed = true
                return nil
            }
            guard !cancelled && !finished else { return url }
            copies.append((receiver, url))
            return nil
        }
        if let surplus { Self.discard([surplus], in: storeDirectory) }
        finishIfReady()
    }

    // Per-name queues avoid scanning the manifest once for every receipt.
    // Unadvertised names retain arrival order behind all advertised files.
    private static func ordered(_ receipts: [(receiver: Int, url: URL)],
                                manifest: [[String]], failed: Bool) -> Result {
        let groups = Dictionary(grouping: receipts, by: \.receiver)
        var urls: [URL] = []
        var indices: [Int] = []
        for (index, names) in manifest.enumerated() {
            guard let group = groups[index] else { continue }
            var slots: [String: [Int]] = [:]
            for slot in names.indices.reversed() { slots[names[slot], default: []].append(slot) }
            var matched = [URL?](repeating: nil, count: names.count)
            var extra: [URL] = []
            for receipt in group {
                if let slot = slots[receipt.url.lastPathComponent]?.popLast() {
                    matched[slot] = receipt.url
                } else {
                    extra.append(receipt.url)
                }
            }
            urls.append(contentsOf: matched.compactMap { $0 })
            urls.append(contentsOf: extra)
            indices.append(contentsOf: repeatElement(index, count: group.count))
        }
        return Result(urls: urls, receiverIndices: indices, failed: failed)
    }

    private func finishIfReady() {
        let batch = lock.withLock { () -> ([(receiver: Int, url: URL)], [[String]], Bool, Bool)? in
            guard let expectedCount, receivedCount >= expectedCount, !finished else { return nil }
            finished = true
            defer { copies.removeAll() }
            return (copies, expectedNames, failed, cancelled)
        }
        guard let (receipts, manifest, hadError, abandoned) = batch else { return }
        queue.addOperation { [incomingDirectory] in
            try? FileManager.default.removeItem(at: incomingDirectory)
        }
        guard !abandoned else {
            Self.discard(receipts.map(\.url), in: storeDirectory)
            return
        }
        let result = Self.ordered(receipts, manifest: manifest, failed: hadError)
        DispatchQueue.main.async { [self] in
            if lock.withLock({ cancelled }) {
                Self.discard(result.urls, in: storeDirectory)
            } else {
                completion(result)
            }
        }
    }

    private func copyReceivedFile(_ url: URL) throws -> URL {
        let source = try incomingFile(url)
        let parent = storeDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard PrivateFileStore.createDirectory(at: parent) else { throw CocoaError(.fileWriteNoPermission) }
        // Until the copy commits, the private directory belongs to this call.
        var copied = false
        defer {
            if !copied { try? FileManager.default.removeItem(at: parent) }
        }
        let file = parent.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: file)
        copied = true
        return file
    }

    private func incomingFile(_ url: URL) throws -> URL {
        let invalid = CocoaError(.fileReadInvalidFileName)
        guard ShelfFileResolution.isLocalFile(url) else { throw invalid }
        let file = url.standardizedFileURL
        let root = incomingDirectory.resolvingSymlinksInPath().standardizedFileURL
        let path = file.resolvingSymlinksInPath().path
        guard path.hasPrefix(root.path + "/") else { throw invalid }
        switch file.lastPathComponent {
        case "", ".", "..": throw invalid
        default: break
        }
        let metadata = try file.resourceValues(forKeys: [.isSymbolicLinkKey])
        if metadata.isSymbolicLink == true { throw invalid }
        return file
    }

    /// Only removes the private, UUID-named parent we created for this file.
    /// Never follows a caller-supplied path out of the shelf store.
    static func discard(_ urls: [URL], in storeDirectory: URL) {
        let root = storeDirectory.standardizedFileURL.path
        for url in urls {
            let parent = url.standardizedFileURL.deletingLastPathComponent()
            guard parent.deletingLastPathComponent().path == root,
                  UUID(uuidString: parent.lastPathComponent) != nil else { continue }
            try? FileManager.default.removeItem(at: parent)
        }
    }
}
