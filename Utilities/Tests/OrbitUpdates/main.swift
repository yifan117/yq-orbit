// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Check app-only decisions using synthetic inputs.

import CoreMedia
import Foundation

// These dependencies link the production declarations. Never launch Finder.
enum FinderNewFileService { static var extensionEnabled: Bool { fatalError() } }
enum L10n { static let shared = (language: "", unused: ()) }
enum FeatureStrings {
    static func finderNewFile(_ language: String) -> (title: String, unused: Void) { fatalError() }
}
enum CommandBarMenus {
    struct Command { let title: String }
    static func items(for pid: pid_t) -> [Command] { fatalError() }
    static func press(_ command: Command) -> Bool { fatalError() }
}

typealias Finder = FinderNewFileToolbarRecovery
let nodes = [0: [1, 2], 1: [3, 4], 2: [5], 3: [6]]
precondition(Finder.boundedDescendants(of: 0) { nodes[$0] ?? [] } == [1, 2, 3, 4, 5, 6])
precondition(Finder.boundedDescendants(of: 0) { $0 < 255 ? [$0 + 1] : [] }.count == 255)
precondition(Finder.boundedDescendants(of: 0) { [$0] }.isEmpty)
precondition(Finder.uniqueMatch(in: ["File", "View", "File"]) { $0 == "File" } == nil)
precondition(Finder.uniqueMatch(in: ["File", "View"]) { $0 == "View" } == "View")
precondition(Finder.uniqueMatch(in: ["File"]) { $0 == "View" } == nil)

typealias Transfer = MediaVideoTargetEncoder.Transfer
let later = CMTime(value: 1, timescale: 30)
precondition(Transfer.next(video: .zero, audio: .zero, videoReady: true, audioReady: true) == .video)
precondition(Transfer.next(video: later, audio: .zero, videoReady: true, audioReady: true) == .audio)
precondition(Transfer.next(video: later, audio: .zero, videoReady: true, audioReady: false) == .video)
precondition(Transfer.next(video: .zero, audio: later, videoReady: false, audioReady: true) == .audio)
precondition(Transfer.next(video: nil, audio: later, videoReady: false, audioReady: false) == .wait)
precondition(Transfer.next(video: nil, audio: later, videoReady: false, audioReady: nil) == .discardAudio)
precondition(Transfer.next(video: later, audio: nil, videoReady: true, audioReady: nil) == .video)
var budget = MediaVideoTargetEncoder.PassBudget()
precondition(budget.scale == 1)
precondition(budget.reduce(actual: 200, target: 100) && budget.scale == 0.47)
precondition(budget.reduce(actual: 101, target: 100) && budget.scale == 0.47 * 0.9)
precondition(!budget.reduce(actual: 101, target: 100))
print("Orbit app-only checks passed")
