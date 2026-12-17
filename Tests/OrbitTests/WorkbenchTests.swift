import Foundation
import Testing
@testable import Orbit

struct WorkbenchTests {
  @MainActor @Test func searchPinAndReopen() {
    let state = OrbitState()
    for (keyword, tool) in [("timezone", Tool.world), ("diff", .compare), ("percent", .math), ("json", .developer), ("deduplicate", .cleanup)] {
      #expect(Tool.matches(keyword).contains(tool))
      let action = QuickAction.catalog.first { $0.tool == tool }!
      state.quickActionIDs = [action.id]
      state.perform(action, reduceMotion: true)
      #expect(state.tab == .tools && state.tool == tool && action.opensPage)
      #expect(state.isSelected(action))
    }
  }

  @Test func savedZones() {
    let home = TimeZone(identifier: "Australia/Sydney")!
    #expect(WorldTime.zones("UTC|bad|UTC|Asia/Tokyo|Australia/Sydney", home: home) == ["UTC","Asia/Tokyo"])
    #expect(WorldTime.zones("", home: home).isEmpty)
    #expect(WorldTime.zones(WorldTime.choices.joined(separator: "|"), home: home).count == 12)
    #expect(WorldTime.label("America/Argentina/Buenos_Aires") == "Buenos Aires")
  }

  @Test func daylightSaving() {
    let zone = TimeZone(identifier: "America/New_York")!
    for (day, hours) in [("2026-03-08", 23), ("2026-11-01", 25), ("2026-12-02", 24)] {
      let date = ISO8601DateFormatter().date(from: day + "T12:00:00Z")!
      let bounds = WorldTime.bounds(date, home: zone)
      #expect(bounds.upperBound.timeIntervalSince(bounds.lowerBound) == Double(hours * 3600 - 60))
    }
    let first = ISO8601DateFormatter().date(from: "2026-11-01T05:30:00Z")!
    let repeated = [first, first.addingTimeInterval(3600)].map { WorldTime.rows([zone], at: $0, military: true)[0] }
    #expect(repeated.map(\.time) == ["01:30", "01:30"])
    #expect(repeated.map(\.utc) == ["UTC−04:00", "UTC−05:00"])
  }

  @Test func dateLineAndQuarterHour() {
    let zones = ["Pacific/Kiritimati", "Pacific/Honolulu", "Asia/Kathmandu"].map { TimeZone(identifier: $0)! }
    let date = ISO8601DateFormatter().date(from: "2026-12-31T18:30:00Z")!
    let rows = WorldTime.rows(zones, at: date, military: false)
    #expect(rows[0].date.contains("2027") && rows[1].date.contains("2026"))
    #expect(rows[2].utc == "UTC+05:45")
    #expect(rows[2].summary.contains("Kathmandu") && rows[2].summary.contains("12:15"))
  }

  @Test func formulas() {
    let cases = [
      "2 + 3 × 4": "14", "2*(3+4)": "14", "-(4+5)": "-9", "0.1+0.2": "0.3",
      "10% of 120": "12", "100+10%": "110", "120 - 15%": "102", "2k ÷ 4": "500",
      "1 mi in km": "1.609344 km", "10 in to cm": "25.4 cm", "2.5 h to min": "150 min",
      "1000 ml in l": "1 l", "2 lb to g": "907.18474 g", "5% * 200": "10", "0.05 * 10": "0.5"
    ]
    for (source, answer) in cases {
      let result = PadMath.lines(source)
      #expect(result.first?.text == answer, "\(source) produced \(result)")
    }
  }
  @Test func referencesAndEditing() {
    let sheet = "# Cost\nbase = 12.50\nannual = base * 12\nannual - 15% # offer\nline2 + ans"
    #expect(PadMath.lines(sheet).map(\.text) == ["12.5","150","127.5","140"])
    #expect(PadMath.lines(sheet.replacingOccurrences(of: "12.50", with: "10")).last?.text == "112")
    #expect(PadMath.lines("x = 1\nx = 3/0\nx + 1\nans").map(\.error) == [false,true,true,true])
  }
  @Test func rejectInvalidMath() {
    for bad in ["1/0", "unknown", "1..2", ".", "2 3", "1 +", "x=", "1e6", "2 kg in m",
      "ans", "12 + ()", "line1 = 2", "3 * 2;", "foo(1)", "1$",
      String(repeating: "(", count: 50) + "2", String(repeating: "a", count: 9000),
      String(repeating: "1\n", count: 120)] {
      #expect(PadMath.lines(bad).first?.error == true, "\(bad.prefix(50))")
    }
  }
  @Test func cleanupOrderAndUnicode() throws {
    let string = "  café  \r\nCafé\ncafé\n \n"
    #expect(try TextStep.apply(TextStep.defaults, to: string) == "café\nCafé")
    #expect(try TextStep.apply([.lower] + TextStep.defaults + [.accents], to: string) == "cafe")
    #expect(try TextStep.apply([.unique,.trim], to: " a\n a \n") == "a\na")
    #expect(try TextStep.apply([.ascending, .number], to: "b2\nb10\nb1") == "1. b1\n2. b2\n3. b10")
    #expect(try TextStep.apply([.spaces, .join], to: "   foo   bar\nbaz") == "foo bar baz")
    #expect(try TextStep.apply([], to: string) == string)
    for step in TextStep.allCases {
      #expect(try !TextStep.apply([step], to: "One\nTwo").isEmpty)
    }
  }
  @Test func recipeRoundTripAndBounds() throws {
    let recipe = TextRecipe(name: "QA", steps: TextStep.defaults)
    #expect(TextRecipe.decode(try JSONEncoder().encode([recipe])) == [recipe])
    #expect(TextRecipe.decode(try JSONEncoder().encode([recipe,recipe])).isEmpty)
    #expect(TextRecipe.decode(Data([0,1,2])).isEmpty)
    #expect(throws: TransformError.self) { try TextStep.apply(Array(repeating: .number, count: 13), to: "a") }
    #expect(throws: TransformError.self) { try TextStep.apply([.trim], to: String(repeating: "\n", count: 5002)) }
    #expect(throws: TransformError.self) { try TextStep.apply([.trim], to: String(repeating: "a", count: 65537)) }
  }
  @Test func jsonKeepsTokens() throws {
    let source = #"{"n":12345678901234567890123456,"x":"a,  \"b\": 12","n":[true,false,null,{},[]],"z":1.000e3}"#
    let formatted = try DeveloperAction.pretty.run(source)
    #expect(formatted.contains("\n  \"n\": 12345678901234567890123456"))
    #expect(try DeveloperAction.compact.run(formatted) == source)
    #expect(try DeveloperAction.pretty.run(formatted) == formatted)
    #expect(try DeveloperAction.detect.run("[1,2]") == "[\n  1,\n  2\n]")
    for value in ["{oops}", "]", "[1,]", "[1 2]", "\"", String(repeating: "[", count: 65)] {
      #expect(throws: TransformError.self) { try DeveloperAction.pretty.run(value) }
    }
  }
  @Test func textRoundTrips() throws {
    for value in ["hello 🌏", "é", "👋🏽\n分", "a+b=/ ?", "  a\tb  ", "e\u{301}"] {
      #expect(try DeveloperAction.unbase64.run(DeveloperAction.base64.run(value)) == value)
      #expect(try DeveloperAction.unurl.run(DeveloperAction.url.run(value)) == value)
    }
    #expect(try DeveloperAction.url.run("a+b c") == "a%2Bb%20c")
    #expect(try DeveloperAction.detect.run("SGVsbG8=") == "Hello")
    #expect(try DeveloperAction.detect.run("a%20b") == "a b")
    #expect(throws: TransformError.self) { try DeveloperAction.unurl.run("%GG") }
    #expect(throws: TransformError.self) { try DeveloperAction.unbase64.run("/w==") }
    #expect(throws: TransformError.self) { try DeveloperAction.pretty.run(String(repeating: "a", count: 65537)) }
  }
  @Test func hashesAndIds() throws {
    #expect(try DeveloperAction.hash.run("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(try DeveloperAction.hash512.run("abc").hasPrefix("ddaf35a193617aba"))
    let ids = DeveloperAction.identifiers(111).split(separator: "\n").compactMap { UUID(uuidString: String($0)) }
    #expect(Set(ids).count == 100)
    #expect(ids.allSatisfy { $0.uuid.6 >> 4 == 4 })
  }
  @Test func timestamps() throws {
    #expect(try DeveloperAction.detect.run("1609459200").hasPrefix("2021-01-01T00:00:00.000Z"))
    #expect(try DeveloperAction.detect.run("1609459200123").hasPrefix("2021-01-01T00:00:00.123Z"))
    #expect(try DeveloperAction.detect.run("2021-01-01T11:00:00+11:00") == "1609459200")
    #expect(try DeveloperAction.iso.run("2021-01-01T00:00:00.123Z") == "1609459200123 ms")
    #expect(throws: TransformError.self) { try DeveloperAction.iso.run("2026-02-30T00:00:00Z") }
    #expect(throws: TransformError.self) { try DeveloperAction.unix.run("123456789012") }
  }
  @Test func offThreadPreview() async throws {
    let preview = TextConversion(input: "a\na\nb", steps: [.unique,.upper])
    let result = await preview.run()
    #expect(try result.get() == "A\nB")
  }

  @Test func canonicalUTC() {
    let local = TimeZone(identifier: "UTC")!
    #expect(WorldTime.zones("GMT|UTC", home: local).isEmpty)
    let zones = WorldTime.zones("UTC|GMT", home: TimeZone(identifier: "Asia/Tokyo")!)
    #expect(zones == ["UTC"])
    #expect(WorldTime.rows([local], at: Date(), military: true).map(\.id) == zones)
  }

  @Test func hashRefreshUsesExactBytes() throws {
    let a = TextConversion(input: "é", steps: [], action: .hash)
    let b = TextConversion(input: "e\u{301}", steps: [], action: .hash)
    #expect(a != b)
    #expect(try DeveloperAction.hash.run(a.input) != DeveloperAction.hash.run(b.input))
  }

  @Test func diffPreservesBothInputs() throws {
    let texts = ["", "a", "a\n", "a\nb", "b\na", "b\nb", "\n", "🌏\nc", " café ", "a\nb\nc"]
    for a in texts {
      for b in texts {
        let diff = try TextComparison(a, b)
        #expect(diff.rows.filter { $0.kind != .removed }.map(\.text).joined(separator: "\n") == b)
        #expect(diff.rows.filter { $0.kind != .added }.map(\.text).joined(separator: "\n") == a)
      }
    }
    let diff = try TextComparison("1\r\nCat", "1\nCut")
    #expect(diff.removed == 1 && diff.added == 1)
    #expect(diff.rows.last?.marked.change == "u")
    let inserted = try TextComparison("Publish today", "Review feedback\nPublish tomorrow")
    #expect(inserted.rows[1].counterpart == nil)
    #expect(inserted.rows.last?.marked.change == "morrow")
    #expect(diff.summary == "  1\n- Cat\n+ Cut")
    #expect(throws: TransformError.self) { try TextComparison("", String(repeating: "\n", count: 500)) }
    #expect(throws: TransformError.self) { try TextComparison(String(repeating: "a", count: 32769), "") }
  }

  @MainActor @Test func editingInvalidatesComparison() async {
    let pair = CompareDraft()
    pair.left = "hello"
    pair.right = "hello!"
    await pair.compare()
    #expect(pair.result?.added == 1)
    pair.left = "hello!"
    #expect(pair.result == nil)
    await pair.compare()
    #expect(pair.result?.added == 0)
  }
}
