// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Unified generation-checked completion and ordered Vision attempts.

import AppKit
import Vision

/// Screen OCR: the user picks an area on the app's own capture surface, the
/// text in it is recognized offline with Vision and lands on the clipboard.
/// Needs Screen Recording, requested contextually on first use.
///
/// The picking and the capture both happen here rather than through the
/// system's capture command. A separate command is judged by macOS on its own
/// standing, which on recent versions can be refused even while this app is
/// allowed, and a refused command writes no file and says nothing: the tool
/// looked dead with no crosshair, no message and nothing to fix (issue #364).
final class ScreenTextService: ObservableObject {
    static let shared = ScreenTextService()

    private var recognitionGeneration = 0

    private init() {}

    func syncWithPreferences() {
        guard AppFeature.screenOCR.isAvailable else {
            cancelSession()
            return
        }
    }

    func suspend() {
        cancelSession()
    }

    private func cancelSession() {
        recognitionGeneration += 1
    }

    func capture() {
        ScreenCaptureService.shared.capture(initial: .text)
    }

    /// The QR shortcut. It uses the same selection surface as screen text,
    /// then reads codes only, so a region of text is never sent through OCR.
    func captureQR() {
        ScreenCaptureService.shared.capture(initial: .qr)
    }

    /// Text capture opened any way other than the Copy text shortcut.
    /// Read QR codes is the combined mode, and only this path consults it.
    func receiveUnifiedCapture(_ capture: ScreenshotSelectionController.Capture) {
        recognize(capture.image,
                  detectQRCodes: UserDefaults.standard.bool(
                    forKey: DefaultsKey.screenOCRDetectQRCodes))
    }

    /// The Copy text shortcut. OCR only, so a code beside the paragraph
    /// cannot replace the text even when Read QR codes is on.
    func receiveDedicatedTextCapture(_ capture: ScreenshotSelectionController.Capture) {
        recognize(capture.image, detectQRCodes: false)
    }

    func receiveQRCapture(_ capture: ScreenshotSelectionController.Capture) {
        recognizeQR(capture.image)
    }

    /// Copies text from an image that has already been captured. Screenshot
    /// previews expose QR results separately, so this path deliberately runs
    /// text recognition even when the image also contains a code.
    func copyText(from image: CGImage) {
        recognize(image, detectQRCodes: false)
    }

    /// What a captured region turned out to hold.
    enum Outcome: Equatable {
        case qr(BarcodeDetector.Reading)
        case text(String)
        case empty

        /// Both kinds of recognition must still own the request and the
        /// clipboard when the main queue delivers their result.
        func deliver(to service: ScreenTextService?, generation: Int, changeCount: Int, qrOnly: Bool) {
            guard service?.recognitionGeneration == generation, AppFeature.screenOCR.isAvailable,
                  NSPasteboard.general.changeCount == changeCount else { return }
            switch self {
            case .qr(let code) where qrOnly:
                ScreenTextService.copyAndConfirm(code.payload, openURL: code.url)
            case .qr(let code):
                QRResultController.shared.show(reading: code)
            case .text(let value):
                ScreenTextService.copyRecognizedText(value)
            case .empty:
                let strings = L10n.shared.s
                QuickToolHUD.show(icon: qrOnly ? "qrcode" : "text.viewfinder",
                                  message: qrOnly ? strings.qrScanNone : strings.ocrNoText)
            }
        }
    }

    /// A QR-only pass. A code is copied and shown at the top of the screen.
    /// A single web address can also be opened from that card.
    private func recognizeQR(_ image: CGImage) {
        guard AppFeature.screenOCR.isAvailable else { return }
        cancelSession()
        let generation = recognitionGeneration
        let count = NSPasteboard.general.changeCount
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bounded = Self.recognitionImage(image)
            let result = BarcodeDetector.read(bounded).map(Outcome.qr) ?? .empty
            DispatchQueue.main.async { [weak self] in
                result.deliver(to: self, generation: generation, changeCount: count, qrOnly: true)
            }
        }
    }

    private func recognize(_ image: CGImage, detectQRCodes: Bool) {
        guard AppFeature.screenOCR.isAvailable else { return }
        recognitionGeneration += 1
        let generation = recognitionGeneration
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        let removeLineBreaks = UserDefaults.standard.bool(forKey: DefaultsKey.screenOCRRemoveLineBreaks)
        let fallbackLanguages = MediaSupport.recognitionLanguages(for: L10n.shared.language.rawValue)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = ScreenTextService.outcome(for: ScreenTextService.recognitionImage(image),
                                                    detectQRCodes: detectQRCodes,
                                                    removeLineBreaks: removeLineBreaks,
                                                    fallbackLanguages: fallbackLanguages)
            DispatchQueue.main.async { [weak self] in
                outcome.deliver(to: self, generation: generation, changeCount: pasteboardChangeCount, qrOnly: false)
            }
        }
    }

    /// A capture can run to tens of megapixels, like a long scrolling
    /// capture in a screenshot preview or a large area on an 8K display.
    /// Past the bound the clipboard history's Copy text uses, either is
    /// scaled down here, off the main thread, before Vision reads it.
    private static func recognitionImage(_ image: CGImage) -> CGImage {
        guard let size = ClipboardImageRecognition.scaledSize(width: image.width, height: image.height) else {
            return image
        }
        return QuickToolsSupport.scaledSRGB(image, width: size.width, height: size.height) ?? image
    }

    /// Decides what a captured region holds. A QR code wins over the text:
    /// it is the thing the user pointed at, and the scan is a fast pass that
    /// falls through to text recognition when no code is found. Pure enough
    /// to exercise directly on a known image.
    static func outcome(for image: CGImage,
                        detectQRCodes: Bool,
                        removeLineBreaks: Bool,
                        fallbackLanguages: [String] = ["en-US"]) -> Outcome {
        if detectQRCodes, let reading = BarcodeDetector.read(image) {
            return .qr(reading)
        }

        // Even a whitespace-only candidate ends the search. Try the fast
        // model only if the accurate pass produced zero candidates.
        let attempts: [(level: VNRequestTextRecognitionLevel, automatic: Bool)] = [(.accurate, true), (.fast, false)]
        for attempt in attempts {
            let lines = recognizedLines(in: image, level: attempt.level,
                                        automaticallyDetectLanguage: attempt.automatic,
                                        preferredLanguages: fallbackLanguages)
            guard !lines.isEmpty else { continue }
            let result = QuickToolsSupport.joinedRecognizedText(lines, removingLineBreaks: removeLineBreaks)
            return result.isEmpty ? .empty : .text(result)
        }
        return .empty
    }

    private static func recognizedLines(
        in image: CGImage,
        level: VNRequestTextRecognitionLevel,
        automaticallyDetectLanguage: Bool,
        preferredLanguages: [String] = []
    ) -> [QuickToolsSupport.RecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = automaticallyDetectLanguage
        if !preferredLanguages.isEmpty {
            let supported = Set((try? request.supportedRecognitionLanguages()) ?? [])
            let languages = preferredLanguages.filter(supported.contains)
            if !languages.isEmpty { request.recognitionLanguages = languages }
        }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch { return [] }
        var lines = [QuickToolsSupport.RecognizedLine]()
        for match in request.results ?? [] {
            guard let best = match.topCandidates(1).first else { continue }
            let box = match.boundingBox
            lines.append(.init(text: best.string, x: box.minX, y: box.midY))
        }
        return lines
    }

    /// Only OCR text follows this preference. A QR code can have no URL
    /// and still needs its own confirmation.
    static func copyRecognizedText(_ text: String) {
        let showConfirmation = UserDefaults.standard.bool(forKey: DefaultsKey.screenOCRShowCopyConfirmation)
        copyAndConfirm(text, showConfirmation: showConfirmation)
    }

    /// Shows the copied value only after the pasteboard accepts it. A QR
    /// result panel uses the return value to stay open when copying fails.
    @discardableResult
    static func copyAndConfirm(_ value: String, openURL: URL? = nil, showConfirmation: Bool = true) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareYQUtilitiesSource()
        guard pasteboard.setString(value, forType: .string) else { return false }
        if showConfirmation {
            QuickToolHUD.showCopied(title: L10n.shared.s.copiedToClipboard,
                                    detail: value,
                                    openURL: openURL)
        }
        return true
    }
}
