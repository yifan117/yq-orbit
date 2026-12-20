// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rebuilt date query detection and calendar rendering.

import Foundation

/// The questions about time that people put into a search field: what day is
/// it three weeks from now, how many days until a date, what time it is
/// somewhere else. Answered by the calendar this Mac already carries, never by
/// the network: the bar promised it does not go to the internet, and that
/// promise is worth more than a currency rate.
///
/// Deliberately narrow, like the calculator: every answer needs a full pattern
/// (a number, a unit and a direction, or a time word and a place). Anything
/// short of that is left to the search, because a launcher that guesses at
/// dates turns "3 dias" into an answer nobody asked for.
enum CommandBarDates {
    struct Result: Equatable {
        /// The answer itself, written the way this Mac writes dates.
        let formatted: String
        /// One line under it: the weekday, the place, whatever gives it sense.
        let detail: String
    }

    // MARK: - Parser vocabulary
    //
    // Not visible text: people type in their own words whatever the interface
    // language is, so each set carries the languages the app speaks, already
    // folded (no accents, lower case).

    private static let todayWords: Set<String> = [
        "today", "hoje", "heute", "hoy", "oggi", "aujourdhui", "aujourd'hui",
        "segodnya", "сегодня", "bugun", "今日", "오늘", "今天",
    ]
    private static let futureWords: Set<String> = [
        "in", "em", "daqui", "dentro", "nach", "tra", "fra", "dans", "через",
        "sonra", "後", "후", "后", "from",
    ]
    private static let pastWords: Set<String> = [
        "ago", "atras", "ha", "hace", "vor", "fa", "назад", "once", "前", "전",
    ]
    private static let untilWords: Set<String> = [
        "until", "till", "ate", "hasta", "bis", "fino", "jusqu", "до", "kadar",
        "까지", "까지는",
    ]
    private static let timeWords: Set<String> = [
        "time", "hora", "horas", "hour", "uhrzeit", "uhr", "ora", "heure",
        "время", "saat", "時刻", "時間", "시간", "时间", "现在",
    ]

    private static let units: [String: Calendar.Component] = {
        var map: [String: Calendar.Component] = [:]
        func add(_ names: [String], _ component: Calendar.Component) {
            for name in names { map[name] = component }
        }
        add(["day", "days", "dia", "dias", "tag", "tage", "giorno", "giorni",
             "jour", "jours", "den", "dnya", "dney", "дня", "дней", "день",
             "gun", "gunler", "日", "일", "天"], .day)
        add(["week", "weeks", "semana", "semanas", "woche", "wochen", "settimana",
             "settimane", "semaine", "semaines", "nedelya", "недели", "недель",
             "неделя", "hafta", "週", "주", "周", "星期"], .weekOfYear)
        add(["month", "months", "mes", "meses", "monat", "monate", "mese", "mesi",
             "mois", "месяц", "месяца", "месяцев", "ay", "月", "월", "个月"], .month)
        add(["year", "years", "ano", "anos", "jahr", "jahre", "anno", "anni",
             "an", "ans", "annee", "annees", "god", "года", "лет", "год", "yil",
             "年", "년"], .year)
        return map
    }()

    /// Places whose everyday name differs from the one the time zone database
    /// uses. The database covers the rest on its own, so this stays a handful
    /// rather than a table to maintain.
    private static let placeAliases: [String: String] = [
        "londres": "London", "lisboa": "Lisbon", "roma": "Rome",
        "moscou": "Moscow", "moscovo": "Moscow", "москва": "Moscow",
        "nova york": "New_York", "nueva york": "New_York", "nova iorque": "New_York",
        "cidade do mexico": "Mexico_City", "ciudad de mexico": "Mexico_City",
        "pequim": "Beijing", "pequin": "Beijing", "toquio": "Tokyo", "tokio": "Tokyo",
        "genebra": "Geneva", "viena": "Vienna", "copenhague": "Copenhagen",
        "praga": "Prague", "atenas": "Athens", "varsovia": "Warsaw",
        "bruxelas": "Brussels", "zurique": "Zurich", "munique": "Munich",
        "colonia": "Cologne", "estocolmo": "Stockholm", "hamburgo": "Hamburg",
    ]

    private static func city(_ identifier: String) -> String {
        let name = identifier.split(separator: "/").last.map(String.init) ?? identifier
        return name.replacingOccurrences(of: "_", with: " ")
    }

    private static let zonesByCity: [String: TimeZone] = {
        let entries = TimeZone.knownTimeZoneIdentifiers.compactMap { id -> (String, TimeZone)? in
            guard let zone = TimeZone(identifier: id) else { return nil }
            return (CommandBarSearch.normalized(city(id)), zone)
        }
        var zones = Dictionary(entries, uniquingKeysWith: { first, _ in first })
        for (alias, target) in placeAliases {
            if let match = zones[CommandBarSearch.normalized(city(target))] { zones[alias] = match }
        }
        return zones
    }()

    // Gather evidence for all three kinds of question in a single scan.
    // A failed calendar operation can still fall through to another reading.
    private struct Question {
        var shift: (Int, Calendar.Component)?
        var directed = false
        var reverse = false
        var writtenDate: String?
        var clock = false
        var place: [String] = []

        init?(_ input: String) {
            let text = input.trimmingCharacters(in: .whitespaces)
            guard text.count <= 80 else { return nil }
            let words = CommandBarSearch.normalized(text).split(separator: " ").map(String.init)
            guard words.count > 1 else { return nil }
            var previous: String?
            for (i, word) in words.enumerated() {
                if shift == nil, let unit = units[word], let previous,
                   let n = Int(previous), (-10_000...10_000).contains(n) {
                    shift = (n, unit)
                }
                previous = word
                let future = futureWords.contains(word)
                let past = pastWords.contains(word)
                if future || past || todayWords.contains(word) { directed = true }
                if past || word == "-" { reverse = true }
                if writtenDate == nil, untilWords.contains(word), i + 1 < words.count {
                    writtenDate = words[(i + 1)...].joined(separator: " ")
                }
                if timeWords.contains(word) {
                    clock = true
                } else if !future && word != "a" && word != "at" && word != "de" {
                    place.append(word)
                }
            }
        }

        var zone: TimeZone? {
            guard clock, let last = place.last else { return nil }
            return zonesByCity[place.joined(separator: " ")] ?? zonesByCity[last]
        }
    }

    static func evaluate(_ input: String,
                         now: Date = Date(),
                         calendar: Calendar = .current,
                         locale: Locale = .current) -> Result? {
        guard let query = Question(input) else { return nil }
        let context = Context(now: now, calendar: calendar, locale: locale)
        if query.directed, let (count, component) = query.shift,
           let date = calendar.date(byAdding: component, value: query.reverse ? -count : count, to: now) {
            let weekday = DateFormatter()
            weekday.locale = locale
            weekday.setLocalizedDateFormatFromTemplate("EEEE")
            return Result(formatted: context.render(date), detail: weekday.string(from: date))
        }
        if let text = query.writtenDate, let answer = context.countdown(text) { return answer }
        guard let zone = query.zone else { return nil }
        let time = context.render(now, dateStyle: .none, timeStyle: .short, zone: zone)
        let day = context.render(now, dateStyle: .full, zone: zone)
        return Result(formatted: time, detail: "\(city(zone.identifier)) · \(day)")
    }

    private struct Context {
        let now: Date
        let calendar: Calendar
        let locale: Locale

        func render(_ date: Date, dateStyle: DateFormatter.Style = .long,
                    timeStyle: DateFormatter.Style = .none, zone: TimeZone? = nil) -> String {
            let writer = DateFormatter()
            writer.locale = locale
            if let zone { writer.timeZone = zone }
            writer.dateStyle = dateStyle
            writer.timeStyle = timeStyle
            return writer.string(from: date)
        }

        func countdown(_ text: String) -> Result? {
            let today = calendar.startOfDay(for: now)
            guard let target = read(text, starting: today),
                  let distance = calendar.dateComponents([.day], from: today,
                                                         to: calendar.startOfDay(for: target)).day else { return nil }
            var local = calendar
            local.locale = locale
            let duration = DateComponentsFormatter()
            duration.allowedUnits = .day
            duration.unitsStyle = .full
            duration.calendar = local
            guard let label = duration.string(from: DateComponents(day: abs(distance))) else { return nil }
            return Result(formatted: label, detail: render(target))
        }

        private func read(_ text: String, starting today: Date) -> Date? {
            let reader = DateFormatter()
            reader.locale = locale
            reader.calendar = calendar
            reader.dateStyle = .short
            if let explicit = reader.date(from: text) { return explicit }

            // For dates without a year use the locale's month/day ordering.
            // Round-trip both fields so invalid days cannot roll into March.
            let fields = text.split { !$0.isNumber }.compactMap { Int($0) }
            guard fields.count == 2 else { return nil }
            let pattern = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? ""
            let dayFirst = pattern.contains("M") && pattern.first(where: { $0 == "M" || $0 == "d" }) == "d"
            let day = fields[dayFirst ? 0 : 1]
            let month = fields[dayFirst ? 1 : 0]
            guard (1...12).contains(month), (1...31).contains(day) else { return nil }

            let year = calendar.component(.year, from: now)
            var request = DateComponents(month: month, day: day)
            for delta in 0...8 {
                request.year = year + delta
                guard let occurrence = calendar.date(from: request), occurrence >= today else { continue }
                let actual = calendar.dateComponents([.month, .day], from: occurrence)
                if actual.month == month && actual.day == day { return occurrence }
            }
            return nil
        }
    }
}
