// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import SwiftUI

struct DiscoverBanner: View {
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Free alternatives to the\nMac apps you love.")
                    .font(.system(size: 30, weight: .heavy)).tracking(-0.8)
                    .minimumScaleFactor(0.78).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text("Open-source tools for your Mac.\nFree to use, inspect and modify.")
                    .foregroundStyle(.white.opacity(0.9))
            }.foregroundStyle(.white).padding(.leading, 22).layoutPriority(1)
            Spacer(minLength: 0)
            artwork.frame(maxWidth: 370).accessibilityHidden(true)
        }
        .frame(height: 160)
        .background(LinearGradient(colors: [Color(red: 0.20, green: 0.15, blue: 0.18),
                                            Color(red: 0.32, green: 0.19, blue: 0.18),
                                            Color(red: 0.63, green: 0.32, blue: 0.23)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.14)))
    }

    private var artwork: some View {
        Canvas { context, size in
            let width = size.width
            let radius = min(width * 0.18, 58)
            for i in 1...39 {
                let x = width * CGFloat(i * 73 % 101) / 101
                let y = size.height * CGFloat(i * i * 19 % 103) / 103
                let diameter: CGFloat = i.isMultiple(of: 5) ? 2.1 : 1.1
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter)),
                             with: .color(.white.opacity(0.55)))
            }
            context.translateBy(x: width * 0.5, y: size.height / 2)
            context.rotate(by: .degrees(-23))
            let light = Color(red: 1, green: 0.91, blue: 0.74)
            let band = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.orange, light, .white, .orange]),
                startPoint: CGPoint(x: -radius * 2.4, y: 0), endPoint: CGPoint(x: radius * 2.4, y: 0))
            for scale in [2.38, 2.92, 3.48] {
                let ring = CGRect(x: -scale * radius, y: -0.50 * radius,
                                  width: 2 * scale * radius, height: radius)
                let path = Path(ellipseIn: ring.insetBy(dx: 0, dy: -(scale - 2.38) * radius * 0.44))
                context.stroke(path, with: scale == 2.38 ? band : .color(light.opacity(0.26)),
                               lineWidth: scale == 2.38 ? 3 : 1)
            }
            func planet(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ colors: [Color]) {
                let disk = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                context.fill(disk, with: .radialGradient(Gradient(colors: colors),
                    center: CGPoint(x: x - 0.42 * r, y: y - 0.72 * r), startRadius: 0, endRadius: r * 1.97))
            }
            let sunset = [light, Color(red: 1, green: 0.56, blue: 0.29),
                          Color(red: 0.91, green: 0.27, blue: 0.09), Color(red: 0.25, green: 0.08, blue: 0.19)]
            planet(0, 0, radius, sunset)
            planet(-2.53 * radius, -0.32 * radius, 0.20 * radius, [.white, light, .brown])
            planet(2.62 * radius, 0.32 * radius, 0.12 * radius, sunset)
            var front = Path()
            front.addRelativeArc(center: .zero, radius: radius, startAngle: .zero, delta: .degrees(180),
                                 transform: CGAffineTransform(scaleX: 2.38, y: 0.5))
            context.stroke(front, with: band, lineWidth: 3)
            for sign: CGFloat in [-1, 1] {
                let star = context.resolve(Text("✦").font(.system(size: 18)).foregroundStyle(light))
                context.draw(star, at: CGPoint(x: sign * radius * 1.15, y: sign * radius * 1.21))
            }
        }
    }
}
