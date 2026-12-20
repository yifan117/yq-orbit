// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum CutPasteProgressSupport {
    static let pollInterval = TimeInterval(0.3)

    static func displayPosition(completed: Int, total: Int) -> Int {
        guard total > 1, completed > 0 else { return 1 }
        return completed >= total ? total : completed + 1
    }

    static func fraction(finishedBytes: Int64, currentBytes: Int64, totalBytes: Int64) -> Double? {
        guard totalBytes > 0 else { return nil }
        // Cap the live estimate at the remaining space before adding it.
        let credited = max(0, finishedBytes)
        if credited >= totalBytes { return 1 }
        let live = min(totalBytes - credited, max(0, currentBytes))
        return Double(credited + live) / Double(totalBytes)
    }

    static func isCrossVolume(source: NSObject?, destination: NSObject?) -> Bool {
        switch (source, destination) {
        case let (a?, b?): return a != b
        default: return false
        }
    }
}

enum CutPastePrivilegeSupport {
    private static func denied(_ reason: NSError) -> Bool {
        switch (reason.domain, reason.code) {
        case (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue),
             (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue),
             (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
            return true
        default:
            return false
        }
    }

    static func needsPrivileges(_ error: Error) -> Bool {
        let failure = error as NSError
        if denied(failure) { return true }
        // Finder retries are limited to the failure and its immediate cause.
        let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        return cause.map(denied) ?? false
    }

    private struct Receipt {
        var moved = 0
        var failed = 0
        var retained = [URL]()

        mutating func record(_ item: URL, delivered: Bool, cancelled: Bool) {
            if delivered {
                moved += 1
            } else if cancelled {
                retained.append(item)
            } else {
                failed += 1
            }
        }
    }

    static func reconcile(
        _ urls: [URL], into directory: URL, canceled: Bool, fm: FileManager
    ) -> (moved: Int, failed: Int, stillCut: [URL]) {
        var batch = Receipt()
        for item in urls {
            // A destination name alone is ambiguous. Even a broken symlink
            // at the source is evidence that the entry is still there.
            let delivered = confirmedAbsent(item, using: fm)
                && fm.fileExists(atPath: directory.appendingPathComponent(item.lastPathComponent).path)
            batch.record(item, delivered: delivered, cancelled: canceled)
        }
        return (batch.moved, batch.failed, batch.retained)
    }

    private static func confirmedAbsent(_ item: URL, using manager: FileManager) -> Bool {
        do {
            _ = try manager.attributesOfItem(atPath: item.path)
            return false
        } catch let failure as CocoaError {
            return failure.code == .fileReadNoSuchFile
        } catch let failure as POSIXError {
            return failure.code == .ENOENT
        } catch {
            return false
        }
    }
}
