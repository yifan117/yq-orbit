// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation
import SwiftUI

// Keep host rights and tick counters synthetic, including a failed read.
class ScriptedHost: SystemMonitorCPUTests.Fixture {
    var fail = false
    var releases = 0
    var mach_task_self_: mach_port_t { 0 }
    func mach_host_self() -> host_t { 42 }
    func mach_port_deallocate(_ task: mach_port_t, _ port: host_t) {
        precondition(port == 42)
        releases += 1
    }
    override func host_statistics(_ host: host_t, _ flavor: host_flavor_t, _ info: host_info_t,
                                  _ count: UnsafeMutablePointer<mach_msg_type_number_t>) -> kern_return_t {
        if fail { return KERN_FAILURE }
        return super.host_statistics(host, flavor, info, count)
    }
}

extension SystemMonitorCPUTests.Monitor {
    func checkFailure(_ suite: TestSuite) {
        ticks = (3, 2, 5, 0)
        _ = readCPUUsage(now: 0)
        fail = true
        suite.expect(readCPUUsage(now: 10) == nil && releases == 2, "failed host read releases its port")
        fail = false
        ticks = (4, 3, 7, 0)
        suite.expect(readCPUUsage(now: 13) == nil, "failure does not extend the last successful baseline")
        ticks = (5, 3, 8, 0)
        suite.expect(readCPUUsage(now: 14) == 0.5 && releases == 4, "readings recover after rebasing")
    }
}

final class DispatchQueue {
    static let main = DispatchQueue(), worker = DispatchQueue()
    static func global(qos: DispatchQoS.QoSClass) -> DispatchQueue {
        precondition(qos == .utility)
        return worker
    }
    var pending: [() -> Void] = []
    struct Deadline {
        let delay: TimeInterval
        static func now() -> Deadline { Deadline(delay: 0) }
        static func + (lhs: Deadline, delay: TimeInterval) -> Deadline { Deadline(delay: delay) }
    }
    func async(_ work: @escaping () -> Void) { pending.append(work) }
    var delay: TimeInterval?
    func asyncAfter(deadline: Deadline, execute: @escaping () -> Void) {
        delay = deadline.delay
        async(execute)
    }
    func addOperation(_ work: @escaping () -> Void) { async(work) }
    func step() { pending.removeFirst()() }
}

final class SystemMonitor {
    var menuBarActive = false, alertsActive = false, shouldRun = false, needPower = false
    var events: [String] = []
    func runOnMain(_ work: @escaping () -> Void) { DispatchQueue.main.async(work) }
    func ensureTimer() { events.append("start") }
    func stopTimerIfIdle() { events.append(menuBarActive || alertsActive ? "keep" : "stop") }
    func resyncIfPlanChanged() { events.append("sync") }
    enum Sample { case power, powerDraw }
    func refresh(forcing: Set<Sample> = []) {
        precondition(forcing.isEmpty || forcing == [.power, .powerDraw])
        events.append(forcing.isEmpty ? "refresh" : "power")
    }
    enum Defaults { case standard }
    func currentPlan(defaults: Defaults) -> SystemMonitor { self }

    final class Source {
        var fire: (() -> Void)?
        func takeRetainedValue() -> Source { self }
    }
    var powerSourceRunLoopSource: Source?
    var installed: Source?
    func IOPSNotificationCreateRunLoopSource(_ callback: @escaping @convention(c) (UnsafeMutableRawPointer?) -> Void,
                                              _ context: UnsafeMutableRawPointer) -> Source? {
        let source = Source()
        source.fire = { callback(context) }
        return source
    }
    func CFRunLoopGetMain() -> Int { 1 }
    func CFRunLoopAddSource(_ loop: Int, _ source: Source, _ mode: CFRunLoopMode) {
        precondition(loop == 1 && mode == .defaultMode)
        installed = source
    }

    func check(_ suite: TestSuite) {
        let main = DispatchQueue.main
        for active in [false, true, true] { setMenuBarActive(active) }
        setAlertsActive(true)
        setMenuBarActive(false)
        setAlertsActive(true)
        setAlertsActive(false)
        suite.expect(events.isEmpty && !alertsActive && !menuBarActive, "flags wait for main")
        while !main.pending.isEmpty { main.step() }
        suite.expect(events == ["start", "refresh", "sync", "start", "refresh", "keep", "sync", "stop"],
                     "consumers resync independently and release the timer only when idle")
        events = []
        installPowerSourceObserver()
        installed?.fire?()
        shouldRun = true
        needPower = true
        main.step()
        installed?.fire?()
        needPower = false
        main.step()
        shouldRun = false
        needPower = true
        installed?.fire?()
        main.step()
        suite.expect(events == ["power"], "power callbacks consult current demand on delivery")
    }
}

enum AppFeature {
    case killProcess
    static var enabled = true
    var isAvailable: Bool { Self.enabled }
}
enum NetworkProcessSamplingPolicy { static let sampleInterval = 3.0 }
enum NetworkProcessSupport {
    static var read: () -> [Int] = { [17] }
    static func currentActivitySamples() -> [Int] { read() }
}
enum KillProcessService {
    static var lookups: [pid_t] = []
    static func startTime(for pid: pid_t) -> UInt64? {
        lookups.append(pid)
        return pid == 3 ? nil : 12
    }
}

final class Processes {
    let maximumCachedRows = 4
    var current = 1, stops = 0
    var leases: [Bool] = []
    var published: [UInt64?] = []
    func networkSamplerIsCurrent(_ generation: Int) -> Bool { generation == current }
    func networkLeaseIsCurrent() -> Bool { leases.removeFirst() }
    func stopNetworkSampler() { stops += 1 }
    func mach_absolute_time() -> UInt64 { 81 }
    func publishNetworkSamples(_ samples: [Int], sampleStartedAt: UInt64?) {
        precondition(samples == [17])
        published.append(sampleStartedAt)
    }
    static func processExisted(_ pid: pid_t, before cutoff: UInt64) -> Bool { pid != 2 && cutoff == 81 }

    func check(_ suite: TestSuite) {
        let worker = DispatchQueue.worker
        func poll(_ lease: [Bool]) {
            leases = lease
            scheduleNetworkSample(generation: current, delay: 0)
            worker.step()
            precondition(leases.isEmpty)
        }
        NetworkProcessSupport.read = { [unowned self] in self.current += 1; return [17] }
        poll([true])
        suite.expect(stops == 0 && published.isEmpty && worker.pending.isEmpty, "superseded read is discarded")
        NetworkProcessSupport.read = { [17] }
        poll([false])
        poll([true, false])
        suite.expect(stops == 2 && published.isEmpty, "lease required before and after collecting activity")
        poll([true, true, false])
        suite.expect(stops == 3 && published == [81] && worker.pending.isEmpty, "lease can expire during publish")
        AppFeature.enabled = false
        poll([true, true, true])
        suite.expect(worker.delay == 3 && worker.pending.count == 1, "one poll follows at the sample interval")
        current += 1
        worker.step()
        suite.expect(published == [81, nil] && worker.pending.isEmpty, "stale continuation exits before lease lookup")

        let rows = (1...5).map { ProcessUsage(pid: pid_t($0), name: "fixture", value: 9,
                                               networkDownBytesPerSec: 2, networkUpBytesPerSec: 7) }
        func bind(_ cutoff: UInt64?) -> [ProcessUsage] {
            withForceQuitIdentity(rows, sampleStartedAt: cutoff, unsafeOwners: [1])
        }
        suite.expect(bind(81) == rows, "disabled force quit skips all identity work")
        AppFeature.enabled = true
        suite.expect(bind(nil) == rows, "a missing cutoff cannot identify a process")
        var expected = rows
        expected[3] = ProcessUsage(pid: 4, name: "fixture", value: 9, networkDownBytesPerSec: 2,
                                   networkUpBytesPerSec: 7, startedAt: 12)
        suite.expect(bind(81) == expected && KillProcessService.lookups == [2, 3, 4],
                     "unsafe, reused, vanished and uncached identities stay untouched")
    }
}

final class Latency {
    final class Session {
        var completion: ((Data?, URLResponse?, Error?) -> Void)?
        func dataTask(with url: URL, completionHandler: @escaping (Data?, URLResponse?, Error?) -> Void) -> Session {
            precondition(url.absoluteString == "https://test.invalid/__down?bytes=0")
            completion = completionHandler
            return self
        }
        var resumes = 0
        func resume() { resumes += 1 }
    }
    let session = Session(), queue = DispatchQueue(), host = "https://test.invalid"
    var generation = 0, now = 0.0
    var task: Session?, latencyMs: Double?, error: Error?
    enum Phase { case download }
    var downloads = 0
    func clock() -> Double { now }
    func startTransfer(_ phase: Phase) { downloads += 1 }
    func fail(_ error: Error) { self.error = error }
    func check(_ suite: TestSuite) {
        func reply(_ status: Int, error: Error? = nil) {
            let response = HTTPURLResponse(url: URL(string: host)!, statusCode: status,
                                           httpVersion: nil, headerFields: nil)
            session.completion?(nil, response, error)
        }
        measureLatency(remaining: 2, best: .greatestFiniteMagnitude)
        now = 0.25
        reply(204)
        now = 1
        queue.step()
        now = 1.5
        reply(299)
        queue.step()
        suite.expect(downloads == 1 && latencyMs == nil && session.resumes == 2, "download begins on delegate queue")
        DispatchQueue.main.step()
        suite.expect(latencyMs == 250, "fastest latency excludes callback queue delay")
        measureLatency(remaining: 1, best: .greatestFiniteMagnitude)
        reply(503)
        generation += 1
        queue.step()
        suite.expect(error == nil, "stale error cannot fail a new generation")
        measureLatency(remaining: 1, best: .greatestFiniteMagnitude)
        reply(300)
        queue.step()
        suite.expect((error as? URLError)?.code == .badServerResponse, "redirect is outside success range")
        measureLatency(remaining: 1, best: .greatestFiniteMagnitude)
        reply(500, error: URLError(.timedOut))
        queue.step()
        suite.expect((error as? URLError)?.code == .timedOut && downloads == 1, "transport error takes priority")
        measureLatency(remaining: 0, best: .greatestFiniteMagnitude)
        DispatchQueue.main.step()
        suite.expect(latencyMs == nil && downloads == 2, "no valid samples clears the old latency")
    }
}
