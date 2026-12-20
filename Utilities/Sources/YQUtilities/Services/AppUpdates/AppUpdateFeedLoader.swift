// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Model request outcomes and enforce a bounded response buffer.

import Foundation

/// A short-lived metadata request. The session retains its delegate until
/// completion, then invalidates; no session or observer survives the check.
final class AppUpdateFeedLoader: NSObject, URLSessionDataDelegate {
    // Delegate callbacks run on the session's serial queue. Cancellation
    // after a missing feed still needs to report the original HTTP outcome.
    private enum ResponseState {
        case rejected, missing, receiving
    }
    private var state = ResponseState.rejected
    private var body = Data()
    private var remainingRedirects = 5
    private let completion: (AppUpdateFeedSupport.LoadResult) -> Void

    private init(completion: @escaping (AppUpdateFeedSupport.LoadResult) -> Void) { self.completion = completion }

    static func load(_ url: URL, completion: @escaping (AppUpdateFeedSupport.LoadResult) -> Void) {
        guard AppUpdateFeedSupport.publicURL(url.absoluteString) != nil else {
            completion(.failed)
            return
        }
        let delegate = AppUpdateFeedLoader(completion: completion)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        session.dataTask(with: url).resume()
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode
        switch status {
        case let code? where AppUpdateFeedSupport.feedIsAbsent(statusCode: code):
            state = .missing
        case let code? where (200..<300).contains(code):
            state = response.expectedContentLength <= Int64(AppUpdateFeedSupport.byteLimit) ? .receiving : .rejected
        default:
            state = .rejected
        }
        completionHandler(state == .receiving ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        if state == .receiving && chunk.count <= AppUpdateFeedSupport.byteLimit - body.count {
            body.append(chunk)
            return
        }
        if state == .receiving { state = .rejected }
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard remainingRedirects > 0 else { return completionHandler(nil) }
        remainingRedirects -= 1
        // Recreate the request so no header follows a cross-host redirect.
        let target = request.url.flatMap { url in
            AppUpdateFeedSupport.publicURL(url.absoluteString) == nil ? nil : url
        }
        completionHandler(target.map { URLRequest(url: $0) })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        switch state {
        case .missing: completion(.absent)
        case .receiving where error == nil: completion(.data(body))
        default: completion(.failed)
        }
    }
}
