// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import CoreGraphics
import Vision

/// Screen captures often contain stripes. Only look for the supported
/// two-dimensional formats before the more expensive text pass.
enum BarcodeDetector {
    static let symbologies: [VNBarcodeSymbology] = [.qr, .microQR, .aztec, .dataMatrix, .pdf417]

    static func decode(_ image: CGImage) -> [QuickToolsSupport.DecodedBarcode] {
        let scan = VNDetectBarcodesRequest()
        scan.symbologies = symbologies
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([scan])
        return scan.results?.compactMap(QuickToolsSupport.DecodedBarcode.init(observation:)) ?? []
    }

    struct Reading: Equatable {
        let payload: String
        let url: URL?
    }

    static func read(_ image: CGImage) -> Reading? {
        Reading(codes: decode(image))
    }
}

private extension QuickToolsSupport.DecodedBarcode {
    init?(observation: VNBarcodeObservation) {
        guard let text = observation.payloadStringValue, !text.isEmpty else { return nil }
        let bounds = observation.boundingBox
        self.init(payload: text, x: Double(bounds.minX), y: Double(bounds.midY))
    }
}

private extension BarcodeDetector.Reading {
    init?(codes: [QuickToolsSupport.DecodedBarcode]) {
        guard let first = codes.first else { return nil }
        // A single web address needs no sorting. Keep the exact scanned
        // spelling for copying, even when the link itself is trimmed.
        if codes.count == 1, let link = QuickToolsSupport.openableURL(from: first.payload) {
            self.init(payload: first.payload, url: link)
            return
        }

        // Joining can discard blank lines. Never infer a single symbol
        // from the resulting text.
        let text = QuickToolsSupport.joinedBarcodePayloads(codes)
        guard !text.isEmpty else { return nil }
        self.init(payload: text, url: nil)
    }
}
