import SwiftUI

// Measurements are for the page between the camera and the tab bar, before display scaling.
struct ControlLayout {
  let width: CGFloat
  let height: CGFloat

  var expanded: Bool { height >= 224 || (width >= 480 && height >= 180) || width >= 560 }
  var short: Bool { height < 180 }
  var shared: Bool { height >= 342 }
  var stacked: Bool { width < 455 && height >= 300 }
  var roomy: Bool { width >= 555 && height >= 342 }
  var stripHeight: CGFloat { roomy ? 78 : 62 }
  var available: CGFloat { height - 36 - (shared ? stripHeight + 12 : 0) }
  var artSize: CGFloat {
    if stacked { return min(158, available - 133) }
    return min(width * 0.39, available - 10)
  }
  var dialSize: CGFloat {
    if stacked { return min(165, available - 150) }
    return min(width * 0.41, available - 8)
  }
  var spacing: CGFloat { short ? 5 : (roomy ? 16 : 8) }
  var buttonHeight: CGFloat { short ? 28 : (roomy ? 38 : 31) }
}

extension OrbitState {
  var controlLayout: ControlLayout {
    ControlLayout(width: bodyWidth - 38, height: bodyHeight - 77)
  }
}

struct PanelSizeMenu: View {
  @ObservedObject var state: OrbitState
  var iconOnly = false

  var body: some View {
    Menu {
      Button("Compact · 404 × 215") { resize(404, 215) }
      Button("Medium · 560 × 340") { resize(560, 340) }
      Button("Large · 760 × 540") { resize(760, 540) }
      Divider()
      Button("Custom size…") {
        state.tool = .appearance
        state.select(
          .tools, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      }
    } label: {
      HStack(spacing: 5) {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
        if !iconOnly {
          Text("\(Int(state.bodyWidth)) × \(Int(state.bodyHeight))")
        }
      }.font(.system(size: 12)).foregroundStyle(secondaryInk)
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Change panel size").help("Change panel size")
  }

  private func resize(_ width: CGFloat, _ height: CGFloat) {
    state.width = width
    state.height = height
  }
}

struct AutoAdvanceToggle: View {
  @ObservedObject var state: OrbitState
  var body: some View {
    Toggle(isOn: $state.autoAdvance) {
      Text(
        state.onBreak
          ? "Auto-start \(state.focusLength) min focus"
          : "Auto-start \(state.breakLength) min break"
      )
      .font(.system(size: 12)).foregroundStyle(secondaryInk).lineLimit(1)
    }.toggleStyle(.switch).controlSize(.small).tint(peach)
      .help("Alternate Focus and Break automatically until you reset or turn this off.")
  }
}

private struct PanelButton: ButtonStyle {
  var primary = false
  var selected = false
  var height: CGFloat = 36
  @Environment(\.isEnabled) var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: height > 34 ? 14 : 12, weight: .medium))
      .lineLimit(1).minimumScaleFactor(0.86)
      .foregroundStyle(primary ? Color.black : (selected ? peach : Color.white))
      .frame(maxWidth: .infinity).frame(height: height)
      .background(
        primary ? peach : (selected ? peach.opacity(0.17) : Color.white.opacity(0.095)),
        in: RoundedRectangle(cornerRadius: 11)
      )
      .opacity(!enabled ? 0.55 : (configuration.isPressed ? 0.7 : 1))
      .contentShape(Rectangle()).orbitHover()
  }
}

private struct Presets: View {
  @ObservedObject var state: OrbitState
  let height: CGFloat
  var body: some View {
    HStack(spacing: 6) {
      ForEach(state.intervalPresets, id: \.self) { value in
        Button("\(value)m") { state.selectInterval(minutes: value) }
          .buttonStyle(PanelButton(selected: state.sessionMinutes == value, height: height))
          .accessibilityAddTraits(state.sessionMinutes == value ? .isSelected : [])
      }
    }.disabled(state.intervalBusy)
  }
}

private struct TimerAction: View {
  @ObservedObject var state: OrbitState
  let height: CGFloat
  var body: some View {
    Button {
      state.toggleFocus()
    } label: {
      Label(state.timerAction, systemImage: state.focusEnd == nil ? "play.fill" : "pause.fill")
    }.buttonStyle(PanelButton(primary: true, height: height))
  }
}

private struct TimerStrip: View {
  @ObservedObject var state: OrbitState
  let layout: ControlLayout
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  var body: some View {
    HStack(spacing: 12) {
      Button {
        state.select(.focus, reduceMotion: reduceMotion)
      } label: {
        HStack(spacing: 10) {
          Image(systemName: state.intervalSymbol).font(.system(size: 20)).foregroundStyle(peach)
            .frame(width: 42, height: 42).background(
              peach.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
          VStack(alignment: .leading, spacing: 2) {
            Text(state.onBreak ? "Break timer" : "Focus timer").font(.system(size: 12))
              .foregroundStyle(secondaryInk)
            Text(timeString(state.focusLeft)).font(.system(size: 19, weight: .medium))
              .monospacedDigit()
          }
        }.fixedSize()
      }.orbitHover().help("Open Focus")
      Spacer(minLength: 0)
      if layout.roomy {
        Presets(state: state, height: 36).frame(maxWidth: 285)
        Spacer(minLength: 0)
      }
      TimerAction(state: state, height: 38).frame(width: 125)
    }.padding(.horizontal, 15).frame(height: layout.stripHeight)
      .background(.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 18))
  }
}

private struct TrackCover: View {
  let artwork: NSImage?
  let side: CGFloat
  var body: some View {
    Group {
      if let artwork {
        Image(nsImage: artwork).resizable().scaledToFill()
      } else {
        Image(systemName: "music.note").font(.system(size: side * 0.34)).foregroundStyle(peach)
      }
    }.frame(width: side, height: side).background(peach.opacity(0.12))
      .clipShape(RoundedRectangle(cornerRadius: min(20, side * 0.16)))
      .accessibilityHidden(true)
  }
}

private struct TrackText: View {
  let track: Player.Playback
  let size: CGFloat
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(track.displayTitle).font(.system(size: size, weight: .semibold))
      Text(track.artist).font(.system(size: max(12, size * 0.62))).foregroundStyle(secondaryInk)
    }.lineLimit(1).help(track.displayTitle + " · " + track.artist)
  }
}

// Make the entire visible control respond, including space around the glyph.
// Press feedback is local and immediate even when the player is busy.
struct PlaybackButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.contentShape(Rectangle())
      .opacity(configuration.isPressed ? 0.55 : 1)
      .orbitHover()
  }
}

private struct Transport: View {
  @ObservedObject var player: Player
  var mini = false
  var large = false

  var body: some View {
    HStack(spacing: 0) {
      if !mini, let active = player.playback.shuffling {
        mode("Shuffle", "shuffle", active, player.toggleShuffle)
        Spacer(minLength: 0)
      }
      control(.previous, "backward.fill", "Previous track")
      Spacer(minLength: 5)
      control(
        .toggle, player.playback.playing ? "pause.fill" : "play.fill",
        player.playback.playing ? "Pause music" : "Play music")
      Spacer(minLength: 5)
      control(.next, "forward.fill", "Next track")
      if !mini, let active = player.playback.repeating {
        Spacer(minLength: 0)
        mode("Repeat", "repeat", active, player.toggleRepeat)
      }
    }.frame(maxWidth: mini ? 130 : 356)
  }

  private func mode(_ label: String, _ icon: String, _ active: Bool, _ action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: large ? 17 : 14))
        .frame(width: 31, height: 34).foregroundStyle(active ? peach : secondaryInk)
        .overlay(alignment: .bottom) {
          if active { Circle().fill(peach).frame(width: 4, height: 4) }
        }
    }.buttonStyle(PlaybackButton()).accessibilityLabel(label).accessibilityValue(active ? "On" : "Off")
      .help((active ? "Turn off " : "Turn on ") + label.lowercased())
  }

  private func control(_ command: Player.Command, _ icon: String, _ label: String) -> some View {
    let main = command == .toggle
    let side: CGFloat = main ? (large ? 53 : 38) : 32
    return Button {
      player.send(command)
    } label: {
      Image(systemName: icon).font(.system(size: large ? 21 : 16))
        .frame(width: side, height: side)
        .foregroundStyle(main ? Color.black : Color.white)
        .background(main ? (mini ? Color.white : peach) : Color.clear, in: Circle())
    }.buttonStyle(PlaybackButton()).accessibilityLabel(label).help(label)
  }
}

private struct MusicStrip: View {
  @ObservedObject var state: OrbitState
  @ObservedObject var player: Player
  let layout: ControlLayout
  @State private var viewer = UUID()
  @Environment(\.accessibilityReduceMotion) var reduceMotion

  var body: some View {
    HStack(spacing: 10) {
      Button {
        state.select(.music, reduceMotion: reduceMotion)
      } label: {
        HStack(spacing: 10) {
          TrackCover(artwork: player.playback.artwork, side: 43)
          if player.connected && !player.playback.title.isEmpty {
            TrackText(track: player.playback, size: 16)
          } else {
            Text(player.connected ? "Open Music" : "Connect a player").foregroundStyle(secondaryInk)
          }
        }
      }.buttonStyle(PlaybackButton()).help("Open Music")
      Spacer(minLength: 0)
      if player.connected && !player.playback.title.isEmpty {
        Transport(player: player, mini: true).fixedSize(horizontal: false, vertical: true)
          .frame(width: 126).disabled(!player.playback.message.isEmpty)
      }
    }.padding(.horizontal, 15).frame(height: layout.stripHeight)
      .background(.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 18))
      .onAppear { player.visible(viewer, true) }
      .onDisappear { player.visible(viewer, false) }
  }
}

struct ExpandedMusic: View {
  @ObservedObject var state: OrbitState
  @ObservedObject var player: Player
  let layout: ControlLayout
  @State private var viewer = UUID()
  @State private var volume: Double?
  @State private var seeking: Double?

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 12) {
        ForEach(MusicApp.allCases, id: \.self) { app in
          Button(app.rawValue) { player.select(app) }
            .foregroundStyle(player.source == app ? peach : secondaryInk)
            .accessibilityAddTraits(player.source == app ? .isSelected : [])
        }
        Spacer()
        if player.linked {
          Button("Disconnect") { player.disconnect() }.foregroundStyle(secondaryInk)
        }
        PanelSizeMenu(state: state)
      }.font(.system(size: 13, weight: .medium)).frame(height: 24)
      if player.connected && !player.playback.title.isEmpty {
        let arrangement =
          layout.stacked
          ? AnyLayout(VStackLayout(spacing: 8))
          : AnyLayout(HStackLayout(spacing: layout.roomy ? 30 : 15))
        arrangement {
          TrackCover(artwork: player.playback.artwork, side: layout.artSize)
          deck
        }.padding(.horizontal, layout.roomy ? 18 : 0)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 14) {
          Image(systemName: "music.note").font(.system(size: 25)).foregroundStyle(peach)
          Text(
            player.playback.message.isEmpty
              ? "Connect a player for playback controls." : player.playback.message
          )
          .foregroundStyle(secondaryInk)
          if !player.connected {
            Button(player.connectTitle) { player.connect() }
              .buttonStyle(PanelButton(primary: true)).frame(width: 175)
          }
        }.frame(maxHeight: .infinity)
      }
      if layout.shared { TimerStrip(state: state, layout: layout) }
    }
    .onAppear { player.visible(viewer, true) }
    .onDisappear { player.visible(viewer, false) }
    .onChange(of: player.source) { _, _ in
      seeking = nil
      volume = nil
    }
    .onChange(of: player.playback.title) { _, _ in seeking = nil }
    .onChange(of: player.connected) { _, _ in
      volume = nil
      seeking = nil
    }
  }

  private var deck: some View {
    let track = player.playback
    let showVolume = layout.available >= 186 && !layout.stacked
    return VStack(spacing: layout.spacing) {
      if layout.short {
        HStack {
          Text(track.displayTitle).font(.system(size: 16, weight: .semibold)).layoutPriority(1)
          Text(track.artist).foregroundStyle(secondaryInk)
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      } else {
        TrackText(track: track, size: layout.roomy ? 30 : 20)
          .frame(maxWidth: .infinity, alignment: layout.stacked ? .center : .leading)
      }
      VStack(spacing: 0) {
        Slider(
          value: Binding(get: { seeking ?? track.position }, set: { seeking = $0 }),
          in: 0...max(1, track.duration)
        ) { editing in
          if !editing, let target = seeking {
            player.seek(target)
            seeking = nil
          }
        }.tint(peach).accessibilityLabel("Track position")
        HStack {
          Text(timeString(Int(seeking ?? track.position)))
          Spacer()
          Text(timeString(Int(track.duration)))
        }.font(.system(size: 11)).foregroundStyle(secondaryInk).monospacedDigit()
      }
      Transport(player: player, large: layout.roomy)
      if showVolume, let level = track.volume {
        HStack(spacing: 9) {
          Button {
            player.toggleMute()
          } label: {
            Image(systemName: level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
              .frame(width: 24, height: 22)
          }.buttonStyle(PlaybackButton()).accessibilityLabel(level == 0 ? "Unmute Spotify" : "Mute Spotify")
          Slider(
            value: Binding(get: { volume ?? Double(level) }, set: { volume = $0 }),
            in: 0...100
          ) { editing in
            if !editing, let target = volume {
              player.setVolume(Int(target.rounded()))
              volume = nil
            }
          }.tint(.white).accessibilityLabel("Spotify volume")
          Text("\(Int((volume ?? Double(level)).rounded()))%").monospacedDigit().frame(
            width: 40, alignment: .trailing)
        }.font(.system(size: 12)).foregroundStyle(secondaryInk)
      }
    }.frame(maxWidth: 402).disabled(!track.message.isEmpty)
  }
}

struct DurationSlider: View {
  @ObservedObject var state: OrbitState
  var body: some View {
    HStack(spacing: 5) {
      Button { state.selectInterval(minutes: state.intervalMinutes - 1) } label: {
        Image(systemName: "minus.circle").frame(width: 22, height: 22).contentShape(Rectangle())
      }.accessibilityLabel("One minute less").disabled(state.intervalMinutes == 1)
      Slider(value: Binding(get: { Double(state.sessionMinutes) },
        set: { state.selectInterval(minutes: Int($0.rounded())) }),
        in: 1...Double(state.intervalRange.upperBound), step: 1)
        .tint(peach).accessibilityLabel("Minutes")
      Button { state.selectInterval(minutes: state.intervalMinutes + 1) } label: {
        Image(systemName: "plus.circle").frame(width: 22, height: 22).contentShape(Rectangle())
      }.accessibilityLabel("One minute more")
        .disabled(state.intervalMinutes >= state.intervalRange.upperBound)
      Text("\(state.sessionMinutes)m").monospacedDigit().frame(width: 38, alignment: .trailing)
    }.font(.system(size: 13)).foregroundStyle(secondaryInk).frame(height: 21)
  }
}

struct ExpandedFocus: View {
  @ObservedObject var state: OrbitState
  let layout: ControlLayout
  @Environment(\.accessibilityReduceMotion) var reduceMotion

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Label("Focus timer", systemImage: "timer").foregroundStyle(peach)
        Spacer()
        Button("Stats & stopwatch") {
          state.tool = .clock
          state.select(.tools, reduceMotion: reduceMotion)
        }.foregroundStyle(secondaryInk)
        PanelSizeMenu(state: state)
      }.font(.system(size: 12, weight: .medium)).frame(height: 24)
      let arrangement =
        layout.stacked
        ? AnyLayout(VStackLayout(spacing: 8))
        : AnyLayout(HStackLayout(spacing: layout.roomy ? 32 : 14))
      arrangement {
        dial
        controls
      }.padding(.horizontal, layout.roomy ? 18 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      if layout.shared {
        MusicStrip(state: state, player: state.player, layout: layout)
      }
    }
  }

  private var dial: some View {
    let side = layout.dialSize
    let line = max(4, side * 0.036)
    let remaining = Double(state.focusLeft) / Double(state.sessionMinutes * 60)
    return ZStack {
      Circle().strokeBorder(.white.opacity(0.14), lineWidth: line)
      Circle().inset(by: line / 2).trim(from: 0, to: remaining)
        .stroke(peach, style: StrokeStyle(lineWidth: line, lineCap: .round))
        .rotationEffect(.degrees(-90))
      if side >= 175 {
        ForEach(0..<60, id: \.self) { i in
          Capsule().fill(.white.opacity(i % 5 == 0 ? 0.5 : 0.22))
            .frame(width: 1.5, height: i % 5 == 0 ? 8 : 4)
            .offset(y: -side * 0.403).rotationEffect(.degrees(Double(i) * 6))
        }
      }
      VStack(spacing: 4) {
        Text(
          state.pausedSeconds != nil
            ? "Paused" : state.focusLeft == 0 ? "Done" : state.onBreak ? "Break" : "Focus"
        )
        .font(.system(size: side > 200 ? 16 : 12, weight: .medium)).foregroundStyle(peach)
        Text(timeString(state.focusLeft))
          .font(.system(size: side * 0.21, weight: .medium)).monospacedDigit()
          .minimumScaleFactor(0.55).lineLimit(1).frame(width: side * 0.75)
        if side >= 146 {
          Group {
            if let end = state.focusEnd {
              Text("Ends \(end, style: .time)")
            } else {
              Text("\(state.sessionMinutes) min session")
            }
          }.font(.system(size: side > 205 ? 14 : 11)).foregroundStyle(secondaryInk)
        }
      }
    }.frame(width: side, height: side).accessibilityElement(children: .combine)
  }

  private var controls: some View {
    let h = layout.short ? CGFloat(24) : layout.buttonHeight
    let auto = !layout.stacked && layout.available >= 216
    return VStack(spacing: layout.short ? 3 : layout.spacing) {
      HStack(spacing: 4) {
        ForEach([false, true], id: \.self) { rest in
          Button {
            if state.onBreak != rest { state.switchInterval() }
          } label: {
            Label(rest ? "Break" : "Focus", systemImage: rest ? "cup.and.saucer" : "timer")
          }.buttonStyle(PanelButton(selected: rest == state.onBreak, height: h))
            .accessibilityAddTraits(rest == state.onBreak ? .isSelected : [])
            .disabled(state.intervalBusy && state.onBreak != rest)
        }
      }
      if state.intervalBusy {
        if !auto { AutoAdvanceToggle(state: state).frame(height: h) }
        else {
          Presets(state: state, height: h)
          DurationSlider(state: state).disabled(true)
        }
      } else {
        Presets(state: state, height: h)
        DurationSlider(state: state)
      }
      if auto {
        AutoAdvanceToggle(state: state).frame(maxWidth: .infinity, alignment: .trailing)
      }
      HStack(spacing: 6) {
        TimerAction(state: state, height: h)
        Button("+5 min") { state.extendInterval() }
          .buttonStyle(PanelButton(height: h)).frame(width: layout.roomy ? 95 : 59)
          .disabled(!state.canExtend)
        Button {
          state.resetFocus()
        } label: {
          Image(systemName: "arrow.counterclockwise")
        }.buttonStyle(PanelButton(height: h)).frame(width: h)
          .help("Reset timer").accessibilityLabel("Reset timer")
      }
    }.frame(maxWidth: 400)
  }
}
