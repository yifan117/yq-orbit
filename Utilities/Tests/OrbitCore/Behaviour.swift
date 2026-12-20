// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
import Foundation

@main
struct OrbitCoreChecks {
    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try installer(temp)
        try selections()
        links()
        expiry()
        cleanup()
        print("Orbit core checks passed")
    }

    static func installer(_ directory: URL) throws {
        typealias Policy = DiskImageInstallerSupport
        let mount = directory.appendingPathComponent("Mounted")
        func resolve(_ paths: [String]) throws -> URL? {
            let images: [[String: Any]] = paths.map {
                ["image-path": $0, "system-entities": [["mount-point": mount.path]]]
            }
            let plist = try PropertyListSerialization.data(fromPropertyList: ["images": images],
                                                           format: .binary, options: 0)
            return Policy.imageURL(mountedAt: mount, hdiutilInfo: plist)
        }
        let unique = try resolve(["/Volumes/assets/Studio.DMG"])
        precondition(unique?.lastPathComponent == "Studio.DMG")
        for paths in [["/Volumes/x.dmg", "/Volumes/y.dmg"], ["relative.dmg"], ["/Volumes/File.txt"], []] {
            let result = try resolve(paths)
            precondition(result == nil)
        }
        let candidate = mount.appendingPathComponent("Studio.app")
        let target = directory.appendingPathComponent("Studio.app")
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: mount)
        precondition(Policy.destinationURL(for: candidate, applicationsURL: directory) == nil)
        precondition(!Policy.offersInstall(volumeIsBrowsable: nil, imageURL: candidate, temporaryDirectories: []))
        precondition(Policy.displayName(preferred: "Studio\n\u{202e}Beta", appURL: candidate) == "Studio Beta")
    }

    static func selections() throws {
        let samples = ["🧑🏽‍💻", "e\u{301}", "工具", "AB"]
        for a in samples {
            for b in samples {
                for separator in ["\r", "\n", "\r\n", "\u{2028}", "\u{2029}"] {
                    let line = a + separator + b
                    let before = NSRange(location: 0, length: a.utf16.count)
                    guard let edit = PlainTextLineMover.moving(.down, in: line, selection: before),
                          let undo = PlainTextLineMover.moving(.up, in: edit.text, selection: edit.selection)
                    else { fatalError("valid movement rejected") }
                    precondition(edit.text == b + separator + a)
                    precondition((edit.text as NSString).substring(with: edit.selection) == a)
                    precondition(undo.text == line && undo.selection == before)
                }
            }
        }
        for invalid in [NSRange(location: NSNotFound, length: 0), NSRange(location: 2, length: Int.max)] {
            precondition(PlainTextLineMover.moving(.up, in: "a\nb", selection: invalid) == nil)
        }
    }

    static func links() {
        let rules = URLCleaning.rules(globalNames: "offer", siteNames: "store.test|campaign",
                                      disabledNames: "youtube.com|si")
        for remaining in ["A=%2B&b=c+d", "a=台灣", "flag", "v=1&v=2", "v=x%23y", "test=💡"] {
            let first = "https://sub.store.test/a?"
            let end = "#keep?utm_source=y"
            let result = URLCleaning.clean(first + "campaign=1&" + remaining + "&%6fffer=2" + end, rules: rules)
            precondition(result?.removed == ["campaign", "offer"])
            precondition(result?.url.utf8.elementsEqual((first + remaining + end).utf8) == true)
            precondition(URLCleaning.clean(result!.url, rules: rules)?.removed.isEmpty == true)
        }
        for retained in ["https://myyoutube.com/?si=x", "https://youtube.com/?si=x", "https://notstore.test/?campaign=x"] {
            precondition(URLCleaning.clean(retained, rules: rules)?.url == retained)
        }
        precondition(URLCleaning.clean("https://first.test/?offer=5\nhttps://second.test/") == nil)
        for t in ["public.image", "public.file-url", "com.adobe.pdf", "org.nspasteboard.ConcealedType"] {
            precondition(!URLCleaning.canRewritePasteboard(types: ["public.url", t]))
        }
    }

    static func cleanup() {
        let start = Date(timeIntervalSince1970: 100)
        var revision = 12
        var cleared = [Int]()
        let cleaner = ClipboardCleanup()
        func apply(_ seconds: Double, trigger: ClipboardCleanup.Event = .poll(10),
                   allowed: () -> Bool = { true }) -> Int? {
            cleaner.process(trigger, now: start.addingTimeInterval(seconds), read: { revision },
                            erase: { cleared.append(revision); revision += 1; return revision },
                            authorized: allowed)
        }
        precondition(apply(0) == nil && apply(9) == nil)
        revision += 1
        precondition(apply(10) == nil && apply(19) == nil)
        precondition(apply(20) == 14 && cleared == [13])
        precondition(apply(21, trigger: .system) == nil && apply(30) == nil)
        revision = 15
        precondition(apply(31, trigger: .system) == 16)
        precondition(apply(31, trigger: .system) == nil && cleared == [13, 15])

        // A revision change during the final check invalidates this clear.
        revision = 17
        precondition(apply(32) == nil)
        var reads = [17, 18].makeIterator()
        let stale = cleaner.process(.poll(10), now: start.addingTimeInterval(42),
                                    read: { reads.next()! }, erase: { fatalError("stale clear") },
                                    authorized: { true })
        precondition(stale == nil)
        revision = 18
        precondition(apply(43) == nil && apply(52) == nil)
        for revokeAt in 1...3 {
            var checks = 0
            let blocked = apply(53, allowed: { checks += 1; return checks < revokeAt })
            precondition(blocked == nil && checks == revokeAt && revision == 18)
        }
        precondition(apply(54) == 19 && cleared == [13, 15, 18])
        let reset = ClipboardCleanup()
        precondition(reset.process(.poll(10), now: start.addingTimeInterval(600),
                                   read: { 20 }, erase: { fatalError("missing baseline") },
                                   authorized: { true }) == nil)
    }

    static func expiry() {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        func sample(_ age: Double, _ current: Int = 9) -> ClipboardAutoClearDecision {
            ClipboardAutoClearSupport.decide(changeCount: current, lastChangeCount: 9,
                lastClearedChangeCount: 8, lastChangeDate: date, now: date.addingTimeInterval(age), delay: 10)
        }
        precondition(sample(10) == .clear && sample(9.99) == .wait && sample(-5) == .wait)
        precondition(sample(100, 10) == .noteChange)
        for available in [true, false] {
            for on in [true, false] {
                for generation in [1, 2] {
                    let granted = ClipboardAutoClearSupport.clearIsAuthorized(enqueuedGeneration: generation,
                        currentGeneration: 2, featureIsAvailable: available, triggerIsEnabled: on)
                    precondition(granted == (available && on && generation == 2))
                }
            }
        }
    }
}
