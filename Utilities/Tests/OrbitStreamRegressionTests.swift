// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Check partial resize profiles and mixed GIF track descriptions.

import CoreMedia
import Foundation

enum OrbitStreamRegressionTests {
    static func run(_ suite: TestSuite) {
        func profile(_ json: String) throws -> MediaImageResizeMode {
            try JSONDecoder().decode(MediaImageResizeMode.self, from: Data(json.utf8))
        }
        do {
            let legacy = try profile(#"{"kind":"exact","width":1,"height":null,"exactMode":"fit"}"#)
            suite.expect(legacy == MediaImageResizeMode(kind: .exact, width: 1, exactMode: .fit),
                         "missing dimensions keep defaults without losing a one-pixel width or fit mode")
            let unknown = try profile(#"{"kind":"future","exactMode":"new","maxDimension":0,"width":20001,"height":-1}"#)
            suite.expect(unknown == MediaImageResizeMode(width: 20_000),
                         "unknown modes fall back and oversized dimensions clamp independently")
            let invalid = try? profile(#"{"width":"320"}"#)
            suite.expect(invalid == nil, "a malformed dimension still throws")
        } catch {
            suite.expect(false, "valid legacy resize profile failed to decode: \(error)")
        }

        func format(_ codec: CMVideoCodecType, _ tags: [CFString: Any]) -> CMFormatDescription? {
            var result: CMFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: codec, width: 64, height: 48,
                                           extensions: tags as CFDictionary, formatDescriptionOut: &result)
            return result
        }
        let transfer = kCMFormatDescriptionExtension_TransferFunction
        guard let opaque = format(kCMVideoCodecType_H264, [kCMFormatDescriptionExtension_ContainsAlphaChannel: false]),
              let srgb = format(kCMVideoCodecType_HEVC, [transfer: kCMFormatDescriptionTransferFunction_sRGB]),
              let alpha = format(kCMVideoCodecType_HEVC, [
                transfer: kCMFormatDescriptionTransferFunction_sRGB,
                kCMFormatDescriptionExtension_AlphaChannelMode: kCMFormatDescriptionAlphaChannelMode_StraightAlpha]),
              let wide = format(kCMVideoCodecType_H264, [kCMFormatDescriptionExtension_PixelAspectRatio: [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: 2,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: 1]]),
              let unknown = format(kCMVideoCodecType_HEVC, [:]) else {
            suite.expect(false, "could not create synthetic format descriptions")
            return
        }
        suite.expect(RecorderExporter.supportsFastGIF([opaque, srgb]), "all compatible streams qualify together")
        suite.expect(!RecorderExporter.supportsFastGIF([opaque, alpha]), "alpha mode alone blocks NV12")
        suite.expect(!RecorderExporter.supportsFastGIF([wide, srgb]), "non-square pixels require the generator")
        suite.expect(!RecorderExporter.supportsFastGIF([unknown]), "untagged HEVC stays on the colour-aware path")
        suite.expect(!RecorderExporter.supportsFastGIF([]), "missing descriptions never qualify")
    }
}
