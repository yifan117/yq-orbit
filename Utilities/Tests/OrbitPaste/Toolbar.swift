// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum Toolbar {
    enum L10n { static let shared = FeatureStrings() }
    struct FeatureStrings {
        let language = "en", title = "New File"
        static func finderNewFile(_ language: String) -> Self { Self() }
    }
    enum FinderNewFileService { static var extensionEnabled = true }
    static var trusted = true
    static func AXIsProcessTrusted() -> Bool { trusted }
    struct FileManager {
        static let `default` = FileManager()
        var homeDirectoryForCurrentUser: URL { NSWorkspace.shared.url! }
    }
    final class NSWorkspace {
        static let shared = NSWorkspace()
        var url: URL?, launched = true, folders = 0
        func urlForApplication(withBundleIdentifier id: String) -> URL? { id == "com.apple.finder" ? url : nil }
        func openApplication(at: URL, configuration: String, completion: (String?, Error?) -> Void) {
            completion(launched ? "Finder" : nil, nil)
        }
        func open(_ url: URL) { folders += 1 }
    }
    final class DispatchQueue {
        static let main = DispatchQueue(), worker = DispatchQueue()
        static func global(qos: DispatchQoS.QoSClass) -> DispatchQueue { worker }
        var tasks = [() -> Void]()
        func async(_ action: @escaping () -> Void) { tasks.append(action) }
        func drain() { while !tasks.isEmpty { tasks.removeFirst()() } }
    }
    static var attempts = 0
    static func restore(in finder: String, title: String) -> Bool {
        attempts += 1
        return finder == "Finder" && title == "New File"
    }
    static func check(_ suite: TestSuite, _ root: URL) {
        let workspace = NSWorkspace.shared
        func attempt(_ expected: Bool, folders: Int, disableBeforeWork: Bool = false) {
            var outcomes = [Bool]()
            restore { outcomes.append($0) }
            FinderNewFileService.extensionEnabled = !disableBeforeWork
            DispatchQueue.worker.drain()
            suite.expect(outcomes.isEmpty, "completion deferred until main queue runs")
            DispatchQueue.main.drain()
            suite.expect(outcomes == [expected] && workspace.folders == folders, "single completion and fallback")
        }
        attempt(false, folders: 0)
        workspace.url = root
        workspace.launched = false
        attempt(false, folders: 1)
        workspace.launched = true
        trusted = false
        attempt(false, folders: 2)
        trusted = true
        attempt(false, folders: 2, disableBeforeWork: true)
        FinderNewFileService.extensionEnabled = true
        attempt(true, folders: 2)
        suite.expect(attempts == 1, "only trusted, enabled Finder attempts toolbar restoration")
    }
}
