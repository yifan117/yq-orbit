import SwiftUI
import UniformTypeIdentifiers

let peach = Color(red: 1, green: 0.71, blue: 0.49)
let panelBlack = Color(white: 0.022)
let secondaryInk = Color(white: 0.70)

private struct HoverHighlight: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var enabled
  @State private var inside = false

  func body(content: Content) -> some View {
    content
      .background(
        .white.opacity(inside && enabled ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9)
      )
      .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: inside)
      .onHover { inside = $0 }
  }
}

extension View {
  func orbitHover() -> some View { modifier(HoverHighlight()) }
}

struct Chip: ButtonStyle {
  var selected = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 12, weight: .medium))
      .frame(maxWidth: .infinity, minHeight: 30)
      .foregroundStyle(selected ? peach : .white.opacity(0.86))
      .background(
        selected ? peach.opacity(0.18) : Color.white.opacity(configuration.isPressed ? 0.23 : 0.09),
        in: RoundedRectangle(cornerRadius: 9)
      )
      .contentShape(Rectangle()).orbitHover()
  }
}

// Concave shoulders follow the top edge of the display. The middle of the
// header stays empty because the physical camera covers those pixels.
private struct CameraCap: Shape {
  let expanded: Bool

  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    let r: CGFloat = expanded ? 0 : 11
    return Path { p in
      p.move(to: .zero)
      p.addQuadCurve(to: CGPoint(x: 4, y: 5), control: CGPoint(x: 4, y: 0))
      p.addLine(to: CGPoint(x: 4, y: h - r))
      p.addQuadCurve(to: CGPoint(x: 4 + r, y: h), control: CGPoint(x: 4, y: h))
      p.addLine(to: CGPoint(x: w - 4 - r, y: h))
      p.addQuadCurve(to: CGPoint(x: w - 4, y: h - r), control: CGPoint(x: w - 4, y: h))
      p.addLine(to: CGPoint(x: w - 4, y: 5))
      p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - 4, y: 0))
      p.closeSubpath()
    }
  }
}

struct OrbitMenuMark: View {
  let expanded: Bool
  let available: Bool
  let waiting: Bool
  let barHeight: CGFloat
  let wing: CGFloat

  var body: some View {
    let height = min(27, barHeight - 3)
    let logo = min(22, height - 2)
    HStack(spacing: 5) {
      ZStack {
        Circle().fill(LinearGradient(colors: [Color(red: 1, green: 0.86, blue: 0.64), peach],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
          .frame(width: logo * 0.64, height: logo * 0.64)
        Ellipse().stroke(.white, lineWidth: 1.1)
          .frame(width: logo * 1.09, height: logo * 0.36).rotationEffect(.degrees(-39))
      }.frame(width: logo, height: logo)
      if expanded {
        Text("Orbit").font(.system(size: 12.5, weight: .semibold))
        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
      }
    }.foregroundStyle(.white).fixedSize()
      .frame(width: expanded ? 87 : 39, height: height)
      .background(Color(white: 0.145), in: Capsule())
      .overlay(alignment: .topTrailing) {
        if waiting {
          ProgressView().controlSize(.mini).background(.black, in: Circle())
            .accessibilityLabel("Checking for updates")
        } else if available {
          Circle().fill(peach).frame(width: 7, height: 7)
            .overlay(Circle().stroke(Color(white: 0.145), lineWidth: 1.25))
            .padding(.trailing, 4).padding(.top, height < 25 ? -1 : 1)
        }
      }
      .scaleEffect(x: min(1, (wing - 10) / (expanded ? 87 : 39)), y: 1)
      .frame(width: wing, height: barHeight)
      .contentShape(Rectangle())
  }
}

struct IslandView: View {
  @ObservedObject private var updates = OrbitUpdates.shared
  @ObservedObject var state: OrbitState
  var toggle: () -> Void
  var quit: () -> Void
  var editShortcuts: () -> Void = {}
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var revealed = false
  @Namespace private var selection

  private var preview: Bool { state.hovering && !state.expanded }
  private var hoverScale: CGFloat { preview && !reduceMotion ? 1.12 : 1 }

  private func present(_ open: Bool) {
    let id = state.presentationID
    let motion: Animation? =
      reduceMotion
      ? nil
      : (open ? .timingCurve(0.18, 0.86, 0.25, 1, duration: 0.24) : .easeInOut(duration: 0.17))
    withAnimation(motion, completionCriteria: .removed) {
      revealed = open
    } completion: {
      if !open { state.finishCollapse(id) }
    }
  }

  @ViewBuilder func page(_ tab: Tab, detached: Bool = false) -> some View {
    switch tab {
    case .awake: AwakeView(state: state)
    case .music:
      if !detached && state.controlLayout.expanded {
        ExpandedMusic(state: state, player: state.player, layout: state.controlLayout)
      } else {
        MusicView(player: state.player, state: detached ? nil : state)
      }
    case .shelf: ShelfView(state: state)
    case .focus:
      if !detached && state.controlLayout.expanded {
        ExpandedFocus(state: state, layout: state.controlLayout)
      } else {
        FocusView(state: state)
      }
    case .tools: ToolsView(state: state)
    case .audio: OrbitAudioView()
    }
  }

  private var pages: some View {
    ZStack {
      ForEach(Tab.allCases, id: \.self) { tab in
        if tab == state.tab || tab == state.departingTab {
          let selected = tab == state.tab
          page(tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(x: selected ? 0 : -state.tabSlide)
            .opacity(selected ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: selected)
            .allowsHitTesting(selected)
            .accessibilityHidden(!selected)
            .transition(
              reduceMotion || state.departingTab == nil
                ? .identity
                : .asymmetric(
                  insertion: .offset(x: state.tabSlide).combined(with: .opacity)
                    .animation(.easeOut(duration: 0.14).delay(0.05)),
                  removal: .identity))
        }
      }
    }.frame(height: state.bodyHeight - 77).clipped()
  }

  private var compactWidth: CGFloat { state.notchWidth + 2 * NotchGeometry.wing }

  private var wing: CGFloat {
    state.panelMounted
      ? NotchGeometry.menuWing(cutout: state.notchWidth, panelWidth: state.panelSize.width)
      : NotchGeometry.wing
  }

  private var menuMark: some View {
    OrbitMenuMark(expanded: state.panelMounted, available: state.updateAvailable,
                  waiting: updates.waitingForCheck, barHeight: state.barHeight, wing: wing)
  }

  private var updateStrip: some View {
    Button { updates.checkNow() } label: {
      HStack {
        Text(updates.onQuit ? "Orbit will update when you quit" : "Orbit update available")
        Spacer()
        Text(updates.waitingForCheck ? "Checking…" : "Review").fontWeight(.semibold)
      }
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(peach).padding(.horizontal, 13).frame(height: NotchGeometry.updateRow - 12)
      .background(peach.opacity(0.18), in: Capsule()).contentShape(Capsule())
    }.buttonStyle(.plain).disabled(updates.waitingForCheck)
      .accessibilityLabel("Review Orbit update " + (updates.ready ?? ""))
      .help("Review the update before installing")
  }

  private var header: some View {
    HStack(spacing: 0) {
      Group {
        if state.panelMounted {
          Menu {
            if let version = updates.ready {
              Button("Review Orbit \(version)…", systemImage: "arrow.down.circle.fill") { updates.checkNow() }
              if updates.onQuit { Text("Installs when you quit Orbit") }
              Divider()
            }
            Button("Command palette     ⌃⌥K") { state.openTools(nil) }
            Button("Detach " + state.tab.rawValue) { state.detach(state.tab) }
            Button("Customize quick actions…") { QuickBarEditor.shared.show(state) }
            Button("Menu bar shortcuts…", action: editShortcuts)
            Button("Suggestions…", systemImage: Tool.suggestions.symbol) {
              state.openTools(.suggestions)
            }
            Divider()
            if let info = Bundle.main.object(forInfoDictionaryKey: "CFBundleGetInfoString")
              as? String
            {
              Text(info)
            }
            if updates.enabled {
              Button(updates.waitingForCheck ? "Checking for Updates…" : "Check for Updates…") {
                updates.checkNow()
              }.disabled(updates.waitingForCheck)
              Menu("Updates") {
                Toggle(
                  "Check on launch and daily", isOn: Binding(get: { updates.checks }, set: updates.setChecks))
                Toggle(
                  "Install automatically on quit",
                  isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                if !updates.automatic && updates.checks {
                  Text("A peach dot means an update is available")
                }
              }
            }
            Button(action: OrbitSupport.open) {
              Label("Buy me a coffee…", systemImage: "cup.and.saucer")
            }
            Button("Source code…") {
              NSWorkspace.shared.open(URL(string: "https://github.com/yifan117/yq-orbit")!)
            }
            Button("Quit Orbit", action: quit).keyboardShortcut("q")
          } label: {
            menuMark
          }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .accessibilityLabel(
              updates.ready == nil ? "Orbit menu" : "Orbit menu, update available"
            )
            .help(updates.ready == nil ? "Orbit menu" : "Update available")
        } else {
          menuMark.accessibilityLabel(state.updateAvailable ? "Open Orbit, update available" : "Open Orbit")
        }
      }.scaleEffect(hoverScale)
        .frame(width: wing, height: state.barHeight)
      Color.clear.frame(width: state.notchWidth, height: state.barHeight)
      Group {
        if state.panelMounted {
          Button {
            if state.expanded { toggle() }
          } label: {
            Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold))
              .foregroundStyle(.white)
              .frame(width: 34, height: min(23, state.barHeight - 3)).background(.white.opacity(0.14), in: Capsule())
              .padding(.trailing, 6)
              .frame(width: wing, height: state.barHeight, alignment: .trailing)
              .contentShape(Rectangle())
          }.orbitHover().accessibilityLabel("Collapse Orbit")
        } else if let awake = state.awake {
          Text(awake.remaining(at: state.now).map { $0 < 60 ? "\($0)s" : "\(($0+59)/60)m" } ?? "∞")
            .font(.system(size: 11, weight: .semibold))
        } else if state.focusEnd != nil {
          Text(state.compactInterval).font(.system(size: 10, weight: .medium))
        } else if let data = state.idleData, !reduceMotion {
          IdleAnimation(data: data).frame(width: 21, height: 21)
        } else {
          Image(systemName: "waveform")
        }
      }.lineLimit(1).minimumScaleFactor(0.66).monospacedDigit()
        .scaleEffect(hoverScale)
        .frame(width: wing, height: state.barHeight)
        .background(Circle().fill(peach.opacity(preview ? 0.18 : 0)).padding(2))
    }.font(.system(size: 13, weight: .medium)).foregroundStyle(peach)
      .animation(
        reduceMotion || state.panelMounted ? nil : .easeOut(duration: 0.13), value: preview
      )
      .background(Color.black, in: CameraCap(expanded: state.panelMounted))
      .overlay {
        if !state.panelMounted {
          Color.clear.contentShape(Rectangle()).onTapGesture {
            if !state.panelMounted { toggle() }
          }
        }
      }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      if state.panelMounted {
        VStack(spacing: 12) {
          QuickActionBar(state: state)
          pages
          if state.updateAvailable { updateStrip }
        }.padding(.horizontal, 19).padding(.top, 9).padding(.bottom, 17)
          .frame(width: state.bodyWidth, height: state.contentHeight)
          .offset(y: revealed ? 0 : -16)
          .opacity(revealed ? 1 : 0)
          .animation(
            reduceMotion
              ? nil
              : (revealed
                ? .easeOut(duration: 0.15).delay(0.07) : .easeIn(duration: 0.09)), value: revealed
          )
          .background(Color.black)
          .mask(alignment: .top) {
            UnevenRoundedRectangle(
              topLeadingRadius: 18, bottomLeadingRadius: 28,
              bottomTrailingRadius: 28, topTrailingRadius: 18
            )
            .scaleEffect(
              x: revealed ? 1 : (compactWidth - 8) / state.bodyWidth,
              y: revealed ? 1 : 0, anchor: .top)
          }
          .scaleEffect(state.panelScale, anchor: .top)
          .frame(width: state.panelSize.width, height: state.panelSize.height, alignment: .top)
          .allowsHitTesting(state.expanded)
          .accessibilityHidden(!state.expanded)
          .onAppear { present(state.expanded) }
          .onChange(of: state.expanded) { _, open in present(open) }
      }
    }
    .foregroundStyle(.white).buttonStyle(.plain).preferredColorScheme(.dark)
    .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
      state.hovering = false
      state.select(.shelf, reduceMotion: reduceMotion || !state.expanded)
      state.expanded = true
      for provider in providers.prefix(24) {
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
          guard let data, data.count <= 16384,
            let url = URL(dataRepresentation: data, relativeTo: nil)
          else { return }
          DispatchQueue.main.async { state.addFiles([url]) }
        }
      }
      return true
    }
    // AppKit can still be showing the expanded frame for one display cycle
    // after SwiftUI removes the panel. Keep the camera cap at the top in both.
    .fixedSize()
    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
  }

}

private struct DisplaySwitch: ToggleStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack {
        configuration.label
        Spacer()
        Capsule().fill(configuration.isOn ? peach : .white.opacity(0.22))
          .frame(width: 36, height: 20)
          .overlay {
            Circle().fill(.white).frame(width: 16, height: 16)
              .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
              .offset(x: configuration.isOn ? 8 : -8)
          }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isOn)
      }.frame(height: 23).contentShape(Rectangle())
    }.buttonStyle(.plain).orbitHover()
      .accessibilityRepresentation {
        Toggle("Keep display on", isOn: configuration.$isOn).toggleStyle(.switch)
      }
  }
}

struct AwakeView: View {
  @ObservedObject var state: OrbitState
  let presets: [(String, DurationChoice)] = [
    ("15m", .minutes(15)), ("30m", .minutes(30)), ("1h", .minutes(60)), ("2h", .minutes(120)),
    ("∞", .indefinite),
  ]
  private var summary: String {
    if let error = state.awakeError { return error }
    if state.awake != nil {
      return state.keepDisplayOn ? "Mac and display awake" : "Mac awake · Display can sleep"
    }
    if state.choice == .indefinite { return "Prevent idle sleep indefinitely" }
    return state.choice.valid
      ? "Prevent idle sleep for " + state.choice.label : "Choose at least one minute"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 11) {
        Image(systemName: "sunrise").font(.system(size: 21)).foregroundStyle(peach)
          .frame(width: 43, height: 43).background(
            peach.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
        VStack(alignment: .leading, spacing: 3) {
          Text("Keep awake").font(.system(size: 17, weight: .semibold))
          Text(summary).foregroundStyle(secondaryInk).font(.system(size: 12))
        }
        Spacer()
        Button {
          state.toggleAwake()
        } label: {
          Text(state.awake == nil ? "Start" : "Stop").font(.system(size: 13, weight: .semibold))
            .foregroundStyle(state.awake == nil ? .black : peach)
            .frame(width: 69, height: 34).background(
              peach.opacity(state.awake == nil ? 1 : 0.2), in: Capsule())
        }.disabled(state.awake == nil && !state.choice.valid)
      }
      Group {
        if let session = state.awake {
          VStack(spacing: 5) {
            if let end = session.end, let seconds = session.remaining(at: state.now) {
              ProgressView(value: min(1, Double(seconds) / end.timeIntervalSince(session.started)))
                .tint(peach)
              HStack {
                Text(timeString(seconds) + " remaining").foregroundStyle(peach)
                Spacer()
                Text(
                  "Ends "
                    + end.formatted(
                      date: Calendar.current.isDate(end, inSameDayAs: state.now)
                        ? .omitted : .abbreviated, time: .shortened)
                ).foregroundStyle(
                  secondaryInk)
              }.monospacedDigit()
            } else {
              HStack {
                Text("Indefinitely").foregroundStyle(peach)
                Spacer()
                Text("Until stopped")
              }
            }
          }
        } else if state.custom {
          HStack {
            Stepper("\(state.hours) hr", value: $state.hours, in: 0...99)
            Stepper("\(state.minutes) min", value: $state.minutes, in: 0...59)
            Button("Presets") {
              state.custom = false
              state.choice = .minutes(60)
            }.buttonStyle(Chip())
          }.monospacedDigit().onChange(of: state.hours * 60 + state.minutes, initial: true) {
            _, n in
            state.choice = .minutes(n)
          }
        } else {
          HStack(spacing: 5) {
            ForEach(presets, id: \.0) { label, choice in
              Button(label) { state.choice = choice }.buttonStyle(
                Chip(selected: state.choice == choice)
              ).help(choice.label)
            }
            Button("Custom") {
              let n: Int
              if case .minutes(let value) = state.choice { n = value } else { n = 60 }
              state.hours = n / 60
              state.minutes = n % 60
              state.custom = true
            }.buttonStyle(Chip()).frame(width: 73)
          }
        }
      }.font(.system(size: 12)).frame(height: 34)
      Toggle(
        isOn: Binding(
          get: { state.keepDisplayOn }, set: { state.setKeepDisplayOn($0) }
        )
      ) {
        Label("Keep display on", systemImage: "display")
          .font(.system(size: 13, weight: .medium))
      }.toggleStyle(DisplaySwitch())
        .help("Turn off to let the display sleep while your Mac keeps working.")
        .accessibilityHint("Only affects the display during an Awake session.")
      Text("Sleep, lid closure and shutdown end the session.")
        .font(.system(size: 11.5)).foregroundStyle(secondaryInk)
    }
  }
}

struct FocusView: View {
  @ObservedObject var state: OrbitState
  var openStats: (() -> Void)?
  @State private var editing = false

  private var presets: [Int] { state.intervalPresets }
  var body: some View {
    VStack(spacing: 9) {
      HStack(spacing: 8) {
        Text(timeString(state.focusLeft)).monospacedDigit().font(.system(size: 36, weight: .medium))
        VStack(alignment: .leading, spacing: 3) {
          Label(state.onBreak ? "Break" : "Focus", systemImage: state.intervalSymbol)
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(peach)
          Button("Stats & stopwatch") {
            if let openStats { openStats(); return }
            state.tool = .clock
            state.select(.tools, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
          }.font(.system(size: 11)).foregroundStyle(secondaryInk)
        }
      }
      HStack(spacing: 6) {
        if state.intervalBusy {
          Text("\(state.sessionMinutes) min").monospacedDigit()
          Button("+5 min") { state.extendInterval() }.buttonStyle(Chip()).frame(width: 72)
            .disabled(!state.canExtend)
          AutoAdvanceToggle(state: state)
        } else if editing {
          Button { state.selectInterval(minutes: state.intervalMinutes - 1) } label: {
            Image(systemName: "minus")
          }.buttonStyle(Chip()).frame(width: 32).accessibilityLabel("One minute less")
            .disabled(state.intervalMinutes == 1)
          Slider(value: Binding(
            get: { Double(state.intervalMinutes) },
            set: { state.selectInterval(minutes: Int($0.rounded())) }
          ), in: 1...Double(state.intervalRange.upperBound), step: 1)
            .tint(peach).accessibilityLabel("Minutes")
          Button { state.selectInterval(minutes: state.intervalMinutes + 1) } label: {
            Image(systemName: "plus")
          }.buttonStyle(Chip()).frame(width: 32).accessibilityLabel("One minute more")
            .disabled(state.intervalMinutes == state.intervalRange.upperBound)
          Text("\(state.intervalMinutes)m").monospacedDigit().frame(width: 38)
          Button("Done") { editing = false }.buttonStyle(Chip(selected: true)).frame(width: 56)
        } else {
          ForEach(presets, id: \.self) { length in
            Button("\(length)m") { state.selectInterval(minutes: length) }
              .buttonStyle(Chip(selected: state.intervalMinutes == length))
          }
          let custom = !presets.contains(state.intervalMinutes)
          Button {
            editing = true
          } label: {
            Label(custom ? "\(state.intervalMinutes)m" : "Set", systemImage: "slider.horizontal.3")
          }.buttonStyle(Chip(selected: custom)).frame(width: 80)
            .accessibilityLabel("Custom duration").help("Set a custom duration")
        }
      }.frame(height: 30)
      HStack(spacing: 6) {
        Button(state.timerAction) { state.toggleFocus() }.buttonStyle(Chip(selected: true))
        Button("Reset") { state.resetFocus() }.buttonStyle(Chip()).frame(width: 75)
        Button {
          state.switchInterval()
        } label: {
          Label(state.onBreak ? "Focus" : "Break", systemImage: state.onBreak ? "timer" : "cup.and.saucer")
        }.buttonStyle(Chip()).disabled(state.intervalBusy).opacity(state.intervalBusy ? 0.48 : 1)
          .help(state.intervalBusy ? "Reset or finish this timer first" : "Switch timer")
      }.frame(maxWidth: 315)
    }.frame(maxWidth: 420)
      .overlay(alignment: .topTrailing) {
        if openStats == nil {
          PanelSizeMenu(state: state, iconOnly: true).padding(.top, 12)
        }
      }
      .onChange(of: state.intervalBusy) { _, _ in editing = false }
      .onChange(of: state.onBreak) { _, _ in editing = false }
  }
}

// Fetch icons by file type, avoiding synchronous I/O for offline volumes.
@MainActor enum FileIcon {
  private static let cache: NSCache<NSString, NSImage> = {
    let icons = NSCache<NSString, NSImage>()
    icons.countLimit = 96
    return icons
  }()
  static func image(for url: URL) -> NSImage {
    let key = (url.hasDirectoryPath ? "/" : url.pathExtension.lowercased()) as NSString
    if let image = cache.object(forKey: key) { return image }
    let type: UTType =
      url.hasDirectoryPath ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
    let image = NSWorkspace.shared.icon(for: type)
    cache.setObject(image, forKey: key)
    return image
  }
}

struct ShelfView: View {
  @ObservedObject var state: OrbitState
  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Text("File shelf").font(.headline)
        if !state.files.isEmpty {
          Text("\(state.files.count)/24").monospacedDigit().font(.caption).foregroundStyle(
            secondaryInk)
        }
        Spacer()
        Button("Capture") { state.capture() }.foregroundStyle(peach)
        Button("Add files…") {
          state.pickFiles()
        }.foregroundStyle(peach).disabled(state.files.count >= 24)
      }
      if state.files.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "tray.and.arrow.down").font(.title2).foregroundStyle(peach)
          Text("Drop files here, then drag them out.").foregroundStyle(secondaryInk)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
          .white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
      } else {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(state.files, id: \.self) { url in
              HStack {
                Image(nsImage: FileIcon.image(for: url)).resizable().frame(
                  width: 22, height: 22)
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
                Menu {
                  FileActions(state: state, url: url)
                } label: {
                  Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for " + url.lastPathComponent)
                .help("AirDrop, copy path and export")
                Button {
                  NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                  Image(systemName: "magnifyingglass")
                }.help("Show in Finder")
                Button {
                  state.files.removeAll { $0 == url }
                } label: {
                  Image(systemName: "xmark")
                }.help("Remove from shelf").accessibilityLabel("Remove " + url.lastPathComponent)
              }.padding(8).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                .help(url.path).onDrag { NSItemProvider(object: url as NSURL) }
            }
          }
        }
      }
    }.font(.system(size: 12))
  }
}

struct MusicView: View {
  @ObservedObject var player: Player
  var state: OrbitState?
  @State private var seeking: Double?
  @State private var viewer = UUID()
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        ForEach(MusicApp.allCases, id: \.self) { app in
          Button(app.rawValue) {
            player.select(app)
          }.foregroundStyle(player.source == app ? peach : secondaryInk)
            .accessibilityAddTraits(player.source == app ? .isSelected : [])
        }
        Spacer()
        if let state { PanelSizeMenu(state: state) }
        if player.connected {
          Button("Disconnect") { player.disconnect() }.foregroundStyle(secondaryInk)
        }
      }.font(.system(size: 12))
      if player.connected && !player.playback.title.isEmpty {
        HStack(spacing: 16) {
          if let cover = player.playback.artwork {
            Image(nsImage: cover).resizable().scaledToFill().frame(width: 76, height: 76).clipShape(
              RoundedRectangle(cornerRadius: 13))
          } else {
            Image(systemName: "music.note").font(.title).foregroundStyle(peach)
              .frame(width: 76, height: 76).background(
                peach.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
          }
          VStack(alignment: .leading, spacing: 3) {
            Text(player.playback.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
            Text(player.playback.artist).foregroundStyle(secondaryInk).lineLimit(1)
            HStack(spacing: 24) {
              control(.previous, "backward.fill")
              control(.toggle, player.playback.playing ? "pause.fill" : "play.fill")
              control(.next, "forward.fill")
            }.font(.system(size: 18)).padding(.top, 6)
          }
          Spacer()
        }
        HStack {
          Text(timeString(Int(seeking ?? player.playback.position)))
          Slider(
            value: Binding(get: { seeking ?? player.playback.position }, set: { seeking = $0 }),
            in: 0...max(1, player.playback.duration)
          ) { editing in
            if !editing, let target = seeking {
              player.seek(target)
              seeking = nil
            }
          }.tint(peach)
          Text(timeString(Int(player.playback.duration)))
        }.font(.system(size: 11)).monospacedDigit()
      } else {
        Spacer()
        Text(
          player.playback.message.isEmpty
            ? "Connect a player for playback controls." : player.playback.message
        )
        .foregroundStyle(secondaryInk)
        if !player.connected {
          Button("Connect \(player.source.rawValue)") { player.connect() }.buttonStyle(
            Chip(selected: true)
          ).frame(width: 165)
        }
        Spacer()
      }
    }.onAppear { player.visible(viewer, true) }
      .onDisappear { player.visible(viewer, false) }
      .onChange(of: player.playback.title) { _, _ in seeking = nil }
      .onChange(of: player.source) { _, _ in seeking = nil }
  }
  private func control(_ command: Player.Command, _ image: String) -> some View {
    Button {
      player.send(command)
    } label: {
      Image(systemName: image).frame(width: 30, height: 25)
    }.orbitHover().accessibilityLabel(command.rawValue)
  }
}
