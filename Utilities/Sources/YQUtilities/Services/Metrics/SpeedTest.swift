// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate latency probe timing from serial progress updates.
// Modified by YQ Software Solutions on 2026-12-20: own transfer timing and byte counts together and centralise cancellation.

import Combine
import Foundation

/// A user-triggered internet speed test: latency, then download, then upload,
/// using Cloudflare's public speed endpoints (the same backend speed.cloudflare.com
/// uses). Time-boxed so it stays bounded on any connection. No third-party
/// framework; no user data ever leaves the machine (the upload body is zeros).
///
/// All mutable state is touched only on the session's serial delegate queue;
/// published values are pushed to the main thread.
final class SpeedTest: NSObject, ObservableObject {
    static let shared = SpeedTest()

    typealias Clock = () -> TimeInterval
    typealias TimeBoxScheduler = (OperationQueue, TimeInterval, @escaping () -> Void) -> () -> Void

    enum Phase: Equatable {
        case idle, latency, download, upload, done
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var latencyMs: Double?
    @Published private(set) var downloadMbps: Double?
    @Published private(set) var uploadMbps: Double?

    var isRunning: Bool {
        switch phase { case .latency, .download, .upload: return true; default: return false }
    }

    private enum Kind { case download, upload }

    /// One measurement spans all download chunks or a single upload.
    private struct Window {
        let kind: Kind
        let start: TimeInterval
        var bytes: Int64 = 0

        func megabitsPerSecond(at end: TimeInterval) -> Double {
            let duration = end - start
            guard duration > 0 else { return 0 }
            return max(0, Double(bytes) * 8 / duration / 1_000_000)
        }
    }

    private let host = "https://speed.cloudflare.com"
    private let sampleSeconds: TimeInterval
    private let clock: Clock
    private let scheduleTimeBox: TimeBoxScheduler
    // Cloudflare's __down caps the size just under 100 MB (100 MB+ returns ~nothing),
    // so request under that and loop chunks back-to-back until the time box — that
    // keeps a fast link's pipe full for a full measurement window.
    private let downloadBytes = 90_000_000
    private let uploadBytes = 100_000_000

    private let queue = OperationQueue()
    private var session: URLSession!
    private var task: URLSessionTask?
    private var window: Window?
    private var generation = 0
    private var cancelTimeBox: (() -> Void)?

    init(configuration: URLSessionConfiguration = .ephemeral, sampleSeconds: TimeInterval = 5,
         clock: @escaping Clock = { ProcessInfo.processInfo.systemUptime },
         scheduleTimeBox: @escaping TimeBoxScheduler = { queue, delay, action in
             let work = DispatchWorkItem { queue.addOperation(action) }
             DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
             return { work.cancel() }
         }) {
        self.sampleSeconds = sampleSeconds
        self.clock = clock
        self.scheduleTimeBox = scheduleTimeBox
        super.init()
        queue.maxConcurrentOperationCount = 1
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func start() {
        guard !isRunning else { return }
        latencyMs = nil; downloadMbps = nil; uploadMbps = nil
        setPhase(.latency)
        queue.addOperation { [weak self] in
            guard let self else { return }
            self.generation += 1
            self.measureLatency(remaining: 5, best: .greatestFiniteMagnitude)
        }
    }

    func cancel() {
        queue.addOperation { [weak self] in self?.stop(at: .idle) }
    }

    private func stop(at terminal: Phase) {
        generation += 1
        retireTask(cancel: true)
        setPhase(terminal)
    }

    private func retireTask(cancel: Bool) {
        window = nil
        cancelTimeBox?()
        cancelTimeBox = nil
        if cancel { task?.cancel() }
        task = nil
    }

    private func setPhase(_ phase: Phase) {
        DispatchQueue.main.async { self.phase = phase }
    }

    // MARK: - Latency (completion-handler tasks bypass the byte-counting delegate)

    private func measureLatency(remaining: Int, best: Double) {
        guard remaining > 0 else {
            DispatchQueue.main.async {
                self.latencyMs = best == .greatestFiniteMagnitude ? nil : best
            }
            startTransfer(.download)
            return
        }

        let endpoint = URL(string: "\(host)/__down?bytes=0")!
        let start = clock()
        let probe = session.dataTask(with: endpoint) { [weak self, generation] _, response, error in
            guard let self else { return }
            // Measure before the queue hop so time waiting to commit the sample is excluded.
            let milliseconds = (self.clock() - start) * 1_000
            self.queue.addOperation {
                guard generation == self.generation else { return }
                self.completeProbe(response, error: error, milliseconds: milliseconds,
                                   remaining: remaining, best: best)
            }
        }
        task = probe
        probe.resume()
    }

    // Stay on the delegate queue through the transition to byte counting.
    private func completeProbe(_ response: URLResponse?, error: Error?, milliseconds: Double,
                               remaining: Int, best: Double) {
        if let error {
            fail(error)
        } else if Self.isSuccessful(response) {
            measureLatency(remaining: remaining - 1, best: min(best, milliseconds))
        } else {
            fail(URLError(.badServerResponse))
        }
    }

    // MARK: - Download / upload (delegate tasks), time-boxed

    private func startTransfer(_ transfer: Kind) {
        generation += 1
        setPhase(transfer == .download ? .download : .upload)
        window = Window(kind: transfer, start: clock())

        let generation = self.generation
        cancelTimeBox?()   // defensive: never leave a previous time box armed
        cancelTimeBox = scheduleTimeBox(queue, sampleSeconds) { [weak self] in
            guard let self, self.generation == generation else { return }
            self.finishTransfer(timedOut: true)
        }
        beginChunk()
    }

    /// Starts one transfer. Download loops these (each capped under Cloudflare's
    /// limit) until the time box; upload is a single body.
    private func beginChunk() {
        guard let kind = window?.kind else { return }
        let task: URLSessionTask
        if kind == .download {
            task = session.dataTask(with: URL(string: "\(host)/__down?bytes=\(downloadBytes)")!)
        } else {
            var request = URLRequest(url: URL(string: "\(host)/__up")!)
            request.httpMethod = "POST"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            task = session.uploadTask(with: request, from: Data(count: uploadBytes))
        }
        self.task = task
        task.resume()
    }

    private func finishTransfer(timedOut: Bool) {
        guard let current = window else { return }
        let rate = current.megabitsPerSecond(at: clock())
        retireTask(cancel: timedOut)
        switch current.kind {
        case .download:
            DispatchQueue.main.async { self.downloadMbps = rate }
            startTransfer(.upload)
        case .upload:
            DispatchQueue.main.async { self.uploadMbps = rate }
            setPhase(.done)
        }
    }

    private static func isSuccessful(_ response: URLResponse?) -> Bool {
        guard let response = response as? HTTPURLResponse else { return false }
        return (200...299).contains(response.statusCode)
    }

    private func fail(_ error: Error) {
        stop(at: .failed(error.localizedDescription))
    }
}

extension SpeedTest: URLSessionDataDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === task, window != nil else {
            completionHandler(.cancel)
            return
        }
        guard Self.isSuccessful(response) else {
            fail(URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if dataTask === task, window?.kind == .download { window?.bytes += Int64(data.count) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        if task === self.task, window?.kind == .upload { window?.bytes = totalBytesSent }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Ignore a stale completion from a task we already moved past (e.g. the
        // download chunk the time box just cancelled, arriving after upload began).
        guard task === self.task, let window else { return }
        if let error = error as NSError?, error.code != NSURLErrorCancelled, window.bytes == 0 {
            fail(error)
            return
        }
        if window.kind == .download {
            beginChunk()   // keep the pipe full until the time box
        } else {
            finishTransfer(timedOut: false)
        }
    }
}
