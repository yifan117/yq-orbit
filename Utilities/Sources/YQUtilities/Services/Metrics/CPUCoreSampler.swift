// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Read processor topology through separate level, slot and registry queries.
// Modified by YQ Software Solutions on 2026-12-20: compute tick deltas directly and pack balanced core groups by sampler slot.

import Darwin
import Foundation
import IOKit

struct CPUCoreTicks {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    func usage(since previous: Self) -> Double? {
        func advance(_ old: UInt32, _ new: UInt32) -> UInt64? {
            // A backwards jump of at least half the counter range wraps.
            if old > new && old - new < 1 << 31 { return nil }
            return UInt64(new &- old)
        }
        guard let u = advance(previous.user, user), let s = advance(previous.system, system),
              let n = advance(previous.nice, nice), let rest = advance(previous.idle, idle) else { return nil }
        let busy = u + s + n
        let total = busy + rest
        return total == 0 ? nil : Double(busy) / Double(total)
    }
}

/// Per logical core load from PROCESSOR_CPU_LOAD_INFO. Called only from the
/// monitor's serial queue.
final class CPUCoreSampler {
    private var previous: (ticks: [CPUCoreTicks], time: TimeInterval)?

    /// One value per logical core, in Mach processor order; nil until a core
    /// has a fresh interval. After a gap the old ticks only become a baseline.
    func sample(now: TimeInterval) -> [Double?] {
        let width = Int(CPU_STATE_MAX)
        func decode(_ info: processor_info_array_t, _ count: Int) -> [CPUCoreTicks] {
            (0..<count).map { slot in
                let row = info.advanced(by: slot * width)
                func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: row[Int(state)]) }
                return CPUCoreTicks(user: ticks(CPU_STATE_USER), system: ticks(CPU_STATE_SYSTEM),
                                    idle: ticks(CPU_STATE_IDLE), nice: ticks(CPU_STATE_NICE))
            }
        }

        let baseline = previous
        let current = processorInfo(PROCESSOR_CPU_LOAD_INFO, stride: width, decode)
        // Every successful read starts the next interval, including stale or resized samples.
        previous = current.map { (ticks: $0, time: now) }
        guard let current else { return [] }
        guard let baseline, baseline.ticks.count == current.count,
              now > baseline.time, now - baseline.time <= 12.5 else {
            return Array(repeating: nil, count: current.count)
        }
        return current.indices.map { current[$0].usage(since: baseline.ticks[$0]) }
    }

    /// Drops the baseline, so the first sample after a pause only sets a new one.
    func reset() {
        previous = nil
    }
}

/// Runs `host_processor_info` and hands `read` the records, `stride` integers
/// per processor, and the processor count.
private func processorInfo<T>(_ flavor: processor_flavor_t, stride: Int,
                              _ read: (processor_info_array_t, Int) -> T) -> T? {
    var processors: natural_t = 0
    var info: processor_info_array_t?
    var count: mach_msg_type_number_t = 0
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    guard host_processor_info(host, flavor, &processors, &info, &count) == KERN_SUCCESS, let info else { return nil }
    defer {
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                      vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
    }
    guard processors > 0, Int(processors) <= Int(count) / stride else { return nil }
    return read(info, Int(processors))
}

/// A core class (sysctl perflevel name, such as "Performance") and the
/// sampler indices of its cores.
struct CPUCoreGroup: Equatable {
    let name: String
    let indices: [Int]
    /// Faster cores get wider bars.
    var weight: Double {
        switch name.lowercased() {
        case "super": return 1.5
        case "performance": return 1.25
        default: return 1
        }
    }
}

struct CPUCoreSegment {
    let group: CPUCoreGroup
    let width: Double
    /// Every bar shares one scale, so a class that wraps onto a row of its
    /// own never gets wider bars than faster cores.
    var barWidth: Double = 14
}

enum CPUCoreLayout {
    /// Packs groups side by side into rows of `width` points, splitting a group
    /// that cannot keep 14 pt bars into balanced chunks. Groups sit 12 pt apart
    /// and bars 4 pt apart; spare width goes to groups by weighted core count,
    /// and the tightest group sets the bar scale for all of them.
    static func rows(groups: [CPUCoreGroup], width: Double) -> [[CPUCoreSegment]] {
        guard width.isFinite, width >= 70 else { return [] }
        var lines: [[CPUCoreSegment]] = []
        var line: [CPUCoreSegment] = []
        var occupied = 0.0
        var scale = Double.infinity

        func flush() {
            guard !line.isEmpty else { return }
            let room = width - Double(line.count - 1) * 12
            let spare = max(0, room - line.reduce(0) { $0 + $1.width })
            let weight = line.reduce(0.0) { $0 + Double($1.group.indices.count) * $1.group.weight }
            lines.append(line.map { part in
                let count = Double(part.group.indices.count)
                let units = count * part.group.weight
                let span = part.width + spare * units / weight
                let bar = (span - (count - 1) * 4) / count
                scale = min(scale, bar / (14 * part.group.weight))
                return CPUCoreSegment(group: part.group, width: span)
            })
            occupied = 0
            line.removeAll(keepingCapacity: true)
        }

        for group in groups where !group.indices.isEmpty {
            let bar = 14 * group.weight
            let capacity = Int(min(12, (width + 4) / (bar + 4)))
            var remaining = group.indices[...]
            var pieces = 1 + (remaining.count - 1) / capacity
            while !remaining.isEmpty {
                // Taking the ceiling of the remaining average keeps earlier
                // pieces larger by at most a single bar.
                let size = 1 + (remaining.count - 1) / pieces
                let chunk = CPUCoreGroup(name: group.name, indices: Array(remaining.prefix(size)))
                remaining = remaining.dropFirst(size)
                pieces -= 1
                let span = max(70, Double(size) * bar + Double(size - 1) * 4)
                if occupied + 12 + span > width { flush() }
                occupied += (line.isEmpty ? 0 : 12) + span
                line.append(CPUCoreSegment(group: chunk, width: span))
            }
        }
        flush()
        for row in lines.indices {
            for i in lines[row].indices {
                let weight = lines[row][i].group.weight
                lines[row][i].barWidth = 14 * weight * scale
            }
        }
        return lines
    }
}

enum CPUCoreTopology {
    /// Read once. Anything that does not add up falls back to one "CPU" group
    /// rather than guessing which core belongs to which class.
    static let groups: [CPUCoreGroup] = read()

    static func groups(for count: Int) -> [CPUCoreGroup] {
        guard groups.reduce(0, { $0 + $1.indices.count }) == count else {
            return count == 0 ? [] : [CPUCoreGroup(name: "CPU", indices: Array(0..<count))]
        }
        return groups
    }

    /// `levels` come from sysctl in perflevel order, `cores` from the device
    /// tree (logical CPU ID and cluster type), and `slots` map each sampler
    /// index to its logical CPU ID.
    static func groups(levels: [(name: String, count: Int)],
                       cores: [(id: Int, type: String)],
                       slots: [Int]) -> [CPUCoreGroup] {
        let fallback = slots.isEmpty ? [] : [CPUCoreGroup(name: "CPU", indices: Array(slots.indices))]
        guard cores.count == slots.count, Set(levels.map(\.name)).count == levels.count else { return fallback }
        var cluster: [Int: String] = [:]
        for core in cores {
            guard cluster.updateValue(core.type, forKey: core.id) == nil else { return fallback }
        }
        var buckets: [String: [Int]] = [:]
        for (index, id) in slots.enumerated() {
            guard let type = cluster.removeValue(forKey: id) else { return fallback }
            buckets[type, default: []].append(index)
        }
        // Join the sampler order to the descending perflevels.
        let ordered = ["S", "P", "E"].compactMap { buckets[$0] }
        guard ordered.count == buckets.count, ordered.count == levels.count else { return fallback }
        var result: [CPUCoreGroup] = []
        for (level, indices) in zip(levels, ordered) {
            guard level.count == indices.count else { return fallback }
            result.append(CPUCoreGroup(name: level.name, indices: indices))
        }
        return result
    }

    private static func read() -> [CPUCoreGroup] {
        #if arch(arm64)
        guard let count = integer("hw.nperflevels"), (1...8).contains(count) else { return [] }
        let stride = MemoryLayout<processor_basic_info>.stride / MemoryLayout<integer_t>.stride
        guard let slots = processorInfo(PROCESSOR_BASIC_INFO, stride: stride, { buffer, size in
            let base = UnsafeRawPointer(buffer).assumingMemoryBound(to: processor_basic_info.self)
            return UnsafeBufferPointer(start: base, count: size).map { Int($0.slot_num) }
        }) else { return [] }
        var levels: [(name: String, count: Int)] = []
        for index in 0..<count {
            let prefix = "hw.perflevel\(index)."
            guard let label = string(prefix + "name"), let width = integer(prefix + "logicalcpu_max") else { return [] }
            levels.append((label, width))
        }
        guard let cores = registryCores() else { return [] }
        return groups(levels: levels, cores: cores, slots: slots)
        #else
        return []
        #endif
    }

    #if arch(arm64)
    private static func registryCores() -> [(id: Int, type: String)]? {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        var children = io_iterator_t()
        guard IORegistryEntryGetChildIterator(root, kIODeviceTreePlane, &children) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(children) }
        var records: [(Int, String)] = []
        while case let node = IOIteratorNext(children), node != 0 {
            defer { IOObjectRelease(node) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(node, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let number = property("logical-cpu-id") as? NSNumber,
                  let bytes = property("cluster-type") as? Data,
                  let cluster = String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8) else { continue }
            records.append((number.intValue, cluster))
        }
        return records
    }
    #endif

    private static func integer(_ key: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(key, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }

    private static func string(_ key: String) -> String? {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0, size < 256 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8)
    }
}
