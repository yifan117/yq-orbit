// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Rework timed lyrics, catalogue matching and artist lookups.
// Modified by YQ Software Solutions on 2026-12-20. Validate metadata and consolidate artist and album candidates.

import Foundation

struct NotchMusicIdentity: Equatable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let bundle: String?
    let pid: Int32?
    let itemIdentifier: String?

    init(_ playback: NotchPlayback) {
        title = playback.track.title ?? ""
        artist = playback.track.artist ?? ""
        album = playback.track.album ?? ""
        duration = playback.duration.rounded()
        bundle = playback.track.appBundleIdentifier
        pid = playback.track.appPID
        itemIdentifier = playback.itemIdentifier
    }
}

struct NotchLyricLine: Equatable, Identifiable {
    let time: Double
    let text: String
    var id: Double { time }
}

struct NotchLyrics: Equatable {
    let lines: [NotchLyricLine]
    let plain: String
    let instrumental: Bool

    /// Highlighting changes only at lyric boundaries. Rebuild this schedule
    /// when playback or the user's offset changes, with no clock while paused.
    func changeDates(for playback: NotchPlayback, offset: Double, from now: Date) -> [Date] {
        guard playback.hasPosition && playback.isPlaying, offset.isFinite,
              playback.rate > 0 && playback.rate.isFinite else { return [now] }
        let position = playback.position(at: now)
        let sample = playback.sampledAt.timeIntervalSinceReferenceDate
        let future = lines.compactMap { line -> Date? in
            let boundary = line.time + offset
            guard boundary > position, boundary <= playback.duration else { return nil }
            let date = sample + (boundary - playback.elapsed) / playback.rate
            guard date.isFinite else { return nil }
            // Rounding down can leave the previous verse highlighted.
            return Date(timeIntervalSinceReferenceDate: max(now.timeIntervalSinceReferenceDate, date).nextUp)
        }
        // A finite SwiftUI timeline can omit its last entry.
        return future.isEmpty ? [now] : [now] + future + [.distantFuture]
    }

    func activeIndex(at position: Double, offset: Double = 0) -> Int? {
        guard position.isFinite, offset.isFinite else { return nil }
        let time = position - offset
        // Binary lifting counts the prefix that has already started.
        var count = 0
        var step = 1
        while step <= lines.count / 2 { step *= 2 }
        while step != 0 {
            let probe = count + step
            if probe <= lines.count && lines[probe - 1].time <= time { count = probe }
            step /= 2
        }
        return count > 0 ? count - 1 : nil
    }
}

/// At most one recording's lyrics and adjustment remain in memory. Hiding the
/// view does not alter this cache; a different or absent playback clears it.
struct NotchLyricsMemory {
    private(set) var track: NotchMusicIdentity?
    private(set) var lyrics: NotchLyrics?
    private(set) var offset = 0.0

    mutating func select(_ next: NotchMusicIdentity?) {
        guard next != track else { return }
        track = next
        lyrics = nil
        offset = 0
    }

    @discardableResult mutating func replace(_ lyrics: NotchLyrics?, for expected: NotchMusicIdentity) -> Bool {
        guard track == expected else { return false }
        self.lyrics = lyrics
        offset = 0
        return true
    }

    mutating func adjustOffset(by amount: Double) {
        guard track != nil, amount.isFinite else { return }
        offset = min(10, max(-10, ((offset + amount) * 4).rounded() / 4))
    }

    mutating func resetOffset() { offset = 0 }
    mutating func clear() { self = Self() }
}

/// A server-side lookup failure may still have working search results. Network
/// failures and client/rate-limit responses must not fan out into more requests.
enum NotchLyricsDownloadResult {
    case payload(Data), missing, serviceUnavailable, failed
    var data: Data? { if case let .payload(data) = self { return data }; return nil }
    var failed: Bool {
        switch self { case .failed, .serviceUnavailable: return true; default: return false }
    }
    var canSearch: Bool { if case .failed = self { return false }; return true }
}

enum NotchLyricsSupport {
    static let maximumBytes = 128 * 1024
    static let maximumLines = 2000

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.notchLyrics.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchLyricsEnabled)
            && NotchSupport.modules(in: defaults).contains(.music)
    }

    static func onlineEnabled(in defaults: UserDefaults = .standard) -> Bool {
        isEnabled(in: defaults) && defaults.bool(forKey: DefaultsKey.notchLyricsOnline)
    }

    static func lookupURL(for track: NotchMusicIdentity) -> URL? {
        guard let album = validatedAlbum(for: track) else { return nil }
        var fields = [URLQueryItem(name: "track_name", value: track.title),
                      URLQueryItem(name: "artist_name", value: track.artist)]
        if !album.isEmpty { fields.append(URLQueryItem(name: "album_name", value: album)) }
        fields.append(URLQueryItem(name: "duration", value: String(track.duration)))
        return lyricsURL(path: "/api/get", fields: fields)
    }

    // An empty release is valid. A nil result rejects the entire request,
    // including discovery queries that would omit the release or shorten the title.
    private static func validatedAlbum(for track: NotchMusicIdentity) -> String? {
        guard track.duration.isFinite, (1...3600).contains(track.duration) else { return nil }
        for field in [track.title, track.artist] {
            guard field.utf8.count <= 1024,
                  !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        }
        let album = catalogAlbum(track.album)
        return album.utf8.count <= 1024 ? album : nil
    }

    private static func lyricsURL(path: String, fields: [URLQueryItem]) -> URL? {
        var request = URLComponents()
        request.scheme = "https"
        request.host = "lrclib.net"
        request.path = path
        request.queryItems = fields
        return request.url
    }

    static func decode(_ data: Data, for track: NotchMusicIdentity) -> NotchLyrics? {
        guard data.count <= maximumBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              equal(object["trackName"] as? String, track.title),
              equal(object["artistName"] as? String, track.artist),
              albumMatches(object["albumName"] as? String, track.album),
              let duration = object["duration"] as? Double, duration.isFinite,
              abs(duration - track.duration) <= 2 else { return nil }
        return Payload(object, duration: track.duration, search: false).lyrics
    }

    private typealias Record = [String: Any]

    // Preserve the original words for deterministic tie breaking even if
    // the instrumental flag suppresses them in the displayed result.
    private struct Payload {
        let plain: String
        let lines: [NotchLyricLine]
        let instrumental: Bool

        init(_ row: Record, duration: Double, search: Bool) {
            let text = row["plainLyrics"] as? String ?? ""
            plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
            instrumental = row["instrumental"] as? Bool == true
            let source = row["syncedLyrics"] as? String ?? ""
            lines = search ? catalogLines(source, duration: duration) : parse(source, duration: duration)
        }

        var lyrics: NotchLyrics? {
            if instrumental { return NotchLyrics(lines: [], plain: "", instrumental: true) }
            guard !plain.isEmpty || !lines.isEmpty else { return nil }
            return NotchLyrics(lines: lines, plain: plain, instrumental: false)
        }

        var stableKey: String {
            plain + "\n" + lines.map { "\($0.time):\($0.text)" }.joined(separator: "\n")
        }
    }

    /// /get can return canonical punctuation and credit separators even for an
    /// exact query. Accept those cosmetic differences without relaxing its album
    /// or recording-length constraints.
    static func decodeCatalogMatch(_ data: Data, for track: NotchMusicIdentity) -> NotchLyrics? {
        guard data.count <= maximumBytes,
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = object["trackName"] as? String,
              let artist = object["artistName"] as? String,
              let album = object["albumName"] as? String,
              Recording(track).accepts(title: title),
              !key(track.artist).isEmpty, creditsMatch(artist, track.artist),
              track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || key(catalogAlbum(album)) == key(catalogAlbum(track.album)) else { return nil }
        object["trackName"] = track.title
        object["artistName"] = track.artist
        object["albumName"] = track.album
        guard let canonical = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return decode(canonical, for: track)
    }

    // Search replies contain up to twenty complete lyric records, rather than
    // the single record returned by /get. Bound both the envelope and each entry.
    static let maximumSearchBytes = 1024 * 1024

    struct Candidate {
        let lyrics: NotchLyrics
        let score: Int
        let distance: Double
        let recordID: Int?
        let stableKey: String
    }

    /// Keep the player's exact credits first. Fallbacks name the primary artist
    /// and normalize punctuation/Latin accents and Russian е/ё for catalog search.
    /// Never remove recording qualifiers (live, remix, acoustic, etc.).
    static func searchURLs(for track: NotchMusicIdentity) -> [URL] {
        guard lookupURL(for: track) != nil else { return [] }
        let lead = artistNames(track.artist).first ?? track.artist
        var searches: [URL] = []
        var credits = Set<String>()
        func add(_ title: String, by artist: String) {
            guard !title.isEmpty, !artist.isEmpty else { return }
            let key = title.lowercased() + "\n" + artist.lowercased()
            guard credits.insert(key).inserted else { return }
            var request = URLComponents()
            request.scheme = "https"
            request.host = "lrclib.net"
            request.path = "/api/search"
            request.queryItems = [URLQueryItem(name: "track_name", value: title),
                                  URLQueryItem(name: "artist_name", value: artist)]
            if let url = request.url, !searches.contains(url) { searches.append(url) }
        }
        add(track.title, by: track.artist)
        add(track.title, by: lead)
        add(searchText(track.title), by: searchText(lead))
        return searches
    }

    static func searchCandidates(_ data: Data, for track: NotchMusicIdentity, durationTolerance: Double = 2,
                                 verifiedArtistAliases: [String] = []) -> [Candidate] {
        let rows = records(data)
        guard !rows.isEmpty else { return [] }
        let match = Recording(track, aliases: verifiedArtistAliases)
        var matches = [Candidate]()
        for row in rows {
            guard let length = row["duration"] as? Double, length.isFinite else { continue }
            let difference = abs(length - track.duration)
            guard difference <= durationTolerance,
                  let score = match.score(row),
                  let size = try? JSONSerialization.data(withJSONObject: row).count,
                  size <= maximumBytes else { continue }
            let payload = Payload(row, duration: track.duration, search: true)
            guard let lyrics = payload.lyrics else { continue }

            let total = score + (lyrics.lines.isEmpty ? 0 : 1)
            let id = row["id"] as? Int ?? 0
            matches.append(Candidate(lyrics: lyrics, score: total, distance: difference,
                                     recordID: id > 0 ? id : nil, stableKey: payload.stableKey))
        }
        return matches
    }

    private static func records(_ data: Data) -> [Record] {
        guard data.count <= maximumSearchBytes,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [Record],
              rows.count <= 20 else { return [] }
        return rows
    }

    // Compile the expected title and credits once per response. A guest
    // may appear in the title under a first name, but cannot replace the
    // primary performer in an otherwise unrelated collaboration.
    private struct Recording {
        let track: NotchMusicIdentity
        let title: String
        let album: String
        let kinds: Set<String>
        let guests: Set<String>
        let firstNames: Set<String>
        let artist: String
        let collaborators: Set<String>
        let permitted: Set<String>
        let aliases: Set<String>
        let primary: String?
        let solo: Bool

        init(_ track: NotchMusicIdentity, aliases verified: [String] = []) {
            self.track = track
            title = titleKey(track.title)
            album = key(catalogAlbum(track.album))
            kinds = recordingKinds(track.album)
            let names = artistNames(track.artist)
            let featured = featuredNames(track.title)
            let contributors = featured + names.dropFirst()
            guests = Set(contributors.map(key))
            firstNames = Set(contributors.compactMap { searchText($0).split(separator: " ").first.map(String.init) })
            artist = key(track.artist)
            primary = names.first.map(key)
            solo = names.count == 1
            aliases = Set(verified.map(key))
            collaborators = Set(names.map(key))
            permitted = collaborators.union(guests).union(aliases)
        }

        func accepts(title candidate: String) -> Bool {
            guard !title.isEmpty, titleKey(candidate) == title else { return false }
            return featuredNames(candidate).allSatisfy {
                guests.contains(key($0)) || firstNames.contains(searchText($0))
            }
        }

        func score(_ row: Record) -> Int? {
            guard let primary, let song = row["trackName"] as? String,
                  let release = row["albumName"] as? String,
                  let credit = row["artistName"] as? String,
                  accepts(title: song), recordingKinds(release) == kinds else { return nil }
            let full = key(credit)
            let names = Set(artistNames(credit).map(key))
            let alias = aliases.contains(full)
            if full != artist && !alias {
                guard names.isSubset(of: permitted),
                      names.contains(primary) || !aliases.isDisjoint(with: names) else { return nil }
            }
            var points = 0
            if equal(song, track.title) { points += 2 }
            if full == artist || names == collaborators || (solo && alias) { points += 4 }
            if key(catalogAlbum(release)) == album { points += 8 }
            return points
        }
    }

    // A known recording with a different length does not need alias lookup.
    static func containsCatalogRecording(_ data: Data, for track: NotchMusicIdentity) -> Bool {
        let rows = records(data)
        guard !rows.isEmpty else { return false }
        let recording = Recording(track)
        return rows.contains { recording.score($0) != nil }
    }

    /// Incorrect catalog durations can accompany a full-length LRC. Keep its
    /// plain text instead of presenting a truncated timeline as synchronized.
    private static func catalogLines(_ source: String, duration: Double) -> [NotchLyricLine] {
        let lines = parse(source, duration: max(duration, 604_800))
        guard (lines.last?.time ?? 0) <= duration + 2 else { return [] }
        return lines.filter { $0.time <= duration }
    }

    /// All candidates already passed recording checks. Resolve ties consistently
    /// rather than hiding available lyrics or depending on API response order.
    static func bestLyrics(in candidates: [Candidate]) -> NotchLyrics? {
        candidates.min {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if $0.recordID != $1.recordID { return ($0.recordID ?? Int.max) < ($1.recordID ?? Int.max) }
            return $0.stableKey < $1.stableKey
        }?.lyrics
    }

    /// Featured credits are artist metadata, and Original Mix is the default
    /// version. Preserve all other title qualifiers for candidate validation.
    private static func catalogTitle(_ title: String) -> String {
        title.replacingOccurrences(of: #"\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+[^\)\]]+[\)\]]"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*(?:[\(\[]\s*original mix\s*[\)\]]|[-–—]\s*original mix)\s*$"#,
                                  with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func featuredNames(_ title: String) -> [String] {
        let pattern = #"[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+([^\)\]]+)[\)\]]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: title, range: NSRange(title.startIndex..., in: title)).flatMap { match -> [String] in
            guard let range = Range(match.range(at: 1), in: title) else { return [] }
            return artistNames(String(title[range]))
        }
    }

    private static func titleKey(_ title: String) -> String { key(catalogTitle(title)) }

    /// One broader query, only after precise searches have no eligible result.
    /// Query text may omit qualifiers; candidate validation still retains them.
    static func prefersDiscovery(for track: NotchMusicIdentity) -> Bool {
        catalogTitle(track.title) != track.title
    }

    static func discoveryURLs(for track: NotchMusicIdentity) -> [URL] {
        guard validatedAlbum(for: track) != nil else { return [] }
        let lead = artistNames(track.artist).first ?? track.artist
        guard !key(lead).isEmpty else { return [] }
        let title = discoveryTitle(track.title)
        let fields: [URLQueryItem]
        if title == track.title {
            // Full-text search can recover word-boundary variants without splitting the title.
            fields = [URLQueryItem(name: "q", value: lead)]
        } else {
            fields = [URLQueryItem(name: "track_name", value: title),
                      URLQueryItem(name: "artist_name", value: lead)]
        }
        guard let url = lyricsURL(path: "/api/search", fields: fields) else { return [] }
        return [url]
    }

    private static func discoveryTitle(_ title: String) -> String {
        let qualifier = #"\s*[\(\[][^\)\]]*(?:mix|edit|version|live|acoustic|instrumental|karaoke)[^\)\]]*[\)\]]"#
        return catalogTitle(title)
            .replacingOccurrences(of: qualifier, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func folded(_ text: String) -> String {
        // Fold Latin accents without turning Cyrillic й into и.
        let locale = Locale(identifier: "en_US_POSIX")
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for letter in text.precomposedStringWithCanonicalMapping {
            let value = String(letter)
            if letter.unicodeScalars.contains(where: { $0.value >= 0x0250 }) {
                result += value.lowercased()
            } else {
                result += value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale)
            }
        }
        return result.replacingOccurrences(of: "ё", with: "е")
    }

    private static func searchText(_ text: String) -> String {
        folded(text).components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func key(_ text: String) -> String {
        searchText(text).replacingOccurrences(of: " ", with: "")
    }

    private static func artistNames(_ text: String) -> [String] {
        let separated = text.replacingOccurrences(
            of: #"[,;，、]|\s+[/&•]\s+|\s+(?:feat\.?|ft\.?|featuring)\s+"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
        return separated.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^группа\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        }.filter { !$0.isEmpty }
    }

    private static func creditsMatch(_ first: String, _ second: String) -> Bool {
        key(first) == key(second) || Set(artistNames(first).map(key)) == Set(artistNames(second).map(key))
    }

    private static func recordingKinds(_ album: String) -> Set<String> {
        let kinds: Set<String> = ["live", "concert", "концерт", "концертная", "remix", "remixes",
                                  "ремикс", "acoustic", "акустика", "instrumental", "karaoke"]
        return kinds.intersection(searchText(album).components(separatedBy: " "))
    }

    /// Apple Music names singles and EPs "Title - Single" and "Title - EP",
    /// while LRCLIB stores the release title alone. Other qualifiers still count.
    static func catalogAlbum(_ album: String) -> String {
        let trimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Single", " - EP"] {
            guard let range = trimmed.range(of: suffix, options: [.anchored, .backwards, .caseInsensitive]),
                  range.lowerBound > trimmed.startIndex else { continue }
            return String(trimmed[..<range.lowerBound])
        }
        return trimmed
    }

    /// A player that reports no album cannot disagree about one: the request
    /// leaves the field out and the service answers with the first record it
    /// holds for that title, artist and length, so the reply names a release
    /// the track never mentioned. A release both sides do carry still has to
    /// be the same one.
    private static func albumMatches(_ value: String?, _ expected: String) -> Bool {
        guard !expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return equal(value.map(catalogAlbum), catalogAlbum(expected))
    }

    private static func equal(_ value: String?, _ expected: String) -> Bool {
        guard let value, !expected.isEmpty else { return false }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(expected.trimmingCharacters(in: .whitespacesAndNewlines), options: [.caseInsensitive],
                     locale: Locale(identifier: "en_US_POSIX")) == .orderedSame
    }

    static func parse(_ source: String, duration: Double) -> [NotchLyricLine] {
        guard source.utf8.count <= maximumBytes, duration.isFinite, duration > 0 else { return [] }
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        var offset = 0.0
        var budget = maximumBytes
        var remaining = maximumLines
        var verses: [(tags: [Double], words: String)] = []
        for row in source.split(whereSeparator: \.isNewline) {
            let line = row.trimmingCharacters(in: trim)
            if line.lowercased().hasPrefix("[offset:"), line.last == "]",
               let ms = Double(line.dropFirst(8).dropLast()), abs(ms) <= 60_000 {
                offset = ms / 1000
                continue
            }
            var suffix = line[...]
            var tags = [Double]()
            while suffix.first == "[", let close = suffix.firstIndex(of: "]"),
                  let time = timestamp(suffix[..<close].dropFirst()) {
                guard remaining > 0 else { return [] }
                remaining -= 1
                tags.append(time)
                suffix = suffix[close...].dropFirst()
            }
            guard !tags.isEmpty else { continue }
            let words = suffix.trimmingCharacters(in: .whitespaces)
            let cost = words.isEmpty ? 0 : tags.count * (words.utf8.count + 1)
            guard cost <= budget else { return [] }
            budget -= cost
            verses.append((tags, words))
        }

        // A late offset can collapse several timestamps to zero. Group
        // after shifting so translations retain file order at that boundary.
        var groups = [Double: [String]]()
        var audible = false
        for verse in verses {
            for tag in verse.tags {
                let start = max(0, tag - offset)
                guard start <= duration else { continue }
                if verse.words.isEmpty {
                    if groups[start] == nil { groups[start] = [] }
                } else {
                    groups[start, default: []].append(verse.words)
                    audible = true
                }
            }
        }
        guard audible else { return [] }
        return groups.keys.sorted().map { time in
            NotchLyricLine(time: time, text: groups[time, default: []].joined(separator: "\n"))
        }
    }

    private static func timestamp(_ value: Substring) -> Double? {
        guard let colon = value.firstIndex(of: ":") else { return nil }
        let whole = value[..<colon]
        let fraction = value[colon...].dropFirst()
        guard whole.allSatisfy(\.isNumber), let minutes = Double(whole), minutes <= 10_080,
              fraction.allSatisfy({ $0.isNumber || $0 == "." }),
              let seconds = Double(fraction), (0..<60).contains(seconds) else { return nil }
        return 60 * minutes + seconds
    }
}

extension NotchLyricsSupport {
    struct ArtistIdentity {
        let id: UUID
        let names: [String]
        let queryNames: [String]
    }

    static func artistCacheKey(for track: NotchMusicIdentity) -> String {
        key(artistNames(track.artist).first ?? track.artist) + "|" + key(catalogAlbum(track.album))
    }

    private static func quotedQuery(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func artistIdentityURL(for track: NotchMusicIdentity) -> URL? {
        guard let primary = artistNames(track.artist).first, !key(primary).isEmpty, primary.utf8.count <= 256 else { return nil }
        let phrase = quotedQuery(primary)
        return metadataURL("artist", query: "artist:\(phrase) OR alias:\(phrase)")
    }

    private static func metadataURL(_ resource: String, query: String) -> URL? {
        var url = URLComponents(string: "https://musicbrainz.org/ws/2/\(resource)/")
        url?.queryItems = [.init(name: "query", value: query), .init(name: "fmt", value: "json"),
                           .init(name: "limit", value: "5")]
        return url?.url
    }

    /// Exact name/alias membership identifies candidates; search scores alone
    /// cannot establish identity. Reject truncated or overly broad results.
    private typealias MetadataRow = [String: Any]

    private static func metadata(_ data: Data, collection: String, countAllowed: (Int) -> Bool) -> [MetadataRow]? {
        guard data.count <= maximumBytes,
              let response = try? JSONSerialization.jsonObject(with: data) as? MetadataRow,
              let total = response["count"] as? Int, countAllowed(total),
              let rows = response[collection] as? [MetadataRow], rows.count <= 5 else { return nil }
        return rows
    }

    private static func soloCredit(_ row: MetadataRow) -> (id: UUID, artist: MetadataRow, name: String?)? {
        guard let credits = row["artist-credit"] as? [MetadataRow], credits.count == 1,
              let artist = credits[0]["artist"] as? MetadataRow,
              let raw = artist["id"] as? String, let id = UUID(uuidString: raw) else { return nil }
        return (id, artist, credits[0]["name"] as? String)
    }

    static func artistIdentities(_ data: Data, for track: NotchMusicIdentity, allowTruncated: Bool = false) -> [ArtistIdentity] {
        guard let first = artistNames(track.artist).first,
              let rows = metadata(data, collection: "artists", countAllowed: { $0 >= 0 && (allowTruncated || $0 <= 5) })
        else { return [] }
        let primary = key(first)
        guard !primary.isEmpty else { return [] }
        var indexed: [UUID: ArtistIdentity] = [:]
        for row in rows {
            let aliases = row["aliases"] as? [MetadataRow] ?? []
            guard aliases.count <= 100, let name = row["name"] as? String, name.utf8.count <= 256,
                  let raw = row["id"] as? String, let id = UUID(uuidString: raw) else { continue }
            var names = [name, row["sort-name"] as? String ?? ""]
            var english = [String]()
            for alias in aliases {
                guard let value = alias["name"] as? String else { continue }
                names.append(value)
                if alias["locale"] as? String == "en", alias["primary"] as? Bool == true {
                    english.append(value)
                }
            }
            names.removeAll { $0.isEmpty || $0.utf8.count > 256 }
            guard names.contains(where: { key($0) == primary }) else { continue }
            var used: Set<String> = [primary]
            var queries = [String]()
            for candidate in english.sorted() + [name] where candidate.utf8.count <= 256 {
                if used.insert(key(candidate)).inserted { queries.append(candidate) }
                if queries.count == 2 { break }
            }
            indexed[id] = ArtistIdentity(id: id, names: names, queryNames: queries)
        }
        return indexed.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    static func artistRecordingURL(for track: NotchMusicIdentity, candidates: [ArtistIdentity]) -> URL? {
        guard candidates.count == 1, track.title.utf8.count <= 256 else { return nil }
        let title = quotedQuery(catalogTitle(track.title))
        return metadataURL("recording", query: "recording:\(title) AND arid:\(candidates[0].id.uuidString.lowercased())")
    }

    static func recordingArtistIdentity(_ data: Data, for track: NotchMusicIdentity,
                                        candidates: [ArtistIdentity]) -> ArtistIdentity? {
        guard candidates.count == 1,
              let rows = metadata(data, collection: "recordings", countAllowed: { $0 >= 0 }) else { return nil }
        let source = candidates[0]
        let expected = Recording(track)
        var names = source.names
        var queries = source.queryNames
        var known = Set(names.map(key))
        var searched = Set(queries.map(key))
        searched.insert(key(artistNames(track.artist).first ?? track.artist))
        for row in rows {
            guard let title = row["title"] as? String, expected.accepts(title: title),
                  let duration = row["length"] as? Double, duration.isFinite,
                  abs(duration / 1000 - track.duration) <= 2,
                  let credit = soloCredit(row), credit.id == source.id,
                  let name = credit.name, name.utf8.count <= 256 else { continue }
            let normalized = key(name)
            guard !normalized.isEmpty else { continue }
            if known.insert(normalized).inserted { names.append(name) }
            if searched.insert(normalized).inserted { queries.append(name) }
        }
        guard !queries.isEmpty else { return nil }
        return ArtistIdentity(id: source.id, names: names, queryNames: Array(queries.prefix(2)))
    }

    static func artistAlbumURL(for track: NotchMusicIdentity) -> URL? {
        let album = catalogAlbum(track.album).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !album.isEmpty, album.utf8.count <= 256 else { return nil }
        return metadataURL("release-group", query: quotedQuery(album))
    }

    /// An ambiguous short artist name needs an independently matching album
    /// credited to exactly one of its identities. Never choose by API order.
    static func artistIdentity(_ data: Data, for track: NotchMusicIdentity, candidates: [ArtistIdentity]) -> ArtistIdentity? {
        guard let groups = metadata(data, collection: "release-groups", countAllowed: { $0 <= 5 }) else { return nil }
        let album = key(catalogAlbum(track.album))
        var match: ArtistIdentity?
        for group in groups {
            guard let title = group["title"] as? String, key(title) == album,
                  let credit = soloCredit(group) else { continue }
            let identity: ArtistIdentity
            if let candidate = candidates.first(where: { $0.id == credit.id }) {
                identity = candidate
            } else {
                let payload: MetadataRow = ["count": 1, "artists": [credit.artist]]
                guard let nested = try? JSONSerialization.data(withJSONObject: payload),
                      let verified = artistIdentities(nested, for: track).first else { continue }
                identity = verified
            }
            if let match, match.id != identity.id { return nil }
            match = identity
        }
        return match
    }

    static func aliasSearchURLs(for track: NotchMusicIdentity, identity: ArtistIdentity) -> [URL] {
        identity.queryNames.compactMap { name in
            var url = URLComponents(string: "https://lrclib.net/api/search")!
            url.queryItems = [URLQueryItem(name: "track_name", value: track.title),
                              URLQueryItem(name: "artist_name", value: name)]
            return url.url
        }
    }
}
