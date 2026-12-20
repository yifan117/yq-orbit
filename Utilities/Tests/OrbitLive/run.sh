#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-live.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
source_dir=Sources/YQUtilities/Services/Notch
{
    cat <<'SWIFT'
import Accelerate
import CoreAudio
import Foundation

enum RadialNowPlayingSupport { static let maximumAdapterReplyBytes = 24 }
enum NotchAudioLevelSupport {
    static func bandRanges(sampleRate: Double, size: Int) -> [Range<Int>] { [] }
}
enum MixerRender {
    static func frames(bytes: UInt32, channels: UInt32) -> Int { Int(bytes / 4 / channels) }
}
SWIFT
    sed -n '/^private final class NotchMusicPipeReader {/,/^}/p' "$source_dir/NotchMusicService.swift"
    sed -n '/^private final class NotchAudioRing {/,/^}/p; /^private final class NotchAudioAnalyzer {/,/^}/p' "$source_dir/NotchAudioLevelService.swift"
    cat <<'SWIFT'

func testFrames() {
    let message = Data("🎵\n\nabc\ndef\n".utf8)
    for split in 0...message.count {
        var rows = [Data]()
        let reader = NotchMusicPipeReader { rows.append($0) }
        reader.append(message.prefix(split))
        reader.append(message.dropFirst(split))
        reader.append(Data("first".utf8))
        reader.append(Data(repeating: 65, count: 20))
        reader.append(Data("next\n".utf8))
        precondition(rows == ["🎵", "", "abc", "def", "next"].map { Data($0.utf8) })
    }
}

func testSignal() {
    for capacity in 1...12 {
        let ring = NotchAudioRing(capacity: capacity)
        var history = [Float]()
        for size in [1, 2, 5, 29, 3, 7] {
            var input = [Float]()
            for _ in 0..<size {
                let sample = Float(history.count)
                history.append(sample)
                input += [sample - 1, sample + 1]
            }
            input.withUnsafeMutableBytes { bytes in
                ring.write(AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            }
            for count in 0...(capacity + 1) {
                var output = [Float](repeating: -1, count: count)
                let valid = count > 0 && count <= min(history.count, capacity)
                precondition(ring.latest(into: &output) == valid)
                if valid { precondition(output.elementsEqual(history.suffix(count))) }
            }
        }
    }
    let analyzer = NotchAudioAnalyzer(sampleRate: 48000)!
    let tone = (0..<analyzer.size).map { Float(sin(2 * Double.pi * 21 * Double($0) / Double(analyzer.size))) }
    let spectrum = analyzer.magnitudes(of: tone)
    precondition(spectrum.count == analyzer.size / 2 && spectrum[21] > 0)
    precondition(spectrum.firstIndex(of: spectrum.max()!) == 21)
    precondition(analyzer.magnitudes(of: []) == spectrum)
    print("Spectrum peak", spectrum[21])
}
testFrames()
testSignal()
print("Orbit live fixtures passed")
SWIFT
} > "$scratch/main.swift"
swiftc -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" "$scratch/main.swift" -o "$scratch/fixtures"
"$scratch/fixtures"
