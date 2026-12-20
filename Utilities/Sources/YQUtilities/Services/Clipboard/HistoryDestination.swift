// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

extension ClipboardHistoryWrite {
    private enum Format {
        case string(String)
        case binary(Data, NSPasteboard.PasteboardType)
        case items([NSPasteboardWriting])

        func publish(on target: any ClipboardHistoryPasteboard) -> Bool {
            switch self {
            case .items(let entries): return target.writeObjects(entries)
            case .string(let value): return target.setString(value, forType: .string)
            case .binary(let bytes, let type): return target.setData(bytes, forType: type)
            }
        }
    }

    // A manual copy has one required format and may offer a second
    // representation for apps that cannot consume the preferred one.
    private var formats: (required: Format, supplementary: Format?) {
        switch self {
        case .files(let urls): return (.items(urls), nil)
        case .text(let value): return (.string(value), nil)
        case .rich(let attributed, let fallback): return (.items([attributed]), .string(fallback))
        case .image(let pixels, let alternate):
            return (.binary(pixels, .png), alternate.map { .binary($0, .tiff) })
        }
    }

    func write(
        to target: any ClipboardHistoryPasteboard, isExpired: () -> Bool
    ) -> ClipboardHistoryWriteResult? {
        let plan = formats
        guard !isExpired() else { return nil }
        _ = target.clearContents()
        let published = !isExpired() && plan.required.publish(on: target)
        if published, let extra = plan.supplementary, !isExpired() {
            _ = extra.publish(on: target)
        }
        let revision = target.changeCount
        return .init(succeeded: published && !isExpired(), changeCount: revision)
    }

    // Automatic paste needs a single publication. Build the entire payload
    // before changing ownership so an unsupported request leaves the board alone.
    private var pastePayload: Format? {
        switch self {
        case .rich: return nil
        case .files(let urls): return .items(urls)
        case .text(let value): return .items([value as NSString])
        case .image(let pixels, let alternate):
            let item = NSPasteboardItem()
            guard item.setData(pixels, forType: .png) else { return nil }
            if let alternate { item.setData(alternate, forType: .tiff) }
            return .items([item])
        }
    }

    func writeForPaste(
        to target: any ClipboardHistoryPasteboard, expected: Int,
        isCurrent: () -> Bool, isCancelled: () -> Bool
    ) -> ClipboardHistoryWriteResult? {
        guard let entry = pastePayload, isCurrent(), !isCancelled(),
              target.changeCount == expected else { return nil }

        let revision = target.clearContents()
        let allowed = !isCancelled()
        guard target.changeCount == revision else { return nil }
        let sent = allowed && entry.publish(on: target)
        let mayPaste = sent && !isCancelled()
        guard target.changeCount == revision else { return nil }
        return .init(succeeded: mayPaste, changeCount: revision)
    }
}
