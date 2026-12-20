// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: track per-disk activity and share registry traversal.

import Darwin
import Foundation
import IOKit

final class DiskSampler {
    private struct DiskMetadata {
        var bsdName: String?
        var wholeDisk: String?
        var fileSystem: String?
        var ioCounterIDs: [String] = []
        var isInternal: Bool?
        var isRemovable: Bool?
        var isEjectable: Bool?
        var smart: DiskSMARTReading?
    }

    private struct Activity {
        var time: TimeInterval
        var counters: DiskIOCounters
        var totals = DiskIOCounters()

        mutating func update(_ next: DiskIOCounters, at now: TimeInterval) -> (Double?, Double?) {
            let elapsed = now - time
            defer {
                counters = next
                time = now
            }
            guard elapsed > 0, elapsed <= DiskSampler.maxGap else { return (nil, nil) }
            let read = next.read - min(next.read, counters.read)
            let written = next.written - min(next.written, counters.written)
            totals.read += read
            totals.written += written
            return (Double(read) / elapsed, Double(written) / elapsed)
        }
    }

    private var activity: [String: Activity] = [:]
    private var metadataCache: [String: (metadata: DiskMetadata, updatedAt: TimeInterval, isFull: Bool)] = [:]
    private static let metadataRefreshInterval: TimeInterval = 30
    /// Panel closed: identity metadata only changes on (re)mount, so a full
    /// lookup stays reusable for a long time; the hourly re-run self-heals
    /// remounts that swapped BSD names while the panel never opened.
    private static let backgroundMetadataRefreshInterval: TimeInterval = 3600
    /// Widest sample gap that still yields a rate: must clear the slowest
    /// background disk cadence (10 s nominal) plus the timer's tolerance and
    /// scheduling slop, or roughly half the background samples get discarded
    /// and their bytes vanish from the session totals. Sleep/pause gaps are
    /// minutes long and still fall outside.
    private static let maxGap: TimeInterval = 15

    func sample(now: TimeInterval, refreshMetadata: Bool = true) -> DiskReading {
        let counters = Self.readCounters()
        let devices = Self.mountedVolumes().map { volume -> DiskDeviceReading in
            let metadata = metadata(for: volume, now: now, refresh: refreshMetadata)
            let wholeDisk = metadata.wholeDisk
            let counter = Self.bestCounter(from: metadata.ioCounterIDs, counters: counters)
            let ioCounters = counter?.counters ?? DiskIOCounters()
            let diskID = counter?.id ?? wholeDisk ?? metadata.bsdName ?? volume.mountPath
            let rates = ratesAndTotals(for: diskID, counters: ioCounters, now: now)
            let isInternal = metadata.isInternal ?? volume.isInternal
            let isRemovable = metadata.isRemovable ?? volume.isRemovable
            let isEjectable = (metadata.isEjectable ?? volume.isEjectable) || (!isInternal && isRemovable)
            return DiskDeviceReading(id: volume.mountPath,
                                     name: volume.name,
                                     mountPath: volume.mountPath,
                                     volumeUUID: volume.volumeUUID,
                                     bsdName: metadata.bsdName,
                                     wholeDisk: wholeDisk,
                                     ioCounterID: counter?.id,
                                     fileSystem: metadata.fileSystem
                                         ?? DiskSupport.fileSystemLabel(type: volume.fileSystemType),
                                     totalBytes: volume.totalBytes,
                                     freeBytes: volume.freeBytes,
                                     purgeableBytes: volume.purgeableBytes,
                                     usedBytes: volume.usedBytes,
                                     isInternal: isInternal,
                                     isRemovable: isRemovable,
                                     isEjectable: isEjectable,
                                     smart: metadata.smart,
                                     readBytesPerSec: rates.readBytesPerSec,
                                     writeBytesPerSec: rates.writeBytesPerSec,
                                     totalReadBytes: rates.totalRead,
                                     totalWrittenBytes: rates.totalWritten)
        }
        return DiskReading(devices: devices.sorted(by: sortVolumes))
    }

    private static func bestCounter(from ids: [String], counters: [String: DiskIOCounters])
        -> (id: String, counters: DiskIOCounters)? {
        for id in ids {
            if let value = counters[id] {
                return (id, value)
            }
        }
        return nil
    }

    private func ratesAndTotals(for diskID: String, counters: DiskIOCounters, now: TimeInterval)
        -> (readBytesPerSec: Double?, writeBytesPerSec: Double?, totalRead: UInt64?, totalWritten: UInt64?) {
        var disk = activity[diskID] ?? Activity(time: now, counters: counters)
        let (read, write) = disk.update(counters, at: now)
        activity[diskID] = disk
        return (read, write, disk.totals.read, disk.totals.written)
    }

    private func metadata(for volume: MountedVolume, now: TimeInterval, refresh: Bool) -> DiskMetadata {
        let path = volume.mountPath
        if let entry = metadataCache[path], entry.isFull || !refresh {
            // Reuse physical APFS identity across background samples. Capacity
            // still comes from this tick's mounted volume, including real zeros.
            let lifetime = entry.isFull && !refresh
                ? Self.backgroundMetadataRefreshInterval : Self.metadataRefreshInterval
            if now - entry.updatedAt < lifetime { return entry.metadata }
        }
        let result = Self.diskutilInfo(for: path)
        metadataCache[path] = (result, now, true)
        return result
    }

    private func sortVolumes(_ lhs: DiskDeviceReading, _ rhs: DiskDeviceReading) -> Bool {
        if lhs.isInternal != rhs.isInternal { return lhs.isInternal && !rhs.isInternal }
        if lhs.mountPath == "/" { return true }
        if rhs.mountPath == "/" { return false }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private struct MountedVolume {
        var name: String
        var mountPath: String
        var volumeUUID: String?
        var totalBytes: UInt64
        var freeBytes: UInt64
        var purgeableBytes: UInt64?
        var usedBytes: UInt64
        var isInternal: Bool
        var isRemovable: Bool
        var isEjectable: Bool
        var bsdName: String?
        var fileSystemType: String?
    }

    private static func mountedVolumes() -> [MountedVolume] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeLocalizedNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsInternalKey,
            .volumeIsReadOnlyKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsLocalKey,
            .volumeUUIDStringKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                               options: [.skipHiddenVolumes]) else {
            return []
        }

        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsLocal != false,
                  let total = positiveUInt(values.volumeTotalCapacity),
                  total > 0 else { return nil }
            // Missing capacity is not evidence that a volume is full. As with
            // a missing total, leave it out until a current reading is available.
            guard let capacity = DiskSupport.capacity(
                total: total,
                rawFree: positiveUInt(values.volumeAvailableCapacity),
                importantFree: importantFree(for: url, isReadOnly: values.volumeIsReadOnly == true)
            ) else { return nil }
            let name = values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent
            let identity = statfsIdentity(for: url.path)
            return MountedVolume(name: name.isEmpty ? url.path : name,
                                 mountPath: url.path,
                                 volumeUUID: values.volumeUUIDString,
                                 totalBytes: total,
                                 freeBytes: capacity.free,
                                 purgeableBytes: capacity.purgeable,
                                 usedBytes: capacity.used,
                                 isInternal: values.volumeIsInternal ?? false,
                                 isRemovable: values.volumeIsRemovable ?? false,
                                 isEjectable: values.volumeIsEjectable ?? false,
                                 bsdName: identity.bsdName,
                                 fileSystemType: identity.fileSystemType)
        }
    }

    private static func statfsIdentity(for mountPath: String) -> (bsdName: String?, fileSystemType: String?) {
        var fs = statfs()
        guard statfs(mountPath, &fs) == 0 else { return (nil, nil) }
        let bsdName = withUnsafeBytes(of: fs.f_mntfromname) { rawBuffer -> String? in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                return nil
            }
            let value = String(cString: base)
            let trimmed = value.replacingOccurrences(of: "/dev/", with: "")
            return trimmed.hasPrefix("disk") ? trimmed : nil
        }
        let fileSystemType = withUnsafeBytes(of: fs.f_fstypename) { rawBuffer -> String? in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: CChar.self) else {
                return nil
            }
            let value = String(cString: base)
            return value.isEmpty ? nil : value
        }
        return (bsdName, fileSystemType)
    }

    /// Free space counting what the system would purge to make room. Only a
    /// writable volume can answer it: asking a mounted image costs a round
    /// trip to the purge service and comes back as an error on every sample,
    /// which is what filled the log while a disk image was attached.
    private static func importantFree(for url: URL, isReadOnly: Bool) -> UInt64? {
        guard !isReadOnly,
              let values = try? url.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]) else { return nil }
        return positiveUInt(values.volumeAvailableCapacityForImportantUsage)
    }

    private static func positiveUInt(_ value: Int?) -> UInt64? {
        guard let value, value >= 0 else { return nil }
        return UInt64(value)
    }

    private static func positiveUInt(_ value: Int64?) -> UInt64? {
        guard let value, value >= 0 else { return nil }
        return UInt64(value)
    }

    private static func diskutilInfo(for mountPath: String) -> DiskMetadata {
        guard let info = runDiskutilInfo(mountPath) else { return DiskMetadata() }
        let bsdName = info["DeviceIdentifier"] as? String
        let parentWholeDisk = info["ParentWholeDisk"] as? String
        let physicalStore = (info["APFSPhysicalStores"] as? [[String: Any]])?.first?["APFSPhysicalStore"] as? String
        let wholeDisk = physicalWholeDisk(from: physicalStore)
            ?? physicalWholeDisk(from: parentWholeDisk)
            ?? physicalWholeDisk(from: bsdName)
        let status = info["SMARTStatus"] as? String
        let vendorKeys = info["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any]
        let ioIDs = ioCounterIDs(bsdName: bsdName,
                                 parentWholeDisk: parentWholeDisk,
                                 physicalStore: physicalStore,
                                 isInternal: info["Internal"] as? Bool ?? false)
        return DiskMetadata(bsdName: bsdName,
                            wholeDisk: wholeDisk,
                            fileSystem: DiskSupport.fileSystemLabel(type: info["FilesystemType"] as? String,
                                                                    name: info["FilesystemName"] as? String),
                            ioCounterIDs: ioIDs,
                            isInternal: info["Internal"] as? Bool,
                            isRemovable: (info["RemovableMediaOrExternalDevice"] as? Bool)
                                ?? (info["Removable"] as? Bool)
                                ?? (info["RemovableMedia"] as? Bool),
                            isEjectable: (info["Ejectable"] as? Bool)
                                ?? (info["EjectableOnly"] as? Bool),
                            smart: DiskSupport.smartReading(status: status, vendorKeys: vendorKeys))
    }

    private static func ioCounterIDs(bsdName: String?, parentWholeDisk: String?,
                                     physicalStore: String?, isInternal: Bool) -> [String] {
        let physicalWhole = physicalWholeDisk(from: physicalStore)
        let parentWhole = physicalWholeDisk(from: parentWholeDisk)
        let bsdWhole = physicalWholeDisk(from: bsdName)
        let raw = isInternal
            ? [physicalWhole, parentWhole, bsdWhole, bsdName]
            : [bsdName, parentWhole, physicalWhole, bsdWhole]
        var seen = Set<String>()
        return raw.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    private static func physicalWholeDisk(from identifier: String?) -> String? {
        guard let identifier, !identifier.isEmpty else { return nil }
        let trimmed = identifier.replacingOccurrences(of: "/dev/", with: "")
        guard trimmed.hasPrefix("disk") else { return nil }
        let digits = trimmed.dropFirst(4).prefix { $0.isNumber }
        return digits.isEmpty ? nil : "disk" + digits
    }

    private static func runDiskutilInfo(_ mountPath: String) -> [String: Any]? {
        let result = BoundedProcessRunner.run(
            "/usr/sbin/diskutil", ["info", "-plist", mountPath],
            timeout: 5, maxOutputBytes: 1024 * 1024)
        guard result.status == 0 else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let plist = try? PropertyListSerialization.propertyList(from: result.output,
                                                                      options: [],
                                                                      format: &format),
              let dict = plist as? [String: Any] else { return nil }
        return dict
    }

    static func readCounters() -> [String: DiskIOCounters] {
        // Media may report both partition and whole-disk entries. Driver
        // statistics win where both sources report the same device.
        let drivers = registryCounters("IOBlockStorageDriver", name: wholeDiskBSDName) { stats in
            DiskIOCounters(read: DiskSupport.uint(stats["Bytes (Read)"]) ?? 0,
                           written: DiskSupport.uint(stats["Bytes (Write)"]) ?? 0)
        }
        let media = registryCounters("IOMedia", name: { property("BSD Name", from: $0) as? String },
                                     decode: counters)
        return drivers.merging(media) { driver, _ in driver }
    }

    private static func registryCounters(_ service: String,
                                         name: (io_registry_entry_t) -> String?,
                                         decode: ([String: Any]) -> DiskIOCounters?) -> [String: DiskIOCounters] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(service),
                                           &iterator) == kIOReturnSuccess else { return [:] }
        defer { IOObjectRelease(iterator) }
        var result: [String: DiskIOCounters] = [:]
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let id = name(entry),
                  let stats = property("Statistics", from: entry) as? [String: Any],
                  let reading = decode(stats) else { continue }
            result[id] = reading
        }
        return result
    }

    private static func counters(from stats: [String: Any]) -> DiskIOCounters? {
        let read = DiskSupport.uint(stats["Bytes (Read)"])
            ?? DiskSupport.uint(stats["Bytes read from block device"])
            ?? DiskSupport.uint(stats["Bytes read by user"])
        let written = DiskSupport.uint(stats["Bytes (Write)"])
            ?? DiskSupport.uint(stats["Bytes written to block device"])
            ?? DiskSupport.uint(stats["Bytes written by user"])
        guard read != nil || written != nil else { return nil }
        return DiskIOCounters(read: read ?? 0, written: written ?? 0)
    }

    private static func wholeDiskBSDName(descendingFrom entry: io_registry_entry_t) -> String? {
        if let whole = property("Whole", from: entry) as? Bool,
           whole,
           let name = property("BSD Name", from: entry) as? String {
            return name
        }

        var iterator = io_iterator_t()
        guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &iterator) == kIOReturnSuccess else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var child = IOIteratorNext(iterator)
        while child != 0 {
            if let name = wholeDiskBSDName(descendingFrom: child) {
                IOObjectRelease(child)
                return name
            }
            IOObjectRelease(child)
            child = IOIteratorNext(iterator)
        }
        return nil
    }

    private static func property(_ key: String, from entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }
}
