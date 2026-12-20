// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Coordinate candidate search, alias lookup and local imports.

import AppKit
import Combine
import UniformTypeIdentifiers

final class NotchLyricsService: ObservableObject {
    static let shared = NotchLyricsService()
    enum State: Equatable { case idle, consent, loading, unavailable, failed, ready }
    @Published private(set) var state: State = .idle
    @Published private var memory = NotchLyricsMemory()
    var lyrics: NotchLyrics? { memory.lyrics }
    var offset: Double { memory.offset }
    private var track: NotchMusicIdentity? { memory.track }
    private var spotifyStart: SpotifyStart?
    private var session: URLSession?
    private var generation = UUID()
    private var visible = false
    private var online = false
    private var settledAttempt: (track: NotchMusicIdentity, failed: Bool, expires: Date)?
    private var artistCache: [String: (identity: NotchLyricsSupport.ArtistIdentity?, failed: Bool, expires: Date)] = [:]
    private var aliasWork: DispatchWorkItem?
    private var lastAliasRequest: TimeInterval = 0
    private var importPanel: NSOpenPanel?
    var isImporting: Bool { importPanel != nil }

    private init() {}

    /// Spotify can subtract the crossfade from the duration just after a song
    /// starts. Keep the timing sample without retaining the cover art.
    private struct SpotifyStart {
        static let maximumFade: TimeInterval = 12
        let context: NotchPlaybackContext
        let duration: TimeInterval
        let elapsed: TimeInterval
        let sampledAt: Date
        var shortened: NotchMusicIdentity?

        init?(_ playback: NotchPlayback) {
            guard playback.track.appBundleIdentifier == "com.spotify.client",
                  let context = playback.commandContext, context.pid > 0, context.pid == playback.track.appPID,
                  let item = playback.itemIdentifier, NotchPlaybackCommand.validIdentifier(item),
                  !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  playback.isPlaying, playback.rate == 1, playback.hasPosition,
                  (0...Self.maximumFade).contains(playback.elapsed), playback.elapsed < playback.duration,
                  playback.duration.rounded() > 0 else { return nil }
            self.context = context
            duration = playback.duration
            elapsed = playback.elapsed
            sampledAt = playback.sampledAt
        }

        func continues(with next: Self) -> Bool {
            let age = next.sampledAt.timeIntervalSince(sampledAt)
            // Allow a second of reporting jitter between the two clocks.
            return next.context == context && age > 0 && age <= Self.maximumFade && next.elapsed > elapsed
                && abs(next.elapsed - elapsed - age) <= 1
        }
    }

    /// The view can repeat a confirmed reading after a pause or reopening.
    private func isShortened(_ next: NotchMusicIdentity?, playback: NotchPlayback?) -> Bool {
        guard let start = spotifyStart, let shortened = start.shortened else { return false }
        return start.context == playback?.commandContext && shortened == next
    }

    func update(playback: NotchPlayback?, visible: Bool) {
        guard NotchLyricsSupport.isEnabled() else { stop(); return }
        let next = playback.map(NotchMusicIdentity.init)
        let wanted = visible && next != nil
        let online = NotchLyricsSupport.onlineEnabled()
        let changedTrack = next != nil && next != track && !isShortened(next, playback: playback)
        guard changedTrack || wanted != self.visible || online != self.online else { return }
        cancel()
        if changedTrack { spotifyStart = nil; memory.select(next); settledAttempt = nil }
        self.visible = wanted
        self.online = online
        switch (lyrics, wanted ? track : nil) {
        case (.some, _): state = .ready
        case (nil, nil): state = .idle
        case (nil, let selection?):
            if online { load(selection) } else { state = .consent }
        }
    }

    /// Called for actual adapter metadata, including an explicit empty snapshot.
    /// A hidden view supplies no such evidence and must not discard an import.
    func playbackChanged(_ playback: NotchPlayback?) {
        guard NotchLyricsSupport.isEnabled() else { stop(); return }
        let incoming = playback.map(NotchMusicIdentity.init)
        guard !isShortened(incoming, playback: playback) else { return }

        // Only uninterrupted playback can extend an unconfirmed Spotify start.
        let sample = playback.flatMap(SpotifyStart.init)
        let continuing = spotifyStart.flatMap { start -> SpotifyStart? in
            guard start.shortened == nil, let sample, start.continues(with: sample) else { return nil }
            return start
        }
        if incoming == track {
            spotifyStart = continuing == nil ? nil : sample
            return
        }

        // Compare rounded identities, but measure the fade using the two raw samples.
        if var start = continuing, let sample, let current = track, let incoming,
           incoming.duration < current.duration, start.duration - sample.duration <= SpotifyStart.maximumFade,
           (incoming.itemIdentifier, incoming.title, incoming.artist, incoming.album)
            == (current.itemIdentifier, current.title, current.artist, current.album) {
            start.shortened = incoming
            spotifyStart = start
            return
        }

        let reopen = visible
        cancel()
        spotifyStart = sample
        memory.select(incoming)
        settledAttempt = nil
        visible = false
        state = .idle
        if let playback { update(playback: playback, visible: reopen) }
    }

    func retry() {
        guard visible, NotchLyricsSupport.onlineEnabled(), let track else { return }
        cancel()
        settledAttempt = nil
        let key = NotchLyricsSupport.artistCacheKey(for: track)
        if let cached = artistCache[key], cached.failed || cached.identity == nil {
            artistCache.removeValue(forKey: key)
        }
        load(track)
    }

    func adjustOffset(by amount: Double) { memory.adjustOffset(by: amount) }
    func resetOffset() { memory.resetOffset() }

    func hide() {
        cancel()
        visible = false
        if !NotchLyricsSupport.isEnabled() {
            spotifyStart = nil
            memory.clear()
            settledAttempt = nil
            artistCache.removeAll()
        }
        state = lyrics == nil ? .idle : .ready
    }

    func stop() {
        cancel()
        visible = false
        online = false
        spotifyStart = nil
        memory.clear()
        settledAttempt = nil
        artistCache.removeAll()
        state = .idle
    }

    private func cancel() {
        generation = UUID()
        aliasWork?.cancel()
        aliasWork = nil
        session?.invalidateAndCancel()
        session = nil
        importPanel?.cancel(nil)
        importPanel = nil
    }

    private func load(_ track: NotchMusicIdentity) {
        if let attempt = settledAttempt, attempt.track == track, attempt.expires > Date() {
            state = attempt.failed ? .failed : .unavailable
            return
        }
        settledAttempt = nil
        guard let url = NotchLyricsSupport.lookupURL(for: track) else { state = .unavailable; return }
        state = .loading
        let requested = generation
        session = NotchLyricsDownload.load(url) { [weak self] result in
            let lyrics = result.data.flatMap { NotchLyricsSupport.decode($0, for: track)
                ?? NotchLyricsSupport.decodeCatalogMatch($0, for: track) }
            DispatchQueue.main.async {
                guard let self, self.acceptsResult(for: track, generation: requested) else { return }
                self.session = nil
                switch (lyrics, result.canSearch) {
                case (let exact?, _):
                    self.finish(exact, for: track, failed: false)
                case (nil, false):
                    self.finish(nil, for: track, failed: true)
                case (nil, true):
                    self.search(track, urls: NotchLyricsSupport.searchURLs(for: track),
                                candidates: [], failed: result.failed, generation: requested)
                }
            }
        }
    }

    private func acceptsResult(for track: NotchMusicIdentity, generation requested: UUID) -> Bool {
        visible && generation == requested && self.track == track && NotchLyricsSupport.onlineEnabled()
    }

    private func finish(_ lyrics: NotchLyrics?, for track: NotchMusicIdentity, failed: Bool) {
        guard memory.replace(lyrics, for: track) else { return }
        if lyrics != nil {
            settledAttempt = nil
            state = .ready
        } else {
            let expiry = Date().addingTimeInterval(failed ? 15 : 60)
            settledAttempt = (track, failed, expiry)
            state = failed ? .failed : .unavailable
        }
    }

    /// Sequential, bounded catalog fallback. Each callback
    /// rechecks visibility, consent and song identity before issuing another request.
    private func search(_ track: NotchMusicIdentity, urls: [URL], candidates: [NotchLyricsSupport.Candidate],
                        failed: Bool, generation requested: UUID,
                        verifiedArtistAliases: [String] = [], mayResolveAliases: Bool = true, mayDiscover: Bool = true) {
        guard acceptsResult(for: track, generation: requested) else { return }
        guard let url = urls.first else {
            // A successful empty pass may try another source. Discovery
            // comes first for decorated titles and last for plain titles.
            guard candidates.isEmpty, !failed, mayDiscover || mayResolveAliases else {
                return finish(NotchLyricsSupport.bestLyrics(in: candidates), for: track, failed: failed)
            }
            if mayResolveAliases && (!mayDiscover || !NotchLyricsSupport.prefersDiscovery(for: track)) {
                return resolveArtist(track, generation: requested)
            }
            return search(track, urls: NotchLyricsSupport.discoveryURLs(for: track),
                          candidates: [], failed: false, generation: requested,
                          verifiedArtistAliases: verifiedArtistAliases,
                          mayResolveAliases: mayResolveAliases, mayDiscover: false)
        }
        session = NotchLyricsDownload.load(url, maximumBytes: NotchLyricsSupport.maximumSearchBytes) { [weak self] result in
            let found = result.data.map { NotchLyricsSupport.searchCandidates($0, for: track,
                                                        verifiedArtistAliases: verifiedArtistAliases) } ?? []
            let knownRecording = result.data.map { NotchLyricsSupport.containsCatalogRecording($0, for: track) } ?? false
            DispatchQueue.main.async {
                guard let self, self.acceptsResult(for: track, generation: requested) else { return }
                self.session = nil
                let accumulated = candidates + found
                if !result.canSearch {
                    self.finish(NotchLyricsSupport.bestLyrics(in: accumulated), for: track, failed: true)
                } else {
                    self.search(track, urls: Array(urls.dropFirst()), candidates: accumulated,
                                failed: failed || result.failed, generation: requested,
                                verifiedArtistAliases: verifiedArtistAliases,
                                mayResolveAliases: mayResolveAliases && !knownRecording, mayDiscover: mayDiscover && !knownRecording)
                }
            }
        }
    }

    /// Alias verification is a last resort, not a request on every track. Only
    /// exact metadata identity membership is accepted, never a search score.
    private func resolveArtist(_ track: NotchMusicIdentity, generation requested: UUID) {
        let key = NotchLyricsSupport.artistCacheKey(for: track)
        if let cached = artistCache[key], cached.expires > Date() {
            searchArtist(track, identity: cached.identity, failed: cached.failed, generation: requested)
            return
        }
        guard let url = NotchLyricsSupport.artistIdentityURL(for: track) else {
            finish(nil, for: track, failed: false)
            return
        }
        requestArtistMetadata(url, track: track, generation: requested) { [weak self] result in
            guard let self else { return }
            guard let data = result.data else {
                self.cacheArtist(nil, for: track, failed: true, generation: requested)
                return
            }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let broad = (object?["count"] as? Int ?? 0) > 5
            let artists = NotchLyricsSupport.artistIdentities(data, for: track, allowTruncated: broad)
            let verification: URL
            let identify: (Data) -> NotchLyricsSupport.ArtistIdentity?
            if artists.count == 1, artists[0].queryNames.isEmpty,
               let url = NotchLyricsSupport.artistRecordingURL(for: track, candidates: artists) {
                verification = url
                identify = { NotchLyricsSupport.recordingArtistIdentity($0, for: track, candidates: artists) }
            } else if artists.count == 1 && !broad {
                return self.cacheArtist(artists.first, for: track, failed: false, generation: requested)
            } else if !artists.isEmpty, let url = NotchLyricsSupport.artistAlbumURL(for: track) {
                verification = url
                identify = { NotchLyricsSupport.artistIdentity($0, for: track, candidates: artists) }
            } else {
                return self.cacheArtist(nil, for: track, failed: false, generation: requested)
            }
            self.requestArtistMetadata(verification, track: track, generation: requested) { [weak self] reply in
                guard let self else { return }
                self.cacheArtist(reply.data.flatMap(identify), for: track,
                                 failed: reply.data == nil, generation: requested)
            }
        }
    }

    /// MusicBrainz requires at most one request per second. A cancelled or
    /// superseded delayed request never leaves this process.
    private func requestArtistMetadata(_ url: URL, track: NotchMusicIdentity, generation requested: UUID,
                                       completion: @escaping (NotchLyricsDownloadResult) -> Void) {
        let delay = max(0, 1.05 - (ProcessInfo.processInfo.systemUptime - lastAliasRequest))
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.acceptsResult(for: track, generation: requested) else { return }
            self.aliasWork = nil
            self.lastAliasRequest = ProcessInfo.processInfo.systemUptime
            self.session = NotchLyricsDownload.load(url) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.acceptsResult(for: track, generation: requested) else { return }
                    self.session = nil
                    completion(result)
                }
            }
        }
        aliasWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cacheArtist(_ identity: NotchLyricsSupport.ArtistIdentity?, for track: NotchMusicIdentity,
                             failed: Bool, generation requested: UUID) {
        guard acceptsResult(for: track, generation: requested) else { return }
        let lifetime: TimeInterval
        switch (failed, identity) {
        case (true, _): lifetime = 15
        case (false, nil): lifetime = 600
        case (false, .some): lifetime = 3600
        }

        let now = Date()
        artistCache = artistCache.filter { $0.value.expires > now }
        if artistCache.count >= 32 {
            let firstExpiry = artistCache.min { $0.value.expires < $1.value.expires }
            if let firstExpiry { artistCache.removeValue(forKey: firstExpiry.key) }
        }
        let key = NotchLyricsSupport.artistCacheKey(for: track)
        artistCache[key] = (identity, failed, now.addingTimeInterval(lifetime))
        searchArtist(track, identity: identity, failed: failed, generation: requested)
    }

    private func searchArtist(_ track: NotchMusicIdentity, identity: NotchLyricsSupport.ArtistIdentity?,
                              failed: Bool, generation requested: UUID) {
        guard acceptsResult(for: track, generation: requested) else { return }
        let discover = !NotchLyricsSupport.prefersDiscovery(for: track)
        if identity == nil && (failed || !discover) {
            return finish(nil, for: track, failed: failed)
        }
        let urls = identity.map { NotchLyricsSupport.aliasSearchURLs(for: track, identity: $0) }
            ?? NotchLyricsSupport.discoveryURLs(for: track)
        search(track, urls: urls, candidates: [], failed: false, generation: requested,
               verifiedArtistAliases: identity?.names ?? [], mayResolveAliases: false,
               mayDiscover: identity != nil && discover)
    }

    func importLyrics() {
        guard visible, NotchLyricsSupport.isEnabled(), let track, importPanel == nil,
              let parent = NotchService.shared.presentationWindow,
              canReturnToLyrics(parent, track: track) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = FeatureStrings.notchMusicExtras(L10n.shared.language).importHint
        // An attached sheet moves/reskins a borderless island. Keep the chooser
        // independent and above its parent instead, without changing the pin.
        panel.level = NSWindow.Level(rawValue: parent.level.rawValue + 1)
        // Like the sheet it replaces, it stays up while another app is active.
        panel.hidesOnDeactivate = false
        importPanel = panel
        let requested = generation
        panel.begin { [weak self, weak panel, weak parent] response in
            guard let self, let panel, self.importPanel === panel else { return }
            let selectedURL = panel.url
            self.importPanel = nil
            guard let parent, self.generation == requested,
                  self.canReturnToLyrics(parent, track: track) else { return }
            defer {
                let returnGeneration = self.generation
                // Dismissal restores the old key window after this callback.
                DispatchQueue.main.async { [weak self, weak parent] in
                    guard let self, let parent, self.generation == returnGeneration,
                          self.importPanel == nil, self.canReturnToLyrics(parent, track: track) else { return }
                    NotchService.shared.open(.music, feedback: false)
                }
            }
            guard response == .OK, let url = selectedURL else { return }
            self.cancel()
            let importedGeneration = self.generation
            DispatchQueue.global(qos: .userInitiated).async {
                func readSelection() -> NotchLyrics? {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
                    defer { try? file.close() }
                    let limit = NotchLyricsSupport.maximumBytes
                    guard let bytes = try? file.read(upToCount: limit + 1), bytes.count <= limit,
                          let text = String(data: bytes, encoding: .utf8) else { return nil }
                    let lines = NotchLyricsSupport.parse(text, duration: track.duration)
                    return lines.isEmpty ? nil : NotchLyrics(lines: lines, plain: "", instrumental: false)
                }
                let selection = readSelection()
                DispatchQueue.main.async {
                    guard self.generation == importedGeneration, self.track == track,
                          self.visible, NotchLyricsSupport.isEnabled(),
                          self.memory.replace(selection, for: track) else { return }
                    self.state = selection == nil ? .failed : .ready
                }
            }
        }
        // isImporting keeps the music surface alive through activation and
        // pointer exit. Completion restores focus after native dismissal.
        NSApp.activate(ignoringOtherApps: true)
        // Activation alone can leave the nonactivating island holding focus.
        panel.makeKeyAndOrderFront(nil)
    }

    private func canReturnToLyrics(_ window: NSWindow, track expected: NotchMusicIdentity) -> Bool {
        let notch = NotchService.shared
        return visible && track == expected && NotchLyricsSupport.isEnabled()
            && notch.acceptsUserInteraction && notch.presentationWindow === window && window.isVisible
            && notch.expanded && notch.selected == .music && !notch.showingAppPanel
            && notch.selectedMetric == nil && notch.captureControls == nil
    }
}

/// An ephemeral request, bounded while bytes arrive. Redirects are refused
/// so track metadata can only reach the hosts disclosed by the opt-in control.
private final class NotchLyricsDownload: NSObject, URLSessionDataDelegate {
    private var data = Data()
    private var accepted = false
    private var status: Int?
    private let completion: (NotchLyricsDownloadResult) -> Void
    private let maximumBytes: Int
    private init(maximumBytes: Int, completion: @escaping (NotchLyricsDownloadResult) -> Void) {
        self.maximumBytes = maximumBytes
        self.completion = completion
    }

    static func load(_ url: URL, maximumBytes: Int = NotchLyricsSupport.maximumBytes, completion: @escaping (NotchLyricsDownloadResult) -> Void) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Developer"
        configuration.httpAdditionalHeaders = ["User-Agent": "YQUtilities/\(version) (https://github.com/yifan117/yq-orbit)", "Accept": "application/json"]
        let delegate = NotchLyricsDownload(maximumBytes: maximumBytes, completion: completion)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        session.dataTask(with: url).resume()
        session.finishTasksAndInvalidate()
        return session
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode
        accepted = status == 200 && response.expectedContentLength <= maximumBytes
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard accepted, chunk.count <= maximumBytes - data.count else {
            accepted = false
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error == nil && accepted { completion(.payload(data)) }
        else if status == 404 { completion(.missing) }
        else if let status, (500...599).contains(status) { completion(.serviceUnavailable) }
        else { completion(.failed) }
    }
}
