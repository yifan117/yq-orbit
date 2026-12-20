// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20. Use a single cache insertion for branded and process icons.

import AppKit
import Darwin

/// Maps helper processes to the app responsible for them and gives processes
/// a human name. Shared by the resource breakdown and the volume mixer, so
/// helper processes roll up into their app with its proper icon.
enum ResponsibleProcess {
    private static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 80
        cache.totalCostLimit = ImageThumbnailer.estimatedBitmapCost(pointSize: 32) * 80
        return cache
    }()

    /// `responsibility_get_pid_responsible_for_pid`, exported by libsystem and
    /// used by the system for the same grouping; resolved at runtime so a
    /// missing symbol degrades to per-process rows instead of breaking.
    private static let resolve: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2) /* RTLD_DEFAULT */,
                                 "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    static func owner(of pid: pid_t) -> pid_t {
        guard let resolve else { return pid }
        let owner = resolve(pid)
        return owner > 0 ? owner : pid
    }

    /// Secure Input and Now Playing attribute a process to its responsible app
    /// first, even if the process is itself a regular app.
    static func regularAppOwner(of pid: pid_t) -> NSRunningApplication? {
        regularAppOwnerPid(of: pid, preferProcessItself: false)
            .flatMap(NSRunningApplication.init(processIdentifier:))
    }

    /// Audio attribution prefers a regular app playing its own sound over
    /// its launcher. Use the real pid that was checked; the workspace can
    /// report -1 for Steam or Device Hub even when found by their real pid.
    static func regularAppOwnerPid(of pid: pid_t, preferProcessItself: Bool = true) -> pid_t? {
        MixerRoutingSupport.regularAppOwnerPid(
            of: pid,
            responsiblePid: owner(of: pid),
            preferProcessItself: preferProcessItself,
            isRegularApp: { NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular },
            parentPid: parent(of:))
    }

    private static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return pid_t(info.pbi_ppid)
    }

    /// Prefers the app's localized name; system processes fall back to their
    /// kernel-reported name (e.g. "WindowServer"), then to the caller's hint.
    static func displayName(pid: pid_t, fallback: String) -> String {
        func read(_ capacity: Int, using fetch: (pid_t, UnsafeMutableRawPointer?, UInt32) -> Int32) -> String? {
            var bytes = [CChar](repeating: 0, count: capacity)
            guard fetch(pid, &bytes, UInt32(capacity)) > 0, bytes[0] != 0 else { return nil }
            return String(cString: bytes)
        }
        if let title = NSRunningApplication(processIdentifier: pid)?.localizedName, !title.isEmpty {
            return title
        }
        if let command = read(256, using: proc_name) { return command }
        // A daemon may expose only its path on macOS 27.
        if let path = read(Int(MAXPATHLEN) * 4, using: proc_pidpath) {
            let component = (path as NSString).lastPathComponent
            if !component.isEmpty { return component }
        }
        return fallback.trimmingCharacters(in: .whitespaces)
    }

    /// The icon is cached as a bitmap of the requested point size, so callers
    /// that draw it larger (the mixer rows) must ask for that size or the
    /// upscale looks blurry.
    static func icon(for pid: pid_t,
                     pointSize: CGFloat = ImageThumbnailer.defaultPointSize) -> NSImage {
        let key = "\(pid)@\(Int(pointSize))" as NSString
        let cost = ImageThumbnailer.estimatedBitmapCost(pointSize: pointSize)
        if let cached = iconCache.object(forKey: key) { return cached }
        func loadIcon() -> NSImage {
            if isCurrentApp(pid: pid), let brand = currentAppIcon(pointSize: pointSize) { return brand }
            let fullSize = NSRunningApplication(processIdentifier: pid)?.icon
                ?? NSWorkspace.shared.icon(for: .unixExecutable)
            return ImageThumbnailer.thumbnail(for: fullSize, pointSize: pointSize) ?? fullSize
        }
        let result = loadIcon()
        iconCache.setObject(result, forKey: key, cost: cost)
        return result
    }

    static func clearIconCache() {
        iconCache.removeAllObjects()
    }

    private static func isCurrentApp(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if let bundleIdentifier = app.bundleIdentifier,
           bundleIdentifier == Bundle.main.bundleIdentifier {
            return true
        }
        return app.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    private static func currentAppIcon(pointSize: CGFloat) -> NSImage? {
        let resources = [("AppIcon", "icns"), ("BrandMark", "png"),
                         ("MenuBarIcon@2x", "png"), ("MenuBarIcon", "png")]
        for (stem, type) in resources {
            guard let file = Bundle.main.url(forResource: stem, withExtension: type) else { continue }
            if let image = ImageThumbnailer.thumbnail(for: file, pointSize: pointSize) { return image }
        }
        return nil
    }
}
