// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Build demand by available metric family and share sampling and cache policy.

import Combine
import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Memory pressure as reported by the kernel, mapped to the traffic-light
/// indicator shown in the panel.
enum MemoryPressure {
    case normal, warning, critical, unknown

    init(kernelLevel: Int32) {
        switch kernelLevel {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }
}

/// One refresh tick of the system monitor. Optionals stay nil when a reading
/// is unavailable on the current hardware, and the UI hides those rows.
struct SystemSnapshot {
    var cpuTemperature: Double?
    /// When the CPU sensor behind `cpuTemperature` was last read, on the
    /// system uptime clock. The value is carried between reads, so anything
    /// judging how long the CPU has been hot has to tell repeats apart from
    /// fresh readings.
    var cpuTemperatureReadAt: TimeInterval?
    var gpuTemperature: Double?
    var batteryTemperature: Double?
    /// The uptime timestamp of the last real battery sensor read. Cached values
    /// keep their original timestamp so they cannot age into a sustained alert.
    var batteryTemperatureReadAt: TimeInterval?
    var cpuUsage: Double?          // 0...1
    /// When `cpuUsage` was last really read, on the system uptime clock; the
    /// value is carried over failed reads, and the hot CPU alert has to tell
    /// those repeats apart from fresh readings.
    var cpuUsageReadAt: TimeInterval?
    var cpuCoreUsage: [Double?] = [] // 0...1 per logical core, only while the menu panel shows the CPU row
    var gpuUsage: Double?          // 0...1
    var memoryUsed: UInt64?
    var memoryAppUsed: UInt64?
    var memoryTotal: UInt64?
    var memoryCompressed: UInt64?
    var memoryCached: UInt64?
    var memorySwapUsed: UInt64?
    var memoryPressure: MemoryPressure = .unknown
    var fanSpeeds: [Double] = []

    // Network
    var netDownBytesPerSec: Double?
    var netUpBytesPerSec: Double?
    var netTotalDown: UInt64?      // since the app started watching
    var netTotalUp: UInt64?

    // Power
    var power: PowerReading?
    var peripheralBatteries: [PeripheralBatteryDevice] = []
    var peripheralBatterySample = PeripheralBatterySample()

    // Disk
    var disk: DiskReading?

    // Connected USB Devices
    var connectedDevices: [ConnectedUSBDevice] = []

    // History (oldest → newest) for the graphs
    var cpuHistory: [Double] = []          // 0...1
    var gpuHistory: [Double] = []          // 0...1
    var memoryHistory: [Double] = []       // 0...1
    var memoryAppHistory: [Double] = []    // 0...1
    var netDownHistory: [Double] = []      // bytes/sec
    var netUpHistory: [Double] = []        // bytes/sec
    var diskReadHistory: [Double] = []     // bytes/sec
    var diskWriteHistory: [Double] = []    // bytes/sec
    var systemPowerHistory: [Double] = []  // watts
    var batteryHistory: [Double] = []      // 0...1 charge level
}

/// What parts of the menu panel are actually visible right now. The popover can
/// be open on Keep Awake, Utilities or Controls; in those states the monitor
/// should not wake the heavier samplers just because the user clicked the icon.
struct SystemMonitorPanelNeeds: Equatable {
    var system = false
    var network = false
    var disk = false
    var power = false
    /// The Power card itself, which lists peripheral batteries unless its
    /// row is hidden. The Power and Battery time detail sets `power` alone.
    var powerCard = false
    var cpu = false
    var gpu = false
    var memory = false
    var battery = false
    var peripheralBattery = false
    var cpuTemperature = false
    var gpuTemperature = false
    var batteryTemperature = false
    var fanSpeed = false
    var connectedDevices = false

    func merging(_ other: Self) -> Self {
        Self(system: system || other.system,
             network: network || other.network,
             disk: disk || other.disk,
             power: power || other.power,
             powerCard: powerCard || other.powerCard,
             cpu: cpu || other.cpu,
             gpu: gpu || other.gpu,
             memory: memory || other.memory,
             battery: battery || other.battery,
             peripheralBattery: peripheralBattery || other.peripheralBattery,
             cpuTemperature: cpuTemperature || other.cpuTemperature,
             gpuTemperature: gpuTemperature || other.gpuTemperature,
             batteryTemperature: batteryTemperature || other.batteryTemperature,
             fanSpeed: fanSpeed || other.fanSpeed,
             connectedDevices: connectedDevices || other.connectedDevices)
    }

    static let none = SystemMonitorPanelNeeds()

    var any: Bool {
        system || network || disk || power || powerCard || cpu || gpu || memory || battery ||
            peripheralBattery || cpuTemperature || gpuTemperature || batteryTemperature || fanSpeed ||
            connectedDevices
    }
}

/// Reads temperatures (SMC), CPU/GPU usage, memory, network and power on a
/// background queue. Runs while the panel is visible (full readings) and/or
/// while a menu bar metric is enabled (only the readings that metric needs).
/// When nothing needs it, the timer stops — zero idle cost.
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()

    @Published private(set) var snapshot = SystemSnapshot()

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.system-monitor", qos: .utility)
    private var timer: Timer?
    private var intervalSeconds = 2
    private var panelClients = 0
    private var menuPanelNeeds: SystemMonitorPanelNeeds = .none
    private var notchVisible = false
    private var notchDetailNeeds: SystemMonitorPanelNeeds = .none
    private var notchAccessoryMonitoring = false
    private var menuBarActive = false
    private var alertsActive = false
    private var refreshInFlight = false
    private struct RefreshRequest {
        var suppressGPU = false
        var forced: Set<MonitorSamplingKind> = []
    }
    private var pendingRefresh: RefreshRequest?
    private var suppressGPUReadsUntil: TimeInterval = 0

    // SMC sensors
    private var smc: SMCClient?
    private var smcTried = false
    private var cpuKeys: [SMCClient.Key] = []
    /// The platform's known CPU core sensors (what the displayed value is
    /// actually computed from) and everything else, split once at discovery:
    /// each SMC read is a kernel call, so the per-tick read sticks to the
    /// core set and only sweeps the rest when the core set goes silent.
    private var preferredCPUKeys: [SMCClient.Key] = []
    private var fallbackCPUKeys: [SMCClient.Key] = []
    private var gpuKeys: [SMCClient.Key] = []
    private var batteryKeys: [SMCClient.Key] = []
    private var fanKeys: [SMCClient.Key] = []
    private var tempKeysPrepared = false
    private var fanKeysPrepared = false
    private var cpuTemperaturePlatform: CPUTemperaturePlatform = .generic

    // Samplers
    private let networkSampler = NetworkSampler()
    private let diskSampler = DiskSampler()
    private let peripheralBatterySampler = PeripheralBatterySampler()
    private let cpuCoreSampler = CPUCoreSampler()
    private var powerSampler: PowerSampler?
    private let usbSampler = USBDeviceSampler()

    // Running state
    private var previousCPUTicks: (busy: UInt64, total: UInt64, time: TimeInterval)?
    private var tickCount = 0
    /// Timer cadence in base ticks (GCD of the needed strides); 1 = every tick.
    private var scheduledWakeTicks = 1
    /// The plan the cadence was last derived from. Activation setters early
    /// return while their flag is unchanged, but a metric or alert toggle can
    /// still change the plan underneath a slow cadence — the comparison is
    /// what triggers the immediate resample instead of a wait of up to 60 s.
    private var lastSyncedPlan: SamplingPlan?
    private var lastCPUUsage: Double?
    private var lastCPUUsageReadAt: TimeInterval?
    private var missedCPUUsageSamples = 0
    private var lastGPUUsage: Double?
    private var missedGPUUsageSamples = 0
    private var memoryCache: CachedMemoryReading?
    private var cpuTemperatureCache: CachedSensorReading?
    private var gpuTemperatureCache: CachedSensorReading?
    private var batteryTemperatureCache: CachedSensorReading?
    private var lastFanSpeeds: [Double] = []
    private var missedFanSpeedSamples = 0
    private var lastDiskReading: DiskReading?
    private var lastPowerReading: PowerReading?
    private var lastPeripheralBatterySample = PeripheralBatterySample()
    /// Peripheral batteries sample on a 15 s stride even in the foreground.
    /// When a surface starts them, or a Bluetooth refresh lands, the next
    /// refresh reads them at once instead of showing devices from the last
    /// time they were on until the stride comes round. Main thread only.
    private var peripheralSamplingEnabled = false
    private var peripheralSampleDue = false
    private var lastConnectedDevices: [ConnectedUSBDevice] = []
    private var lastPublishedPlan: SamplingPlan?
    private var lastPublishedForeground: Bool?

    // History
    private let historyCapacity = 120
    private var cpuHistory: MetricHistory
    private var gpuHistory: MetricHistory
    private var memoryHistory: MetricHistory
    private var memoryAppHistory: MetricHistory
    private var netDownHistory: MetricHistory
    private var netUpHistory: MetricHistory
    private var diskReadHistory: MetricHistory
    private var diskWriteHistory: MetricHistory
    private var powerHistory: MetricHistory
    private var batteryHistory: MetricHistory
    private var powerSourceRunLoopSource: CFRunLoopSource?

    private init() {
        cpuHistory = MetricHistory(capacity: historyCapacity)
        gpuHistory = MetricHistory(capacity: historyCapacity)
        memoryHistory = MetricHistory(capacity: historyCapacity)
        memoryAppHistory = MetricHistory(capacity: historyCapacity)
        netDownHistory = MetricHistory(capacity: historyCapacity)
        netUpHistory = MetricHistory(capacity: historyCapacity)
        diskReadHistory = MetricHistory(capacity: historyCapacity)
        diskWriteHistory = MetricHistory(capacity: historyCapacity)
        powerHistory = MetricHistory(capacity: historyCapacity)
        batteryHistory = MetricHistory(capacity: historyCapacity)
        if PowerSampler.hasInternalBattery {
            installPowerSourceObserver()
        }
        peripheralBatterySampler.onBluetoothRefresh = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.peripheralSamplingEnabled else { return }
                self.peripheralSampleDue = true
                self.refresh(suppressImmediateGPU: true)
            }
        }
    }

    deinit {
        if let powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSourceRunLoopSource, .defaultMode)
        }
    }

    // MARK: - Lifecycle

    /// The same system notification used by the reference battery monitor.
    /// It removes the normal background sampling delay after unplugging,
    /// charging changes or a newly calculated time-to-empty value.
    private func installPowerSourceObserver() {
        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        powerSourceRunLoopSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<SystemMonitor>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async {
                guard monitor.shouldRun,
                      monitor.currentPlan(defaults: .standard).needPower else { return }
                monitor.refresh(forcing: [.power, .powerDraw])
            }
        }, context)?.takeRetainedValue()
        if let powerSourceRunLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSourceRunLoopSource, .defaultMode)
        }
    }

    /// Independent from the menu panel, so either surface can close without
    /// taking the other surface’s readings away.
    func setNotchDetailNeeds(_ needs: SystemMonitorPanelNeeds) {
        runOnMain { [weak self] in
            guard let self, self.notchDetailNeeds != needs else { return }
            self.notchDetailNeeds = needs
            self.stopTimerIfIdle()
            self.ensureTimer()
            if needs.any { self.refresh(suppressImmediateGPU: true); self.scheduleDeferredGPURefreshIfNeeded() }
        }
    }

    /// This background consumer only requests accessory batteries. It does
    /// not make CPU, graphics, temperature or disk sampling foreground work.
    func setNotchAccessoryMonitoring(_ enabled: Bool) {
        runOnMain { [weak self] in
            guard let self, self.notchAccessoryMonitoring != enabled else { return }
            self.notchAccessoryMonitoring = enabled
            self.stopTimerIfIdle()
            self.ensureTimer()
            if enabled { self.refresh(suppressImmediateGPU: true) }
        }
    }

    func setNotchVisible(_ visible: Bool) {
        runOnMain { [weak self] in
            guard let self, self.notchVisible != visible else { return }
            self.notchVisible = visible
            if visible {
                self.ensureTimer()
                self.refresh(suppressImmediateGPU: true)
                self.scheduleDeferredGPURefreshIfNeeded()
            } else {
                self.stopTimerIfIdle()
                // Foreground cadence can change even when another consumer
                // still needs exactly the same metric families.
                self.ensureTimer()
            }
        }
    }

    /// A full monitor surface became visible.
    func panelDidAppear() {
        runOnMain { [weak self] in
            guard let self else { return }
            panelClients += 1
            ensureTimer()
            refresh(suppressImmediateGPU: true)
            scheduleDeferredGPURefreshIfNeeded()
        }
    }

    /// A full monitor surface closed: keep going only if the menu panel or menu
    /// bar metrics still need readings.
    func panelDidDisappear() {
        runOnMain { [weak self] in
            guard let self else { return }
            panelClients = max(0, panelClients - 1)
            stopTimerIfIdle()
        }
    }

    /// The menu popover reports exactly which monitor sections are on screen.
    /// This avoids paying for GPU, network or power reads while the panel is open
    /// on another section.
    func setMenuPanelNeeds(_ needs: SystemMonitorPanelNeeds) {
        runOnMain { [weak self] in
            guard let self else { return }
            let previous = menuPanelNeeds
            let changed = previous != needs
            let defaults = UserDefaults.standard
            let wasSampling = changed && currentPlan(defaults: defaults).needGPUUsage
            if changed { menuPanelNeeds = needs }
            let gpu = changed && currentPlan(defaults: defaults).needGPUUsage
            guard shouldRun else { stopTimerIfIdle(); return }
            ensureTimer()
            guard changed else { return }
            let opening = !previous.system && needs.system && defaults.bool(forKey: DefaultsKey.monitorSysGPU)
            let deferGPU = gpu && (opening || !wasSampling)
            refresh(suppressImmediateGPU: deferGPU)
            if deferGPU { scheduleDeferredGPURefreshIfNeeded() }
        }
    }

    /// The menu popover animation can briefly raise compositor GPU usage. When
    /// GPU is pinned to the menu bar, keep the previous value through that short
    /// window instead of sampling the animation itself.
    func suppressGPUReadsForTransientUI(duration: TimeInterval = 0.9) {
        runOnMain { [weak self] in
            guard let self else { return }
            let until = ProcessInfo.processInfo.systemUptime + max(0.1, duration)
            suppressGPUReadsUntil = max(suppressGPUReadsUntil, until)
            if shouldSample(), currentPlan(defaults: .standard).needGPUUsage {
                scheduleDeferredGPURefreshIfNeeded()
            }
        }
    }

    /// Toggles continuous light sampling for the menu bar metrics.
    func setMenuBarActive(_ active: Bool) {
        runOnMain { [weak self] in
            guard let self else { return }
            guard active != menuBarActive else {
                if active { resyncIfPlanChanged() }
                return
            }
            menuBarActive = active
            if active {
                ensureTimer()
                refresh()
            } else {
                stopTimerIfIdle()
            }
        }
    }

    /// Optional alert rules can keep only the necessary samplers alive even when
    /// no monitor UI is visible and no metric is pinned to the menu bar.
    func setAlertsActive(_ active: Bool) {
        runOnMain { [weak self] in
            guard let self else { return }
            guard active != alertsActive else {
                if active { resyncIfPlanChanged() }
                return
            }
            alertsActive = active
            if active {
                ensureTimer()
                refresh()
            } else {
                stopTimerIfIdle()
            }
        }
    }

    /// A settings change can swap which metrics are needed without flipping
    /// any activation flag. On a slow wake cadence the newly pinned metric
    /// would sit on its placeholder until the next wake (up to 60 s), so a
    /// changed plan resamples right away.
    private func resyncIfPlanChanged() {
        syncPeripheralBatterySampling()
        guard shouldSample() else { return }
        let plan = currentPlan(defaults: .standard)
        guard plan != lastSyncedPlan else { return }
        syncTimerCadence(plan: plan)
        refresh()
    }

    /// The hub switching a metric on or off changes the plan without touching
    /// any activation flag; resample right away like any settings change.
    func planDidChange() {
        runOnMain { [weak self] in self?.resyncIfPlanChanged() }
    }

    /// Changes the sampling cadence (seconds). Restarts a running timer.
    func setInterval(seconds: Int) {
        runOnMain { [weak self] in
            guard let self else { return }
            let clamped = max(1, seconds)
            guard clamped != intervalSeconds else { return }
            intervalSeconds = clamped
            // Strides are derived from the interval, so the wake cadence must
            // resync before the timer is rebuilt on the new base interval.
            syncTimerCadence(plan: currentPlan(defaults: .standard))
            if timer != nil { restartTimer() }
        }
    }

    private func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async { work() }
        }
    }

    private func scheduleDeferredGPURefreshIfNeeded() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self,
                  self.shouldRun,
                  self.currentPlan(defaults: .standard).needGPUUsage else { return }
            self.refresh()
        }
    }

    /// True while at least one full monitor surface (Settings or onboarding) is
    /// on screen. A depth count, not a bool, so overlapping appear/disappear from
    /// independent surfaces cannot desync.
    private var fullMonitorVisible: Bool { panelClients > 0 }

    private var shouldRun: Bool { fullMonitorVisible || menuPanelNeeds.any || notchDetailNeeds.any || notchVisible || notchAccessoryMonitoring || menuBarActive || alertsActive }

    private func shouldSample(defaults: UserDefaults = .standard) -> Bool {
        shouldRun && currentPlan(defaults: defaults).any
    }

    private struct SamplingPlan: Equatable {
        var needCPU = false
        var needCPUCores = false
        var needMemory = false
        var needNetwork = false
        var needDisk = false
        var needPower = false
        var needPowerDraw = false
        var needPeripheralBattery = false
        var needGPUUsage = false
        var needGPUUsageMenuBar = false
        var needCPUTemperature = false
        var needGPUTemperature = false
        var needBatteryTemperature = false
        var needChipTemperatureMenuBar = false
        var needFanSpeed = false
        var needFanSpeedMenuBar = false
        var needConnectedDevices = false

        var needSMC: Bool { needPower || needTemperature || needFanSpeed }

        /// The power reading keeps the chosen interval while its watts are in
        /// the menu bar; battery charge and time alone stay on the slow stride.
        var powerKind: MonitorSamplingKind { needPowerDraw ? .powerDraw : .power }

        /// GPU usage, chip temperatures and fan speed pinned to the menu bar
        /// keep the chosen interval too; read only for alerts or the battery
        /// temperature they stay on their slow background strides.
        var gpuUsageKind: MonitorSamplingKind { needGPUUsageMenuBar ? .gpuUsageMenuBar : .gpuUsage }
        var temperatureKind: MonitorSamplingKind {
            needChipTemperatureMenuBar ? .temperatureMenuBar : .temperature
        }
        var fanSpeedKind: MonitorSamplingKind { needFanSpeedMenuBar ? .fanSpeedMenuBar : .fanSpeed }

        var needTemperature: Bool {
            needCPUTemperature || needGPUTemperature || needBatteryTemperature
        }

        var any: Bool {
            needCPU || needMemory || needNetwork || needDisk || needPower ||
                needPeripheralBattery || needGPUUsage || needTemperature || needFanSpeed || needConnectedDevices
        }
    }

    private struct CachedMemoryReading {
        var used: UInt64
        var appUsed: UInt64
        var total: UInt64
        var compressed: UInt64
        var cached: UInt64
        var swapUsed: UInt64?
        var pressure: MemoryPressure
        var updatedAt: TimeInterval
        var missedSamples: Int
    }

    private func currentPlan(defaults: UserDefaults) -> SamplingPlan {
        let menuPanelNeeds = self.menuPanelNeeds.merging(notchDetailNeeds)
        func enabled(_ key: String) -> Bool { defaults.bool(forKey: key) }
        func available(_ feature: AppFeature) -> Bool { enabled(feature.availabilityKey) }
        let system = fullMonitorVisible || menuPanelNeeds.system
        let power = fullMonitorVisible || menuPanelNeeds.power || notchVisible
        let temperatures = system && enabled(DefaultsKey.monitorSysTemps)
        var plan = SamplingPlan()

        if available(.monitorCPU) {
            let row = system && enabled(DefaultsKey.monitorSysCPU)
            plan.needCPU = row || notchVisible || menuPanelNeeds.cpu || enabled(DefaultsKey.menuBarCPU)
                || enabled(DefaultsKey.monitorAlertCPU)
            plan.needCPUCores = menuPanelNeeds.system && row && enabled(DefaultsKey.monitorSysCPUCores)
            let pinned = enabled(DefaultsKey.menuBarCPUTemperature)
            plan.needChipTemperatureMenuBar = pinned
            plan.needCPUTemperature = pinned || temperatures || menuPanelNeeds.cpuTemperature
                || enabled(DefaultsKey.monitorAlertCPUTemperature)
        }
        if available(.monitorGPU) {
            plan.needGPUUsageMenuBar = enabled(DefaultsKey.menuBarGPU)
            plan.needGPUUsage = plan.needGPUUsageMenuBar || notchVisible || menuPanelNeeds.gpu
                || (system && enabled(DefaultsKey.monitorSysGPU))
            let pinned = enabled(DefaultsKey.menuBarGPUTemperature)
            if pinned { plan.needChipTemperatureMenuBar = true }
            plan.needGPUTemperature = pinned || temperatures || menuPanelNeeds.gpuTemperature
        }
        if available(.monitorPower) {
            plan.needPowerDraw = enabled(DefaultsKey.menuBarPower)
            plan.needPower = power || plan.needPowerDraw
            if PowerSampler.hasInternalBattery {
                // A visible power surface already needs a reading regardless of the battery row.
                if menuPanelNeeds.battery || enabled(DefaultsKey.menuBarBattery)
                    || enabled(DefaultsKey.menuBarBatteryTime) || enabled(DefaultsKey.monitorAlertBattery) {
                    plan.needPower = true
                }
                plan.needBatteryTemperature = menuPanelNeeds.batteryTemperature
                    || (power && enabled(DefaultsKey.monitorPwrTemperature))
                    || enabled(DefaultsKey.menuBarBatteryTemperature) || enabled(DefaultsKey.monitorAlertBatteryTemperature)
            }
            plan.needPeripheralBattery = notchAccessoryMonitoring || menuPanelNeeds.peripheralBattery
                || (menuPanelNeeds.powerCard && defaults.bool(forKey: DefaultsKey.monitorPwrPeripherals))
                || enabled(DefaultsKey.menuBarPeripheralBattery)
        }
        if available(.fanControl), Self.fanTelemetryAvailable {
            plan.needFanSpeedMenuBar = enabled(DefaultsKey.menuBarFanSpeed)
            plan.needFanSpeed = plan.needFanSpeedMenuBar || fullMonitorVisible || menuPanelNeeds.fanSpeed
        }
        plan.needConnectedDevices = available(.connectedDevices) && (
            fullMonitorVisible || menuPanelNeeds.connectedDevices || enabled(DefaultsKey.menuBarConnectedDevices)
                || (menuPanelNeeds.system && enabled(DefaultsKey.monitorSysConnectedDevices)))
        plan.needNetwork = available(.monitorNetwork) && (
            fullMonitorVisible || notchVisible || menuPanelNeeds.network || enabled(DefaultsKey.menuBarNetwork))
        plan.needDisk = available(.monitorDisk) && (
            fullMonitorVisible || menuPanelNeeds.disk || enabled(DefaultsKey.menuBarDiskUsage)
                || enabled(DefaultsKey.menuBarDiskActivity) || enabled(DefaultsKey.monitorAlertDisk))
        plan.needMemory = available(.monitorMemory) && (
            notchVisible || menuPanelNeeds.memory || (system && enabled(DefaultsKey.monitorSysMemory))
                || enabled(DefaultsKey.menuBarMemory) || enabled(DefaultsKey.monitorAlertMemory))
        return plan
    }

    private func syncPeripheralBatterySampling() {
        let enabled = shouldRun && currentPlan(defaults: .standard).needPeripheralBattery
        if enabled != peripheralSamplingEnabled { peripheralSampleDue = enabled }
        peripheralSamplingEnabled = enabled
        peripheralBatterySampler.setEnabled(enabled)
    }

    private func ensureTimer() {
        syncPeripheralBatterySampling()
        guard shouldSample() else { return }
        syncTimerCadence(plan: currentPlan(defaults: .standard))
        guard timer == nil else { return }
        startTimer()
    }

    private func stopTimerIfIdle() {
        syncPeripheralBatterySampling()
        guard !shouldSample() else { return }
        timer?.invalidate()
        timer = nil
    }

    /// Keeps the timer waking only when the next needed sample can be due.
    /// The cadence is the GCD of the needed strides, so every sample still
    /// lands exactly on its original schedule; the tick counter is realigned
    /// onto the new grid or `tick % stride` could become unreachable.
    private func syncTimerCadence(plan: SamplingPlan) {
        lastSyncedPlan = plan
        let foreground = fullMonitorVisible || menuPanelNeeds.any || notchDetailNeeds.any || notchVisible
        let desired = MonitorSamplingPolicy.wakeTicks(for: Self.neededKinds(of: plan),
                                                      intervalSeconds: intervalSeconds,
                                                      foreground: foreground)
        guard desired != scheduledWakeTicks else { return }
        scheduledWakeTicks = desired
        tickCount = MonitorSamplingPolicy.alignedTick(tickCount, wakeTicks: desired)
        if timer != nil {
            restartTimer()
        }
    }

    private static func neededKinds(of plan: SamplingPlan) -> [MonitorSamplingKind] {
        let requests: [(Bool, MonitorSamplingKind)] = [
            (plan.needCPU, .cpu), (plan.needMemory, .memory), (plan.needNetwork, .network),
            (plan.needDisk, .disk), (plan.needPower, plan.powerKind),
            (plan.needPeripheralBattery, .peripheralBattery), (plan.needGPUUsage, plan.gpuUsageKind),
            (plan.needTemperature, plan.temperatureKind), (plan.needFanSpeed, plan.fanSpeedKind),
            (plan.needConnectedDevices, .connectedDevices)
        ]
        return requests.compactMap { $0.0 ? $0.1 : nil }
    }

    private func startTimer() {
        let cadenceSeconds = TimeInterval(intervalSeconds * scheduledWakeTicks)
        let t = Timer(timeInterval: cadenceSeconds, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        t.tolerance = cadenceSeconds * 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func restartTimer() {
        timer?.invalidate()
        timer = nil
        startTimer()
    }

    // MARK: - Refresh

    private func refresh(suppressImmediateGPU: Bool = false, forcing: Set<MonitorSamplingKind> = []) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.refresh(suppressImmediateGPU: suppressImmediateGPU, forcing: forcing) }
            return
        }
        let defaults = UserDefaults.standard
        let plan = currentPlan(defaults: defaults)
        syncPeripheralBatterySampling()
        guard plan.any else {
            stopTimerIfIdle()
            return
        }
        if refreshInFlight {
            var pending = pendingRefresh ?? RefreshRequest()
            if suppressImmediateGPU { pending.suppressGPU = true }
            pending.forced.formUnion(forcing)
            pendingRefresh = pending
            return
        }
        syncTimerCadence(plan: plan)
        refreshInFlight = true
        let suppressGPUReadsUntil = self.suppressGPUReadsUntil
        let foregroundSampling = fullMonitorVisible || menuPanelNeeds.any || notchDetailNeeds.any || notchVisible
        let intervalSeconds = self.intervalSeconds
        // Ticks advance by the timer's cadence so `tick % stride` keeps
        // measuring base intervals; mutated on main only, read by the queue
        // through the captured value.
        let tick = tickCount
        tickCount &+= scheduledWakeTicks
        let forcePeripheralSample = plan.needPeripheralBattery && peripheralSampleDue
        if forcePeripheralSample { peripheralSampleDue = false }
        queue.async { [weak self] in
            guard let self else { return }
            self.prepareIfNeeded(needSMC: plan.needSMC,
                                 needTemperature: plan.needTemperature,
                                 needFanSpeed: plan.needFanSpeed)
            let now = ProcessInfo.processInfo.systemUptime

            var next = SystemSnapshot()

            // Publishing a snapshot redraws the menu bar (attributed-string
            // rebuild + width measurement); on ticks where every needed metric
            // was stride-skipped the values are pure carry-over, so the publish
            // is skipped below to save that work.
            var sampledAnything = false
            func take(_ kind: MonitorSamplingKind) -> Bool {
                let sample = MonitorSamplingPolicy.shouldSample(kind,
                                                                tick: tick,
                                                                intervalSeconds: intervalSeconds,
                                                                foreground: foregroundSampling,
                                                                forced: forcing)
                if sample { sampledAnything = true }
                return sample
            }

            if !plan.needCPUCores { self.cpuCoreSampler.reset() }
            if plan.needCPU {
                let due = take(.cpu)
                if due && plan.needCPUCores { next.cpuCoreUsage = self.cpuCoreSampler.sample(now: now) }
                if due, let load = self.readCPUUsage(now: now) {
                    self.cpuHistory.push(load)
                    self.lastCPUUsage = load
                    self.lastCPUUsageReadAt = now
                    self.missedCPUUsageSamples = 0
                } else if MonitorSamplingPolicy.expiresAfterMiss(&self.missedCPUUsageSamples) {
                    self.lastCPUUsage = nil
                    self.lastCPUUsageReadAt = nil
                }
                next.cpuUsage = self.lastCPUUsage
                next.cpuUsageReadAt = self.lastCPUUsageReadAt
            }

            if plan.needMemory, take(.memory), let (reading, fresh) = self.stabilizedMemoryReading(now: now) {
                next.memoryUsed = reading.used
                next.memoryAppUsed = reading.appUsed
                next.memoryTotal = reading.total
                next.memoryCompressed = reading.compressed
                next.memoryCached = reading.cached
                next.memorySwapUsed = reading.swapUsed
                next.memoryPressure = reading.pressure
                if fresh, reading.total > 0 {
                    let total = Double(reading.total)
                    self.memoryHistory.push(Double(reading.used) / total)
                    self.memoryAppHistory.push(Double(reading.appUsed) / total)
                }
            }
            if plan.needNetwork, take(.network) {
                let network = self.networkSampler.sample(now: now)
                next.netDownBytesPerSec = network.downBytesPerSec
                next.netUpBytesPerSec = network.upBytesPerSec
                next.netTotalDown = network.totalDown
                next.netTotalUp = network.totalUp
                if let down = network.downBytesPerSec { self.netDownHistory.push(down) }
                if let up = network.upBytesPerSec { self.netUpHistory.push(up) }
            }
            if plan.needDisk {
                if take(.disk) {
                    let sample = self.diskSampler.sample(now: now, refreshMetadata: foregroundSampling)
                    self.lastDiskReading = sample
                    var reads: Double?
                    var writes: Double?
                    for device in sample.uniqueIODevices {
                        if let rate = device.readBytesPerSec { reads = (reads ?? 0) + rate }
                        if let rate = device.writeBytesPerSec { writes = (writes ?? 0) + rate }
                    }
                    if let reads { self.diskReadHistory.push(reads) }
                    if let writes { self.diskWriteHistory.push(writes) }
                }
                next.disk = self.lastDiskReading
            }

            if plan.needPower, let powerSampler = self.powerSampler {
                if take(plan.powerKind) {
                    let power = powerSampler.sample()
                    self.lastPowerReading = power
                    next.power = power
                    if let watts = power.systemWatts { self.powerHistory.push(watts) }
                    if let charge = power.chargePercent { self.batteryHistory.push(Double(charge) / 100.0) }
                } else {
                    next.power = self.lastPowerReading
                }
            }

            if plan.needPeripheralBattery {
                if take(.peripheralBattery) || forcePeripheralSample {
                    sampledAnything = true
                    self.lastPeripheralBatterySample = self.peripheralBatterySampler.sample(now: now)
                }
                next.peripheralBatterySample = self.lastPeripheralBatterySample
                next.peripheralBatteries = self.lastPeripheralBatterySample.devices
            }

            // GPU usage is the priciest normal monitor read. When the panel first
            // opens, skip the immediate read so the popover animation does not
            // become a visible one-sample GPU spike. A deferred refresh follows.
            if plan.needGPUUsage {
                let suppressed = suppressImmediateGPU || now < suppressGPUReadsUntil
                if !suppressed, take(plan.gpuUsageKind) {
                    if let reading = Self.readGPUUsage() {
                        let value = MetricFormat.stabilizedGPUUsage(previous: self.lastGPUUsage, current: reading)
                        self.gpuHistory.push(value)
                        self.lastGPUUsage = value
                        self.missedGPUUsageSamples = 0
                    } else if MonitorSamplingPolicy.expiresAfterMiss(&self.missedGPUUsageSamples) {
                        self.lastGPUUsage = nil
                    }
                }
                next.gpuUsage = self.lastGPUUsage
            }
            if plan.needTemperature {
                // All sensors share one cadence. Keep the last successful timestamp for alerts.
                let due = take(plan.temperatureKind)
                let stride = MonitorSamplingPolicy.sampleStride(for: plan.temperatureKind,
                                                                 intervalSeconds: intervalSeconds,
                                                                 foreground: foregroundSampling)
                let lifetime = max(12, 2.2 * Double(stride * intervalSeconds))
                func temperature(_ reading: @autoclosure () -> Double?, cache: inout CachedSensorReading?,
                                 chip: Bool) -> Double? {
                    guard due else { return cache?.value }
                    let floor = chip ? TemperatureSensorSelector.minimumChipTemperature : 1
                    return TemperatureSensorSelector.stabilizedTemperature(reading(), cache: &cache, now: now,
                                                                           maxAge: lifetime, minimum: floor)
                }
                if plan.needCPUTemperature {
                    next.cpuTemperature = temperature(self.cpuTemperature(), cache: &self.cpuTemperatureCache, chip: true)
                    next.cpuTemperatureReadAt = self.cpuTemperatureCache?.updatedAt
                }
                if plan.needGPUTemperature {
                    next.gpuTemperature = temperature(self.maxTemperature(of: self.gpuKeys),
                                                      cache: &self.gpuTemperatureCache, chip: true)
                }
                if plan.needBatteryTemperature {
                    next.batteryTemperature = temperature(self.maxTemperature(of: self.batteryKeys),
                                                          cache: &self.batteryTemperatureCache, chip: false)
                    next.batteryTemperatureReadAt = self.batteryTemperatureCache?.updatedAt
                }
            }
            if plan.needFanSpeed {
                if take(plan.fanSpeedKind) {
                    if let speeds = self.readFanSpeeds() {
                        self.lastFanSpeeds = speeds
                        self.missedFanSpeedSamples = 0
                    } else if MonitorSamplingPolicy.expiresAfterMiss(&self.missedFanSpeedSamples) {
                        self.lastFanSpeeds = []
                    }
                }
                next.fanSpeeds = self.lastFanSpeeds
            }

            if plan.needConnectedDevices {
                if take(.connectedDevices) {
                    self.lastConnectedDevices = self.usbSampler.sample()
                }
                next.connectedDevices = self.lastConnectedDevices
            }

            if foregroundSampling {
                func values(_ series: MetricHistory) -> [Double] { series.publishedValues(whileVisible: true) }
                if plan.needCPU { next.cpuHistory = values(self.cpuHistory) }
                if plan.needGPUUsage { next.gpuHistory = values(self.gpuHistory) }
                if plan.needMemory {
                    next.memoryHistory = values(self.memoryHistory)
                    next.memoryAppHistory = values(self.memoryAppHistory)
                }
                if plan.needNetwork {
                    next.netDownHistory = values(self.netDownHistory)
                    next.netUpHistory = values(self.netUpHistory)
                }
                if plan.needDisk {
                    next.diskReadHistory = values(self.diskReadHistory)
                    next.diskWriteHistory = values(self.diskWriteHistory)
                }
                if plan.needPower {
                    next.systemPowerHistory = values(self.powerHistory)
                    next.batteryHistory = values(self.batteryHistory)
                }
            }

            DispatchQueue.main.async { [next, sampledAnything] in
                self.finishRefresh(next, plan: plan, foreground: foregroundSampling, sampled: sampledAnything)
            }
        }
    }

    private func finishRefresh(_ next: SystemSnapshot, plan: SamplingPlan, foreground: Bool, sampled: Bool) {
        // Unchanged carry-over requires no redraw. Keep the in-flight flag set through publication.
        if sampled || lastPublishedPlan != plan || lastPublishedForeground != foreground {
            snapshot = next
            lastPublishedPlan = plan
            lastPublishedForeground = foreground
        }
        refreshInFlight = false
        guard let pending = pendingRefresh else { return }
        pendingRefresh = nil
        if shouldRun {
            refresh(suppressImmediateGPU: pending.suppressGPU, forcing: pending.forced)
        }
    }

    private func stabilizedMemoryReading(now: TimeInterval) -> (CachedMemoryReading, isFresh: Bool)? {
        let pressure = Self.readMemoryPressure()
        let fresh: Bool
        var reading: CachedMemoryReading
        if let sample = SystemInfo.memoryUsage(), sample.total > 0 {
            fresh = true
            reading = CachedMemoryReading(used: sample.used, appUsed: sample.appUsed, total: sample.total,
                                          compressed: sample.compressed, cached: sample.cached,
                                          swapUsed: sample.swapUsed ?? memoryCache?.swapUsed,
                                          pressure: memoryCache?.pressure ?? .unknown, updatedAt: now, missedSamples: 0)
        } else {
            guard let previous = memoryCache, previous.missedSamples < 4, now - previous.updatedAt <= 12 else {
                memoryCache = nil
                return nil
            }
            fresh = false
            reading = previous
            reading.missedSamples += 1
        }
        if pressure != .unknown { reading.pressure = pressure }
        memoryCache = reading
        return (reading, fresh)
    }

    // MARK: - Sensor preparation

    /// Opens the SMC lazily. Temperature key discovery is heavier (it enumerates
    /// every SMC key) so it waits until the panel or a pinned temperature metric
    /// actually needs it.
    private func prepareIfNeeded(needSMC: Bool,
                                 needTemperature: Bool,
                                 needFanSpeed: Bool) {
        if needSMC, !smcTried {
            smcTried = true
            smc = SMCClient()
            cpuTemperaturePlatform = TemperatureSensorSelector.currentPlatform()
            powerSampler = PowerSampler(smc: smc)
        }
        guard let client = smc else { return }

        if needFanSpeed, !fanKeysPrepared {
            fanKeysPrepared = true
            let count = Self.fanTelemetryCount
            if count > 0 {
                let keys = (0..<count).compactMap { client.key(named: "F\($0)Ac") }
                if keys.count == count { fanKeys = keys }
            }
        }

        guard needTemperature, !tempKeysPrepared else { return }
        tempKeysPrepared = true

        let platform = cpuTemperaturePlatform
        func cpu(_ name: String) -> Bool { TemperatureSensorSelector.isCPUTemperatureKey(name, platform: platform) }
        let sensors = client.keys { name in
            cpu(name) || name.hasPrefix("Tg") || name.range(of: "^TB[0-9]T$", options: .regularExpression) != nil
        }
        for sensor in sensors {
            let name = sensor.name
            if name.hasPrefix("Tg") { gpuKeys.append(sensor) }
            if name.hasPrefix("TB") { batteryKeys.append(sensor) }
            guard cpu(name) else { continue }
            cpuKeys.append(sensor)
            // Preserve the full fallback set for chips without responding core keys.
            if TemperatureSensorSelector.isCPUCoreKey(name, platform: platform) {
                preferredCPUKeys.append(sensor)
            } else {
                fallbackCPUKeys.append(sensor)
            }
        }
    }

    static let fanTelemetryCount: Int = {
        guard let client = SMCClient(),
              let countKey = client.key(named: "FNum"),
              let countValue = client.readValue(countKey),
              let count = FanControlPolicy.fanCount(from: countValue) else { return 0 }
        let readings = (0..<count).map { index -> Double? in
            guard let key = client.key(named: "F\(index)Ac") else { return nil }
            return client.readValue(key)
        }
        guard FanControlPolicy.telemetryReadings(expectedCount: count,
                                                 readings: readings) != nil else { return 0 }
        return count
    }()

    static var fanTelemetryAvailable: Bool { fanTelemetryCount > 0 }

    private func readFanSpeeds() -> [Double]? {
        guard let smc, !fanKeys.isEmpty else { return nil }
        return FanControlPolicy.telemetryReadings(expectedCount: fanKeys.count,
                                                  readings: fanKeys.map { smc.readValue($0) })
    }

    private func cpuTemperature() -> Double? {
        guard smc != nil else { return nil }
        // The core set decides the displayed value whenever it answers, so a
        // normal tick reads only those keys; the remaining Tp/Te keys are
        // swept exactly when they would have mattered before the split — a
        // Mac without this chip's core sensors, or a tick with no plausible
        // core reading.
        var readings = temperatureReadings(of: preferredCPUKeys)
        if let value = TemperatureSensorSelector.displayedCPUTemperature(readings: readings,
                                                                         platform: cpuTemperaturePlatform) {
            return value
        }
        readings += temperatureReadings(of: fallbackCPUKeys)
        return TemperatureSensorSelector.displayedCPUTemperature(readings: readings,
                                                                 platform: cpuTemperaturePlatform)
    }

    private func temperatureReadings(of keys: [SMCClient.Key]) -> [(key: String, value: Double)] {
        guard let smc else { return [] }
        return keys.compactMap { key -> (key: String, value: Double)? in
            guard let value = smc.readValue(key) else { return nil }
            return (key.name, value)
        }
    }

    private func maxTemperature(of keys: [SMCClient.Key]) -> Double? {
        guard let smc else { return nil }
        let values = keys.compactMap { key -> Double? in
            guard let v = smc.readValue(key), v > 1, v < 125 else { return nil }
            return v
        }
        return values.max()
    }

    // MARK: - CPU usage

    /// Aggregated load from HOST_CPU_LOAD_INFO; usage is the busy-tick share
    /// since the previous refresh. After a gap (CPU was not needed, or the Mac
    /// slept) the old ticks only serve as a baseline: their average over the
    /// whole gap is not a current reading and must not reach the history.
    private func readCPUUsage(now: TimeInterval) -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        // mach_host_self() returns a send right the caller owns; release it or each
        // call leaks a mach port (this runs on every sampling tick).
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle

        defer { previousCPUTicks = (busy, total, now) }
        guard let previous = previousCPUTicks, total > previous.total else { return nil }
        guard now - previous.time <= 12.5 else {
            // The held value and its read time predate the gap: drop them so the
            // UI and the CPU alert wait for a fresh reading, as after launch.
            lastCPUUsage = nil
            lastCPUUsageReadAt = nil
            return nil
        }
        return Double(busy - previous.busy) / Double(total - previous.total)
    }

    // MARK: - GPU usage

    /// "Device Utilization %" published by the graphics accelerator
    /// (AGXAccelerator on Apple Silicon).
    private static func readGPUUsage() -> Double? {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IOAccelerator"),
                                           &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }

        // The advance lives in the `while` condition so the `defer` only
        // releases. With the advance inside the defer, returning from the loop
        // ran it: it released the entry it was done with and then took a
        // reference on the next service that nothing released. Machines with a
        // second IOAccelerator (Intel dual graphics, an eGPU) leaked one
        // io_object_t per sampling tick that way.
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            // Fetch ONLY PerformanceStatistics, not the whole (large) property
            // tree. Copying every property each tick is what made continuous GPU
            // sampling for the menu bar expensive.
            guard let ref = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString,
                                                            kCFAllocatorDefault, 0),
                  let stats = ref.takeRetainedValue() as? [String: Any],
                  let utilization = stats["Device Utilization %"] as? Int
            else { continue }
            return Double(utilization) / 100.0
        }
        return nil
    }

    // MARK: - Memory pressure

    private static func readMemoryPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .unknown
        }
        return MemoryPressure(kernelLevel: level)
    }
}
