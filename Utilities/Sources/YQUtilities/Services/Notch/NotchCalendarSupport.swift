// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Rework calendar selection, countdown scheduling and clock formatting.

import AppKit
import Foundation
import EventKit

struct NotchCalendarColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    static let fallback = Self(red: 0.35, green: 0.65, blue: 1)
}

struct NotchCalendarEvent: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let calendar: String
    let start: Date
    let end: Date
    let allDay: Bool
    let location: String
    /// Teams, Zoom or Google Meet join link from the event URL, location or notes.
    var meetingURL: URL? = nil
    var color: NotchCalendarColor = .fallback
    var calendarItemIdentifier = ""
    var recurring = false
    /// How a countdown chosen from the event's menu remembers it; see
    /// `NotchCalendarSupport.countdownKey`.
    var countdownKey = ""
}

/// What the closed island counts down to: an event's start or, while the
/// event is happening, its end.
struct NotchCalendarCountdown: Equatable, Sendable {
    let event: NotchCalendarEvent
    let ongoing: Bool

    var target: Date { ongoing ? event.end : event.start }

    /// A start shows within `leadTime` before it. An end shows during the hour
    /// before it once the event has begun, or for a joinable meeting's whole
    /// duration when Join is on, so the island keeps Join while you are late
    /// or need to rejoin.
    func isShown(at now: Date, leadTime: TimeInterval, joinsThroughEnd: Bool = false) -> Bool {
        let remaining = target.timeIntervalSince(now)
        guard remaining > 0 else { return false }
        guard ongoing else { return remaining <= leadTime }
        return event.start <= now && (keepsJoin(joinsThroughEnd) || remaining <= NotchCalendarSupport.timeLeftLeadTime)
    }

    fileprivate func keepsJoin(_ joins: Bool) -> Bool {
        ongoing && joins && event.meetingURL != nil
    }

    fileprivate func opens(leadTime: TimeInterval, joins: Bool) -> Date {
        if !ongoing { return event.start.addingTimeInterval(-leadTime) }
        if keepsJoin(joins) { return event.start }
        let lastHour = event.end.addingTimeInterval(-NotchCalendarSupport.timeLeftLeadTime)
        return max(event.start, lastHour)
    }
}

/// One calendar offered in Settings, grouped under its account like Calendar.app.
struct NotchCalendarChoice: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let sourceID: String
    let source: String
    var color: NotchCalendarColor = .fallback
}

enum NotchCalendarSupport {
    /// How long before its end the event under way counts down.
    static let timeLeftLeadTime: TimeInterval = 60 * 60

    /// Minutes before a start the countdown appears; the settings menu
    /// offers the presets, and any stored value is held to the range.
    static let defaultCountdownLeadMinutes = 60
    static let countdownLeadPresets = [15, 30, 60, 120]
    static let countdownLeadRange = 5...240

    static func countdownLeadMinutes(_ minutes: Int) -> Int {
        min(countdownLeadRange.upperBound, max(countdownLeadRange.lowerBound, minutes))
    }

    static func countdownLeadTime(in defaults: UserDefaults = .standard) -> TimeInterval {
        let stored = defaults.object(forKey: DefaultsKey.notchCalendarCountdownLead) as? Int
        return TimeInterval(countdownLeadMinutes(stored ?? defaultCountdownLeadMinutes) * 60)
    }

    // Anchor both views to the same weekday. Adding civil days keeps the
    // grid aligned across changes in the local UTC offset.
    private static func grid(from day: Date, weeks: Int, calendar: Calendar) -> [Date] {
        let weekday = calendar.component(.weekday, from: day)
        let padding = (7 + weekday - calendar.firstWeekday) % 7
        guard let first = calendar.date(byAdding: .day, value: -padding, to: day) else { return [] }
        return (0..<(7 * weeks)).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    static func monthDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        guard let month = calendar.dateInterval(of: .month, for: date) else { return [] }
        return grid(from: month.start, weeks: 6, calendar: calendar)
    }

    static func weekDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        grid(from: calendar.startOfDay(for: date), weeks: 1, calendar: calendar)
    }

    static func readInterval(month: Date?, now: Date, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let weekEnd = calendar.date(byAdding: .day, value: 7, to: today) ?? now
        if let month {
            let days = monthDays(containing: month, calendar: calendar)
            if let first = days.first, let last = days.last,
               let end = calendar.date(byAdding: .day, value: 1, to: last) {
                return DateInterval(start: first, end: calendar.isDate(month, equalTo: now, toGranularity: .month)
                                    ? max(end, weekEnd) : end)
            }
        }
        return DateInterval(start: today, end: weekEnd)
    }

    static func needsCurrentRead(visible: DateInterval, current: DateInterval,
                                 countdownEnabled: Bool) -> Bool {
        countdownEnabled && (visible.start > current.start || visible.end < current.end)
    }

    /// End dates are exclusive, including all-day events and midnight boundaries.
    static func events(_ events: [NotchCalendarEvent], on day: Date,
                       calendar: Calendar = .current) -> [NotchCalendarEvent] {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return [] }
        let rows = events.filter { event in
            event.end > interval.start && event.start < interval.end
        }
        // Day rows keep completed events and break simultaneous starts by ID.
        return rows.sorted { lhs, rhs in
            if lhs.allDay == rhs.allDay { return (lhs.start, lhs.id) < (rhs.start, rhs.id) }
            return lhs.allDay
        }
    }

    static func requestFailed(status: EKAuthorizationStatus, hasError: Bool) -> Bool {
        hasError || ![.fullAccess, .denied, .restricted].contains(status)
    }

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults)
            && AppFeature.notchCalendar.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchCalendarEnabled)
            && NotchSupport.modules(in: defaults).contains(.calendar)
    }

    static func showsCountdown(in defaults: UserDefaults = .standard) -> Bool {
        showsCountdown(chosen: false, in: defaults)
    }

    /// An event chosen from its menu counts down even while the countdown
    /// for every event is off.
    static func showsCountdown(chosen: Bool, in defaults: UserDefaults = .standard) -> Bool {
        isEnabled(in: defaults) && (chosen || defaults.bool(forKey: DefaultsKey.notchCalendarCountdown))
    }

    static func showsTimeLeft(in defaults: UserDefaults = .standard) -> Bool {
        isEnabled(in: defaults) && defaults.bool(forKey: DefaultsKey.notchCalendarTimeLeft)
    }

    /// A Join control on the closed island when the countdown event has a meeting link.
    static func showsJoinButton(in defaults: UserDefaults = .standard) -> Bool {
        isEnabled(in: defaults) && defaults.bool(forKey: DefaultsKey.notchCalendarJoinButton)
    }

    /// Whether the closed island should offer Join for this countdown.
    static func showsJoinButton(for countdown: NotchCalendarCountdown?,
                                in defaults: UserDefaults = .standard) -> Bool {
        showsJoinButton(in: defaults) && countdown?.event.meetingURL != nil
    }

    /// Whether the closed island still follows this countdown under current options.
    static func follows(_ countdown: NotchCalendarCountdown, chosen: Bool,
                        in defaults: UserDefaults = .standard) -> Bool {
        if countdown.ongoing {
            return showsTimeLeft(in: defaults) || showsJoinButton(for: countdown, in: defaults)
        }
        return showsCountdown(chosen: chosen, in: defaults)
    }

    /// The number beside a row of the month grid. Rows start on the calendar's
    /// first weekday, so the same calendar numbers them: every day of a row
    /// then shares one number, where ISO weeks would straddle two rows on a
    /// Mac whose week starts on Sunday.
    static func weekNumber(of date: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.weekOfYear, from: date)
    }

    /// What VoiceOver reads for that number, since no day's label names its week.
    static func weekNumberLabel(of date: Date, text: NotchCalendarStrings, calendar: Calendar = .current) -> String {
        String(format: text.weekNumber, weekNumber(of: date, calendar: calendar))
    }

    static func startsWeek(_ date: Date, calendar: Calendar = .current) -> Bool {
        calendar.component(.weekday, from: date) == calendar.firstWeekday
    }

    /// Names the event a countdown was chosen for across refreshes, edits and
    /// relaunches: the event itself or, in a series, one occurrence by the
    /// date it first fell on, which moving that occurrence leaves unchanged.
    static func countdownKey(identifier: String, occurrence: Date?) -> String {
        guard let occurrence else { return identifier }
        return identifier + "@" + String(occurrence.timeIntervalSinceReferenceDate.rounded())
    }

    static func isChosen(_ event: NotchCalendarEvent, in chosen: Set<String>) -> Bool {
        !event.countdownKey.isEmpty && chosen.contains(event.countdownKey)
    }

    /// Events chosen from their menu in the island, by countdown key, each
    /// with the end it had when last read. Only these identifiers are kept,
    /// never an event's text, and each is forgotten once its event ends.
    static func chosenCountdowns(in defaults: UserDefaults = .standard) -> [String: Date] {
        (defaults.dictionary(forKey: DefaultsKey.notchCalendarChosenCountdowns) ?? [:]).compactMapValues { $0 as? Date }
    }

    static func setCountdown(_ chosen: Bool, for event: NotchCalendarEvent, in defaults: UserDefaults = .standard) {
        guard !event.countdownKey.isEmpty else { return }
        var choices = chosenCountdowns(in: defaults)
        choices[event.countdownKey] = chosen ? event.end : nil
        storeChosenCountdowns(choices, in: defaults)
    }

    static func storeChosenCountdowns(_ choices: [String: Date], in defaults: UserDefaults = .standard) {
        if choices.isEmpty { defaults.removeObject(forKey: DefaultsKey.notchCalendarChosenCountdowns) }
        else { defaults.set(choices, forKey: DefaultsKey.notchCalendarChosenCountdowns) }
    }

    /// The choices after a read: an event read again keeps its current end,
    /// so a moved event stays chosen, and a choice whose event has ended is
    /// forgotten. Nil when nothing changes, so a read writes no preference.
    static func refreshedChoices(_ choices: [String: Date], events: [NotchCalendarEvent],
                                 now: Date) -> [String: Date]? {
        var refreshed = choices
        for event in events where refreshed[event.countdownKey] != nil { refreshed[event.countdownKey] = event.end }
        refreshed = refreshed.filter { $0.value > now }
        return refreshed == choices ? nil : refreshed
    }

    /// Stored as excluded identifiers so a calendar added later starts shown.
    static func excludedCalendars(in defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: DefaultsKey.notchCalendarExcluded) ?? [])
    }

    static func setCalendar(_ identifier: String, shown: Bool, in defaults: UserDefaults = .standard) {
        var excluded = excludedCalendars(in: defaults)
        if shown { excluded.remove(identifier) } else { excluded.insert(identifier) }
        defaults.set(excluded.sorted(), forKey: DefaultsKey.notchCalendarExcluded)
    }

    /// The calendars to pass to EventKit: nil reads every calendar, including
    /// ones added later. An empty result means read nothing; the caller must
    /// not hand `[]` to EventKit, which treats it like nil.
    static func calendarsToRead<C>(_ calendars: [C], excluded: Set<String>,
                                   identifier: (C) -> String) -> [C]? {
        let included = calendars.filter { !excluded.contains(identifier($0)) }
        return included.count == calendars.count ? nil : included
    }

    /// Accounts in name order, each with its calendars in name order.
    static func grouped(_ choices: [NotchCalendarChoice]) -> [[NotchCalendarChoice]] {
        Dictionary(grouping: choices, by: \.sourceID).values
            .map { $0.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
            .sorted {
                let order = $0[0].source.localizedStandardCompare($1[0].source)
                return order == .orderedSame ? $0[0].sourceID < $1[0].sourceID : order == .orderedAscending
            }
    }

    // Claim each ID at the first valid occurrence, even if a particular
    // view will hide it. A later duplicate cannot replace a finished event.
    private static func uniqueEvents(_ events: [NotchCalendarEvent]) -> [NotchCalendarEvent] {
        var seen: Set<String> = []
        return events.filter { event in
            guard event.start < event.end,
                  event.start.timeIntervalSinceReferenceDate.isFinite,
                  event.end.timeIntervalSinceReferenceDate.isFinite else { return false }
            return seen.insert(event.id).inserted
        }
    }

    private static func precedes(_ lhs: NotchCalendarEvent, _ rhs: NotchCalendarEvent) -> Bool {
        (lhs.start, lhs.end, lhs.id) < (rhs.start, rhs.end, rhs.id)
    }

    static func ordered(_ events: [NotchCalendarEvent]) -> [NotchCalendarEvent] {
        uniqueEvents(events).sorted(by: precedes)
    }

    static func upcoming(_ events: [NotchCalendarEvent], now: Date) -> [NotchCalendarEvent] {
        uniqueEvents(events).filter { $0.end > now }.sorted(by: precedes)
    }

    static func next(_ events: [NotchCalendarEvent], now: Date) -> NotchCalendarEvent? {
        uniqueEvents(events).lazy.filter { !$0.allDay && $0.end > now }.min(by: precedes)
    }

    /// Visit the same targets for display and scheduling. Even a countdown
    /// hidden by a higher priority call can have the next transition.
    private static func forEachCountdown(_ events: [NotchCalendarEvent], starts: Bool, ends: Bool,
                                         joins: Bool, chosen: Set<String>,
                                         visit: (NotchCalendarCountdown) -> Void) {
        for event in uniqueEvents(events) where !event.allDay {
            if starts || isChosen(event, in: chosen) {
                visit(NotchCalendarCountdown(event: event, ongoing: false))
            }
            if ends || (joins && event.meetingURL != nil) {
                visit(NotchCalendarCountdown(event: event, ongoing: true))
            }
        }
    }

    /// Keep Join available during a live call. Otherwise prefer the nearest
    /// target, keeping the current event when its end coincides with a start.
    static func countdown(_ events: [NotchCalendarEvent], now: Date, starts: Bool, ends: Bool,
                          joins: Bool = false, chosen: Set<String> = [],
                          leadTime: TimeInterval) -> NotchCalendarCountdown? {
        func preferred(_ lhs: NotchCalendarCountdown, over rhs: NotchCalendarCountdown) -> Bool {
            if lhs.keepsJoin(joins) != rhs.keepsJoin(joins) { return lhs.keepsJoin(joins) }
            if lhs.target != rhs.target { return lhs.target < rhs.target }
            if lhs.ongoing != rhs.ongoing { return lhs.ongoing }
            return precedes(lhs.event, rhs.event)
        }

        var best: NotchCalendarCountdown?
        forEachCountdown(events, starts: starts, ends: ends, joins: joins, chosen: chosen) { candidate in
            guard candidate.isShown(at: now, leadTime: leadTime, joinsThroughEnd: joins) else { return }
            if let best, !preferred(candidate, over: best) { return }
            best = candidate
        }
        return best
    }

    /// The Controls tile names the next start at any distance within the
    /// week read, not only in the countdown's lead time. An appointment already
    /// in progress is known; the one after it is what comes next. The month
    /// grid can load weeks further ahead, where a weekday alone would read as
    /// this week's, so the tile stops at the week.
    static func tileEvent(_ events: [NotchCalendarEvent], now: Date,
                          calendar: Calendar = .current) -> NotchCalendarEvent? {
        let week = readInterval(month: nil, now: now, calendar: calendar)
        return uniqueEvents(events).lazy.filter { event in
            !event.allDay && event.start > now && event.start < week.end
        }.min(by: precedes)
    }

    /// A start later today reads as its time; a later day adds its weekday.
    static func tileStartText(_ start: Date, now: Date, locale: Locale, calendar: Calendar = .current) -> String {
        let clock = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        let today = calendar.isDate(start, inSameDayAs: now)
        return start.formatted(today ? clock : clock.weekday(.abbreviated))
    }

    /// When the window before each moment followed opens and closes: the lead
    /// time before a start, the hour before an end (or the whole meeting when
    /// Join keeps it), which opens no earlier than its event's start.
    static func countdownTransition(_ events: [NotchCalendarEvent], now: Date, starts: Bool, ends: Bool,
                                    joins: Bool = false, chosen: Set<String> = [],
                                    leadTime: TimeInterval) -> Date? {
        var next: Date?
        func consider(_ date: Date) {
            guard date > now else { return }
            next = next.map { min($0, date) } ?? date
        }
        forEachCountdown(events, starts: starts, ends: ends, joins: joins, chosen: chosen) { countdown in
            consider(countdown.opens(leadTime: leadTime, joins: joins))
            consider(countdown.target)
        }
        return next
    }

    static let stripDotWidth: CGFloat = 6
    static let stripTitleSpacing: CGFloat = 5
    static let stripClockSpacing: CGFloat = 4
    static let stripJoinSpacing: CGFloat = 6
    static let stripClockSize: CGFloat = 13
    static let stripLineHeight: CGFloat = {
        let clock = NSFont.monospacedDigitSystemFont(ofSize: stripClockSize, weight: .medium)
        return (clock.ascender - clock.descender + clock.leading).rounded(.up)
    }()

    private static let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let hrefDetector = try? NSRegularExpression(
        pattern: #"href\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive])

    /// The first Teams, Zoom or Google Meet link on the event: its URL field,
    /// then its location, then its notes. Other http links stay out so a map
    /// or agenda page never becomes Join. Notes are only scanned in memory.
    static func meetingURL(url: URL?, location: String, notes: String?) -> URL? {
        if let url, isMeetingURL(url) { return url }
        for text in [location, notes ?? ""] {
            if let found = firstMeetingURL(in: text) { return found }
        }
        return nil
    }

    static func isMeetingURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        let web = scheme == "http" || scheme == "https"
        let host = url.host?.lowercased()
        func hasDomain(_ domain: String) -> Bool {
            host == domain || host?.hasSuffix("." + domain) == true
        }
        let path = url.path.lowercased()
        if hasDomain("zoom.us") || hasDomain("zoom.com") || hasDomain("zoomgov.com") {
            if scheme == "zoommtg" || scheme == "zoomus" {
                guard path == "/join",
                      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                else { return false }
                return items.contains { item in
                    item.name.lowercased() == "confno"
                        && item.value?.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil
                }
            }
            guard web else { return false }
            return path.range(of: #"^/(?:[jws]/[0-9]+|my/[a-z0-9._-]+|wc/(?:join/[0-9]+|[0-9]+/(?:join|start)))/?$"#,
                              options: .regularExpression) != nil
        }
        let nativeTeams = scheme == "msteams" || scheme == "ms-teams"
        if hasDomain("teams.microsoft.com") || hasDomain("teams.live.com") || hasDomain("teams.office.com")
            || (nativeTeams && host == nil) {
            guard web || nativeTeams else { return false }
            return path.range(of: #"^/(?:meet/[0-9]+|(?:l/)?meetup-join/[^/\s]+(?:/[0-9]+)?)/?$"#,
                              options: .regularExpression) != nil
        }
        if hasDomain("meet.google.com"), web || scheme == "googlemeet" {
            return path.range(of: #"^/(?:[a-z]{3}-[a-z]{4}-[a-z]{3}|lookup/[^/\s]+)/?$"#,
                              options: .regularExpression) != nil
        }
        return false
    }

    static func firstMeetingURL(in text: String) -> URL? {
        let trimmed = decodeHTMLEntities(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty else { return nil }
        // Foundation can encode the remainder of an invitation into a URL.
        // Let the detector find the link's end when the field contains prose.
        if !trimmed.contains(where: \.isWhitespace) {
            if let direct = URL(string: trimmed), isMeetingURL(direct) { return direct }
            if !trimmed.contains("://"),
               let https = URL(string: "https://" + trimmed), isMeetingURL(https) { return https }
        }
        for candidate in urls(in: trimmed) where isMeetingURL(candidate) { return candidate }
        return nil
    }

    /// Links found by the system detector, plus `href="…"` values Outlook
    /// HTML notes leave when the detector skips the markup.
    static func urls(in text: String) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        func append(_ url: URL) {
            let key = url.absoluteString.lowercased()
            if seen.insert(key).inserted { found.append(url) }
        }
        if let detector = linkDetector {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in detector.matches(in: text, options: [], range: range) {
                if let url = match.url { append(url) }
            }
        }
        if let hrefDetector {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            hrefDetector.enumerateMatches(in: text, options: [], range: range) { match, _, _ in
                guard let match, match.numberOfRanges > 1,
                      let hrefRange = Range(match.range(at: 1), in: text),
                      let url = URL(string: String(text[hrefRange])) else { return }
                append(url)
            }
        }
        return found
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    /// Width reserved for the icon-only Join control beside the countdown clock.
    static let stripJoinWidth: CGFloat = 22

    /// Reserve one clock shape for the selected lead, including restored
    /// values, so counting through 100 minutes does not resize the island.
    static func countdownShape(leadTime: TimeInterval) -> String {
        // Supported leads span at most 240 minutes. Partial minutes round up.
        return leadTime.isFinite && leadTime > 99 * 60 ? "000:00" : "00:00"
    }

    /// The time beside the countdown clock in the closed island: when the
    /// event starts or, while it is happening, when it ends.
    static func timeText(_ countdown: NotchCalendarCountdown, locale: Locale) -> String {
        (countdown.ongoing ? "→\u{2009}" : "·\u{2009}")
            + countdown.target.formatted(.dateTime.hour().minute().locale(locale))
    }

    private static func secondsRemaining(until target: Date, now: Date) -> TimeInterval {
        let interval = target.timeIntervalSince(now)
        guard interval.isFinite, interval > 0, interval < Double(Int.max) else { return 0 }
        return interval.rounded(.up)
    }

    static func countdownText(until start: Date, now: Date) -> String {
        let seconds = Int(secondsRemaining(until: start, now: now))
        let parts = seconds.quotientAndRemainder(dividingBy: 60)
        return String(format: "%d:%02d", parts.quotient, parts.remainder)
    }

    static func countdownAccessibilityText(until start: Date, now: Date, locale: Locale) -> String {
        let seconds = secondsRemaining(until: start, now: now)
        return Duration.seconds(seconds).formatted(.units(
            allowed: [.minutes, .seconds], width: .wide,
            fractionalPart: .hide(rounded: .down)).locale(locale))
    }

    /// The link Calendar resolves to one appointment. A series shares one
    /// identifier across its occurrences, so the clicked start (UTC, or the
    /// local day for all-day events) picks the right one.
    static func eventURL(_ event: NotchCalendarEvent, calendar: Calendar = .current) -> URL? {
        guard !event.calendarItemIdentifier.isEmpty,
              let identifier = event.calendarItemIdentifier
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        var path = "ical://ekevent/"
        if event.recurring {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = event.allDay ? calendar.timeZone : TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            path += formatter.string(from: event.start) + "/"
        }
        return URL(string: path + identifier + "?method=show&options=more")
    }

    static func nextRefresh(_ events: [NotchCalendarEvent], now: Date,
                            calendar: Calendar = .current) -> Date {
        var refresh = now.addingTimeInterval(900)
        let today = calendar.startOfDay(for: now)
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), tomorrow > now {
            refresh = min(refresh, tomorrow)
        }
        for event in uniqueEvents(events) where event.end > now {
            let boundary = event.start > now ? event.start : event.end
            refresh = min(refresh, boundary)
        }
        return refresh
    }
}
