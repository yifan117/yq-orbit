// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation

/// Runs a saved script link's command in the background, debounced so typing
/// does not spawn a process per keystroke, and cached by exactly what was
/// typed so a later keystroke never overwrites the screen with a stale
/// answer meant for a different query.
///
/// The behavior here is a background process and a timer, not a
/// calculation, so the command bar tests run a copy of it against small
/// scripts they write instead of checking it as a pure function.
final class CommandBarScriptRunner {
    struct Result: Equatable {
        let text: String
    }

    /// How long the query has to sit still before a script actually runs.
    static let debounce: TimeInterval = 0.25

    /// Called on the main thread whenever a result becomes ready, so the
    /// caller can refresh what is on screen.
    var onResult: (() -> Void)?

    private struct Request: Hashable {
        let link: UUID
        let argument: String
    }

    private final class Session {}
    private var session = Session()
    private var cache: [Request: Result] = [:]
    /// The keys whose process is running right now. Without it, a script
    /// slower than the debounce would be launched again by the next refresh
    /// while the first one is still going, since nothing is cached yet.
    /// Touched only from the main thread, like the cache, so it needs no lock.
    private var inFlight: Set<Request> = []
    /// What to do with a run's answer once it lands, keyed like the cache.
    /// It holds one at most: the bar copies one answer and closes once, so
    /// only the last Return on a script row decides what happens.
    private var answerHandlers: [Request: (Result) -> Void] = [:]
    private var pendingWorkItem: DispatchWorkItem?

    /// A result only belongs to the current opening of the bar. Clearing the
    /// session also prevents delayed work from a closed bar from publishing a
    /// stale answer when it opens again.
    func reset() {
        session = Session()
        cancelPending()
        cache.removeAll()
        inFlight.removeAll()
        answerHandlers.removeAll()
    }

    /// A query that no longer names a script must not leave its delayed run
    /// behind. Work already executing is bounded by Shell's timeout and its
    /// result is ignored unless this opening still owns it.
    func cancelPending() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
    }

    /// The answer for this exact link and argument, if the script already
    /// ran for it.
    func cachedResult(linkID: UUID, argument: String) -> Result? {
        cache[Request(link: linkID, argument: argument)]
    }

    /// Schedules a debounced run, replacing whatever was pending. Does
    /// nothing when a result is already cached for this exact link and
    /// argument, or when that same run is still going.
    func schedule(link: CommandBarLink, argument: String) {
        let request = Request(link: link.id, argument: argument)
        guard cache[request] == nil, !inFlight.contains(request) else { return }
        cancelPending()
        let next = DispatchWorkItem { [weak self] in
            self?.execute(request, destination: link.destination)
        }
        pendingWorkItem = next
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: next)
    }

    /// Runs at once instead of waiting out the debounce, for the moment
    /// Return is pressed before a result exists yet. `whenAnswered` gets the
    /// result once it lands, also when that same run was already going. It
    /// takes the place of one given for an earlier run, and a Return that
    /// waits for the answer row instead drops that one; it is dropped with
    /// the rest of the session when the bar closes.
    func runNow(link: CommandBarLink, argument: String,
                whenAnswered: ((Result) -> Void)? = nil) {
        let cacheKey = Request(link: link.id, argument: argument)
        guard cache[cacheKey] == nil else { return }
        answerHandlers = whenAnswered.map { [cacheKey: $0] } ?? [:]
        guard !inFlight.contains(cacheKey) else { return }
        cancelPending()
        execute(cacheKey, destination: link.destination)
    }

    /// A run waits out its debounce or is going.
    var isAwaiting: Bool { pendingWorkItem != nil || !inFlight.isEmpty }

    private func execute(_ request: Request, destination: String) {
        pendingWorkItem = nil
        inFlight.insert(request)
        let path = (destination as NSString).expandingTildeInPath
        // Keep the process independent of the bar. Only its original session
        // can publish the result, even if another opening ran the same request.
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak session] in
            let (status, output) = Shell.run(path, [request.argument], maxOutputBytes: 64 * 1024)
            let answer = CommandBarLinks.resultText(output)
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session, session === self.session else { return }
                self.inFlight.remove(request)
                let whenAnswered = self.answerHandlers.removeValue(forKey: request)
                let result: Result
                if let answer {
                    result = Result(text: answer)
                } else if status != 0 {
                    result = Result(text: self.failureText)
                } else {
                    return
                }
                self.cache[request] = result
                self.onResult?()
                whenAnswered?(result)
            }
        }
    }

    private var failureText: String {
        FeatureStrings.commandBar(L10n.shared.language).scriptRunFailed
    }
}
