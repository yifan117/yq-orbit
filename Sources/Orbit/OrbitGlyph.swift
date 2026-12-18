import SwiftUI

/// The two pieces of the Orbit mark, in the 100-unit grid of the vector master.
struct OrbitGlyph: View {
  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 100, y: size.height / 100)
      context.fill(Self.framePath, with: .color(.white))
      context.fill(Self.notch, with: .linearGradient(
        Gradient(colors: [Color(red: 1, green: 0.79, blue: 0.55),
                          Color(red: 1, green: 0.51, blue: 0.16)]),
        startPoint: CGPoint(x: 50, y: 4), endPoint: CGPoint(x: 50, y: 26)))
    }
    .aspectRatio(1, contentMode: .fit)
    .accessibilityHidden(true)
  }

  private static let framePath = Path { p in
    p.move(to: CGPoint(x: 23, y: 5))
    p.addLine(to: CGPoint(x: 23, y: 20))
    p.addQuadCurve(to: CGPoint(x: 18, y: 31), control: CGPoint(x: 18, y: 22))
    p.addLine(to: CGPoint(x: 18, y: 68))
    p.addQuadCurve(to: CGPoint(x: 32, y: 82), control: CGPoint(x: 18, y: 82))
    p.addLine(to: CGPoint(x: 68, y: 82))
    p.addQuadCurve(to: CGPoint(x: 82, y: 68), control: CGPoint(x: 82, y: 82))
    p.addLine(to: CGPoint(x: 82, y: 31))
    p.addQuadCurve(to: CGPoint(x: 77, y: 20), control: CGPoint(x: 82, y: 22))
    p.addLine(to: CGPoint(x: 77, y: 5))
    p.addQuadCurve(to: CGPoint(x: 96, y: 31), control: CGPoint(x: 96, y: 8))
    p.addLine(to: CGPoint(x: 96, y: 68))
    p.addQuadCurve(to: CGPoint(x: 68, y: 96), control: CGPoint(x: 96, y: 96))
    p.addLine(to: CGPoint(x: 32, y: 96))
    p.addQuadCurve(to: CGPoint(x: 4, y: 68), control: CGPoint(x: 4, y: 96))
    p.addLine(to: CGPoint(x: 4, y: 31))
    p.addQuadCurve(to: CGPoint(x: 23, y: 5), control: CGPoint(x: 4, y: 8))
    p.closeSubpath()
  }

  private static let notch = Path { p in
    p.move(to: CGPoint(x: 30, y: 4))
    p.addLine(to: CGPoint(x: 70, y: 4))
    p.addLine(to: CGPoint(x: 70, y: 16))
    p.addQuadCurve(to: CGPoint(x: 60, y: 26), control: CGPoint(x: 70, y: 26))
    p.addLine(to: CGPoint(x: 40, y: 26))
    p.addQuadCurve(to: CGPoint(x: 30, y: 16), control: CGPoint(x: 30, y: 26))
    p.closeSubpath()
  }
}
