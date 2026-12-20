// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20: exercise extracted app-only declarations.

struct DiskReading {
    struct Drive {
        let readBytesPerSec: Double?
        let writeBytesPerSec: Double?
    }
    let uniqueIODevices: [Drive]
}

struct FanControlCurvePoint {
    let temperature: Int
    let coolingLevel: Int
}

enum FanControlPolicy {
    static let minimumCurveTemperature = 20, maximumCurveTemperature = 110
    static let minimumCoolingLevel = 0, maximumCoolingLevel = 100, coolingLevelStep = 5
}

// SwiftUI owns the real storage. Preserve reference semantics across captured view copies.
@propertyWrapper final class State<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
typealias ProcessUsage = String
enum BreakdownKind { case network, cpu }
final class ProcessUsageService {
    static let shared = ProcessUsageService()
    var cached: [String]?
    var networkMonitoringIsWarmingUp = false
    var events: [String] = []
    var limits: [Int] = []
    var percentages: [Double?] = []
    func top(_ kind: BreakdownKind, limit: Int, sampleInterval: TimeInterval = 2,
             cpuPercentage: Double? = nil, gpuPercentage: Double? = nil) -> [String] {
        limits.append(limit)
        percentages = [cpuPercentage, gpuPercentage]
        return ["sample"]
    }
    func startNetworkMonitoring() { events.append("start") }
    func stopNetworkMonitoring() { events.append("stop") }
    func cachedTop(_ kind: BreakdownKind, limit: Int) -> [String]? { cached }
}

final class DispatchQueue {
    static let main = DispatchQueue(), worker = DispatchQueue()
    enum QoS { case utility }
    static func global(qos: QoS) -> DispatchQueue { worker }
    private var pending: [() -> Void] = []
    func async(execute body: @escaping () -> Void) { pending.append(body) }
    func asyncAfter(deadline: DispatchTime, execute body: @escaping () -> Void) { pending.append(body) }
    func drain() { while !pending.isEmpty { pending.removeFirst()() } }
}

extension BreakdownKind {
    func processRefreshInterval(configuredMonitorInterval: Int) -> TimeInterval { 4 }
}

enum Defaults {
    static func sanitizedMonitorInterval(_ interval: Int) -> Int { interval }
}

struct Sampler {
    struct Date {
        static var now: Double = 0
        let instant = now
        func timeIntervalSince(_ previous: Self) -> TimeInterval { instant - previous.instant }
    }
    struct Monitor {
        struct Snapshot {
            var cpuUsage: Double? = 0.25
            var gpuUsage: Double? = 0.5
        }
        var snapshot = Snapshot()
    }
    struct Kind { var processKind: BreakdownKind? = .cpu }
    var kind = Kind()
    var monitor = Monitor()
    let monitorInterval = 2
    let appLimit = 6, processLimit = 15
    @State var netApps = true
    @State var lastAppRefresh = Date()
    @State var lastProcessRefresh = Date()
    let processes = PanelProcessFeed()
}

func runMenuFixtures() {
    let suite = TestSuite()
    suite.expect(Layout.restoredOrder("invalid,,") == PanelSectionID.allCases, "default tabs")
    let tabs = Layout.restoredOrder("network,network,keepAwake,power,utilities,unknown")
    suite.expect(Array(tabs.prefix(7)) == [.network, .disk, .keepAwake, .brightness, .power, .utilities, .controls],
                 "companions follow their saved anchor")
    suite.expect(Array(Layout.restoredOrder("controls,utilities,disk,network").prefix(4))
                 == [.controls, .utilities, .disk, .network], "explicit companion positions win")
    suite.expect(Layout.moving(1, onto: 3, in: [1, 2, 3]) == [2, 3, 1], "drag down")
    suite.expect(Layout.moving(3, onto: 1, in: [1, 2, 3]) == [3, 1, 2], "drag up")
    suite.expect(Layout.moving(nil, onto: 2, in: [1, 2]) == nil, "ignore external drops")
    for (seconds, clock, text) in [(-1, "0:00", "0 s"), (59, "0:59", "59 s"),
                                   (60, "1:00", "1 min 00 s"), (3601, "1:00:01", "1 h 00 min")] {
        let time = Remaining(seconds: seconds)
        suite.expect(time.clock == clock && time.description == text, "boundary \(seconds)")
    }
    suite.expect(updating(["c", "a", "b"], uid: "d", selected: true, devices: ["d", "b"])
                 == ["d", "b", "c", "a"], "offline routes keep their relative order")
    suite.expect(updating(["c", "b"], uid: "c", selected: false, devices: ["b"]) == ["b"], "disable offline device")
    let viewport = CGRect(x: 8, y: 12, width: 30, height: 20)
    func offset(_ dx: CGFloat, _ dy: CGFloat, _ precise: Bool) -> CGFloat? {
        horizontalOffset(in: viewport, width: 60, dx: dx, dy: dy, precise: precise)
    }
    suite.expect(offset(2, 2, true) == nil && offset(0, -1, false) == 20, "wheel direction and mouse scale")
    suite.expect(offset(0, -1, true) == 9 && offset(0, -9, false) == 30, "precise motion and bounds")
    let combined = Click(row: true, flags: [.command, .shift])
    suite.expect({ if case .toggle = combined { return true }; return false }(), "command wins")
    let modified = Click(row: false, flags: .option)
    suite.expect({ if case .card(true) = modified { return true }; return false }(), "modified card")
    suite.expect(diskActivity(from: DiskReading(uniqueIODevices: [.init(readBytesPerSec: nil, writeBytesPerSec: nil)])) == nil,
                 "no readings differ from an idle device")
    let activity = diskActivity(from: DiskReading(uniqueIODevices: [
        .init(readBytesPerSec: 0, writeBytesPerSec: nil), .init(readBytesPerSec: nil, writeBytesPerSec: 10)]))
    suite.expect(activity?.read == 0 && activity?.write == 10, "independent channels")
    let curve = Curve()
    let size = CGSize(width: 102, height: 112)
    curve.points = [.init(temperature: 30, coolingLevel: 10), .init(temperature: 60, coolingLevel: 40),
                    .init(temperature: 90, coolingLevel: 70)]
    curve.movePoint(at: 1, to: CGPoint(x: -1, y: -1), in: size)
    suite.expect(curve.points[1].temperature == 31 && curve.points[1].coolingLevel == 70, "upper level and lower temperature")
    curve.movePoint(at: 1, to: CGPoint(x: 300, y: 400), in: size)
    suite.expect(curve.points[1].temperature == 89 && curve.points[1].coolingLevel == 10, "lower level and upper temperature")

    let feed = PanelProcessFeed()
    let service = ProcessUsageService.shared
    var accepted = true, retries = 0, reads = 0
    func request(_ rows: [String], force: Bool = false, delay: Double = 0) {
        feed.refresh(.network, limit: 6, force: force, delay: delay, accepts: { accepted },
                     sample: { reads += 1; return rows }, retry: { retries += 1 })
    }
    func deliver() { DispatchQueue.worker.drain(); DispatchQueue.main.drain() }
    feed.monitorNetwork(true)
    feed.monitorNetwork(true)
    service.cached = ["recent"]
    request(["old"], force: true, delay: 1)
    suite.expect(feed.rows == ["recent"] && !feed.loading, "cache paints immediately")
    request(["fresh"])
    deliver()
    suite.expect(reads == 1 && feed.rows == ["fresh"], "superseded timer never reads")
    request(["stale"])
    request(["new"])
    deliver()
    suite.expect(feed.rows == ["new"], "only current request publishes")
    service.networkMonitoringIsWarmingUp = true
    request([])
    deliver()
    suite.expect(feed.rows == ["new"] && retries == 1 && feed.loading, "empty warmup preserves rows and retries")
    request(["hidden"])
    accepted = false
    deliver()
    suite.expect(feed.rows == ["new"], "hidden section rejects pending result")
    accepted = true
    request(["late"])
    feed.clear()
    feed.clear()
    deliver()
    suite.expect(feed.rows.isEmpty && !feed.loading && service.events == ["start", "stop"],
                 "clear invalidates outstanding work and balances monitoring")
    let card = Sampler()
    Sampler.Date.now = 2
    card.refreshAppRows(force: false)
    deliver()
    suite.expect(service.limits.isEmpty, "network skips the two-second boundary")
    Sampler.Date.now = 2.25
    card.refreshAppRows(force: false, delay: 0.2)
    suite.expect(card.lastAppRefresh.instant == 2.25, "network timestamps the scheduled request")
    card.refreshAppRows(force: false, delay: 0.2)
    DispatchQueue.main.drain()
    deliver()
    suite.expect(service.limits == [6], "network coalesces and uses six rows")

    Sampler.Date.now = 0
    var detail = Sampler()
    Sampler.Date.now = 3.2
    detail.refreshProcessRows(force: false, delay: 0.2)
    detail.monitor.snapshot.cpuUsage = nil
    suite.expect(detail.lastProcessRefresh.instant == 0, "detail waits for its timer")
    Sampler.Date.now = 3.4
    DispatchQueue.main.drain()
    deliver()
    suite.expect(detail.lastProcessRefresh.instant == 3.4 && service.limits == [6, 15],
                 "detail accepts the exact 80 percent boundary and timestamps the read")
    suite.expect(service.percentages == [25, 50], "CPU and GPU percentages come from the scheduled snapshot")
    suite.finish()
}
