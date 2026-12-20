// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Carbon.HIToolbox
import ApplicationServices
import Foundation

enum FinderRenameSupport {
    static func acceptsFocusedRole(_ role: String?) -> Bool {
        switch role {
        case nil, kAXTextAreaRole, kAXComboBoxRole, kAXTextFieldRole, "AXSecureTextField":
            return false
        default:
            return true
        }
    }
}

enum FinderCutPasteKeySupport {
    typealias CommandLabel = (Int64) -> String?

    enum Command: String, CaseIterable {
        case cut = "X", copy = "C", paste = "V"

        var character: String { rawValue }

        var ansiKeyCode: Int64 {
            let code: Int
            switch self {
            case .copy: code = kVK_ANSI_C
            case .paste: code = kVK_ANSI_V
            case .cut: code = kVK_ANSI_X
            }
            return Int64(code)
        }
    }

    static func commandLabel(_ keyCode: Int64) -> String? {
        GlobalShortcut.layoutKeyLabel(for: keyCode, usesCommand: true)
    }

    static func keyCode(for command: Command, label: CommandLabel = commandLabel) -> Int64 {
        GlobalShortcut.commandKeyCode(
            typing: command.rawValue,
            ansiKeyCode: command.ansiKeyCode,
            label: label
        )
    }

    static func command(forKeyCode physical: Int64, label: CommandLabel = commandLabel) -> Command? {
        if let mapped = label(physical).flatMap(Command.init(rawValue:)) { return mapped }
        // A layout without a Latin command key can still use its ANSI position.
        return Command.allCases.first { candidate in
            physical == candidate.ansiKeyCode && physical == keyCode(for: candidate, label: label)
        }
    }
}
