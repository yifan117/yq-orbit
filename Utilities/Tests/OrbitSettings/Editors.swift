// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

import Foundation
import SwiftUI

struct RadialMenuItem {
    let id: UUID
    var payload: String
    var children: [Self] = []
}

enum RadialMenuIconStore {
    static func invalidate(_ payload: String) {}
}

final class Radial {
    struct Profile {
        let id: UUID
        var items: [RadialMenuItem]
    }
    var profiles: [Profile] = []
    var selectedProfileIndex = 0
    var selectedProfileID: UUID?
    var openSubmenuID: UUID?
    var dragging: RadialMenuItem?
    var writes = 0
    func persist() { writes += 1 }
}

struct FinderNewFileItem {
    struct Template { let id: Int }
    static let maximum = 2
    let id: Int
    let canDelete: Bool
    var template: Template?
}

enum FinderNewFileService {
    static var acceptsTemplateEdits = true
    static var acceptsNewWork = true
    static var deleted: [Int] = []
    static func removeTemplate(_ template: FinderNewFileItem.Template) { deleted.append(template.id) }
}

final class Finder {
    var items: [FinderNewFileItem] = []
    func persist(_ result: [FinderNewFileItem]) { items = result }
}

enum MouseButtonShortcutSupport {
    static func canMap(_ value: Int64) -> Bool { value >= 3 }
}

enum MouseSpacesGestureSupport {
    static func canBind(_ value: Int64) -> Bool { value >= 4 }
}

enum RadialMenuSupport {
    static func claimsMouseButton(_ value: Int64) -> Bool { value == 4 }
}

final class Mouse {
    let text = (captureUnsupported: "bad", captureWheel: "wheel", captureExists: "used",
                spacesCaptureUnsupported: "drag", spacesCaptureExists: "assigned")
    var spacesEnabled = true
    var spacesButton = 6
    var mappings: [Int64: String] = [4: "wheel", 5: "save"]
    var pendingButton: Int64?
    var recordError: String? = "error"
    var captureFeedback: String?
    var spacesFeedback: String?
    var capturing = true
    var spacesCapturing = true
    func stopCapture() { capturing = false }
    func stopSpacesCapture() { spacesCapturing = false }
}

final class Links {
    var globalNames = "other"
    var siteNames = ""
    var disabledNames = ""
    var parameterDrafts: [String: String] = [:]
}

struct GlobalShortcut: Equatable {
    let storageValue: String
}
struct Strings { let shortcutConflictFormat = "Used by %@" }
struct Language { let s = Strings() }
enum DefaultsKey { static let finderRenameShortcut = "rename" }
enum WindowLayoutAction {
    case left
    var shortcutKey: String { "left" }
    static let clearedShortcutStorageValue = "none"
}
enum GlobalShortcutRole {
    case finderRename, reserved
    static func conflict(for shortcut: GlobalShortcut, excluding role: Self?, includeInactive: Bool = false) -> Self? {
        if shortcut.storageValue == "inactive" && includeInactive { return .reserved }
        if shortcut.storageValue == "rename" && role != .finderRename { return .finderRename }
        return nil
    }
    func title(_ strings: Strings) -> String { "role" }
}
final class WindowLayoutService {
    static let shared = WindowLayoutService()
    var saves = 0
    func syncWithPreferences() { saves += 1 }
    func shortcutConflictTitle(_ shortcut: GlobalShortcut, excluding action: WindowLayoutAction? = nil) -> String? {
        shortcut.storageValue == "left" && action == nil ? "layout" : nil
    }
}
final class FinderRenameService {
    static let shared = FinderRenameService()
    var saves = 0
    func syncWithPreferences() { saves += 1 }
}
enum SystemShortcutTakeover {
    static var released: [String] = []
    static func isTakenOver(_ key: String) -> Bool { true }
    static func setTakeOver(_ key: String, _ value: Bool) { if !value { released.append(key) } }
    static func conflictsWithMacOS(_ shortcut: GlobalShortcut, for role: GlobalShortcutRole? = nil) -> Bool {
        shortcut.storageValue == "system"
    }
}
enum SystemShortcutTakeoverSupport {
    enum Decision { case offer, save(Bool) }
    static func recorderDecision(shortcut: GlobalShortcut, conflictsWithMacOS: Bool,
                                 takenOver: Bool, current: GlobalShortcut?) -> Decision {
        conflictsWithMacOS ? .offer : .save(takenOver && current != shortcut)
    }
}

@propertyWrapper final class Box<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    var projectedValue: Binding<Value> {
        Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
    }
}

@MainActor class ShortcutRow {
    let action = WindowLayoutAction.left
    let l10n = Language()
    @Box var rawValue = "initial"
    @Box var errorText: String? = nil
    @Box var pendingTakeOver: GlobalShortcut? = nil
}
@MainActor final class Layout: ShortcutRow {}
@MainActor final class Central: ShortcutRow {}
@MainActor final class Rename {
    let l10n = Language()
    @Box var renameShortcutRaw = "initial"
    @Box var renameError: String? = nil
    @Box var pendingRenameTakeOver: GlobalShortcut? = nil
}

func id(_ n: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
}

let wheel = Radial()
let entries = (0...3).map { RadialMenuItem(id: id($0), payload: String($0)) }
let submenu = RadialMenuItem(id: id(4), payload: "root", children: entries)
wheel.profiles = [.init(id: id(5), items: [submenu]), .init(id: id(6), items: [])]
wheel.openSubmenuID = submenu.id
wheel.move(entries[0], before: entries[2])
wheel.swap(entries[1], with: entries[3])
wheel.remove(id: entries[0].id)
wheel.upsert(.init(id: entries[2].id, payload: "new"))
precondition(wheel.profiles[0].items[0].children.map(\.payload) == ["3", "new", "1"])
wheel.swap(entries[0], with: entries[3])
precondition(wheel.writes == 4)
wheel.openSubmenuID = id(99)
wheel.upsert(entries[0])
precondition(wheel.profiles[0].items.count == 2)
wheel.deleteProfile(id: id(6))
wheel.deleteProfile(id: id(5))
precondition(wheel.selectedProfileID == id(5) && wheel.profiles.count == 1 && wheel.writes == 6)

let finder = Finder()
let template = FinderNewFileItem.Template(id: 42)
let a = FinderNewFileItem(id: 1, canDelete: true, template: template)
let b = FinderNewFileItem(id: 2, canDelete: true, template: template)
precondition(finder.save(a) && finder.save(b))
precondition(!finder.save(.init(id: 3, canDelete: true)))
finder.remove(a)
precondition(FinderNewFileService.deleted.isEmpty)
precondition(finder.save(.init(id: 2, canDelete: true)))
precondition(FinderNewFileService.deleted == [42])
FinderNewFileService.acceptsTemplateEdits = false
precondition(!finder.save(a))

let mouse = Mouse()
mouse.handleCapture(4)
precondition(mouse.captureFeedback == "wheel")
mouse.handleCapture(6)
precondition(mouse.captureFeedback == "used")
mouse.handleCapture(7)
precondition(mouse.pendingButton == 7 && !mouse.capturing && mouse.recordError == nil)
mouse.handleSpacesCapture(3)
precondition(mouse.spacesFeedback == "drag")
mouse.handleSpacesCapture(7)
precondition(mouse.spacesFeedback == "assigned")
mouse.handleSpacesCapture(8)
precondition(mouse.spacesButton == 8 && !mouse.spacesCapturing)

let links = Links()
for site in [URLCleaning.allSites, "example.org"] {
    links.disabledNames = URLCleaning.storageValue(forTokens: [site: ["campaign", "keep"]])
    links.parameterDrafts[site] = " campaign "
    links.addParameter(to: site)
    precondition(URLCleaning.tokens(from: links.disabledNames)[site] == ["keep"])
    let saved = URLCleaning.rules(globalNames: links.globalNames, siteNames: links.siteNames, disabledNames: "")
    precondition(saved.added[site]?.contains("campaign") == true)
    links.remove("campaign", from: site)
    let updated = URLCleaning.rules(globalNames: links.globalNames, siteNames: links.siteNames, disabledNames: "")
    precondition(updated.added[site]?.contains("campaign") != true)
}

MainActor.assumeIsolated {
    let central = Central()
    central.save(.init(storageValue: "inactive"))
    precondition(central.errorText == "Used by role" && central.rawValue == "initial")
    let layout = Layout()
    layout.save(.init(storageValue: "inactive"))
    precondition(layout.rawValue == "inactive" && WindowLayoutService.shared.saves == 1)
    layout.save(.init(storageValue: "system"))
    precondition(layout.pendingTakeOver != nil && WindowLayoutService.shared.saves == 1)
    layout.clear()
    precondition(layout.pendingTakeOver == nil && layout.rawValue == "none")
    let rename = Rename()
    rename.saveRenameShortcut(.init(storageValue: "left"))
    precondition(rename.renameError == "Used by layout")
    rename.saveRenameShortcut(.init(storageValue: "rename"))
    precondition(rename.renameError == nil && FinderRenameService.shared.saves == 1)
    precondition(SystemShortcutTakeover.released == ["left", "left", "rename"])
    print("Settings editor checks passed")
}
