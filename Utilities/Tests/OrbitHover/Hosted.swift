// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified 20 December 2026 by YQ Software Solutions. Simulate the hosted status reader.

import CoreGraphics
import Foundation

typealias Bars = [UInt32: CGRect]
typealias Items = [UInt32: [CGRect]]

final class Queue {
    private(set) var jobs: [() -> Void] = []
    func async(_ job: @escaping () -> Void) { jobs.append(job) }
    func drain() {
        while !jobs.isEmpty { jobs.removeFirst()() }
    }
}

final class Monitor {
    enum DispatchQueue { static let main = Queue() }
    enum NSEvent { static var mouseLocation = CGPoint.zero }
    struct NSScreen {
        static var screens = [NSScreen()]
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
    }
    struct ProcessInfo {
        static var processInfo = ProcessInfo()
        var systemUptime = 10.0
    }
    enum NotchMenuBarSpace {
        static func hostedStatusItems(bars: Bars, primaryTop: CGFloat) -> Items {
            bars.mapValues { [$0.offsetBy(dx: 0, dy: -primaryTop)] }
        }
    }
    let menuSpaceQueue = Queue()
    var hostedStatusTimer: Bool? = true
    var readingHostedStatusItems = false
    var trusted = true
    var hostedStatusGeneration = 0
    var lastHostedStatusRead = -Double.infinity
    var hostedMenuBars: Bars = [1: CGRect(x: 0, y: 776, width: 1000, height: 24),
                                2: CGRect(x: -600, y: 576, width: 600, height: 24)]
    var samples: [Items] = []
    var syncs = 0

    func AXIsProcessTrusted() -> Bool { trusted }
    func syncHostedStatusMonitoring() { syncs += 1 }
    func applyHostedStatusItems(_ items: Items) { samples.append(items) }

    static func check(_ suite: TestSuite) {
        let monitor = Monitor()
        func poll(_ time: Double) {
            ProcessInfo.processInfo.systemUptime = time
            monitor.readHostedStatusItems()
        }
        func deliver() {
            monitor.menuSpaceQueue.drain()
            DispatchQueue.main.drain()
        }

        poll(10)
        poll(11)
        suite.expect(monitor.menuSpaceQueue.jobs.count == 1, "only one AX read may be pending")
        monitor.menuSpaceQueue.drain()
        suite.expect(monitor.readingHostedStatusItems && monitor.samples.isEmpty, "results wait for main delivery")
        DispatchQueue.main.drain()
        suite.expect(monitor.samples.first?[2]?.first?.minY == -224, "secondary bar uses the primary display top")
        poll(14.99)
        suite.expect(!monitor.readingHostedStatusItems, "away from menus the idle deadline applies")
        poll(15)
        deliver()
        suite.expect(monitor.samples.count == 2, "the five-second idle deadline is inclusive")
        NSEvent.mouseLocation = CGPoint(x: -300, y: 569)
        poll(15.24)
        suite.expect(!monitor.readingHostedStatusItems, "a nearby pointer still respects the fast deadline")
        poll(15.25)
        deliver()
        suite.expect(monitor.samples.count == 3, "the eight-point margin also covers a mirrored menu")

        poll(16)
        monitor.hostedStatusGeneration += 1
        deliver()
        suite.expect(!monitor.readingHostedStatusItems && monitor.samples.count == 3, "a restarted monitor rejects old slots")
        poll(17)
        monitor.hostedMenuBars[1] = nil
        deliver()
        suite.expect(!monitor.readingHostedStatusItems && monitor.samples.count == 3, "a display change discards the snapshot")
        poll(18)
        monitor.hostedStatusTimer = nil
        deliver()
        suite.expect(!monitor.readingHostedStatusItems && monitor.samples.count == 3, "a stopped timer ignores late delivery")
        monitor.trusted = false
        poll(19)
        suite.expect(monitor.syncs == 0, "a stopped monitor stays idle")
        monitor.hostedStatusTimer = true
        poll(20)
        suite.expect(monitor.syncs == 1 && monitor.menuSpaceQueue.jobs.isEmpty, "loss of trust resyncs without AX reads")
        monitor.trusted = true
        NSScreen.screens = []
        poll(21)
        NSScreen.screens = [NSScreen()]
        monitor.hostedMenuBars = [:]
        poll(22)
        suite.expect(monitor.samples.suffix(2).allSatisfy { $0.isEmpty } && monitor.samples.count == 5,
                     "missing primary display or menu bars clears stale frames immediately")
    }
}
