import AppKit
import IOKit.pwr_mgt
import SwiftUI

enum DurationChoice: Equatable, Codable {
  case minutes(Int)
  case indefinite

  var valid: Bool {
    switch self {
    case .minutes(let value): return (1...5999).contains(value)
    case .indefinite: return true
    }
  }

  var label: String {
    switch self {
    case .minutes(let value):
      let hours = value / 60
      let minutes = value % 60
      if hours == 0 { return "\(minutes) min" }
      return minutes == 0 ? "\(hours) hr" : "\(hours) hr \(minutes) min"
    case .indefinite: return "Indefinitely"
    }
  }
}

final class SleepLease {
  enum Kind {
    case system, display
    var type: CFString {
      switch self {
      case .system: kIOPMAssertionTypePreventUserIdleSystemSleep as CFString
      case .display: kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
      }
    }
  }
  private let kind: Kind
  private(set) var id: IOPMAssertionID = 0
  var active: Bool { id != 0 }
  init(_ kind: Kind) { self.kind = kind }

  // nil alone means indefinite. Never turn a just-expired timer into a
  // zero-second IOKit timeout, which would keep the Mac awake indefinitely.
  func start(until end: Date?, at date: Date) -> Bool {
    guard !active else { return false }
    let seconds = end?.timeIntervalSince(date)
    if let seconds, seconds <= 0 { return false }
    var token: IOPMAssertionID = 0
    let name = kind == .system ? "Orbit Awake" : "Orbit Awake Display"
    let result = IOPMAssertionCreateWithDescription(
      kind.type, name as CFString, nil, nil, nil, seconds ?? 0,
      kIOPMAssertionTimeoutActionRelease as CFString, &token)
    guard result == kIOReturnSuccess, token != 0 else { return false }
    id = token
    return true
  }

  var heldBySystem: Bool {
    guard active, let properties = IOPMAssertionCopyProperties(id)?.takeRetainedValue() else {
      return false
    }
    let level = (properties as NSDictionary)[kIOPMAssertionLevelKey as String] as? NSNumber
    return level?.intValue == Int(kIOPMAssertionLevelOn)
  }

  func stop() {
    guard active else { return }
    IOPMAssertionRelease(id)
    id = 0
  }
  deinit { stop() }
}

enum Tab: String, CaseIterable {
  case music = "Music"
  case shelf = "Shelf"
  case focus = "Focus"
  case awake = "Awake"
  case tools = "Tools"
  case audio = "Audio"
  var position: Int { Self.allCases.firstIndex(of: self) ?? 0 }

  private var minimumSize: CGSize {
    switch self {
    case .tools: return CGSize(width: 540, height: 376)
    case .audio: return CGSize(width: 480, height: 340)
    default: return CGSize(width: 404, height: 215)
    }
  }

  func bodySize(requested: CGSize) -> CGSize {
    CGSize(width: max(requested.width, minimumSize.width),
           height: max(requested.height, minimumSize.height))
  }

  func slideOffset(from old: Tab) -> CGFloat {
    guard self != old else { return 0 }
    return position > old.position ? 12 : -12
  }

  var symbol: String {
    switch self {
    case .music: "music.note"
    case .shelf: "folder"
    case .focus: "timer"
    case .awake: "pills"
    case .tools: "square.grid.2x2"
    case .audio: "slider.vertical.3"
    }
  }
}

struct Session: Codable, Equatable {
  let duration: DurationChoice
  let started: Date
  var end: Date? {
    guard case .minutes(let n) = duration else { return nil }
    return started.addingTimeInterval(Double(n * 60))
  }
  func remaining(at date: Date) -> Int? {
    end.map { max(0, Int(ceil($0.timeIntervalSince(date)))) }
  }
}

func timeString(_ seconds: Int) -> String {
  if seconds >= 3600 {
    return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
  }
  return String(format: "%d:%02d", seconds / 60, seconds % 60)
}

@MainActor final class OrbitState: ObservableObject {
  // Retain only the outgoing page while it moves out. A later selection
  // invalidates its completion, including A → B → A reversals.
  @Published private(set) var departingTab: Tab?
  private var switchID = 0
  private(set) var tabSlide: CGFloat = 0
  @Published var tab: Tab = .awake {
    willSet {
      let order = pinnedActions.filter { $0.tool == nil }.map(\.tab)
      if let previous = order.firstIndex(of: tab), let next = order.firstIndex(of: newValue), previous != next {
        tabSlide = next > previous ? 12 : -12
      } else {
        tabSlide = newValue.slideOffset(from: tab)
      }
    }
  }

  @Published private(set) var showingUtilitiesIntro = false

  // Only a deliberate opening of the island or the Tools palette counts.
  // Dragging files, hovering and targeted deep links have their own destinations.
  func prepareFirstOpen(hasCompanion: Bool) {
    guard hasCompanion, let preferences, !preferences.bool(forKey: "utilitiesIntroSeen") else { return }
    preferences.set(true, forKey: "utilitiesIntroSeen")
    showingUtilitiesIntro = true
    tool = nil
    search = ""
    select(.tools, reduceMotion: true)
  }

  func dismissUtilitiesIntro() { showingUtilitiesIntro = false }

  func chooseTab(_ destination: Tab, reduceMotion: Bool) {
    preferences?.set(destination.rawValue, forKey: "chosenIslandTab")
    select(destination, reduceMotion: reduceMotion)
  }

  func select(_ destination: Tab, reduceMotion: Bool) {
    if destination != .tools && showingUtilitiesIntro { dismissUtilitiesIntro() }
    guard destination != tab else { return }
    switchID &+= 1
    let id = switchID
    // AppKit resizes the window immediately. Animating between different page
    // sizes would temporarily move hit targets and lay out the old page at the new size.
    guard !reduceMotion, expanded, bodySize == destination.bodySize(requested: requestedSize) else {
      if departingTab != nil { departingTab = nil }
      tab = destination
      return
    }
    departingTab = tab
    withAnimation(.easeOut(duration: 0.11), completionCriteria: .removed) {
      tab = destination
    } completion: {
      if self.switchID == id { self.departingTab = nil }
    }
  }

  // Keep the full AppKit frame until SwiftUI has finished hiding the content.
  @Published private(set) var panelMounted = false
  @Published var hovering = false
  private(set) var presentationID = 0
  @Published var expanded = false {
    didSet {
      guard expanded != oldValue else { return }
      if !expanded && showingUtilitiesIntro { dismissUtilitiesIntro() }
      presentationID &+= 1
      if expanded && !panelMounted { panelMounted = true }
    }
  }

  func finishCollapse(_ id: Int) {
    guard !expanded, panelMounted, id == presentationID else { return }
    panelMounted = false
  }

  @Published var notchWidth: CGFloat = 190
  @Published var barHeight: CGFloat = 32
  @Published var choice: DurationChoice = .minutes(60)
  @Published var custom = false
  @Published var hours = 1
  @Published var minutes = 0
  @Published var awake: Session?
  @Published private(set) var awakeError: String?
  @Published private(set) var keepDisplayOn = true
  @Published private(set) var focusLength = 25
  @Published private(set) var breakLength = 5
  @Published private(set) var onBreak = false
  @Published private(set) var pausedSeconds: TimeInterval?
  @Published var autoAdvance = false
  @Published private(set) var extraMinutes = 0
  var intervalMinutes: Int { onBreak ? breakLength : focusLength }
  var sessionMinutes: Int { intervalMinutes + extraMinutes }
  var canExtend: Bool { sessionMinutes + 5 <= intervalRange.upperBound }
  var intervalPresets: [Int] { onBreak ? [5, 10, 15, 20] : [15, 25, 45, 60] }
  var timerAction: String {
    if focusEnd != nil { return "Pause" }
    if pausedSeconds != nil { return "Resume" }
    return onBreak ? "Start break" : "Start focus"
  }
  var intervalRange: ClosedRange<Int> { onBreak ? 1...60 : 1...120 }
  var intervalBusy: Bool { focusEnd != nil || pausedSeconds != nil }
  var intervalSymbol: String { onBreak ? "cup.and.saucer.fill" : "timer" }
  var compactInterval: String {
    focusLeft >= 3600 ? "\((focusLeft + 59) / 60)m" : timeString(focusLeft)
  }
  let shelfSharing = ShelfSharing()
  @Published var focusLeft = 1500
  @Published var focusEnd: Date?
  var preferences: UserDefaults?
  @Published var files = [URL]() {
    didSet { preferences?.set(files.map(\.path), forKey: "shelfPaths") }
  }
  @Published var completions = [Date]()
  @Published var myTools = Tool.starterTools {
    didSet { preferences?.set(myTools.map(\.rawValue), forKey: "myTools") }
  }

  @Published var quickActionIDs = QuickAction.defaults {
    didSet { preferences?.set(quickActionIDs, forKey: "quickActionIDs") }
  }
  @Published var tool: Tool?
  // The menu bar drawer has a separate "openOnHover" preference.
  @Published var openNotchOnHover = false {
    didSet {
      preferences?.set(openNotchOnHover, forKey: "openNotchOnHover")
      if !openNotchOnHover && hovering { hovering = false }
    }
  }
  @Published var maskNotch = false
  @Published var idleData: Data?
  @Published var search = ""
  @Published var width: CGFloat = 404
  @Published var height: CGFloat = 215
  @Published var panelLimit = CGSize(width: 760, height: 540)
  private var requestedSize: CGSize {
    CGSize(width: min(width, panelLimit.width), height: min(height, panelLimit.height))
  }
  private var bodySize: CGSize {
    var size = tab.bodySize(requested: requestedSize)
    if tab == .tools && showingUtilitiesIntro { size.height = max(size.height, 448) }
    return size
  }
  var bodyWidth: CGFloat { bodySize.width }
  var bodyHeight: CGFloat { bodySize.height }
  @Published var updateAvailable = false
  var contentHeight: CGFloat { bodyHeight + (updateAvailable ? NotchGeometry.updateRow : 0) }
  var panelScale: CGFloat { min(1, panelLimit.width / bodyWidth, panelLimit.height / contentHeight) }
  var panelSize: CGSize {
    CGSize(width: ceil(bodyWidth * panelScale), height: ceil(contentHeight * panelScale))
  }
  var openTools: (Tool?) -> Void = { _ in }
  var detach: (Tab) -> Void = { _ in }
  var notify: (String, String, URL?) -> Void = { _, _, _ in }
  let colorSampler = NSColorSampler()
  let clipboard = ClipboardStore()
  let workbench = Workbench()
  func restore(_ prefs: UserDefaults, at date: Date = Date()) {
    preferences = prefs
    // Earlier versions wrote their starter list even if nobody edited it.
    // Upgrade only that exact sequence, once. Removing Utilities must stick.
    let saved = prefs.stringArray(forKey: "myTools")
    let previous = Tool.starterTools.dropFirst().map(\.rawValue)
    let upgrade = !prefs.bool(forKey: "utilitiesStarterApplied") && saved == previous
    myTools = Tool.restoredTools(upgrade ? nil : saved)
    prefs.set(true, forKey: "utilitiesStarterApplied")
    if let name = prefs.string(forKey: "chosenIslandTab"), let chosen = Tab(rawValue: name) {
      tab = chosen
    }
    quickActionIDs = prefs.stringArray(forKey: "quickActionIDs").map(QuickAction.sanitized) ?? QuickAction.defaults
    keepDisplayOn = prefs.object(forKey: "awakeKeepDisplayOn") as? Bool ?? true
    let work = prefs.integer(forKey: "focusMinutes")
    let rest = prefs.integer(forKey: "breakMinutes")
    if (1...120).contains(work) { focusLength = work }
    if (1...60).contains(rest) { breakLength = rest }
    if !intervalBusy { focusLeft = intervalMinutes * 60 }
    openNotchOnHover = prefs.object(forKey: "openNotchOnHover") as? Bool ?? false
    maskNotch = prefs.bool(forKey: "maskNotch")
    idleData = prefs.data(forKey: "idleData").flatMap(IdleAnimation.validated)
    let paths = prefs.stringArray(forKey: "shelfPaths") ?? []
    addFiles(paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) })
    completions = prefs.array(forKey: "focusHistory") as? [Date] ?? []
    width = CGFloat(min(760, max(404, prefs.integer(forKey: "panelWidth"))))
    height = CGFloat(min(540, max(215, prefs.integer(forKey: "panelHeight"))))
    if prefs.bool(forKey: "history") { clipboard.start() }
    player.restore(prefs)
    restoreAwake(at: date)
  }

  // Keep the original start and duration. Relaunching must never restart a
  // countdown or interpret a corrupt duration as an indefinite session.
  static let awakeKey = "orbit.awake.session.v1"
  private func restoreAwake(at date: Date) {
    guard awake == nil, let preferences,
      preferences.object(forKey: Self.awakeKey) != nil else { return }
    guard let data = preferences.data(forKey: Self.awakeKey),
      let session = try? JSONDecoder().decode(Session.self, from: data),
      session.duration.valid, session.started <= date,
      session.end.map({ $0 > date }) ?? true
    else {
      preferences.removeObject(forKey: Self.awakeKey)
      return
    }
    closedLid.set(false, session: nil)
    choice = session.duration
    if case .minutes(let n) = choice {
      custom = ![15, 30, 60, 120].contains(n)
      hours = n / 60
      minutes = n % 60
    }
    startAwake(session, at: date)
  }

  @Published var now = Date()
  let lease = SleepLease(.system)
  let displayLease = SleepLease(.display)
  let closedLid = ClosedLid()
  let player = Player()
  private var clock: Timer?

  func toggleAwake() {
    if awake != nil {
      stopAwake()
      return
    }
    guard choice.valid else { return }
    let date = Date()
    startAwake(Session(duration: choice, started: date), at: date)
  }

  private func startAwake(_ session: Session, at date: Date) {
    now = date
    guard lease.start(until: session.end, at: date) else {
      preferences?.removeObject(forKey: Self.awakeKey)
      awakeError = "Couldn’t keep Mac awake."
      return
    }
    awakeError = nil
    awake = session
    if let data = try? JSONEncoder().encode(session) {
      preferences?.set(data, forKey: Self.awakeKey)
    }
    if keepDisplayOn { setKeepDisplayOn(true, at: now) }
    if closedLid.selected { closedLid.set(true, session: session, at: date) }
    updateTimer()
  }

  func setKeepDisplayOn(_ enabled: Bool, at date: Date = Date()) {
    awakeError = nil
    if let session = awake, session.remaining(at: date) == 0 { stopAwake() }
    if enabled, let session = awake, !displayLease.active {
      guard displayLease.start(until: session.end, at: date) else {
        keepDisplayOn = false
        awakeError = "Only the Mac is awake. Retry display."
        return
      }
    } else if !enabled {
      displayLease.stop()
    }
    keepDisplayOn = enabled
    preferences?.set(enabled, forKey: "awakeKeepDisplayOn")
  }

  // On display transitions check our own assertions, never synthesize input
  // or wake a screen the user has explicitly turned off.
  func checkAwake(at date: Date = Date()) {
    guard let session = awake else { return }
    if session.remaining(at: date) == 0 {
      stopAwake()
      return
    }
    if !lease.heldBySystem {
      lease.stop()
      guard lease.start(until: session.end, at: date) else {
        stopAwake()
        awakeError = "Awake stopped. Try again."
        return
      }
    }
    if keepDisplayOn && !displayLease.heldBySystem {
      displayLease.stop()
      setKeepDisplayOn(true, at: date)
    }
  }

  func stopAwake() {
    preferences?.removeObject(forKey: Self.awakeKey)
    releaseAwake()
  }

  // Quitting and updating release both IOKit assertions immediately. Stop
  // and explicit sleep also forget the saved session.
  func prepareForExit() {
    releaseAwake()
    player.shutdown()
  }

  private func releaseAwake() {
    closedLid.set(false, session: awake)
    displayLease.stop()
    lease.stop()
    awake = nil
    awakeError = nil
    updateTimer()
  }

  func selectInterval(minutes: Int) {
    guard !intervalBusy, intervalRange.contains(minutes) else { return }
    if onBreak { breakLength = minutes } else { focusLength = minutes }
    preferences?.set(minutes, forKey: onBreak ? "breakMinutes" : "focusMinutes")
    focusLeft = minutes * 60
  }

  func switchInterval() {
    guard !intervalBusy else { return }
    onBreak.toggle()
    focusLeft = intervalMinutes * 60
  }

  func toggleFocus(at date: Date = Date()) {
    if let end = focusEnd {
      refresh(at: date)
      guard focusEnd == end else { return }
      // Preserve fractions of a second across repeated pauses.
      pausedSeconds = end.timeIntervalSince(date)
      focusEnd = nil
    } else {
      let seconds = pausedSeconds ?? Double(intervalMinutes * 60)
      pausedSeconds = nil
      focusLeft = Int(ceil(seconds))
      focusEnd = date.addingTimeInterval(seconds)
    }
    updateTimer()
  }

  // A running or paused session can grow without changing the next preset.
  func extendInterval(at date: Date = Date()) {
    guard canExtend else { return }
    if let end = focusEnd {
      guard end > date else { refresh(at: date); return }
      extraMinutes += 5
      focusEnd = end.addingTimeInterval(300)
      refresh(at: date)
    } else if let pausedSeconds {
      extraMinutes += 5
      self.pausedSeconds = pausedSeconds + 300
      focusLeft = Int(ceil(pausedSeconds)) + 300
    } else {
      selectInterval(minutes: intervalMinutes + 5)
    }
  }

  func resetFocus() {
    focusEnd = nil
    pausedSeconds = nil
    extraMinutes = 0
    focusLeft = intervalMinutes * 60
    updateTimer()
  }

  func refresh(at date: Date = Date()) {
    now = date
    if awake?.remaining(at: date) == 0 { stopAwake() }
    if let end = focusEnd {
      focusLeft = max(0, Int(ceil(end.timeIntervalSince(date))))
      if focusLeft == 0 {
        focusEnd = nil
        extraMinutes = 0
        if !onBreak {
          completions = Array((completions + [end]).suffix(1000))
          preferences?.set(completions, forKey: "focusHistory")
        }
        notify(intervalSymbol, onBreak ? "Break complete" : "Focus complete", nil)
        NSSound.beep()
        if autoAdvance {
          // Start at observation time. Never credit unattended rounds after sleep.
          switchInterval()
          toggleFocus(at: date)
        } else {
          updateTimer()
        }
      }
    }
  }

  private func updateTimer() {
    if awake?.end == nil && focusEnd == nil {
      clock?.invalidate()
      clock = nil
    } else if clock == nil {
      let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      }
      t.tolerance = 0.12
      RunLoop.main.add(t, forMode: .common)
      clock = t
    }
  }

  nonisolated static func isLocalFile(_ url: URL) -> Bool {
    url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost")
      && url.user == nil && url.password == nil && url.port == nil
      && url.query == nil && url.fragment == nil && url.path.hasPrefix("/")
      && !url.path.utf8.contains(0)
  }

  func addFiles(_ urls: [URL]) {
    var updated = files
    for url in urls where updated.count < 24 {
      guard Self.isLocalFile(url), !updated.contains(url) else { continue }
      updated.append(url)
    }
    if updated != files { files = updated }
  }
}
