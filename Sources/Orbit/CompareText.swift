import SwiftUI

struct TextComparison {
  struct Row {
    enum Kind: String { case same = " ", removed = "-", added = "+" }
    let kind: Kind
    let left: Int?
    let right: Int?
    let text: String
    var counterpart: String?
    var marked: (prefix: String, change: String, suffix: String) {
      guard let counterpart else { return (text, "", "") }
      let a = Array(text), b = Array(counterpart)
      var first = 0, last = 0
      while first < min(a.count, b.count), a[first] == b[first] { first += 1 }
      while last < min(a.count, b.count) - first, a[a.count-last-1] == b[b.count-last-1] { last += 1 }
      return (String(a.prefix(first)), String(a[first..<(a.count-last)]), String(a.suffix(last)))
    }
  }
  let rows: [Row]
  var added: Int { rows.filter { $0.kind == .added }.count }
  var removed: Int { rows.filter { $0.kind == .removed }.count }
  var summary: String { rows.map { $0.kind.rawValue + " " + $0.text }.joined(separator: "\n") }

  // Prefer a nearby edit with a matching prefix or suffix over an unrelated insertion.
  // Bound the search so replacing a full document does not require a similarity matrix.
  private static func pairs(_ a: [String], _ b: [String], _ old: Range<Int>, _ new: Range<Int>) -> [Int: Int] {
    var result = [Int: Int]()
    var next = new.lowerBound
    for i in old where next < new.upperBound {
      let end = min(new.upperBound, next + 5)
      var chosen = next, best = 0
      for j in next..<end {
        let prefix = zip(a[i].utf8.prefix(48), b[j].utf8.prefix(48)).prefix(while: ==).count
        let suffix = zip(a[i].utf8.suffix(48).reversed(), b[j].utf8.suffix(48).reversed()).prefix(while: ==).count
        let score = prefix + suffix
        if score > best { best = score; chosen = j }
      }
      if best == 0 && old.upperBound - i > new.upperBound - next { continue }
      result[i] = chosen
      next = chosen + 1
    }
    return result
  }

  init(_ original: String, _ revision: String) throws {
    func lines(_ text: String) throws -> [String] {
      guard text.utf8.count <= 32768 else { throw TransformError("Use up to 32 KiB per side.") }
      let result = text.isEmpty ? [] : text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      guard result.count <= 500 else { throw TransformError("Use up to 500 lines per side.") }
      return result.map(String.init)
    }
    let a = try lines(original), b = try lines(revision)
    // Intern lines first to keep repeated comparisons independent of line length.
    var ids = [Data: Int]()
    func token(_ string: String) -> Int {
      let data = Data(string.utf8)
      if let old = ids[data] { return old }
      let id = ids.count
      ids[data] = id
      return id
    }
    let left = a.map(token), right = b.map(token)
    let diff = right.difference(from: left)
    var minus = Set<Int>(), plus = Set<Int>()
    for edit in diff {
      switch edit {
      case .remove(let index, _, _): minus.insert(index)
      case .insert(let index, _, _): plus.insert(index)
      }
    }
    var i = 0, j = 0, output = [Row]()
    while i < a.count || j < b.count {
      let x = i, y = j
      while minus.contains(i) { i += 1 }
      while plus.contains(j) { j += 1 }
      if x == i, y == j {
        guard i < a.count, j < b.count, left[i] == right[j] else { throw TransformError("Unable to match lines.") }
        output.append(Row(kind: .same, left: i+1, right: j+1, text: a[i]))
        i += 1
        j += 1
      } else {
        let paired = Self.pairs(a, b, x..<i, y..<j)
        let originals = Dictionary(uniqueKeysWithValues: paired.map { ($1, $0) })
        for index in x..<i {
          output.append(Row(kind: .removed, left: index+1, right: nil, text: a[index],
            counterpart: paired[index].map { b[$0] }))
        }
        for index in y..<j {
          output.append(Row(kind: .added, left: nil, right: index+1, text: b[index],
            counterpart: originals[index].map { a[$0] }))
        }
      }
    }
    rows = output
  }
}

@MainActor final class CompareDraft: ObservableObject {
  @Published var left = "" { didSet { reset() } }
  @Published var right = "" { didSet { reset() } }
  @Published var result: TextComparison?
  @Published var message: String?
  @Published var working = false
  private var revision = UUID()
  private func reset() {
    revision = UUID()
    working = false
    result = nil
    message = nil
  }
  func compare() async {
    let a = left, b = right, id = revision
    working = true
    let result = await Task.detached(priority: .userInitiated) { Result { try TextComparison(a, b) } }.value
    guard revision == id else { return }
    working = false
    switch result {
    case .failure(let error): message = (error as? TransformError)?.message ?? "Could not compare."
    case .success(let comparison): self.result = comparison
    }
  }
}

struct ComparePanel: View {
  @ObservedObject var draft: CompareDraft
  @State private var changesOnly = false
  var body: some View {
    VStack(spacing: 9) {
      if let diff = draft.result {
        HStack {
          Button("Edit texts") { draft.result = nil }.foregroundStyle(peach)
          Spacer()
          Text("+\(diff.added)  −\(diff.removed)").monospacedDigit()
          Toggle("Changes only", isOn: $changesOnly).toggleStyle(.checkbox)
          Button("Copy diff") { ClipboardStore.copy(diff.summary) }.foregroundStyle(peach)
        }
        if diff.added + diff.removed == 0 {
          Spacer()
          Label("No line changes", systemImage: "checkmark.circle").foregroundStyle(peach)
          Spacer()
        } else {
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(diff.rows.indices, id: \.self) { i in
                let row = diff.rows[i]
                if !changesOnly || row.kind != .same { line(row) }
              }
            }
          }
        }
      } else {
        HStack {
          Text("Original").foregroundStyle(secondaryInk)
          Spacer()
          Button("Swap") {
            let old = draft.left
            draft.left = draft.right
            draft.right = old
          }.foregroundStyle(peach)
          Spacer()
          Text("Revision").foregroundStyle(secondaryInk)
        }
        HStack {
          LocalEditor(text: $draft.left, hint: "Before", label: "Original")
          LocalEditor(text: $draft.right, hint: "After", label: "Revision")
        }
        HStack {
          Button("Clear") { draft.left = ""; draft.right = "" }
          Spacer()
          Text(draft.message ?? "Line endings are normalised.").foregroundStyle(secondaryInk).font(.caption)
          Button(draft.working ? "Working…" : "Compare") { Task { await draft.compare() } }
            .disabled(draft.working || (draft.left.isEmpty && draft.right.isEmpty)).foregroundStyle(peach)
        }
      }
    }
  }

  private func line(_ row: TextComparison.Row) -> some View {
    let ink: Color = row.kind == .removed ? .pink : row.kind == .added ? .mint : secondaryInk
    let marked = row.marked
    return HStack(alignment: .top, spacing: 5) {
      Text(row.left.map(String.init) ?? "").frame(width: 26)
      Text(row.right.map(String.init) ?? "").frame(width: 26)
      Text(row.kind.rawValue)
      (Text(verbatim: marked.prefix) + Text(verbatim: marked.change).bold().underline()
        + Text(verbatim: marked.suffix)).textSelection(.enabled)
      Spacer(minLength: 0)
    }.font(.system(size: 12, design: .monospaced)).foregroundStyle(ink)
      .padding(4).background(ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
  }
}
