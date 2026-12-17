import SwiftUI
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Identifiable {
  case apps = "Launcher"
  case clipboard = "Clipboard"
  case notes = "Quick notes"
  case snippets = "Snippets"
  case capture = "Capture"
  case color = "Eyedropper"
  case files = "Convert & zip"
  case shortcuts = "Shortcuts"
  case calendar = "Calendar"
  case reminders = "Reminders"
  case clock = "Stopwatch"
  case prompt = "Prompter"
  case sound = "Audio & mic"
  case stats = "System stats"
  case devices = "Devices"
  case windows = "Tile windows"
  case mirror = "Mirror"
  case lyrics = "Lyrics"
  case spectrum = "Visualizer"
  case terminal = "Terminal"
  case usage = "AI usage"
  case keys = "Keyboard"
  case alerts = "Alerts"
  case appearance = "Appearance"
  case suggestions = "Suggestions"
  case utilities = "YQ Utilities"
  case world = "World clocks"
  case math = "Math pad"
  case cleanup = "Text cleanup"
  case developer = "Dev tools"
  case compare = "Compare text"
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .world: "globe"
    case .math: "function"
    case .cleanup: "text.line.first.and.arrowtriangle.forward"
    case .compare: "arrow.left.arrow.right"
    case .developer: "chevron.left.forwardslash.chevron.right"
    case .utilities: "wrench.and.screwdriver"
    case .apps: "square.grid.2x2.fill"
    case .clipboard: "clipboard"
    case .notes: "note.text"
    case .snippets: "text.quote"
    case .capture: "camera.viewfinder"
    case .color: "eyedropper"
    case .files: "doc.zipper"
    case .shortcuts: "square.stack.3d.up.fill"
    case .calendar: "calendar"
    case .reminders: "list.bullet.circle"
    case .clock: "stopwatch"
    case .prompt: "text.alignleft"
    case .sound: "speaker.wave.2"
    case .stats: "chart.xyaxis.line"
    case .devices: "airpodspro"
    case .windows: "rectangle.split.2x1"
    case .mirror: "video"
    case .lyrics: "quote.bubble"
    case .spectrum: "waveform"
    case .terminal: "terminal"
    case .usage: "chart.bar"
    case .keys: "keyboard"
    case .alerts: "bell"
    case .suggestions: "bubble.left.and.text.bubble.right"
    case .appearance: "slider.horizontal.3"
    }
  }
  var keywords: String {
    switch self {
    case .world: "time zones timezone utc city meeting planner"
    case .math: "calculator notepad convert percent arithmetic variables units"
    case .cleanup: "workflow trim deduplicate sort lines case whitespace"
    case .compare: "diff differences revisions changes side by side"
    case .developer: "developer json format minify url base64 uuid sha256 hash unix timestamp iso 8601"
    case .utilities: "mouse dock windows scroll mixer homebrew uninstaller cleaner ports fan monitor open source"
    case .files: "gif video heic png jpg pdf tiff zip unzip"
    case .clipboard: "ocr copy search"
    case .sound: "mute input output volume"
    case .stats: "cpu memory ram network"
    case .devices: "usb keyboard battery airpods bluetooth eject"
    case .clock: "focus streak history"
    case .alerts: "downloads screenshot guard charge hud haptic api calls"
    case .keys: "knock caps lock clean"
    case .suggestions: "feedback sign in login account email support idea purchase"
    case .appearance: "hide size lottie notch"
    case .usage: "claude codex cursor copilot"
    case .capture: "screenshot"
    default: ""
    }
  }
  static func matches(_ search: String) -> [Tool] {
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if term.isEmpty { return allCases }
    return allCases.filter {
      ($0.rawValue + " " + $0.keywords).localizedCaseInsensitiveContains(term)
    }
    .sorted {
      $0.rawValue.localizedCaseInsensitiveHasPrefix(term)
        && !$1.rawValue.localizedCaseInsensitiveHasPrefix(term)
    }
  }
}

extension String {
  fileprivate func localizedCaseInsensitiveHasPrefix(_ value: String) -> Bool {
    lowercased().hasPrefix(value.lowercased())
  }
}

@MainActor final class Workbench: ObservableObject {
  let planner = PlannerDraft()
  let comparison = CompareDraft()
  let pad = MathDraft()
  let cleanup = CleanupDraft()
  let developer = DeveloperDraft()
  @Published var started: Date?
  @Published var elapsed: TimeInterval = 0
  @Published var scriptStart: Date?
  @Published var scriptOffset = 0.0
  @Published var speed = 28.0
  @Published var snippets: [String: String] =
    UserDefaults.standard.dictionary(forKey: "snippets") as? [String: String] ?? [:]
  {
    didSet { UserDefaults.standard.set(snippets, forKey: "snippets") }
  }
  func pauseScript() {
    if let scriptStart { scriptOffset += Date().timeIntervalSince(scriptStart) * speed }
    scriptStart = nil
  }
}

struct ToolsView: View {
  @ObservedObject var state: OrbitState
  @FocusState var searching: Bool
  var detached = false
  @State private var localTool: Tool?
  @State private var query = ""
  var current: Tool? { detached ? localTool : state.tool }
  var search: String { detached ? query : state.search }
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  var body: some View {
    VStack(spacing: 12) {
      if let tool = current {
        HStack {
          Button {
            if detached {
              localTool = nil
              query = ""
            } else {
              state.tool = nil
              state.search = ""
            }
          } label: {
            Label("All tools", systemImage: "chevron.left")
          }.foregroundStyle(peach)
          Spacer()
          Label(tool.rawValue, systemImage: tool.symbol).font(.headline)
          Spacer()
          if !detached {
            Button {
              state.detach(.tools)
            } label: {
              Image(systemName: "macwindow.badge.plus").frame(width: 64, alignment: .trailing)
            }.help("Detach this tool")
          }
        }.frame(height: 24)
        detail(tool).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(peach)
          TextField("Find a tool, tab or snippet", text: detached ? $query : $state.search)
            .textFieldStyle(.plain).focused($searching)
            .onSubmit { runFirst() }
          if search.isEmpty {
            Text("⌃⌥K").foregroundStyle(secondaryInk)
          } else {
            Button {
              if detached { query = "" } else { state.search = "" }
              searching = true
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(secondaryInk)
            }.accessibilityLabel("Clear search")
          }
        }.padding(.horizontal, 12).frame(height: 34)
          .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
        let matches = Tool.matches(search).filter {
          $0 != .utilities || OrbitUtilities.shared.bundle != nil
        }
        let tabMatches = tabs
        let keys = snippets
        ScrollView {
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6
          ) {
            ForEach(search.isEmpty ? matches.filter { $0 != .suggestions } : matches) { tool in
              tile(tool.rawValue, tool.symbol) { launch(tool) }
            }
            ForEach(tabMatches, id: \.self) { tab in
              tile(tab.rawValue, tab.symbol) { showTab(tab) }
            }
            ForEach(keys, id: \.self) { key in
              tile(key, "text.quote") { copySnippet(key) }
            }
          }
          if search.isEmpty {
            Button { launch(.suggestions) } label: {
              HStack(spacing: 6) {
                Image(systemName: Tool.suggestions.symbol).frame(width: 18).foregroundStyle(peach)
                Text(Tool.suggestions.rawValue).fontWeight(.medium)
                Spacer()
                Text("Share an idea").foregroundStyle(secondaryInk)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(secondaryInk)
              }.font(.system(size: 12)).padding(.horizontal, 8).frame(height: 30)
                .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 9)).orbitHover()
            }
            Button(action: OrbitSupport.open) {
              HStack(spacing: 6) {
                Image(systemName: "cup.and.saucer").frame(width: 18).foregroundStyle(peach)
                Text("Buy me a coffee").fontWeight(.medium)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(secondaryInk)
              }.font(.system(size: 12)).padding(.horizontal, 8).frame(height: 30)
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9)).orbitHover()
            }.help("Support development on Buy Me a Coffee")
              .accessibilityHint("Opens Buy Me a Coffee in your browser")
          }
          if matches.isEmpty && keys.isEmpty && tabMatches.isEmpty {
            EmptyTool(
              symbol: "magnifyingglass", title: "No matches",
              detail: "Try a tool name, a tab or a snippet shortcut."
            ).padding(.top, 28)
          }
        }
      }
    }.font(.system(size: 13)).tint(peach)
      .onReceive(NotificationCenter.default.publisher(for: .orbitSearch)) { _ in
        if !detached { searching = true }
      }
  }
  var tabs: [Tab] {
    Tab.allCases.filter {
      !search.isEmpty && $0 != .tools
        && $0.rawValue.localizedCaseInsensitiveContains(search)
    }
  }
  var snippets: [String] {
    guard !search.isEmpty else { return [] }
    return state.workbench.snippets.keys.filter {
      !search.isEmpty && $0.localizedCaseInsensitiveContains(search)
    }.sorted()
  }
  func showTab(_ tab: Tab) {
    if detached { state.expanded = true }
    state.select(tab, reduceMotion: reduceMotion)
  }
  func copySnippet(_ key: String) {
    if let value = state.workbench.snippets[key] {
      ClipboardStore.copy(value)
      if !detached { state.expanded = false }
    }
  }
  func launch(_ tool: Tool) {
    switch tool {
    case .sound:
      if detached { localTool = tool } else { state.tool = nil; showTab(.audio) }
    case .capture: state.capture()
    case .color: state.sampleColor()
    case .files:
      showTab(.shelf)
      state.pickFiles()
    default: if detached { localTool = tool } else { state.tool = tool }
    }
  }
  func runFirst() {
    if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
    if snippets.contains(search) {
      copySnippet(search)
    } else if let first = Tool.matches(search).first {
      launch(first)
    } else if let first = tabs.first {
      showTab(first)
    } else if let first = snippets.first {
      copySnippet(first)
    }
  }
  func tile(_ title: String, _ symbol: String, run: @escaping () -> Void) -> some View {
    Button(action: run) {
      HStack(spacing: 6) {
        Image(systemName: symbol).frame(width: 18).foregroundStyle(peach)
        Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        Spacer(minLength: 0)
      }.padding(.horizontal, 8).frame(height: 30)
        .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 9)).orbitHover()
    }
  }
  @ViewBuilder func detail(_ tool: Tool) -> some View {
    switch tool {
    case .world: WorldPlanner(draft: state.workbench.planner)
    case .compare: ComparePanel(draft: state.workbench.comparison)
    case .math: MathPad(draft: state.workbench.pad)
    case .cleanup: CleanupPanel(draft: state.workbench.cleanup)
    case .developer: DeveloperPanel(draft: state.workbench.developer)
    case .apps, .shortcuts: Launcher(shortcuts: tool == .shortcuts)
    case .notes, .prompt: NotesView(model: state.workbench, prompting: tool == .prompt)
    case .snippets: SnippetView(model: state.workbench)
    case .clock: ProgressViewPanel(state: state, model: state.workbench)
    case .clipboard: ClipboardView(model: state.clipboard)
    case .calendar, .reminders: Agenda(reminders: tool == .reminders)
    case .mirror: MirrorView()
    case .terminal: ShellView()
    case .lyrics: LyricsView(player: state.player)
    case .spectrum: SpectrumView()
    case .usage: UsageView()
    case .utilities: UtilitiesView()
    case .stats: StatsView()
    case .sound: OrbitAudioView()
    case .devices: DevicesView()
    case .windows: TileView()
    case .keys: KeysView()
    case .alerts: AlertsView()
    case .suggestions: AccountView(account: .shared)
    case .appearance: AppearanceView(state: state)
    case .capture, .files, .color: Button(tool.rawValue) { launch(tool) }.buttonStyle(Chip())
    }
  }
}

extension Notification.Name {
  static let orbitSearch = Notification.Name("OrbitSearch")
}
