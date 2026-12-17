import Observation
import SwiftUI

// Views in the notch and detached windows observe the same colour, including button styles.
@Observable final class OrbitHighlight {
  static let shared = OrbitHighlight()
  static let presets = ["Peach", "Lilac", "Mint", "Blue", "System"]
  private(set) var choice = "Peach"
  private(set) var custom = 0xFFB57D

  static func colour(_ name: String, custom: Int) -> Color {
    switch name {
    case "Lilac": return Color(red: 0.79, green: 0.70, blue: 1)
    case "Mint": return Color(red: 0.48, green: 0.92, blue: 0.76)
    case "Blue": return Color(red: 0.51, green: 0.78, blue: 1)
    case "System": return Color(nsColor: .controlAccentColor)
    case "Custom":
      return Color(red: Double(custom >> 16 & 255) / 255, green: Double(custom >> 8 & 255) / 255,
        blue: Double(custom & 255) / 255)
    default: return brandPeach
    }
  }

  var colour: Color {
    let value = Self.colour(choice, custom: custom)
    guard choice == "Custom" || choice == "System",
      let rgb = NSColor(value).usingColorSpace(.sRGB) else { return value }
    // Keep the highlighted captions legible over both black and the tinted selection.
    let brightness = rgb.redComponent * 0.213 + rgb.greenComponent * 0.715 + rgb.blueComponent * 0.072
    let amount = max(0, (0.64 - brightness) / max(0.01, 1 - brightness))
    return Color(nsColor: rgb.blended(withFraction: amount, of: .white) ?? rgb)
  }

  func restore(_ prefs: UserDefaults) {
    let saved = prefs.string(forKey: "highlight") ?? ""
    choice = (Self.presets + ["Custom"]).contains(saved) ? saved : "Peach"
    custom = prefs.object(forKey: "highlightRGB") as? Int ?? 0xFFB57D
    if !(0...0xFFFFFF).contains(custom) { custom = 0xFFB57D }
  }
  func choose(_ name: String, in prefs: UserDefaults?) {
    guard (Self.presets + ["Custom"]).contains(name) else { return }
    choice = name
    prefs?.set(name, forKey: "highlight")
  }
  func chooseCustom(_ colour: Color, in prefs: UserDefaults?) {
    guard let rgb = NSColor(colour).usingColorSpace(.sRGB) else { return }
    func byte(_ v: CGFloat) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
    custom = byte(rgb.redComponent) << 16 | byte(rgb.greenComponent) << 8 | byte(rgb.blueComponent)
    prefs?.set(custom, forKey: "highlightRGB")
    choose("Custom", in: prefs)
  }
}

var peach: Color { OrbitHighlight.shared.colour }

struct HighlightPicker: View {
  @ObservedObject var state: OrbitState
  private let highlight = OrbitHighlight.shared
  var body: some View {
    HStack(spacing: 10) {
      Text("Highlight").fontWeight(.medium)
      Spacer()
      ForEach(OrbitHighlight.presets, id: \.self) { name in
        Button { highlight.choose(name, in: state.preferences) } label: {
          Circle().fill(OrbitHighlight.colour(name, custom: 0)).frame(width: 21, height: 21)
            .overlay {
              if name == highlight.choice {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
              }
            }.frame(width: 25, height: 28).contentShape(Rectangle())
        }.accessibilityLabel(name).help(name)
          .accessibilityAddTraits(name == highlight.choice ? .isSelected : [])
      }
      ColorPicker("Custom", selection: Binding(
        get: { OrbitHighlight.colour("Custom", custom: highlight.custom) },
        set: { highlight.chooseCustom($0, in: state.preferences) }), supportsOpacity: false)
        .labelsHidden().accessibilityLabel("Custom highlight")
      Text(highlight.choice).foregroundStyle(peach).frame(width: 56, alignment: .trailing)
    }
  }
}

extension Tool {
  var displayTitle: String { self == .appearance ? "Settings" : rawValue }
  static let starterTools: [Tool] = [.apps, .clipboard, .notes, .capture, .color, .files, .sound, .stats]
  static var library: [Tool] { allCases.filter { $0 != .appearance && $0 != .suggestions } }
  static func restoredTools(_ values: [String]?) -> [Tool] {
    guard let values else { return starterTools }
    var seen = Set<Tool>()
    return values.compactMap(Tool.init(rawValue:)).filter { library.contains($0) && seen.insert($0).inserted }
  }
}

extension OrbitState {
  func toggleTool(_ tool: Tool) {
    guard Tool.library.contains(tool) else { return }
    if myTools.contains(tool) { myTools.removeAll { $0 == tool } }
    else { myTools.append(tool) }
  }
  func replacePin(_ id: String, with action: QuickAction) {
    guard let index = quickActionIDs.firstIndex(of: id), !quickActionIDs.contains(action.id),
      QuickAction.catalog.contains(action) else { return }
    quickActionIDs[index] = action.id
  }
}

struct PinControl: View {
  @ObservedObject var state: OrbitState
  let action: QuickAction
  var compact = false
  private var pinned: Bool { state.quickActionIDs.contains(action.id) }
  private var full: Bool { state.quickActionIDs.count >= QuickAction.maximum }
  var body: some View {
    Group {
      if !pinned && full {
        Menu {
          Text("Choose a tab to replace")
          ForEach(state.pinnedActions) { slot in
            Button("Replace " + slot.title) { state.replacePin(slot.id, with: action) }
          }
        } label: {
          if compact { Image(systemName: "pin").frame(width: 24, height: 28) }
          else { Text("Pin…") }
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      } else {
        Button {
          if pinned { state.quickActionIDs.removeAll { $0 == action.id } }
          else { state.pin(action) }
        } label: {
          if compact { Image(systemName: pinned ? "pin.fill" : "pin").frame(width: 24, height: 28) }
          else { Text(pinned ? "Unpin" : "Pin") }
        }
      }
    }.help((pinned ? "Unpin " : "Pin as a tab · ") + action.title)
      .accessibilityLabel((pinned ? "Unpin " : "Pin as a tab · ") + action.title)
  }
}
