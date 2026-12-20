// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Coordinate artwork requests and fallback search.

import Foundation
import ImageIO

/// Finds a cover for a Firefox-family browser, which publishes none to Now
/// Playing, or a 60-pixel one for YouTube Music. The playing tab's YouTube
/// thumbnail comes first, found through the browser's saved session. YouTube
/// Music keeps playing while the tab shows another page, and then the session
/// holds no video, so Apple's catalog supplies the album art instead. All of
/// it waits for its option in Settings. Covers stay in memory for the few
/// most recent tracks, and nothing is written to disk.
final class NotchBrowserArtwork {
    static let shared = NotchBrowserArtwork()

    /// Firefox saves the session up to fifteen seconds after a change, so a
    /// track that just started may not carry its title there yet.
    private static let attemptDelays: [TimeInterval] = [0, 2, 5, 10, 18, 30]
    /// A track whose tab never showed up is not looked up again for a while.
    private static let failureCooldown: TimeInterval = 60
    private static let rememberedCovers = 8

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.notch-browser-artwork", qos: .utility)
    private let lock = NSLock()
    private var covers: [String: Data] = [:]
    private var coverOrder: [String] = []
    private var failedAt: [String: Date] = [:]
    private var wanted: String?
    private var inFlight: String?
    private var generation = UUID()
    private var downloadSession: URLSession?
    /// The YouTube tabs of the last session file read, or nil when it could
    /// not be read, so an attempt that finds the same file unchanged decodes
    /// nothing. Every other tab is dropped as the file is read, and these go
    /// once no lookup runs. Lookup queue only.
    private var session: (file: URL, modified: Date, size: Int, tabs: [NotchBrowserArtworkSupport.SessionTab]?)?

    private struct Lookup {
        let key: String
        let generation: UUID
        let bundle: String
        let title: String
        let artist: String?
        /// A session saved after this lists the tab of whatever plays now.
        let started: Date
        let found: () -> Void
    }

    func artwork(for playback: NotchPlayback) -> Data? {
        guard let key = NotchBrowserArtworkSupport.lookupKey(for: playback) else { return nil }
        return lock.withLock { covers[key] }
    }

    /// Starts one lookup per track. `found` runs on the lookup queue once a
    /// cover is ready for `artwork(for:)`. Repeated readings of the same track
    /// keep the running lookup and its `found` callback. A reading with
    /// nothing to look up, or none at all, stops the previous lookup.
    func request(for playback: NotchPlayback?, found: @escaping () -> Void) {
        guard let playback, let key = NotchBrowserArtworkSupport.lookupKey(for: playback),
              let bundle = playback.track.appBundleIdentifier,
              let title = playback.track.title else { return cancel() }
        // Exchange sessions under the lock and cancel the old one outside it.
        let transition = lock.withLock { () -> (URLSession?, UUID?) in
            wanted = key
            if inFlight == key { return (nil, nil) }
            let previous = downloadSession
            downloadSession = nil
            generation = UUID()
            inFlight = nil
            if covers[key] != nil { return (previous, nil) }
            if let failure = failedAt[key], Date().timeIntervalSince(failure) < Self.failureCooldown {
                return (previous, nil)
            }
            inFlight = key
            return (previous, generation)
        }
        transition.0?.invalidateAndCancel()
        guard let requested = transition.1 else {
            queue.async { [self] in
                if lock.withLock({ inFlight == nil }) { session = nil }
            }
            return
        }
        attempt(0, Lookup(key: key, generation: requested, bundle: bundle, title: title, artist: playback.track.artist,
                          started: Date(), found: found))
    }

    /// Stops the download too. A late reply cannot continue a cancelled lookup,
    /// even when the same track has already started a new one.
    func cancel() {
        let previous = lock.withLock { () -> URLSession? in
            generation = UUID()
            wanted = nil
            inFlight = nil
            let previous = downloadSession
            downloadSession = nil
            return previous
        }
        previous?.invalidateAndCancel()
        queue.async { [self] in
            if lock.withLock({ inFlight == nil }) { session = nil }
        }
    }

    private func accepts(_ lookup: Lookup) -> Bool {
        NotchBrowserArtworkSupport.isEnabled()
            && lock.withLock { generation == lookup.generation && wanted == lookup.key && inFlight == lookup.key }
    }

    /// Each response returns to the lookup queue and rechecks consent and
    /// identity before it can decode, retry, download another URL or publish.
    private func load(_ url: URL, accept: String, for lookup: Lookup, completion: @escaping (Data?) -> Void) {
        guard accepts(lookup) else { return finish(lookup, failed: false) }
        func replaceSession(_ next: URLSession?) -> Bool {
            lock.withLock {
                guard generation == lookup.generation, wanted == lookup.key else { return false }
                downloadSession = next
                return true
            }
        }
        let task = NotchBrowserArtworkDownload.load(url, accept: accept) { [self] data in
            queue.async { [self] in
                guard accepts(lookup) else { return finish(lookup, failed: false) }
                if replaceSession(nil) { completion(data) }
            }
        }
        if !replaceSession(task) { task.invalidateAndCancel() }
    }

    private func attempt(_ index: Int, _ lookup: Lookup, askedApple: Bool = false) {
        queue.asyncAfter(deadline: .now() + Self.attemptDelays[index]) { [self] in
            // A newer track took over, music stopped or the option went off.
            // A newer track's own request runs its own lookup.
            guard accepts(lookup) else { return finish(lookup, failed: false) }
            let snapshot = youTubeTabs(bundle: lookup.bundle)
            let tabs = snapshot?.tabs ?? []
            let local = NotchBrowserArtworkSupport.artworkURLs(forTrack: lookup.title, artist: lookup.artist, in: tabs)
            func fetch(_ urls: [URL], retryOnFailure: Bool) {
                download(urls, for: lookup) { [self] data in
                    if let data {
                        store(data, for: lookup)
                    } else if retryOnFailure {
                        retry(index, lookup, askedApple: true)
                    } else {
                        finish(lookup, failed: true)
                    }
                }
            }
            if !local.isEmpty { return fetch(local, retryOnFailure: false) }
            guard !askedApple, let snapshot,
                  NotchBrowserArtworkSupport.asksAppleMusic(tabs: tabs, savedAt: snapshot.modified,
                                                          lookupStarted: lookup.started),
                  let url = NotchBrowserArtworkSupport.appleMusicSearchURL(
                    title: lookup.title, artist: lookup.artist, country: Locale.current.region?.identifier) else {
                return retry(index, lookup, askedApple: askedApple)
            }
            load(url, accept: "application/json", for: lookup) { [self] result in
                let cover = result.flatMap {
                    NotchBrowserArtworkSupport.appleMusicArtworkURL(inSearch: $0, title: lookup.title, artist: lookup.artist)
                }
                guard let cover else { return retry(index, lookup, askedApple: true) }
                fetch([cover], retryOnFailure: true)
            }
        }
    }

    private func retry(_ index: Int, _ lookup: Lookup, askedApple: Bool) {
        guard accepts(lookup) else { return finish(lookup, failed: false) }
        if index + 1 < Self.attemptDelays.count {
            attempt(index + 1, lookup, askedApple: askedApple)
        } else {
            finish(lookup, failed: true)
        }
    }

    private func store(_ data: Data, for lookup: Lookup) {
        guard accepts(lookup) else { return finish(lookup, failed: false) }
        let key = lookup.key
        let published = lock.withLock { () -> Bool in
            guard generation == lookup.generation, wanted == key else { return false }
            coverOrder.removeAll { $0 == key }
            coverOrder.append(key)
            let evicted = coverOrder.dropLast(Self.rememberedCovers)
            for oldKey in evicted { covers.removeValue(forKey: oldKey) }
            coverOrder.removeFirst(evicted.count)
            covers[key] = data
            return true
        }
        guard published else { return }
        finish(lookup, failed: false)
        lookup.found()
    }

    /// Runs on the lookup queue whenever a lookup ends.
    private func finish(_ lookup: Lookup, failed: Bool) {
        let idle = lock.withLock {
            guard generation == lookup.generation else { return false }
            downloadSession = nil
            if inFlight == lookup.key { inFlight = nil }
            if failed {
                let now = Date()
                let cutoff = now.addingTimeInterval(-Self.failureCooldown)
                failedAt = failedAt.filter { $0.value > cutoff }
                failedAt[lookup.key] = now
            }
            return inFlight == nil
        }
        // Browser session data belongs to this serial queue, outside the lock.
        if idle { session = nil }
    }

    /// The YouTube tabs of the browser's newest session file and when it was
    /// saved, or nil when it cannot be read. The file is decoded again only
    /// once its date or size changes.
    private func youTubeTabs(bundle: String) -> (modified: Date, tabs: [NotchBrowserArtworkSupport.SessionTab])? {
        guard let file = latestSessionFile(bundle: bundle) else { return nil }
        // Cache a failed read too. Only a changed file warrants another decode.
        if session?.file != file.url || session?.modified != file.modified || session?.size != file.size {
            let tabs = autoreleasepool { () -> [NotchBrowserArtworkSupport.SessionTab]? in
                guard file.size <= NotchBrowserArtworkSupport.maximumSessionFileBytes,
                      let contents = try? Data(contentsOf: file.url),
                      let decoded = NotchBrowserArtworkSupport.decodeMozLZ4(contents) else { return nil }
                let open = NotchBrowserArtworkSupport.openTabs(inSession: decoded)
                return NotchBrowserArtworkSupport.youTubeTabs(open)
            }
            session = (file.url, file.modified, file.size, tabs)
        }
        guard let tabs = session?.tabs else { return nil }
        return (file.modified, tabs)
    }

    /// The running profile keeps rewriting its recovery file, so the newest
    /// file across the browser's profiles belongs to the window playing now.
    private func latestSessionFile(bundle: String) -> (url: URL, modified: Date, size: Int)? {
        guard let folder = NotchBrowserArtworkSupport.profileFolders[bundle],
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let profiles = (try? FileManager.default.contentsOfDirectory(
            at: support.appendingPathComponent(folder, isDirectory: true), includingPropertiesForKeys: nil)) ?? []
        var latest: (url: URL, modified: Date, size: Int)?
        for profile in profiles {
            for path in NotchBrowserArtworkSupport.sessionFiles {
                let file = profile.appendingPathComponent(path)
                guard let info = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let date = info.contentModificationDate, let size = info.fileSize else { continue }
                if let latest, latest.modified >= date { continue }
                latest = (file, date, size)
            }
        }
        return latest
    }

    /// Tries each address in turn and keeps the first real image.
    private func download(_ urls: [URL], for lookup: Lookup, completion: @escaping (Data?) -> Void) {
        // Keep a cursor into the original list across asynchronous retries.
        func tryCover(at index: Int) {
            guard accepts(lookup) else { return finish(lookup, failed: false) }
            guard index < urls.count else { return completion(nil) }
            load(urls[index], accept: "image/jpeg", for: lookup) { data in
                guard let image = data.flatMap(Self.squareCover) else { return tryCover(at: index + 1) }
                completion(image)
            }
        }
        tryCover(at: urls.startIndex)
    }

    /// The island shrinks a cover to 320 pixels on its long edge before it
    /// crops a square. A 16:9 thumbnail would keep only 180 pixels of height
    /// and blur when stretched, so the cover arrives as its centre square.
    /// For YouTube Music that square is the album art without the side bars.
    private static func squareCover(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let square = image.cropping(to: NotchBrowserArtworkSupport.centreSquare(
                  width: image.width, height: image.height)) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, square,
                                   [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// A single ephemeral request with no cookies or cache, bounded while bytes
/// arrive. The delegate refuses redirects, so a request only ever reaches the
/// host it names, whether YouTube's thumbnails, Apple's search or Apple's artwork.
private final class NotchBrowserArtworkDownload: NSObject, URLSessionDataDelegate {
    private var data = Data()
    private var accepted = false
    private let completion: (Data?) -> Void
    private init(completion: @escaping (Data?) -> Void) { self.completion = completion }

    static func load(_ url: URL, accept: String, completion: @escaping (Data?) -> Void) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": "YQUtilities", "Accept": accept]
        let delegate = NotchBrowserArtworkDownload(completion: completion)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        session.dataTask(with: url).resume()
        session.finishTasksAndInvalidate()
        return session
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        accepted = (response as? HTTPURLResponse)?.statusCode == 200
            && response.expectedContentLength <= NotchBrowserArtworkSupport.maximumArtworkBytes
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard accepted, chunk.count <= NotchBrowserArtworkSupport.maximumArtworkBytes - data.count else {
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
        completion(error == nil && accepted ? data : nil)
    }
}
