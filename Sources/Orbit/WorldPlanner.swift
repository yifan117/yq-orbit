import SwiftUI

enum WorldTime {
  static let maxZones = 12
  static let choices = Array(Set(TimeZone.knownTimeZoneIdentifiers + ["UTC"]).subtracting(["GMT"])).sorted()
  static func zones(_ saved: String, home: TimeZone) -> [String] {
    var seen = Set([home.identifier == "GMT" ? "UTC" : home.identifier])
    return saved.split(separator: "|").map { $0 == "GMT" ? "UTC" : String($0) }.filter {
      choices.contains($0) && seen.insert($0).inserted
    }.prefix(maxZones).map { $0 }
  }

  static func label(_ id: String) -> String {
    String(id.split(separator: "/").last ?? "").replacingOccurrences(of: "_", with: " ")
  }

  // Absolute minutes within the home day distinguish both occurrences of a repeated hour.
  static func bounds(_ date: Date, home: TimeZone) -> ClosedRange<Date> {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = home
    let start = cal.startOfDay(for: date)
    let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
    return start...max(start, end.addingTimeInterval(-60))
  }

  static func offset(_ seconds: Int) -> String {
    let minutes = abs(seconds / 60)
    return String(format: "%@%02d:%02d", seconds < 0 ? "−" : "+", minutes / 60, minutes % 60)
  }

  struct Row: Identifiable {
    let id: String
    let date: String
    let time: String
    let utc: String
    let daylight: Bool
    var summary: String { "\(WorldTime.label(id)) · \(date) · \(time) (\(utc))" }
  }
  static func rows(_ zones: [TimeZone], at date: Date, military: Bool) -> [Row] {
    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.dateFormat = "EEE d MMM yyyy"
    let clock = DateFormatter()
    clock.locale = stamp.locale
    clock.dateFormat = military ? "HH:mm" : "h:mm a"
    var calendar = Calendar(identifier: .gregorian)
    return zones.map { zone in
      stamp.timeZone = zone
      clock.timeZone = zone
      calendar.timeZone = zone
      let hour = calendar.component(.hour, from: date)
      return Row(id: zone.identifier == "GMT" ? "UTC" : zone.identifier, date: stamp.string(from: date), time: clock.string(from: date),
        utc: "UTC" + offset(zone.secondsFromGMT(for: date)), daylight: (7..<19).contains(hour))
    }
  }
}

@MainActor final class PlannerDraft: ObservableObject {
  @Published var instant: Date?
}

struct WorldPlanner: View {
  @AppStorage("world.locations") private var saved = "UTC|Europe/London|America/New_York|Asia/Tokyo"
  @AppStorage("world.military") private var military = true
  @ObservedObject var draft: PlannerDraft
  @State private var searching = false
  @State private var query = ""
  private var home: TimeZone { .current }
  private var homeID: String { home.identifier == "GMT" ? "UTC" : home.identifier }
  private var pins: [String] { WorldTime.zones(saved, home: home) }
  private var matches: [String] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "_")
    let excluded = Set(pins + [homeID])
    return WorldTime.choices.filter { !excluded.contains($0) && (term.isEmpty || $0.localizedCaseInsensitiveContains(term)) }
  }

  var body: some View {
    if searching {
      VStack {
        HStack {
          TextField("Search time zones, e.g. New York", text: $query)
            .textFieldStyle(.roundedBorder).onSubmit { if let id = matches.first { add(id) } }
          Button("Cancel") { searching = false }.foregroundStyle(peach)
        }
        let results = matches
        ScrollView {
          LazyVStack(alignment: .leading) {
            if results.isEmpty { Text("No matching time zone").foregroundStyle(secondaryInk) }
            ForEach(results, id: \.self) { id in
              Button { add(id) } label: {
                Label(id.replacingOccurrences(of: "_", with: " "), systemImage: "plus.circle")
                  .frame(maxWidth: .infinity, alignment: .leading).padding(6).contentShape(Rectangle())
              }.orbitHover()
            }
          }
        }
      }
    } else {
      TimelineView(.everyMinute) { context in
        let instant = draft.instant ?? context.date
        let bounds = WorldTime.bounds(instant, home: home)
        let others = pins
        let rows = WorldTime.rows([home] + others.compactMap(TimeZone.init(identifier:)), at: instant, military: military)
        VStack(spacing: 8) {
          HStack {
            DatePicker("Local time", selection: Binding(get: { instant }, set: { draft.instant = $0 }),
              displayedComponents: [.date, .hourAndMinute]).labelsHidden().datePickerStyle(.field)
            Button("Now") { draft.instant = nil }.foregroundStyle(peach).disabled(draft.instant == nil)
            Spacer()
            Button(military ? "24 h" : "12 h") { military.toggle() }.help("Switch hour format")
            Button("Add city") { query = ""; searching = true }.foregroundStyle(peach)
              .disabled(others.count >= WorldTime.maxZones)
          }
          HStack {
            Text("00").foregroundStyle(secondaryInk)
            Slider(value: Binding(get: { bounds.clampedMinutes(instant) }, set: { minutes in
              draft.instant = bounds.lowerBound.addingTimeInterval(minutes.rounded() * 60)
            }), in: 0...max(1, bounds.clampedMinutes(bounds.upperBound)))
              .accessibilityLabel("Minute of local day")
            Text("24").foregroundStyle(secondaryInk)
          }.font(.caption.monospacedDigit())
          ScrollView {
            VStack(spacing: 4) {
              ForEach(rows) { row in
                HStack(spacing: 7) {
                  Image(systemName: row.daylight ? "sun.max.fill" : "moon.fill")
                    .foregroundStyle(row.daylight ? peach : secondaryInk).frame(width: 16)
                  Text(WorldTime.label(row.id)).lineLimit(1).help(row.id)
                  Spacer(minLength: 2)
                  Text(row.utc).font(.caption).foregroundStyle(secondaryInk)
                  Text(row.date).font(.caption).frame(width: 102)
                  Text(row.time).font(.headline).frame(width: 78, alignment: .trailing)
                  if row.id == homeID {
                    Image(systemName: "house").frame(width: 20).accessibilityLabel("Local time")
                  } else {
                    Menu {
                      Button("Move to top") { saved = ([row.id] + others.filter { $0 != row.id }).joined(separator: "|") }
                      Button("Remove") { saved = others.filter { $0 != row.id }.joined(separator: "|") }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton)
                      .menuIndicator(.hidden).frame(width: 20).accessibilityLabel("Manage " + row.id)
                  }
                }.monospacedDigit().padding(.horizontal, 8).frame(height: 31)
                  .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
              }
            }
          }
          HStack {
            Text(draft.instant == nil ? "Live · local time first" : "Planning · local time first").foregroundStyle(secondaryInk)
            Spacer()
            Button("Copy all times") { ClipboardStore.copy(rows.map(\.summary).joined(separator: "\n")) }.foregroundStyle(peach)
          }
        }
      }
    }
  }
  private func add(_ id: String) {
    guard matches.contains(id), pins.count < WorldTime.maxZones else { return }
    saved = (pins + [id]).joined(separator: "|")
    searching = false
  }
}

private extension ClosedRange where Bound == Date {
  func clampedMinutes(_ date: Date) -> Double {
    floor(Swift.min(upperBound, Swift.max(lowerBound, date)).timeIntervalSince(lowerBound) / 60)
  }
}
