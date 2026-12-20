// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import Carbon.HIToolbox
import CoreWLAN

/// Typing into whatever app has the caret. The bar never activates, so the
/// target still has focus; the only thing to wait for is the summoning chord
/// leaving the keyboard, or every character would land as a shortcut.
enum CommandBarTyping {
    static func post(text: String, attempt: Int) {
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl])
        if attempt >= 100 {
            NSSound.beep()
            return
        }
        guard held.isEmpty else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
                post(text: text, attempt: attempt + 1)
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            guard !IsSecureEventInputEnabled() else {
                NSSound.beep()
                return
            }
            TextSnippetService.postExpansion(deleteCount: 0,
                                             typedTrigger: "",
                                             text: text,
                                             trailingKeyCode: nil,
                                             trailingFlags: [])
        }
    }
}

/// The things a person tries in a command bar on the first day: put the Mac to
/// sleep, restart it, turn Wi-Fi off, drop an emoji into what they are
/// writing, get today's date, open a folder they use every day.
///
/// Each one is small on purpose and nothing here runs, polls or holds a
/// resource while the bar is closed.
extension CommandBarExtras {
    // MARK: - Power

    /// Runs the action. Sleep goes through pmset, which needs no permission
    /// at all; the others go through the system's own Apple Event, the same
    /// one the Apple menu uses, and it asks the person to confirm on its own
    /// screen as well.
    static func run(_ action: PowerAction) {
        perform {
            if let command = action.appleScript {
                return AppleScriptRunner.runDetailed(command).ok
            }
            _ = Shell.run("/usr/bin/pmset", ["sleepnow"])
            return true
        }
    }

    private static func perform(_ action: @escaping () throws -> Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            if (try? action()) != true {
                DispatchQueue.main.async { NSSound.beep() }
            }
        }
    }

    // MARK: - Wi-Fi

    /// The last known Wi-Fi state, filled in by a background pass. The row
    /// reads this instead of asking CoreWLAN on the main thread: the query
    /// crosses to the Wi-Fi daemon, and the bar opens on a keystroke.
    static var cachedWiFiPower: Bool?

    /// Whether this Mac has a Wi-Fi interface at all, and whether it is on.
    /// Blocking; callers run it on a background queue.
    static func readWiFiPowerState() -> Bool? {
        guard let interface = CWWiFiClient.shared().interface() else { return nil }
        return interface.powerOn()
    }

    /// Turns the radio on or off. The same crossing to the Wi-Fi daemon the read
    /// above pays for and the heavier half of it, so it never runs on the
    /// keystroke that ran the row; a failure reports itself with a beep.
    static func setWiFiPower(_ on: Bool) {
        perform {
            guard let radio = CWWiFiClient.shared().interface() else { return false }
            try radio.setPower(on)
            return true
        }
    }

    // MARK: - Folders people live in

    /// A fixed set of destinations, not a file search: the folders every Mac
    /// has, opened in the Finder.
    static func standardFolders() -> [(name: String, url: URL)] {
        let manager = FileManager.default
        let directories: [(FileManager.SearchPathDirectory, String)] = [
            (.downloadsDirectory, "Downloads"),
            (.documentDirectory, "Documents"),
            (.desktopDirectory, "Desktop"),
            (.moviesDirectory, "Movies"),
            (.picturesDirectory, "Pictures"),
            (.musicDirectory, "Music"),
        ]
        var folders: [(name: String, url: URL)] = []
        for (directory, fallbackName) in directories {
            guard let url = manager.urls(for: directory, in: .userDomainMask).first else { continue }
            let name = manager.displayName(atPath: url.path)
            folders.append((name.isEmpty ? fallbackName : name, url))
        }
        let home = manager.homeDirectoryForCurrentUser
        folders.append((manager.displayName(atPath: home.path), home))
        folders.append((manager.displayName(atPath: "/Applications"),
                        URL(fileURLWithPath: "/Applications")))
        return folders
    }
}
