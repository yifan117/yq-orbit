// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for the Mac launcher refactor.

import CoreServices
import Foundation

/// Finds files by name in the folders the person named, through the index
/// macOS already keeps.
///
/// Nothing is indexed, watched or remembered here: an empty field does no
/// work, a query is asked of Spotlight once and its answer is thrown away when
/// the bar closes. No permission is asked for either, because what comes back
/// is filtered down to what the person can already see in Finder.
///
/// `MDQuery` rather than `NSMetadataQuery` for one reason: it can be told to
/// stop at a thousand names. A broad word has hundreds of thousands of answers
/// on a full disk, and the newer class has no way to say no to them.
///
/// Not part of the pure-function test harness (`./build.sh --test`): the rules
/// live in `CommandBarFileSearchSupport` and are tested there; what is left is
/// a timer and a call into Spotlight.
final class CommandBarFileSearch {
    /// How long the field has to sit still before Spotlight is asked. Typing
    /// is faster than this, which is the point: a query per keystroke would
    /// ask for eight searches to answer one.
    static let debounce: TimeInterval = 0.12

    /// Called on the main thread when results for some query become ready.
    var onResult: (() -> Void)?

    private var cache: [String: [String]] = [:]
    private var inFlight: Set<String> = []
    private var pendingWorkItem: DispatchWorkItem?
    private var generation = 0
    private var currentQuery: String?
    private let searchQueue = DispatchQueue(label: "com.yqsoftware.utilities.commandbar.files",
                                            qos: .userInitiated)
    private let activeQueryLock = NSLock()
    private var cancellationGeneration = 0
    private var activeQuery: (generation: Int, query: MDQuery)?

    /// One opening of the bar owns its results. Clearing the session also
    /// stops a search started before it closed from publishing into the next.
    func reset() {
        generation &+= 1
        cancelPending()
        cache.removeAll()
        inFlight.removeAll()
    }

    func cancelPending() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        currentQuery = nil
        stopActiveQuery()
    }

    /// The paths already found for exactly this query, or nil while nothing
    /// has been asked for it yet.
    func cachedPaths(for query: String) -> [String]? {
        cache[query]
    }

    /// Asks for this query once the field stops moving. A query already
    /// answered, or already being answered, is left alone.
    func schedule(query: String, scopes: [String], patterns: [String]) {
        currentQuery = query
        guard !scopes.isEmpty, cache[query] == nil, !inFlight.contains(query),
              let expression = CommandBarFileSearchSupport.expression(for: query) else { return }

        pendingWorkItem?.cancel()
        stopActiveQuery()
        let token = activeQueryLock.withLock { cancellationGeneration }
        let request = Request(text: query, expression: expression, scopes: scopes,
                              ignored: patterns, cancellation: token)
        let timer = DispatchWorkItem { [weak self] in self?.execute(request) }
        pendingWorkItem = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: timer)
    }

    /// A search waits out its debounce or is going.
    var isAwaiting: Bool { pendingWorkItem != nil || !inFlight.isEmpty }

    private struct Request {
        let text: String
        let expression: String
        let scopes: [String]
        let ignored: [String]
        let cancellation: Int
    }

    private func execute(_ request: Request) {
        pendingWorkItem = nil
        let session = generation
        inFlight.insert(request.text)
        searchQueue.async { [weak self] in
            guard let self else { return }
            let candidates = self.search(expression: request.expression, scopes: request.scopes,
                                         cancellationGeneration: request.cancellation)
            let rows = CommandBarFileSearchSupport.offerable(paths: candidates, patterns: request.ignored,
                                                             isPackage: Self.isPackage(atPath:))
            DispatchQueue.main.async { [weak self] in
                self?.complete(request, session: session, paths: rows)
            }
        }
    }

    private func complete(_ request: Request, session: Int, paths: [String]) {
        // A closed session cannot clear a newer request for the same text.
        guard session == generation else { return }
        inFlight.remove(request.text)
        let token = activeQueryLock.withLock { cancellationGeneration }
        guard token == request.cancellation else { return }
        cache[request.text] = paths
        if CommandBarFileSearchSupport.shouldPublishResult(for: request.text, currentQuery: currentQuery) {
            onResult?()
        }
    }

    /// The Spotlight call itself, kept inside one synchronous function so the
    /// query object never outlives it.
    private func search(expression: String,
                        scopes: [String],
                        cancellationGeneration runGeneration: Int) -> [String] {
        let liveScopes = scopes.filter(Self.isSearchableDirectory)
        guard !liveScopes.isEmpty else { return [] }
        guard let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil)
        else { return [] }
        let canStart = activeQueryLock.withLock {
            guard cancellationGeneration == runGeneration else { return false }
            activeQuery = (runGeneration, query)
            return true
        }
        guard canStart else { return [] }
        defer {
            activeQueryLock.withLock {
                if activeQuery?.generation == runGeneration { activeQuery = nil }
            }
        }
        MDQuerySetMaxCount(query, CFIndex(CommandBarFileSearchSupport.candidateLimit))
        MDQuerySetSearchScope(query, liveScopes as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        // Compute the name once per result, before comparing it with its peers.
        let hits = (0..<MDQueryGetResultCount(query)).compactMap { index -> (name: String, path: String)? in
            guard let pointer = MDQueryGetResultAtIndex(query, index) else { return nil }
            let item = unsafeBitCast(pointer, to: MDItem.self)
            guard let value = MDItemCopyAttribute(item, kMDItemPath) as? String else { return nil }
            return ((value as NSString).lastPathComponent, value)
        }
        return hits.sorted { lhs, rhs in
            switch lhs.name.localizedCaseInsensitiveCompare(rhs.name) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return lhs.path < rhs.path
            }
        }.map(\.path)
    }

    /// Stops the synchronous Spotlight query itself, not merely its callback.
    /// The queue is serial, so a slow old query can never overlap the text the
    /// person is typing now or keep working after the bar closes.
    private func stopActiveQuery() {
        activeQueryLock.withLock {
            cancellationGeneration &+= 1
            if let activeQuery { MDQueryStop(activeQuery.query) }
            activeQuery = nil
        }
    }

    /// Finder package status comes from the filesystem, so document bundles
    /// and future package types are sealed without maintaining an extension list.
    private static func isPackage(atPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }

    /// A restored preference can point at something that moved or became a
    /// file. Only live, ordinary directories become Spotlight scopes.
    static func isSearchableDirectory(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        return !isPackage(atPath: path)
    }
}
