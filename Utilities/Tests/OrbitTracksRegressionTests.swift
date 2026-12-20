// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit
import CoreServices

enum OrbitTracksRegressionTests {
    static func run(_ suite: TestSuite) {
        let mode = MediaImageResizeMode(kind: .height, maxDimension: 900, width: 501, height: 317, exactMode: .fill)
        do {
            let encoded = try JSONEncoder().encode(mode)
            let fields = try JSONSerialization.jsonObject(with: encoded) as? NSDictionary
            suite.expect(fields == ["kind": "height", "maxDimension": 900, "width": 501, "height": 317,
                                    "exactMode": "fill"], "saving a profile preserves inactive resize settings")
            let restored = try JSONDecoder().decode(MediaImageResizeMode.self, from: encoded)
            suite.expect(restored == mode, "a resize profile round trips")
        } catch {
            suite.expect(false, "resize coding failed with \(error)")
        }

        // Construct descriptors only. No command is sent.
        let track = RadialNowPlayingSnapshot(title: "Test", artist: nil, album: nil, artworkData: nil,
                                             appBundleIdentifier: nil, appPID: nil)
        let playback = NotchPlayback(track: track, isPlaying: true, elapsed: 0, duration: 60, rate: 1,
                                     sampledAt: .distantPast, canSeek: true)
        var capabilities = NotchMusicAutomationCapabilities()
        func event(_ command: NotchPlaybackCommand, pid: Int32 = 12) -> NSAppleEventDescriptor? {
            NotchMusicAutomation.event(command, playback: playback, capabilities: capabilities, pid: pid)
        }
        suite.expect(event(.seek(0)) == nil, "a seek requires an advertised position")
        capabilities.position = .init(code: 0x706F736E, integer: true)
        for seconds in [-Double.leastNonzeroMagnitude, 604_800.nextUp, .nan, .infinity] {
            suite.expect(event(.seek(seconds)) == nil, "positions are bounded before rounding")
        }
        for (seconds, expected) in [(0.0, 0), (2.5, 3), (604_800, 604_800)] {
            let value = event(.seek(seconds))?.paramDescriptor(forKeyword: keyAEData)
            suite.expect(value?.descriptorType == typeSInt32 && value?.int32Value == Int32(expected),
                         "integer seek carries the rounded position at \(seconds)")
        }
        capabilities.position = .init(code: 0x706F736E, integer: false)
        suite.expect(event(.seek(2.5))?.paramDescriptor(forKeyword: keyAEData)?.doubleValue == 2.5,
                     "fractional seek keeps its precision")
        capabilities.commands["pause"] = .init(eventClass: 1, eventID: 2)
        suite.expect(event(.toggle)?.eventID == 2 && event(.toggle, pid: 0) == nil && event(.next) == nil,
                     "only declared transport commands with a positive destination are built")

        typealias Artwork = NotchBrowserArtworkLifecycleTests
        let service = Artwork.Service()
        let enabled = Artwork.NotchBrowserArtworkSupport.enabled
        Artwork.NotchBrowserArtworkSupport.enabled = true
        defer { Artwork.NotchBrowserArtworkSupport.enabled = enabled }
        var callbacks = 0
        func lookup(_ key: String) -> Artwork.Service.Lookup {
            service.wanted = key
            service.inFlight = key
            service.session = 1
            return .init(key: key, generation: service.generation, bundle: "test", title: key,
                         artist: nil, started: .distantPast) {
                suite.expect(service.inFlight == nil && service.session == nil && service.covers[key] != nil,
                             "publication follows completion and cache insertion")
                callbacks += 1
            }
        }
        for index in 0..<8 { service.store(Data([UInt8(index)]), for: lookup(String(index))) }
        service.store(Data([90]), for: lookup("0"))
        service.store(Data([91]), for: lookup("8"))
        suite.expect(service.covers.count == 8 && service.covers["0"] == Data([90])
                     && service.covers["1"] == nil && callbacks == 10, "refreshed covers become newest")
        let old = lookup("stale")
        service.generation = UUID()
        let active = lookup("active")
        service.store(Data(), for: old)
        service.finish(old, failed: true)
        suite.expect(service.session == 1 && service.inFlight == "active" && service.failedAt.isEmpty
                     && callbacks == 10, "a stale response cannot end the newer session")
        service.failedAt = ["expired": .distantPast, "recent": Date()]
        service.finish(active, failed: true)
        suite.expect(Set(service.failedAt.keys) == ["active", "recent"] && service.session == nil,
                     "failure prunes obsolete cooldowns and releases the session")
    }
}
