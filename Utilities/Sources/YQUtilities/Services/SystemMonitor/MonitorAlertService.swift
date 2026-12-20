// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share sustained checks and separate disk eligibility from priority.

import Combine
import Foundation

/// Optional Monitor notifications. Everything is off by default, throttled, and
/// driven by the existing SystemMonitor sampler.
final class MonitorAlertService {
    static let shared = MonitorAlertService()

    private var cancellables = Set<AnyCancellable>()
    private var sustained: [MonitorAlertKind: SustainedAlertGate] = [:]
    private var lastSent: [MonitorAlertKind: Date] = [:]
    private var diskAlertGate = DiskAlertGate()

    private init() {}

    /// Owns the whole lifecycle: the snapshot sink only exists while some
    /// alert is on for an available metric, so the service costs nothing
    /// otherwise. The alert toggles in Settings call this on every change.
    func syncWithPreferences() {
        let enabled = Self.anyEnabled(in: .standard)
        if enabled {
            startSinkIfNeeded()
        } else {
            stopSink()
        }
        SystemMonitor.shared.setAlertsActive(enabled)
        if enabled {
            Notifier.requestPermission()
        }
    }

    static func anyEnabled(in defaults: UserDefaults, includingDisk: Bool = true) -> Bool {
        AppFeature.anyMonitorAlertEnabled(
            includingDisk: includingDisk,
            isAvailable: {
                defaults.bool(forKey: $0.availabilityKey)
                    && ($0 != .monitorPower || PowerSampler.hasInternalBattery)
            },
            boolFor: { defaults.bool(forKey: $0) }
        )
    }

    private func startSinkIfNeeded() {
        guard cancellables.isEmpty else { return }
        SystemMonitor.shared.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                self?.evaluate(snapshot)
            }
            .store(in: &cancellables)
    }

    private func stopSink() {
        cancellables.removeAll()
        sustained.removeAll()
    }

    private func evaluate(_ snapshot: SystemSnapshot) {
        let defaults = UserDefaults.standard
        guard Self.anyEnabled(in: defaults) else {
            sustained.removeAll()
            return
        }
        let strings = FeatureStrings.monitorAlerts(L10n.shared.language)

        func alertOn(_ key: String, _ feature: AppFeature) -> Bool {
            defaults.bool(forKey: key)
                && defaults.bool(forKey: feature.availabilityKey)
                && (feature != .monitorPower || PowerSampler.hasInternalBattery)
        }

        func check(_ kind: MonitorAlertKind, enabled: Bool, reading: Double?, at time: TimeInterval?,
                   key: String, range: ClosedRange<Int>, fallback: Int, title: String,
                   message: (Double, Int) -> String) {
            guard enabled else {
                sustained[kind] = nil
                return
            }
            let limit = Defaults.sanitizedPercent(defaults.integer(forKey: key), fallback: fallback, range: range)
            let threshold = kind == .cpu ? Double(limit) / 100 : Double(limit)
            guard sustained[kind, default: SustainedAlertGate()].shouldAlert(
                reading: reading, threshold: threshold, readAt: time
            ), let reading else { return }
            send(kind, title: title, body: message(reading, limit))
        }

        check(.cpu, enabled: alertOn(DefaultsKey.monitorAlertCPU, .monitorCPU),
              reading: snapshot.cpuUsage, at: snapshot.cpuUsageReadAt,
              key: DefaultsKey.monitorAlertCPUThreshold, range: 50...100, fallback: 90,
              title: strings.cpuTitle) { _, limit in
            String(format: strings.cpuBodyFormat, limit)
        }
        check(.cpuTemperature, enabled: alertOn(DefaultsKey.monitorAlertCPUTemperature, .monitorCPU),
              reading: snapshot.cpuTemperature, at: snapshot.cpuTemperatureReadAt,
              key: DefaultsKey.monitorAlertCPUTemperatureThreshold, range: 70...105, fallback: 90,
              title: strings.cpuTemperatureTitle) { value, _ in
            String(format: strings.cpuTemperatureBodyFormat, Self.formattedTemperature(value, defaults: defaults))
        }
        check(.batteryTemperature, enabled: alertOn(DefaultsKey.monitorAlertBatteryTemperature, .monitorPower),
              reading: snapshot.batteryTemperature, at: snapshot.batteryTemperatureReadAt,
              key: DefaultsKey.monitorAlertBatteryTemperatureThreshold, range: 30...50, fallback: 40,
              title: strings.batteryTemperatureTitle) { value, _ in
            String(format: strings.batteryTemperatureBodyFormat, Self.formattedTemperature(value, defaults: defaults))
        }

        if alertOn(DefaultsKey.monitorAlertMemory, .monitorMemory),
           snapshot.memoryPressure == .critical {
            send(.memory, title: strings.memoryTitle, body: strings.memoryBody)
        }

        if alertOn(DefaultsKey.monitorAlertDisk, .monitorDisk) {
            evaluateDisk(snapshot.disk, defaults: defaults, strings: strings)
        }

        if alertOn(DefaultsKey.monitorAlertBattery, .monitorPower),
           let battery = lowBattery(from: snapshot, defaults: defaults) {
            let body = String(format: strings.batteryBodyFormat, battery)
            send(.battery, title: strings.batteryTitle, body: body)
        }
    }

    private func evaluateDisk(_ reading: DiskReading?, defaults: UserDefaults, strings: MonitorAlertFeatureStrings) {
        let threshold = Defaults.sanitizedPercent(defaults.integer(forKey: DefaultsKey.monitorAlertDiskFreePercent),
                                                  fallback: 10,
                                                  range: 5...30)
        guard let alert = diskAlertGate.next(from: reading, threshold: threshold, now: Date()) else { return }
        let limit = alert.limitPercent.formatted(.number.precision(.fractionLength(0...1)).locale(MetricFormat.locale))
        let body = String(format: strings.diskBodyFormat, alert.name, limit)
        Notifier.post(title: strings.diskTitle, body: body) { [weak self] accepted in
            self?.diskAlertGate.finish(alert, accepted: accepted, now: Date())
        }
    }

    private func lowBattery(from snapshot: SystemSnapshot,
                            defaults: UserDefaults) -> Int? {
        let threshold = Defaults.sanitizedPercent(defaults.integer(forKey: DefaultsKey.monitorAlertBatteryPercent),
                                                  fallback: 15,
                                                  range: 5...50)
        guard let power = snapshot.power,
              power.hasBattery,
              !power.isCharging,
              let charge = power.chargePercent,
              charge <= threshold else { return nil }
        return charge
    }

    private static func formattedTemperature(_ celsius: Double, defaults: UserDefaults) -> String {
        let unit = TemperatureUnit(rawValue: defaults.string(forKey: DefaultsKey.temperatureUnit) ?? "") ?? .celsius
        return MetricFormat.temperature(celsius, unit: unit)
    }

    private func send(_ kind: MonitorAlertKind, title: String, body: String) {
        let now = Date()
        let minutes = Defaults.sanitizedMonitorAlertCooldown(
            UserDefaults.standard.integer(forKey: DefaultsKey.monitorAlertCooldownMinutes)
        )
        if let previous = lastSent[kind], now.timeIntervalSince(previous) < Double(minutes * 60) {
            return
        }
        lastSent[kind] = now
        Notifier.post(title: title, body: body)
    }
}

private enum MonitorAlertKind: Hashable {
    case cpu, cpuTemperature, memory, battery, batteryTemperature
}

/// A volume's first warning and its escalation each start a six-hour interval
/// once Notification Center accepts the request. Samples arrive on the main
/// queue, as do the results from Notifier.
struct DiskAlertGate {
    struct Alert {
        fileprivate let volumeID: String
        let name: String
        let isCritical: Bool
        let limitPercent: Double
    }

    private struct History {
        var repeatAfter = Date.distantPast
        var wasCritical = false
        var retryAfter = Date.distantPast
    }

    private var history: [String: History] = [:]
    private var pending = Set<String>()

    mutating func next(from reading: DiskReading?, threshold: Int, now: Date) -> Alert? {
        let limit = Double(threshold)
        var firstWarning: Alert?
        for disk in reading?.devices ?? [] {
            guard disk.totalBytes >= 10_000_000_000 else { continue }
            let available = Double(disk.freeBytes) / Double(disk.totalBytes) * 100
            guard available < limit else { continue }
            let urgent = available < limit / 2
            if !urgent && firstWarning != nil { continue }
            let id = disk.volumeUUID.flatMap { $0.isEmpty ? nil : $0 } ?? disk.mountPath
            guard canNotify(id, urgent: urgent, now: now) else { continue }
            let alert = Alert(volumeID: id, name: disk.name, isCritical: urgent,
                              limitPercent: urgent ? limit / 2 : limit)
            if urgent {
                pending.insert(id)
                return alert
            }
            firstWarning = alert
        }
        if let firstWarning { pending.insert(firstWarning.volumeID) }
        return firstWarning
    }

    private func canNotify(_ id: String, urgent: Bool, now: Date) -> Bool {
        guard !pending.contains(id) else { return false }
        guard let record = history[id] else { return true }
        if now < record.retryAfter { return false }
        return now >= record.repeatAfter || (urgent && !record.wasCritical)
    }

    mutating func finish(_ alert: Alert, accepted: Bool, now: Date) {
        guard let id = pending.remove(alert.volumeID) else { return }
        // Retain active deadlines even across unmounts. Prune only at delivery time.
        history = history.filter { max($0.value.repeatAfter, $0.value.retryAfter) > now }
        history[id] = deliveryHistory(for: alert, accepted: accepted, now: now)
    }

    private func deliveryHistory(for alert: Alert, accepted: Bool, now: Date) -> History {
        if accepted {
            return History(repeatAfter: now.addingTimeInterval(6 * 60 * 60), wasCritical: alert.isCritical)
        }
        // A denied escalation must not reset the earlier warning's cooldown.
        var previous = history[alert.volumeID] ?? History()
        previous.retryAfter = now.addingTimeInterval(60)
        return previous
    }
}
