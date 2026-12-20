// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: update both scroll edges from one geometry snapshot.

import SwiftUI

/// A scrolling page fades where more of it lies beyond an edge, so a card is
/// never sliced by a hard line. At rest at the start there is nothing to fade,
/// and the last row at the end stays clear. Earlier systems keep the hard edge.
struct NotchScrollEdgeFade: ViewModifier {
    var axis: Axis = .vertical
    var length: CGFloat = 16
    @State private var edges = Edges(start: false, end: false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .onScrollGeometryChange(for: Edges.self) { geometry in
                    let origin = geometry.contentOffset
                    let viewport = geometry.containerSize
                    let content = geometry.contentSize
                    func clipped(_ start: CGFloat, _ extent: CGFloat, _ length: CGFloat) -> Edges {
                        Edges(start: start > 1, end: start + extent < length - 1)
                    }
                    return axis == .vertical
                        ? clipped(origin.y, viewport.height, content.height)
                        : clipped(origin.x, viewport.width, content.width)
                } action: { _, current in edges = current }
                .mask { fadeMask }
        } else {
            content
        }
    }

    private struct Edges: Equatable { var start: Bool; var end: Bool }

    private var fadeMask: some View {
        let vertical = axis == .vertical
        return Rectangle().fill(.black)
            .overlay(alignment: vertical ? .top : .leading) {
                fade(toStart: true).opacity(edges.start ? 1 : 0)
            }
            .overlay(alignment: vertical ? .bottom : .trailing) {
                fade(toStart: false).opacity(edges.end ? 1 : 0)
            }
            .compositingGroup()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: edges)
    }

    /// Erases the mask toward the edge it sits on.
    private func fade(toStart: Bool) -> some View {
        let vertical = axis == .vertical
        let from: UnitPoint = vertical ? (toStart ? .top : .bottom) : (toStart ? .leading : .trailing)
        let to: UnitPoint = vertical ? (toStart ? .bottom : .top) : (toStart ? .trailing : .leading)
        return LinearGradient(colors: [.black, .black.opacity(0.32), .clear], startPoint: from, endPoint: to)
            .frame(width: vertical ? nil : length, height: vertical ? length : nil)
            .blendMode(.destinationOut)
    }
}

extension View {
    func notchScrollEdgeFade(_ axis: Axis = .vertical, length: CGFloat = 16) -> some View {
        modifier(NotchScrollEdgeFade(axis: axis, length: length))
    }
}
