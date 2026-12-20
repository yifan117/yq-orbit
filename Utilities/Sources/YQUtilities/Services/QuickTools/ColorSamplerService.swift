// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Shared one sRGB conversion between colour formatting, copy and feedback.

import AppKit

/// Picks the color of any pixel from the shared capture surface and copies it
/// in the configured format. The native sampler remains the permission-free
/// fallback. Clipboard history keeps every picked color automatically.
final class ColorSamplerService: ObservableObject {
    static let shared = ColorSamplerService()

    /// The system sampler must stay referenced while its loupe is up.
    private var activeSampler: NSColorSampler?

    private init() {}

    func pick() {
        ScreenCaptureService.shared.capture(initial: .color)
    }

    func pickNative() {
        guard activeSampler == nil else { return }
        let sampler = NSColorSampler()
        activeSampler = sampler
        sampler.show { [weak self] color in
            DispatchQueue.main.async {
                self?.activeSampler = nil
                guard let color else { return }
                self?.copy(color)
            }
        }
    }

    func receiveUnifiedColor(_ color: NSColor) {
        copy(color)
    }

    /// The string the configured copy format would produce for this color,
    /// so a preview (the capture loupe's readout bar) can show exactly what
    /// a copy will put on the pasteboard.
    func formattedValue(_ color: NSColor) -> String? {
        color.usingColorSpace(.sRGB).map { format($0, preferences: .standard) }
    }

    private func format(_ color: NSColor, preferences: UserDefaults) -> String {
        let style = preferences.string(forKey: DefaultsKey.colorPickerFormat) ?? "hex"
        return ColorValue.string(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent,
                                 format: ColorCopyFormat.sanitized(style),
                                 bareHex: preferences.bool(forKey: DefaultsKey.colorPickerBareHex))
    }

    /// Copies without the HUD. The capture surface calls this while its
    /// shielding-level panels are still up, where the HUD would be invisible,
    /// and shows its own confirmation instead.
    @discardableResult
    func copyQuietly(_ color: NSColor) -> String? {
        write(color, confirm: false)
    }

    private func copy(_ color: NSColor) {
        _ = write(color, confirm: true)
    }

    private func write(_ color: NSColor, confirm: Bool) -> String? {
        guard let swatch = color.usingColorSpace(.sRGB) else { return nil }
        let text = format(swatch, preferences: .standard)
        let board = NSPasteboard.general
        board.clearContents()
        board.declareYQUtilitiesSource()
        board.setString(text, forType: .string)
        if confirm { QuickToolHUD.show(icon: "eyedropper", message: text, swatch: swatch) }
        return text
    }
}
