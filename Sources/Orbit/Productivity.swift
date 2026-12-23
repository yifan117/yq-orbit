import EventKit
import SwiftUI

struct Launcher: View {
  let shortcuts: Bool
  @AppStorage("launcherApps") var paths = Data()
  @State var names = [String]()
  @State var message = ""
  @State var loading = false
  var apps: [String] { (try? JSONDecoder().decode([String].self, from: paths)) ?? [] }

  var body: some View {
    let empty = shortcuts ? names.isEmpty : apps.isEmpty
    VStack(spacing: 12) {
      if empty {
        Spacer(minLength: 0)
        EmptyTool(
          symbol: shortcuts ? "square.stack.3d.up.fill" : "square.grid.2x2.fill",
          title: shortcuts ? "Apple Shortcuts" : "Pin your favourite apps",
          detail: shortcuts
            ? "Load your shortcuts, then click a name to run it."
            : "Open apps from Orbit without adding menu bar icons.")
      }
      if shortcuts {
        Button(loading ? "Loading…" : (empty ? "Load Apple Shortcuts" : "Refresh shortcuts")) {
          loading = true
          Task {
            defer { loading = false }
            do {
              let output = try await LocalTask.run("/usr/bin/shortcuts", ["list"])
              names = output.components(separatedBy: .newlines).filter { !$0.isEmpty }
              message = names.isEmpty ? "No shortcuts found" : "Select a shortcut to run it"
            } catch { message = "Couldn’t list shortcuts" }
          }
        }.buttonStyle(Chip(selected: true)).frame(width: 180).disabled(loading)
      } else {
        Button("Pin apps…") {
          let pick = NSOpenPanel()
          pick.directoryURL = URL(fileURLWithPath: "/Applications")
          pick.allowedContentTypes = [.applicationBundle]
          pick.allowsMultipleSelection = true
          OrbitFilePanels.shared.present(pick, message: "Pin apps to Orbit Launcher") { pick in
            var list = apps
            for url in pick.urls where !list.contains(url.path) { list.append(url.path) }
            paths = (try? JSONEncoder().encode(list)) ?? paths
          }
        }.buttonStyle(Chip(selected: true)).frame(width: 160)
      }
      if !message.isEmpty { Text(message).foregroundStyle(secondaryInk) }
      if empty {
        Spacer(minLength: 0)
      } else {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))]) {
            if shortcuts {
              ForEach(names, id: \.self) { name in
                Button(name) {
                  Task {
                    message = "Running…"
                    do {
                      _ = try await LocalTask.run("/usr/bin/shortcuts", ["run", "--", name])
                      message = "Completed"
                    } catch { message = "Couldn’t run shortcut" }
                  }
                }.buttonStyle(Chip())
              }
            } else {
              ForEach(apps, id: \.self) { path in
                let url = URL(fileURLWithPath: path)
                Button {
                  NSWorkspace.shared.openApplication(at: url, configuration: .init())
                } label: {
                  HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(
                      width: 25, height: 25)
                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                  }
                }.buttonStyle(Chip()).contextMenu {
                  Button("Unpin") {
                    paths = (try? JSONEncoder().encode(apps.filter { $0 != path })) ?? paths
                  }
                }
              }
            }
          }
        }
      }
    }
  }

}

struct EmptyTool: View {
  let symbol: String
  let title: String
  let detail: String
  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: symbol).font(.system(size: 21)).foregroundStyle(peach)
        .frame(width: 46, height: 46).background(
          peach.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
      Text(title).font(.system(size: 16, weight: .semibold))
      Text(detail).foregroundStyle(secondaryInk).multilineTextAlignment(.center).frame(
        maxWidth: 360
      )
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct NotesView: View {
  @ObservedObject var model: Workbench
  let prompting: Bool
  @AppStorage("note") var note = ""
  @State var textHeight = 0.0
  @State var viewport = 0.0
  var distance: Double { max(0, textHeight - viewport) }
  var body: some View {
    VStack {
      if prompting {
        GeometryReader { frame in
          TimelineView(.animation(minimumInterval: 1 / 30, paused: model.scriptStart == nil)) {
            time in
            let shift = model.scriptStart.map { time.date.timeIntervalSince($0) * model.speed } ?? 0
            Text(note.isEmpty ? "Write your script in Quick notes." : note)
              .font(.system(size: 23, weight: .medium)).lineSpacing(5)
              .frame(width: frame.size.width, alignment: .leading).fixedSize(
                horizontal: false, vertical: true
              )
              .background(
                GeometryReader { proxy in
                  Color.clear.onAppear { textHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, size in textHeight = size }
                }
              )
              .offset(y: -min(model.scriptOffset + shift, max(0, textHeight - frame.size.height)))
              .onChange(of: model.scriptOffset + shift >= distance) { _, reached in
                if reached && model.scriptStart != nil {
                  model.scriptOffset = distance
                  model.scriptStart = nil
                }
              }
          }
          .onChange(of: frame.size.height, initial: true) { _, height in viewport = height }
        }.clipped()
        HStack {
          Button(
            model.scriptStart == nil
              ? (model.scriptOffset >= distance && distance > 0 ? "Replay" : "Read") : "Pause"
          ) {
            if model.scriptStart == nil {
              if model.scriptOffset >= distance { model.scriptOffset = 0 }
              model.scriptStart = Date()
            } else {
              model.pauseScript()
            }
          }.buttonStyle(Chip(selected: true)).frame(width: 80).disabled(distance == 0)
          Button("Reset") {
            model.scriptStart = nil
            model.scriptOffset = 0
          }.buttonStyle(Chip()).frame(width: 80)
          Text("Speed")
          Slider(
            value: Binding(
              get: { model.speed },
              set: { speed in
                let active = model.scriptStart != nil
                model.pauseScript()
                model.speed = speed
                if active { model.scriptStart = Date() }
              }), in: 8...90)
        }
      } else {
        TextEditor(text: $note).scrollContentBackground(.hidden).padding(8)
          .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
          .onChange(of: note) { _, value in
            model.scriptOffset = 0
            if value.count > 50000 { note = String(value.prefix(50000)) }
          }
        Text("Saved locally · Open Prompter to read this note").font(.caption).foregroundStyle(
          secondaryInk)
      }
    }.onChange(of: distance) { _, limit in
      if prompting && model.scriptOffset >= limit {
        model.scriptStart = nil
        model.scriptOffset = limit
      }
    }.onDisappear { if prompting { model.pauseScript() } }
  }
}

struct SnippetView: View {
  @ObservedObject var model: Workbench
  @State var key = ""
  @State var value = ""
  var body: some View {
    VStack {
      HStack {
        TextField("Shortcut", text: $key).frame(width: 110)
        TextField("Expansion", text: $value)
        Button(model.snippets[key] == nil ? "Add" : "Replace") {
          model.snippets[key] = value
          key = ""
          value = ""
        }.disabled(key.isEmpty || value.isEmpty || key.count > 36 || value.count > 8000)
          .foregroundStyle(peach)
      }
      Text("Use ⌃⌥K, type the shortcut and press Return to copy. Paste with ⌘V.")
        .font(.caption).foregroundStyle(secondaryInk)
      if model.snippets.isEmpty {
        Spacer()
        EmptyTool(
          symbol: "text.quote", title: "No snippets yet",
          detail: "Try “sig” for a signature or “intro” for a greeting.")
        Spacer()
      } else {
        ScrollView {
          ForEach(model.snippets.keys.sorted(), id: \.self) { name in
            HStack {
              Button(name) { ClipboardStore.copy(model.snippets[name] ?? "") }.foregroundStyle(
                peach)
              Text(model.snippets[name] ?? "").lineLimit(1)
              Spacer()
              Button("Delete") { model.snippets[name] = nil }
            }.padding(6)
          }
        }
      }
    }
  }

}

struct FocusWeek {
  let days: [Date]
  let counts: [Int]
  let streak: Int
  init(_ dates: [Date], now: Date, calendar: Calendar = .current) {
    let today = calendar.startOfDay(for: now)
    let byDay = Dictionary(grouping: dates, by: calendar.startOfDay)
    days = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    counts = days.map { byDay[$0]?.count ?? 0 }
    var n = 0
    var d = byDay[today] == nil ? calendar.date(byAdding: .day, value: -1, to: today) : today
    while let day = d, byDay[day] != nil {
      n += 1
      d = calendar.date(byAdding: .day, value: -1, to: day)
    }
    streak = n
  }
}

struct ProgressViewPanel: View {
  @ObservedObject var state: OrbitState
  @ObservedObject var model: Workbench
  var body: some View {
    let week = FocusWeek(state.completions, now: Date())
    VStack(spacing: 14) {
      HStack {
        TimelineView(.periodic(from: Date(), by: model.started == nil ? 3600 : 0.1)) { tick in
          let elapsed = model.elapsed + (model.started.map { tick.date.timeIntervalSince($0) } ?? 0)
          Text(timeString(max(0, Int(elapsed)))).font(.title.monospacedDigit()).frame(width: 160)
        }.id(model.started)
        Button(model.started == nil ? "Start" : "Pause") {
          if let date = model.started {
            model.elapsed += Date().timeIntervalSince(date)
            model.started = nil
          } else {
            model.started = Date()
          }
        }.buttonStyle(Chip(selected: true))
        Button("Reset") {
          model.started = nil
          model.elapsed = 0
        }.buttonStyle(Chip())
      }
      HStack {
        Text("Focus sessions · last 7 days")
        Spacer()
        Text("\(week.streak) day streak").foregroundStyle(peach)
      }
      HStack(alignment: .bottom) {
        ForEach(week.days.indices, id: \.self) { i in
          VStack {
            Text("\(week.counts[i])")
            Capsule().fill(peach.opacity(week.counts[i] == 0 ? 0.2 : 0.9))
              .frame(
                width: 22,
                height: 4 + 60 * CGFloat(week.counts[i]) / CGFloat(max(1, week.counts.max() ?? 1)))
            Text(week.days[i], format: .dateTime.weekday(.abbreviated)).foregroundStyle(
              secondaryInk)
          }.frame(maxWidth: .infinity)
        }
      }
    }
  }
}

struct Agenda: View {
  let reminders: Bool
  @State var store = EKEventStore()
  @State var lines = [String]()
  @State var connected = false
  @State var title = ""
  @State var message = ""
  @State var due = Date().addingTimeInterval(3600)
  @State var includeDue = false
  var body: some View {
    VStack {
      if connected {
        if reminders {
          HStack {
            TextField("New reminder", text: $title)
            Toggle("Due", isOn: $includeDue)
            if includeDue { DatePicker("", selection: $due).labelsHidden() }
            Button("Add") { add() }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
              .foregroundStyle(peach)
          }
        }
        HStack {
          Text(reminders ? "Open reminders" : "Next seven days").foregroundStyle(secondaryInk)
          Spacer()
          Button("Refresh") { load() }.foregroundStyle(peach)
        }
        ScrollView {
          ForEach(lines.indices, id: \.self) { index in
            Text(lines[index]).frame(maxWidth: .infinity, alignment: .leading).padding(6)
          }
        }
      } else {
        EmptyTool(
          symbol: reminders ? "list.bullet.circle" : "calendar",
          title: reminders ? "Reminders" : "The week ahead",
          detail: reminders
            ? "See open reminders and add a task to your default list."
            : "Connect Calendar to see your next seven days of events.")
        Button(reminders ? "Connect Reminders" : "Show upcoming events") {
          Task {
            do {
              if reminders {
                connected = try await store.requestFullAccessToReminders()
              } else {
                connected = try await store.requestFullAccessToEvents()
              }
              if connected { load() } else { message = "Enable access in Privacy & Security." }
            } catch { message = error.localizedDescription }
          }
        }.buttonStyle(Chip(selected: true)).frame(width: 210)
      }
      Text(message).font(.caption)
    }
  }
  func add() {
    guard let list = store.defaultCalendarForNewReminders() else {
      message = "Set a default reminders list first."
      return
    }
    let item = EKReminder(eventStore: store)
    item.title = title
    item.calendar = list
    if includeDue {
      item.dueDateComponents = Calendar.current.dateComponents(
        [.year, .month, .day, .hour, .minute], from: due)
    }
    do {
      try store.save(item, commit: true)
      title = ""
      load()
    } catch { message = error.localizedDescription }
  }
  func load() {
    message = ""
    if reminders {
      let query = store.predicateForIncompleteReminders(
        withDueDateStarting: nil, ending: nil, calendars: nil)
      store.fetchReminders(matching: query) { items in
        let rows = (items ?? []).sorted {
          ($0.dueDateComponents?.date ?? .distantFuture)
            < ($1.dueDateComponents?.date ?? .distantFuture)
        }.prefix(100).map {
          (($0.dueDateComponents?.date?.formatted()).map { $0 + "  ·  " } ?? "") + ($0.title ?? "")
        }
        DispatchQueue.main.async {
          lines = rows
          message = rows.isEmpty ? "No open reminders" : ""
        }
      }
    } else {
      let now = Date()
      let query = store.predicateForEvents(
        withStart: now, end: now.addingTimeInterval(604800), calendars: nil)
      lines = store.events(matching: query).sorted { $0.startDate < $1.startDate }
        .prefix(100).map { $0.startDate.formatted() + "  ·  " + ($0.title ?? "") }
      if lines.isEmpty { message = "No upcoming events" }
    }
  }
}
