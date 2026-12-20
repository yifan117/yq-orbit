// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct Segment: Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let bytes: UInt64
    public let fraction: Double

    public var shareText: String {
        if fraction > 0 && fraction < 0.001 {
            return "Less than " + 0.001.formatted(.percent.precision(.fractionLength(1)))
        }
        if fraction > 0.999 && fraction < 1 {
            return "More than " + 0.999.formatted(.percent.precision(.fractionLength(1)))
        }
        return fraction.formatted(.percent.precision(.fractionLength(1)))
    }
}

public struct Listing: Sendable {
    public let folder: Item
    public let measure: Measure
    public let ranked: [Int]
    public let segments: [Segment]

    public var linkSummary: String? {
        var notes: [String] = []
        if folder.duplicates > 0 {
            notes.append(folder.duplicates == 1 ? "1 duplicate hard link skipped"
                         : "\(folder.duplicates.formatted()) duplicate hard links skipped")
        }
        if folder.excluded > 0 {
            notes.append(folder.excluded == 1 ? "1 symbolic link or special item skipped"
                         : "\(folder.excluded.formatted()) symbolic links or special items skipped")
        }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }

    public init(snapshot: Snapshot, id: Int, measure: Measure) throws {
        let folder = snapshot.items[id]
        self.folder = folder
        self.measure = measure
        let ranked = try snapshot.ranked(id, by: measure)
        self.ranked = ranked
        let total = folder.sizes[measure]
        var parts = [Segment]()
        if total > 0 && !folder.sizes.overflow {
            var rest = total
            for i in ranked.prefix(6) {
                let child = snapshot.items[i]
                let bytes = child.sizes[measure]
                guard bytes > 0 else { break }
                parts.append(Segment(id: i, name: child.name, bytes: bytes,
                                     fraction: Double(bytes) / Double(total)))
                rest -= bytes
            }
            if rest > 0 {
                parts.append(Segment(id: -1, name: "Other items", bytes: rest,
                                     fraction: Double(rest) / Double(total)))
            }
        }
        segments = parts
    }
}
