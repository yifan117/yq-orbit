// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Combine
import Foundation
import UniformTypeIdentifiers

enum FinderPasteImageSupport {
    enum Content: Equatable {
        case normalPaste
        case image(String, Data?)
    }

    static func preferredImageType(in typeIdentifiers: [String]) -> String? {
        var firstImage: String?
        for name in typeIdentifiers {
            switch name {
            case UTType.fileURL.identifier: return nil
            case UTType.png.identifier: firstImage = name
            default:
                if firstImage == nil, UTType(name)?.conforms(to: .image) == true {
                    firstImage = name
                }
            }
        }
        return firstImage
    }

    static func read(
        expectedChangeCount: Int, changeCount: () -> Int,
        types: () -> [String], data: (String) -> Data?
    ) -> Content? {
        // A provider can publish another item while supplying either value.
        func snapshot<T>(_ readValue: () -> T) -> T? {
            let value = readValue()
            return changeCount() == expectedChangeCount ? value : nil
        }
        guard changeCount() == expectedChangeCount, let offered = snapshot(types) else { return nil }
        guard let format = preferredImageType(in: offered) else { return .normalPaste }
        return snapshot { Content.image(format, data(format)) }
    }

    static func fileName(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let fields: [Calendar.Component] = [.year, .month, .day, .hour, .minute, .second]
        let values = fields.map { calendar.component($0, from: date) }
        return String(format: "Pasted_Image_%04d%02d%02d_%02d%02d%02d.png", arguments: values)
    }

    final class PasteDelivery {
        private let generation: Int
        private let request: ClipboardHistoryPasteRequest
        private let started = ContinuousClock.now
        private var layoutSubscription: AnyCancellable?

        init(changeCount: Int, context: ClipboardHistoryPasteRequest? = nil) {
            request = context ?? .init()
            generation = changeCount
        }

        var isPending: Bool {
            started.duration(to: .now) < .seconds(1) && request.isValid
        }

        func accepts(changeCount: Int) -> Bool {
            generation == changeCount && isPending
        }

        func watchLayout(in center: NotificationCenter = .default) {
            guard layoutSubscription == nil else { return }
            layoutSubscription = center.publisher(for: GlobalShortcut.keyboardLayoutDidChange)
                .prefix(1)
                .sink { [weak request] _ in request?.cancel() }
        }
    }
}
