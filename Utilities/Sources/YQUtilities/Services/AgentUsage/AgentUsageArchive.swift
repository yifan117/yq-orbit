// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Separate checkpoint framing, counted collections and replay validation.

import Foundation

/// The counters read so far and where reading stopped in each log, kept in
/// the app's own cache folder so a launch reads only what the agents wrote
/// since, instead of every log of the last thirteen weeks again. It holds
/// what the store holds in memory and nothing more: no prompt, reply or tool
/// output. Removed when the AI section is turned off.
///
/// A compact binary layout with shared strings: months of history hold
/// hundreds of thousands of responses that repeat a few models, folders and
/// sessions. A checksum covers everything after the magic, and every value
/// read back is checked the way the parser checks it. Anything unexpected,
/// including a file another build wrote, reads as nothing, and the logs are
/// read from their start as before.
enum AgentUsageArchive {
    struct Contents: Equatable {
        var providers: Set<AgentProvider>
        var store: AgentUsageStore.Saved
        var cursors: [AgentLogCursor.Saved]
    }

    private static let fileName = "agent-usage.bin"
    private static let magic: [UInt8] = Array("VAUA".utf8)
    private static let format = 8

    /// The parser and the store change between versions; what one build
    /// read is not taken for what another would have.
    static var build: String { build(info: Bundle.main.infoDictionary) }

    /// A Developer build keeps the version of the release it comes from, so
    /// its build stamp tells two of them apart.
    static func build(info: [String: Any]?) -> String {
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "")-\(info?["CFBundleVersion"] as? String ?? "")"
        guard let stamp = info?["YQUtilitiesBuildCommit"] as? String else { return version }
        return "\(version) \(stamp)"
    }

    /// A cache the logs can rebuild: Time Machine leaves it out of backups,
    /// and if macOS clears it the next launch reads the logs from their start.
    private static var folder: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return caches.appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("AgentUsage", isDirectory: true)
    }

    private static var url: URL? {
        folder?.appendingPathComponent(fileName, isDirectory: false)
    }

    static func load() -> Contents? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return decode(data, build: build)
    }

    @discardableResult
    static func save(_ contents: Contents) -> Bool {
        guard let folder, let url, PrivateFileStore.createDirectory(at: folder, container: folder) else { return false }
        return PrivateFileStore.write(encode(contents, build: build), to: url)
    }

    /// The store and cursors a launch resumes with, given the logs `found`
    /// now, left as reading every log from its start would leave them. A log
    /// gone, replaced or rewritten since gives back what it gave, and one
    /// still there is read from its start again. A response it shared with
    /// another log kept the largest count either gave, so those logs are read
    /// again too. Limits and the plan describe the account when they were
    /// read, not the log, so the latest reading stays: a fresh read would
    /// fall back to an older one. `unchanged` tells whether the result is
    /// still what was saved.
    typealias Resumed = (store: AgentUsageStore, cursors: [String: AgentLogCursor], unchanged: Bool)

    static func resume(_ contents: Contents, logs found: Set<String>, since horizon: Date, cursorRoot: URL? = nil) -> Resumed {
        // Only cancellation can interrupt a restore.
        resume(contents, logs: found, since: horizon, cursorRoot: cursorRoot, shouldContinue: { true })!
    }

    static func resume(_ contents: Contents, logs found: Set<String>, since horizon: Date, cursorRoot: URL?,
                       shouldContinue: () -> Bool) -> Resumed? {
        var cursors: [String: AgentLogCursor] = [:]
        let root = cursorRoot.map { AgentLogRoot(provider: .cursor, url: $0) }
        var cursorChanged = false
        for saved in contents.cursors {
            guard shouldContinue() else { return nil }
            guard found.contains(saved.path), (saved.provider == .cursor) == (root?.accepts(saved.path) == true) else { continue }
            cursors[saved.path] = AgentLogCursor(saved: saved, cursorRoot: cursorRoot, shouldContinue: shouldContinue)
            if saved.provider == .cursor {
                let pruned = cursors[saved.path]?.dropCursorCoverage(before: horizon) == true
                if pruned || saved.cursorSample == nil { cursorChanged = true }
            }
        }
        guard shouldContinue() else { return nil }
        let store = AgentUsageStore(saved: contents.store)
        // Reconstruct shared Cursor replies by replaying usage while retaining open turns.
        var replay = Set<String>()
        for item in contents.store.records where item.sources.count > 1 {
            if item.record.provider == .cursor && item.key.hasPrefix("cursor-transcript:") {
                replay.formUnion(item.sources)
            }
        }
        let missing = store.files.subtracting(cursors.keys)
        let invalid = missing.union(store.files(sharingWith: missing).subtracting(replay))
        for path in invalid { cursors.removeValue(forKey: path) }
        store.forget(files: invalid)
        replay.subtract(invalid)
        if !replay.isEmpty {
            store.forgetUsage(files: replay)
            for path in replay { cursors[path]?.needsUsageReplay = true }
        }
        store.reprice()
        store.dropRecords(before: horizon)
        let intact = !cursorChanged && replay.isEmpty && cursors.count == contents.cursors.count
        return (store, cursors, intact && store.saved == contents.store)
    }

    static func remove() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Layout

    static func encode(_ contents: Contents, build: String) -> Data {
        var body = Writer()
        body.string(build)
        let providers = contents.providers.sorted { $0.rawValue < $1.rawValue }
        body.list(providers) { $0.provider($1) }
        body.list(contents.store.records) { $0.entry($1) }
        body.list(contents.store.limits) { $0.limits($1) }
        body.optional(contents.store.codexPlan) { $0.string($1) }
        body.date(contents.store.codexPlanObserved)
        body.list(contents.store.turns) { $0.session($1) }
        body.list(contents.store.waiting) { $0.session($1) }
        body.list(contents.cursors) { $0.cursor($1) }

        var table = Writer()
        table.int(format)
        table.list(body.strings) { output, text in
            output.count(text.utf8.count)
            output.bytes.append(contentsOf: text.utf8)
        }
        var data = Data(capacity: magic.count + table.bytes.count + body.bytes.count + 8)
        data.append(contentsOf: magic)
        data.append(contentsOf: table.bytes)
        data.append(contentsOf: body.bytes)
        withUnsafeBytes(of: checksum(table.bytes, body.bytes).littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// FNV-1a over the header and the body.
    private static func checksum(_ parts: [UInt8]...) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for part in parts {
            for byte in part { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        }
        return hash
    }

    static func decode(_ data: Data, build: String) -> Contents? {
        guard data.starts(with: magic), data.count > magic.count + 8 else { return nil }
        let payload = Array(data.dropFirst(magic.count).dropLast(8))
        let trailer = data.suffix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        guard UInt64(littleEndian: trailer) == checksum(payload) else { return nil }
        var input = Reader(bytes: payload)
        return try? input.contents(for: build)
    }

    // MARK: Writing

    private struct Writer {
        var bytes: [UInt8] = []
        private(set) var strings: [String] = []
        private var positions: [String: Int] = [:]

        mutating func list<T>(_ items: [T], _ emit: (inout Writer, T) -> Void) {
            count(items.count)
            for item in items { emit(&self, item) }
        }

        mutating func entry(_ value: AgentUsageStore.Saved.Record) {
            string(value.key)
            record(value.record)
            let billing = value.billable
            let reuse = billing.tokens == value.record.tokens
            bool(reuse)
            if !reuse { tokens(billing.tokens) }
            bool(billing.isAggregate)
            int(billing.longCacheWrite)
            bytes.append(billing.serviceTier.rawValue)
            bool(billing.hasEventTimestamp)
            bool(billing.assumesStandardTier)
            bool(billing.domestic)
            int(billing.webSearches)
            list(value.sources) { $0.string($1) }
        }

        mutating func cursor(_ log: AgentLogCursor.Saved) {
            string(log.path)
            provider(log.provider)
            unsigned(log.offset)
            unsigned(log.identity)
            bool(log.discarding)
            date(log.modified)
            state(log.state, provider: log.provider)
            unsigned(log.fingerprint)
            if log.provider == .cursor { optional(log.cursorSample) { $0.unsigned($1) } }
        }

        mutating func unsigned(_ value: UInt64) {
            var rest = value
            repeat {
                let digit = UInt8(truncatingIfNeeded: rest) & 127
                rest >>= 7
                bytes.append(rest == 0 ? digit : digit | 128)
            } while rest != 0
        }

        mutating func int(_ value: Int) {
            unsigned(UInt64(bitPattern: Int64(value) << 1 ^ Int64(value) >> 63))
        }

        mutating func count(_ value: Int) { unsigned(UInt64(value)) }
        mutating func bool(_ value: Bool) { bytes.append(value ? 1 : 0) }

        mutating func double(_ value: Double) {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
        }

        mutating func date(_ value: Date) { double(value.timeIntervalSinceReferenceDate) }

        mutating func string(_ value: String) {
            if let position = positions[value] {
                count(position)
            } else {
                positions[value] = strings.count
                count(strings.count)
                strings.append(value)
            }
        }

        mutating func optional<Value>(_ value: Value?, _ write: (inout Writer, Value) -> Void) {
            bool(value != nil)
            if let value { write(&self, value) }
        }

        mutating func dictionary<Value>(_ values: [String: Value], _ write: (inout Writer, Value) -> Void) {
            list(values.keys.sorted()) { output, key in
                output.string(key)
                if let item = values[key] { write(&output, item) }
            }
        }

        mutating func provider(_ value: AgentProvider) { string(value.rawValue) }

        mutating func tokens(_ value: AgentTokens) {
            for part in [value.input, value.cacheWrite, value.cacheRead, value.output, value.reasoning] { int(part) }
        }

        mutating func record(_ value: AgentUsageRecord) {
            provider(value.provider)
            date(value.date)
            string(value.model)
            string(value.project)
            string(value.session)
            int(value.requests)
            tokens(value.tokens)
            optional(value.cost) { $0.double($1) }
            double(value.savings)
        }

        mutating func limits(_ value: AgentLimits) {
            provider(value.provider)
            count(value.windows.count)
            for window in value.windows {
                string(window.id)
                string(window.kind.rawValue)
                optional(window.minutes) { $0.int($1) }
                optional(window.scope) { $0.string($1) }
                double(window.usedPercent)
                optional(window.resetsAt) { $0.date($1) }
                optional(window.estimatedResetsAt) { $0.date($1) }
            }
            date(value.observedAt)
            switch value.source {
            case .sessionLog: count(0)
            case .claudeApp: count(1)
            case .account: count(2)
            }
        }

        mutating func session(_ value: AgentLiveSession) {
            string(value.id)
            provider(value.provider)
            date(value.started)
            date(value.lastActivity)
            string(value.model)
            string(value.project)
            tokens(value.tokens)
            double(value.cost)
        }

        mutating func state(_ value: AgentLogState, provider: AgentProvider) {
            string(value.session)
            string(value.project)
            string(value.model)
            bool(value.turnOpen)
            bool(value.sawUsageRecords)
            optional(value.lastTotal) { $0.tokens($1) }
            optional(value.serviceTier) { $0.bytes.append($1.rawValue) }
            bool(value.codexSubagent)
            bool(value.codexHeaderRead)
            string(value.codexRoot)
            string(value.codexTotalsSession)
            dictionary(value.copilotTotals) { $0.tokens($1) }
            dictionary(value.copilotRequests) { $0.int($1) }
            dictionary(value.copilotRequestModels) { $0.string($1) }
            dictionary(value.copilotReportedRequests) { $0.int($1) }
            optional(value.copilotTurnID) { $0.string($1) }
            bool(value.copilotFinalResponse)
            if provider == .cursor {
                int(value.cursorPromptCount)
                optional(value.cursorPromptTimestamp) { $0.date($1) }
                optional(value.cursorLastActivity) { $0.date($1) }
                let ranges = value.cursorUnmeteredMinutes.rangeView
                count(ranges.count)
                for range in ranges {
                    unsigned(UInt64(range.lowerBound))
                    unsigned(UInt64(range.count))
                }
                dictionary(value.cursorUnmeteredModelMinutes) { $0.int($1) }
                optional(value.cursorUndatedResponseThrough) { $0.date($1) }
                dictionary(value.cursorUnmeteredResponses) { writer, gap in
                    writer.optional(gap.minute) { $0.int($1) }
                    writer.string(gap.model)
                    writer.optional(gap.undatedThrough) { $0.date($1) }
                }
            }
        }
    }

    // MARK: Reading

    private struct Malformed: Error {}

    private struct Reader {
        private var remaining: ArraySlice<UInt8>
        private var strings: [String] = []

        init(bytes: [UInt8]) { remaining = bytes[...] }

        mutating func contents(for build: String) throws -> Contents {
            guard try int() == format else { throw Malformed() }
            strings = try list { input in
                let size = try input.count()
                return String(decoding: try input.take(size), as: UTF8.self)
            }
            guard try string() == build else { throw Malformed() }
            let providers = Set(try list { try $0.provider() })
            let store = try AgentUsageStore.Saved(
                records: list { try $0.entry() }, limits: list { try $0.limits() },
                codexPlan: optional { try $0.string() }, codexPlanObserved: date(),
                turns: list { try $0.session() }, waiting: list { try $0.session() })
            let logs = try list { try $0.cursor() }
            guard remaining.isEmpty else { throw Malformed() }
            return Contents(providers: providers, store: store, cursors: logs)
        }

        mutating func list<T>(_ read: (inout Reader) throws -> T) throws -> [T] {
            let size = try count()
            var items: [T] = []
            items.reserveCapacity(min(size, 4096))
            for _ in 0..<size { items.append(try read(&self)) }
            return items
        }

        mutating func entry() throws -> AgentUsageStore.Saved.Record {
            let key = try string()
            let reading = try record()
            let billed = try bool() ? reading.tokens : try tokens()
            let bill = try AgentBillable(tokens: billed, isAggregate: bool(), longCacheWrite: amount(),
                                         serviceTier: serviceTier(), hasEventTimestamp: bool(),
                                         assumesStandardTier: bool(), domestic: bool(), webSearches: amount())
            return .init(key: key, record: reading, billable: bill, sources: try list { try $0.string() })
        }

        mutating func cursor() throws -> AgentLogCursor.Saved {
            let path = try string()
            let kind = try provider()
            let end = try unsigned()
            let inode = try unsigned()
            let skipping = try bool()
            let timestamp = try date()
            let progress = try state(provider: kind, offset: end)
            let digest = try unsigned()
            let sample = kind == .cursor ? try optional { try $0.unsigned() } : nil
            return .init(path: path, provider: kind, offset: end, identity: inode, discarding: skipping,
                         modified: timestamp, state: progress, fingerprint: digest, cursorSample: sample)
        }

        mutating func byte() throws -> UInt8 {
            guard let next = remaining.popFirst() else { throw Malformed() }
            return next
        }

        mutating func serviceTier() throws -> AgentServiceTier {
            guard let tier = AgentServiceTier(rawValue: try byte()) else { throw Malformed() }
            return tier
        }

        mutating func take(_ length: Int) throws -> ArraySlice<UInt8> {
            guard remaining.count >= length else { throw Malformed() }
            let part = remaining.prefix(length)
            remaining = remaining.dropFirst(length)
            return part
        }

        mutating func unsigned() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                let digit = try byte()
                result |= UInt64(digit & 127) << shift
                if digit & 128 == 0 { return result }
            }
            throw Malformed()
        }

        mutating func int() throws -> Int {
            let raw = try unsigned()
            return Int(Int64(bitPattern: raw >> 1) ^ -Int64(bitPattern: raw & 1))
        }

        /// A count can never exceed the bytes left, which keeps a damaged
        /// file from asking for an enormous allocation.
        mutating func count() throws -> Int {
            let value = try unsigned()
            guard value <= UInt64(remaining.count) else { throw Malformed() }
            return Int(value)
        }

        mutating func bool() throws -> Bool {
            switch try byte() {
            case 0: return false
            case 1: return true
            default: throw Malformed()
            }
        }

        mutating func double() throws -> Double {
            let raw = try take(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
            let value = Double(bitPattern: UInt64(littleEndian: raw))
            guard value.isFinite else { throw Malformed() }
            return value
        }

        mutating func date() throws -> Date { Date(timeIntervalSinceReferenceDate: try double()) }

        mutating func string() throws -> String {
            let position = try unsigned()
            guard position < UInt64(strings.count) else { throw Malformed() }
            return strings[Int(position)]
        }

        mutating func optional<Value>(_ read: (inout Reader) throws -> Value) throws -> Value? {
            try bool() ? try read(&self) : nil
        }

        mutating func dictionary<Value>(_ read: (inout Reader) throws -> Value) throws -> [String: Value] {
            var values: [String: Value] = [:]
            for _ in 0..<(try count()) {
                let key = try string()
                guard values[key] == nil else { throw Malformed() }
                values[key] = try read(&self)
            }
            return values
        }

        mutating func provider() throws -> AgentProvider {
            guard let provider = AgentProvider(rawValue: try string()) else { throw Malformed() }
            return provider
        }

        /// Counts are never negative in a log, and never more than the rest
        /// of the file here.
        mutating func tokens() throws -> AgentTokens {
            AgentTokens(input: try amount(), cacheWrite: try amount(), cacheRead: try amount(),
                        output: try amount(), reasoning: try amount())
        }

        mutating func amount() throws -> Int {
            let value = try int()
            guard value >= 0 else { throw Malformed() }
            return value
        }

        mutating func record() throws -> AgentUsageRecord {
            AgentUsageRecord(provider: try provider(), date: try date(), model: try string(), project: try string(),
                             session: try string(), requests: try amount(),
                             tokens: try tokens(), cost: try optional { try $0.double() },
                             savings: try double())
        }

        mutating func limits() throws -> AgentLimits {
            let agent = try provider()
            let windows = try list { input -> AgentLimitWindow in
                let identifier = try input.string()
                guard let type = AgentLimitWindow.Kind(rawValue: try input.string()) else { throw Malformed() }
                return try AgentLimitWindow(id: identifier, kind: type, minutes: input.optional { try $0.int() },
                                            scope: input.optional { try $0.string() }, usedPercent: input.double(),
                                            resetsAt: input.optional { try $0.date() },
                                            estimatedResetsAt: input.optional { try $0.date() })
            }
            let time = try date()
            let sources: [AgentLimits.Source] = [.sessionLog, .claudeApp, .account]
            let tag = try unsigned()
            guard tag < UInt64(sources.count) else { throw Malformed() }
            return AgentLimits(provider: agent, windows: windows, observedAt: time, source: sources[Int(tag)])
        }

        mutating func session() throws -> AgentLiveSession {
            AgentLiveSession(id: try string(), provider: try provider(), started: try date(),
                             lastActivity: try date(), model: try string(), project: try string(),
                             tokens: try tokens(), cost: try double())
        }

        mutating func state(provider: AgentProvider, offset: UInt64) throws -> AgentLogState {
            var value = AgentLogState(session: try string(), project: try string(), model: try string(), turnOpen: try bool(),
                                      sawUsageRecords: try bool(), lastTotal: try optional { try $0.tokens() }, serviceTier: try optional { try $0.serviceTier() })
            value.codexSubagent = try bool()
            value.codexHeaderRead = try bool()
            value.codexRoot = try string()
            value.codexTotalsSession = try string()
            value.copilotTotals = try dictionary { try $0.tokens() }
            value.copilotRequests = try dictionary { try $0.amount() }
            value.copilotRequestModels = try dictionary { try $0.string() }
            value.copilotReportedRequests = try dictionary { try $0.amount() }
            value.copilotTurnID = try optional { try $0.string() }
            value.copilotFinalResponse = try bool()
            guard provider == .cursor else { return value }
            let maximumEntries = offset / 8
            value.cursorPromptCount = try amount()
            guard UInt64(value.cursorPromptCount) <= maximumEntries else { throw Malformed() }
            value.cursorPromptTimestamp = try optional { try $0.date() }
            value.cursorLastActivity = try optional { try $0.date() }
            let covered = try coverage(maximumEntries)
            value.cursorUnmeteredMinutes = covered
            value.cursorUnmeteredModelMinutes = try dictionary { try $0.amount() }
            for (name, minute) in value.cursorUnmeteredModelMinutes {
                guard !name.isEmpty, Self.validModel(name), covered.contains(minute) else { throw Malformed() }
            }
            value.cursorUndatedResponseThrough = try optional { try $0.date() }
            let responses = try dictionary { try $0.gap() }
            guard UInt64(responses.count) <= maximumEntries,
                  responses.keys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 }) else { throw Malformed() }
            value.restoreUnmeteredResponses(responses)
            return value
        }

        private static func validModel(_ name: String) -> Bool {
            name.utf8.count <= 256 && !name.hasPrefix("<")
        }

        private mutating func gap() throws -> CursorUnmeteredResponse {
            let minute = try optional { try $0.amount() }
            let model = try string()
            let through = try optional { try $0.date() }
            guard Self.validModel(model), minute != Int.max else { throw Malformed() }
            switch (minute, through) {
            case (.some, nil), (nil, .some):
                return CursorUnmeteredResponse(minute: minute, model: model, undatedThrough: through)
            default: throw Malformed()
            }
        }

        private mutating func coverage(_ maximum: UInt64) throws -> IndexSet {
            let limit = min(maximum, UInt64(AgentUsageSnapshot.historyDuration / 60) + 1)
            var result = IndexSet()
            var minimum: UInt64 = 0
            for _ in 0..<(try count()) {
                let first = try unsigned()
                let size = try unsigned()
                // Adjacent intervals would have been encoded as one range.
                guard first >= minimum, size != 0, size <= limit - UInt64(result.count),
                      first <= UInt64(Int.max) - size else { throw Malformed() }
                let end = first + size
                result.insert(integersIn: Int(first)..<Int(end))
                minimum = end + 1
            }
            return result
        }
    }
}
