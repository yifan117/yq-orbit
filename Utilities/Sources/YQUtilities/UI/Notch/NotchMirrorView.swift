// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: dispatch passive activities through the shared island surface.

import SwiftUI

/// What the island shows closed, drawn for another display. It takes no
/// clicks itself: a click on its window brings the island there, open.
struct NotchMirrorView: View {
    @ObservedObject var service: NotchService
    @ObservedObject var mirror: NotchMirrorModel

    var body: some View {
        content
            .frame(width: mirror.size.width, height: mirror.size.height, alignment: .top)
            .foregroundStyle(.white)
            .tint(UtilityStyle.peach)
            .fontDesign(.rounded)
            .allowsHitTesting(false)
            // A fully clear copy still needs a window-server hit surface for
            // its native tracking area and activation button, like the live island.
            .background(NotchShape.island(height: mirror.size.height, geometry: mirror.geometry)
                .fill(Color.black.opacity(0.01)))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
            .environment(\.notchPresentation, true)
            .tint(.white)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        let geometry = mirror.geometry
        let size = mirror.size
        if let activity = mirror.activity {
            NotchActivitySurface(service: service, activity: activity, size: size, floating: geometry.floats,
                                 geometry: geometry.floats ? geometry : mirror.strip, interactive: false)
                .modifier(NotchMascotActivityVisit(
                    service: service,
                    track: service.mascotOn
                        ? NotchMascotSupport.track(overActivity: geometry.floats ? geometry : mirror.strip, size: size,
                                                   side: service.mascotSide)
                        : nil))
        } else if geometry.floats {
            NotchCapsuleRestingView(service: service, size: size, displayGeometry: geometry)
        } else {
            NotchRestingStrip(service: service, displayGeometry: geometry)
        }
    }
}
