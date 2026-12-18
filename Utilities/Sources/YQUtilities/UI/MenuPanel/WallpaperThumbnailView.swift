// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

struct WallpaperThumbnailView: View {
    let image: NSImage?
    var height: CGFloat = 54

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(UtilityStyle.peach.opacity(0.11))
            .frame(maxWidth: .infinity)
            .frame(height: height)
            // The cell owns its size; an aspect-fill image must not widen it.
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
