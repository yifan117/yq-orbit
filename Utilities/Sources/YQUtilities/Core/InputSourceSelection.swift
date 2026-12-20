// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import Carbon.HIToolbox
import Foundation

/// Selecting an enabled keyboard input source through the system's Text
/// Input Sources services. Shared by the paths that switch a source while
/// their own surface is up: the Super key tap cycles to the next source, and
/// the Command Bar borrows a Latin layout for the length of a presentation.
enum InputSourceSelection {
    /// What one enabled source looks like once read out of TIS. Plain values,
    /// so decisions over them stay pure and testable.
    struct Snapshot: Equatable {
        let id: String
        /// A layout rather than an input method: a layout types what is
        /// printed on the keys, a method types whatever it is set to produce.
        let isLayout: Bool
        let isASCIICapable: Bool
    }

    // MARK: - Decisions (pure)

    /// The source to borrow when plain Latin typing is wanted, or nil when
    /// there is nothing to switch to: either the current source is already an
    /// ASCII layout, or none is enabled (a Mac set to Cyrillic and Greek
    /// alone has no Latin layout to borrow). First enabled wins, because that
    /// is the order the Input menu shows.
    static func asciiLayoutID(currentID: String?, snapshots: [Snapshot]) -> String? {
        var candidate: String?
        var needsCurrent = currentID != nil
        for source in snapshots {
            let eligible = source.isLayout && source.isASCIICapable
            if needsCurrent && source.id == currentID {
                if eligible { return nil }
                needsCurrent = false
            }
            if candidate == nil && eligible { candidate = source.id }
            if !needsCurrent && candidate != nil { break }
        }
        return candidate
    }

    /// The short code the island's layout notice shows: the source's first
    /// language without its script or region, so "zh-Hans" reads as ZH. Empty
    /// when a source claims no language, which leaves the notice its mark alone.
    static func shortCode(languages: [String]) -> String {
        guard let base = languages.first?.split(separator: "-").first else { return "" }
        return base.uppercased()
    }

    // MARK: - TIS access

    static func currentSourceID() -> String? {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return inputSourceString(current, property: kTISPropertyInputSourceID)
    }

    /// Selects an enabled source by its id, answering whether the system
    /// took the request. The two mistakes are not symmetric: recording
    /// against a switch that never lands restores a source the caller never
    /// left — a no-op — while failing to record one that lands strands the
    /// typist on the borrowed layout, so the caller records on acceptance.
    static func select(sourceID: String) -> Bool {
        guard let source = selectableInputSources().first(where: {
            inputSourceString($0, property: kTISPropertyInputSourceID) == sourceID
        }) else { return false }
        return TISSelectInputSource(source) == noErr
    }

    // MARK: - Shared TIS plumbing

    /// The enabled, selectable keyboard sources, in the order the system
    /// keeps them. TIS talks to the text-input server from the main thread.
    static func selectableInputSources() -> [TISInputSource] {
        guard let list = TISCreateInputSourceList(nil, false) else { return [] }
        let values = list.takeRetainedValue() as NSArray
        return (values as! [TISInputSource]).filter {
            inputSourceString($0, property: kTISPropertyInputSourceCategory)
                == kTISCategoryKeyboardInputSource as String
                && inputSourceBool($0, property: kTISPropertyInputSourceIsSelectCapable)
        }
    }

    static func snapshots() -> [Snapshot] {
        selectableInputSources().map {
            Snapshot(id: inputSourceString($0, property: kTISPropertyInputSourceID) ?? "",
                     isLayout: inputSourceString($0, property: kTISPropertyInputSourceType)
                         == kTISTypeKeyboardLayout as String,
                     isASCIICapable: inputSourceBool($0, property: kTISPropertyInputSourceIsASCIICapable))
        }
    }

    /// What the island's notice says about the source now typing: its id, so
    /// a caller can tell one change from the next, its short code and the
    /// name the system itself shows in the Input menu.
    struct Reading: Equatable {
        let id: String
        let code: String
        let name: String
    }

    static func currentReading() -> Reading? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = inputSourceString(source, property: kTISPropertyInputSourceID)
        else { return nil }
        return Reading(id: id,
                       code: shortCode(languages: languages(of: source)),
                       name: inputSourceString(source, property: kTISPropertyLocalizedName) ?? "")
    }

    /// The languages a source types, in the order TIS keeps them.
    static func languages(of source: TISInputSource) -> [String] {
        let array: CFArray? = property(kTISPropertyInputSourceLanguages, of: source)
        return (array as? [String]) ?? []
    }

    // Values are borrowed from the source. Keep the Unmanaged boundary here
    // so all three property types follow the same ownership convention.
    private static func property<Value: AnyObject>(_ key: CFString, of source: TISInputSource) -> Value? {
        guard let address = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<Value>.fromOpaque(address).takeUnretainedValue()
    }

    static func inputSourceString(_ source: TISInputSource, property key: CFString) -> String? {
        let string: CFString? = property(key, of: source)
        return string as String?
    }

    static func inputSourceBool(_ source: TISInputSource, property key: CFString) -> Bool {
        let flag: CFBoolean? = property(key, of: source)
        return flag.map { CFBooleanGetValue($0) } ?? false
    }
}
