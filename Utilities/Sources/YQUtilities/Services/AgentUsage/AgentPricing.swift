// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Merge legacy corrections with the shipped tier list within the model limit.
// YQ modification 2026-12-20 — Validate rate tables and calculate charges by request category.

import Foundation

/// US dollars per million tokens, from each provider's published API list.
struct AgentPrice: Equatable {
    let input: Double
    let output: Double
    let cacheRead: Double
    /// Short-lived cache writes. Providers that do not bill writes separately
    /// charge the input price.
    let cacheWrite: Double
    /// Long-lived cache writes.
    let cacheWriteLong: Double
    /// Premium for the fast tier, on every token category, where it is sold.
    var fastMultiplier: Double? = 1
    var ultrafast: AgentUltrafastPrice?
    /// A premium on the whole request once the prompt passes a threshold,
    /// for the models that charge one.
    var longContext: AgentLongContext?
}

/// Multipliers on Standard rates, chosen using the time of the response.
struct AgentUltrafastPrice: Equatable {
    let promotionalMultiplier: Double
    let listMultiplier: Double
    let listStartsAt: Date
}

enum AgentServiceTier: UInt8 {
    case standard = 0, fast, ultrafast, unknown
}

/// Past `above` prompt tokens, input and cache rates are multiplied by
/// `input` and output by `output`, on top of any fast tier.
struct AgentLongContext: Equatable {
    let above: Int
    let input: Double
    let output: Double
}

/// What one response bills, beyond its model.
struct AgentBillable: Equatable {
    var tokens = AgentTokens()
    /// Session totals do not reveal individual prompt sizes. Price these at
    /// base rates instead of inferring a long-context request from their sum.
    var isAggregate = false
    /// The part of `tokens.cacheWrite` kept for an hour.
    var longCacheWrite = 0
    var serviceTier: AgentServiceTier = .standard
    /// Log readers may have substituted a file time for a missing event timestamp.
    var hasEventTimestamp = true
    /// Another copy of this response can supply a tier that its log omitted.
    var assumesStandardTier = false
    /// Inference pinned to the United States.
    var domestic = false
    var webSearches = 0
}

/// Every price the island knows, kept out of the code: a copy ships with the
/// app, and a newer one published with the project replaces it, so a model
/// launched after a release gets its API value without an update. Fields a
/// later list adds are ignored; a list that breaks these rules is refused as a
/// whole, and the last good one stays.
struct AgentPriceList: Equatable {
    struct Model: Equatable {
        let id: String
        let price: AgentPrice
    }

    struct Plan: Equatable {
        /// Found inside the plan the agents record, like "max_20x".
        let match: String
        let name: String
        let monthly: Double?
    }

    /// Only a list written for this reader is used; a later, incompatible
    /// one waits for an app that understands it.
    static let schema = 1
    static let maximumSize = 256 << 10
    private static let maximumModels = 500

    /// The day the list was last reviewed; the newer of two lists wins.
    let updated: Date
    let claude: [Model]
    var codex: [Model]
    let claudePlans: [Plan]
    let codexPlans: [Plan]
    let webSearch: Double
    let usOnlyMultiplier: Double
    /// These trailing Codex entries carry explicit tier availability. Older lists omit the section.
    var tieredModelCount: Int?

    static let empty = AgentPriceList(updated: .distantPast, claude: [], codex: [], claudePlans: [], codexPlans: [],
                                      webSearch: 0, usOnlyMultiplier: 1)

    static func decode(_ data: Data) -> AgentPriceList? {
        guard data.count <= maximumSize else { return nil }
        return try? read(Field(JSONSerialization.jsonObject(with: data)))
    }

    private enum Invalid: Error { case field }

    /// Optional fields are optional only when absent. A null or malformed
    /// object aborts the entire import, including any previously read rows.
    private struct Field {
        let raw: Any
        init(_ raw: Any) { self.raw = raw }

        func value<T>() throws -> T {
            guard let value = raw as? T else { throw Invalid.field }
            return value
        }

        func optional(_ key: String) throws -> Field? {
            let object: [String: Any] = try value()
            return object[key].map(Field.init)
        }

        func required(_ key: String) throws -> Field {
            guard let child = try optional(key) else { throw Invalid.field }
            return child
        }

        func amount(_ bounds: ClosedRange<Double> = 0...1_000) throws -> Double {
            let n: NSNumber = try value()
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), bounds.contains(n.doubleValue) else { throw Invalid.field }
            return n.doubleValue
        }

        func identifier(limit: Int) throws -> String {
            let text: String = try value()
            guard (1...limit).contains(text.utf8.count) else { throw Invalid.field }
            for byte in text.utf8 {
                switch byte {
                case 97...122, 48...57, 45, 46, 95: continue // a-z, 0-9, dash, dot, underscore
                default: throw Invalid.field
                }
            }
            return text
        }

        func rows() throws -> [Field] {
            let values: [Any] = try value()
            return values.map(Field.init)
        }
    }

    private static func read(_ root: Field) throws -> Self {
        let stamp: String = try root.required("updated").value()
        guard try root.required("schema").amount() == Double(schema), let updated = day(stamp) else {
            throw Invalid.field
        }
        let anthropic = try root.required("claude")
        let openAI = try root.required("codex")
        let extra = try openAI.optional("tieredModels")?.rows()
        return try Self(updated: updated,
                        claude: models(anthropic, claude: true),
                        codex: models(openAI, claude: false, additional: extra ?? []),
                        claudePlans: plans(anthropic), codexPlans: plans(openAI),
                        webSearch: anthropic.required("webSearch").amount(0...1),
                        usOnlyMultiplier: anthropic.required("usOnlyMultiplier").amount(1...3),
                        tieredModelCount: extra?.count)
    }

    private static func plans(_ provider: Field) throws -> [Plan] {
        let rows = try provider.required("plans").rows()
        guard rows.count <= 50 else { throw Invalid.field }
        return try rows.map { row in
            let title: String = try row.required("name").value()
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...24).contains(name.count) else { throw Invalid.field }
            return try Plan(match: row.required("match").identifier(limit: 40), name: name,
                            monthly: row.optional("monthly")?.amount(0...100_000))
        }
    }

    private static func models(_ provider: Field, claude: Bool, additional: [Field] = []) throws -> [Model] {
        let base = try provider.required("models").rows()
        guard !base.isEmpty, base.count + additional.count <= maximumModels else { throw Invalid.field }
        var ids = Set<String>()
        func model(_ row: Field, explicit: Bool) throws -> Model {
            let id = try row.required("id").identifier(limit: 64)
            guard id.hasPrefix("claude-") == claude, ids.insert(id).inserted else { throw Invalid.field }
            let input = try row.required("input").amount()
            let write = try row.optional("cacheWrite")?.amount() ?? input
            let fast = try row.optional("fastMultiplier")?.amount(1...10)
            let schedule = try row.optional("ultrafast")
            guard explicit || schedule == nil else { throw Invalid.field }
            let price = try AgentPrice(input: input, output: row.required("output").amount(),
                                       cacheRead: row.required("cacheRead").amount(), cacheWrite: write,
                                       cacheWriteLong: row.optional("cacheWriteLong")?.amount() ?? write,
                                       fastMultiplier: explicit ? fast : (fast ?? 1),
                                       ultrafast: schedule.map(ultrafast),
                                       longContext: row.optional("longContext").map(context))
            return Model(id: id, price: price)
        }
        let standard = try base.map { try model($0, explicit: false) }
        return try standard + additional.map { try model($0, explicit: true) }
    }

    private static func context(_ row: Field) throws -> AgentLongContext {
        try AgentLongContext(above: Int(row.required("above").amount(1_000...10_000_000)),
                             input: row.required("inputMultiplier").amount(1...10),
                             output: row.required("outputMultiplier").amount(1...10))
    }

    private static func ultrafast(_ row: Field) throws -> AgentUltrafastPrice {
        let text: String = try row.required("listStartsAt").value()
        let iso = ISO8601DateFormatter()
        guard let date = iso.date(from: text), iso.string(from: date) == text else { throw Invalid.field }
        return try AgentUltrafastPrice(promotionalMultiplier: row.required("promotionalMultiplier").amount(1...10),
                                       listMultiplier: row.required("listMultiplier").amount(1...10), listStartsAt: date)
    }

    /// The newer of the list inside the app and the last one downloaded. On
    /// the same day the download wins, since it may carry a correction.
    static func newer(_ shipped: AgentPriceList?, _ downloaded: AgentPriceList?) -> AgentPriceList? {
        guard var result = downloaded else { return shipped }
        guard let shipped else { return result }
        if shipped.updated > result.updated { return shipped }
        // An explicit empty section withdraws the tier. Only fill an absent section.
        guard result.tieredModelCount == nil, let count = shipped.tieredModelCount else { return result }
        let tiers = shipped.codex.suffix(count)
        let reserved = Set(tiers.lazy.map(\.id))
        var combined = result.codex
        combined.removeAll { reserved.contains($0.id) }
        guard combined.count <= maximumModels - count else { return result }
        combined.append(contentsOf: tiers)
        result.codex = combined
        result.tieredModelCount = count
        return result
    }

    /// "2026-09-22", read as that day in UTC.
    private static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (2024...2100).contains(parts[0]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }
}

/// Costs are what the same traffic would bill through the API. A plan pays a
/// flat price instead, so the island presents them as API value.
enum AgentPricing {
    private static let lock = NSLock()
    private static var installed = AgentPriceList.empty

    /// The list prices come from, safe to read from any thread.
    static var list: AgentPriceList { lock.withLock { installed } }

    /// Makes `list` the one prices come from; false when nothing changes.
    @discardableResult
    static func install(_ list: AgentPriceList) -> Bool {
        lock.withLock {
            guard installed != list else { return false }
            installed = list
            return true
        }
    }

    /// Provider prefixes, snapshot dates and context tags vary by where the
    /// model runs; the family name in the middle does not.
    static func normalized(_ model: String) -> String {
        var text = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let origin = text.range(of: "claude-")?.lowerBound {
            text = text[origin...].replacingOccurrences(of: ".", with: "-")
        }
        let start = text.lastIndex(of: "/").map { text.index(after: $0) } ?? text.startIndex
        return String(text[start...].prefix { $0 != "[" && $0 != "@" })
    }

    /// Words that make a variant a model of its own, with its own price.
    static let siblings = ["mini", "nano", "pro", "lite", "research", "search", "audio", "realtime",
                           "transcribe", "tts", "cyber", "image", "law"]

    /// A short numeric suffix is a separate release. Four or more digits
    /// can identify a dated snapshot. Defer the sibling check until the
    /// most specific family is known, since that family can name the sibling.
    static func price(for model: String, in list: AgentPriceList = AgentPricing.list) -> AgentPrice? {
        let id = normalized(model)
        let families = id.hasPrefix("claude-") ? list.claude : list.codex
        var winner: AgentPrice?
        var length = -1
        for family in families where id.hasPrefix(family.id) {
            let count = family.id.count
            guard count > length else { continue }
            let tail = id.dropFirst(count)
            guard let separator = tail.first else { return family.price }
            guard separator == "-" || separator == ":" || separator == "_" else { continue }
            let digits = tail.dropFirst().prefix(4).prefix(while: \.isNumber)
            guard digits.isEmpty || digits.count == 4 else { continue }
            length = count
            winner = family.price
        }
        guard length >= 0 else { return nil }
        let suffix = id.dropFirst(length)
        return siblings.contains(where: { suffix.contains($0) }) ? nil : winner
    }

    private static func premium(_ bill: AgentBillable, _ rates: AgentPrice, at date: Date?) -> Double? {
        switch bill.serviceTier {
        case .unknown: return nil
        case .standard: return 1
        case .fast: return rates.fastMultiplier
        case .ultrafast:
            guard bill.hasEventTimestamp, let response = date, let schedule = rates.ultrafast else { return nil }
            if response >= schedule.listStartsAt { return schedule.listMultiplier }
            return schedule.promotionalMultiplier
        }
    }

    static func cost(_ billable: AgentBillable, model: String, at date: Date? = nil) -> (cost: Double?, savings: Double) {
        let counts = billable.tokens
        if billable.isAggregate && counts.total == 0 { return (0, 0) }
        let catalog = list
        guard let rates = price(for: model, in: catalog),
              let tier = premium(billable, rates, at: date) else { return (nil, 0) }
        let base = tier * (billable.domestic ? catalog.usOnlyMultiplier : 1)
        let context = rates.longContext.flatMap { rule in
            !billable.isAggregate && counts.prompt > rule.above ? rule : nil
        }
        let inputFactor = base * (context?.input ?? 1)
        let outputFactor = base * (context?.output ?? 1)
        let extended = min(counts.cacheWrite, max(billable.longCacheWrite, 0))
        func input(_ quantity: Int, _ price: Double) -> Double {
            Double(quantity) * price * inputFactor
        }
        // Preserve invoice order and convert from per-million rates once.
        var subtotal = input(counts.input, rates.input)
        subtotal += input(counts.cacheWrite - extended, rates.cacheWrite)
        subtotal += input(extended, rates.cacheWriteLong)
        subtotal += input(counts.cacheRead, rates.cacheRead)
        subtotal += Double(counts.output) * rates.output * outputFactor
        let search = Double(max(billable.webSearches, 0)) * catalog.webSearch
        let saved = input(counts.cacheRead, max(0, rates.input - rates.cacheRead))
        return (subtotal / 1_000_000 + search, saved / 1_000_000)
    }

    static func displayName(_ model: String) -> String {
        let id = normalized(model)
        let claude = id.hasPrefix("claude-")
        guard claude || id.hasPrefix("gpt-") else { return id }
        var body = id.dropFirst(claude ? 7 : 4)
        if claude { body = body.prefix { $0 != ":" } }
        var words: [String] = []
        var version: [String] = []
        for part in body.split(separator: "-") {
            if part == "latest" || (part.count >= 6 && part.allSatisfy(\.isNumber)) { continue }
            if claude {
                if part.first == "v", part.dropFirst().first?.isNumber == true { continue }
                if part.allSatisfy({ $0.isNumber || $0 == "." }) {
                    version.append(String(part))
                    continue
                }
            }
            words.append(String(part))
        }
        if claude {
            var title = words.map(\.capitalized)
            if !version.isEmpty { title.insert(version.joined(separator: "."), at: min(1, title.count)) }
            return title.joined(separator: " ")
        }
        // Strip yyyy-mm-dd only if a model name precedes it.
        if words.count > 3, let year = Int(words[words.count - 3]), (2000...2100).contains(year),
           words.suffix(2).allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }) {
            words.removeLast(3)
        }
        var title = ["GPT"]
        for (index, word) in words.enumerated() {
            if index == 0 && word.first?.isNumber == true { title[0] += "-" + word }
            else { title.append(word.capitalized) }
        }
        return title.joined(separator: " ")
    }
}

/// Subscriptions, recognized from what the agents keep on disk.
enum AgentPlans {
    static func claude(organizationType: String?, rateLimitTier: String?,
                       list: AgentPriceList = AgentPricing.list) -> AgentPlan? {
        let type = (organizationType ?? "").lowercased()
        let recorded = (rateLimitTier ?? "").lowercased() + " " + type
        if let plan = list.claudePlans.first(where: { recorded.contains($0.match) }) {
            return AgentPlan(name: plan.name, monthlyPrice: plan.monthly)
        }
        // A plan newer than the list still shows its own name.
        let name = type.replacingOccurrences(of: "claude_", with: "").replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : AgentPlan(name: name.capitalized, monthlyPrice: nil)
    }

    static func codex(planType: String?, list: AgentPriceList = AgentPricing.list) -> AgentPlan? {
        guard let raw = planType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        if let plan = list.codexPlans.first(where: { $0.match == raw }) {
            return AgentPlan(name: plan.name, monthlyPrice: plan.monthly)
        }
        return AgentPlan(name: raw.prefix(1).uppercased() + raw.dropFirst(), monthlyPrice: nil)
    }
}
