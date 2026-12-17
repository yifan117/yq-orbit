import SwiftUI

// Preserve straight quotes, literal dashes and indentation when typing code.
private struct PlainInput: NSViewRepresentable {
  @Binding var text: String
  let label: String

  final class Coordinator: NSObject, NSTextViewDelegate {
    var binding: Binding<String>
    init(_ binding: Binding<String>) { self.binding = binding }
    func textDidChange(_ notification: Notification) {
      if let view = notification.object as? NSTextView { binding.wrappedValue = view.string }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator($text) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.drawsBackground = false
    scroll.autohidesScrollers = true
    guard let view = scroll.documentView as? NSTextView else { return scroll }
    view.drawsBackground = false
    view.isRichText = false
    view.importsGraphics = false
    view.allowsUndo = true
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.isAutomaticLinkDetectionEnabled = false
    view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    view.textColor = .white
    view.insertionPointColor = .white
    view.textContainerInset = NSSize(width: 4, height: 9)
    view.setAccessibilityLabel(label)
    view.delegate = context.coordinator
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.binding = $text
    if let view = scroll.documentView as? NSTextView, !view.string.utf8.elementsEqual(text.utf8) {
      view.breakUndoCoalescing()
      view.undoManager?.removeAllActions(withTarget: view)
      view.string = text
    }
  }
}

struct LocalEditor: View {
  @Binding var text: String
  let hint: String
  let label: String
  var body: some View {
    PlainInput(text: $text, label: label)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .topLeading) {
        if text.isEmpty {
          Text(hint).font(.system(size: 13, design: .monospaced)).foregroundStyle(secondaryInk)
            .padding(9).allowsHitTesting(false)
        }
      }.background(.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 10))
  }
}

struct TextConversion: Equatable, Sendable {
  let input: String
  let steps: [TextStep]
  var action: DeveloperAction?
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.action == rhs.action && lhs.steps == rhs.steps && lhs.input.utf8.elementsEqual(rhs.input.utf8)
  }
  func run() async -> Result<String, TransformError> {
    let job = Task.detached(priority: .userInitiated) { () -> Result<String, TransformError> in
      do {
        try Task.checkCancellation()
        return .success(try action?.run(input) ?? TextStep.apply(steps, to: input))
      } catch let error as TransformError { return .failure(error) }
      catch { return .failure(TransformError("Cancelled")) }
    }
    return await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
  }
}

private struct PreviewPanel: View {
  @Binding var input: String
  var steps = [TextStep]()
  var action: DeveloperAction?
  let hint: String
  @State private var finished: TextConversion?
  @State private var result: Result<String, TransformError>?
  private var request: TextConversion { TextConversion(input: input, steps: steps, action: action) }
  private var ready: Result<String, TransformError>? { finished == request ? result : nil }
  var body: some View {
    VStack(spacing: 7) {
      HStack(spacing: 8) {
        LocalEditor(text: $input, hint: hint, label: "Source text")
        ScrollView {
          Group {
            if input.isEmpty { Text("Preview").foregroundStyle(secondaryInk) }
            else if let ready {
              switch ready {
              case .success(let string):
                if string.isEmpty { Text("Empty result").foregroundStyle(secondaryInk) }
                else { Text(verbatim: string).textSelection(.enabled) }
              case .failure(let error): Text(error.message).foregroundStyle(peach)
              }
            } else { Text("Working…").foregroundStyle(secondaryInk) }
          }.font(.system(size: 13, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
      }
      HStack {
        let value = ready.flatMap { try? $0.get() } ?? ""
        Button("Clear") { input = "" }.disabled(input.isEmpty)
        if action == .detect, input.utf8.count <= 65536,
          let inferred = DeveloperAction.guess(input.trimmingCharacters(in: .whitespacesAndNewlines)) {
          Text(inferred.rawValue).foregroundStyle(secondaryInk).lineLimit(1)
        } else {
          Text("\(input.utf8.count) bytes").foregroundStyle(secondaryInk)
        }
        Spacer()
        Button("Use result") { input = value }.disabled(value.isEmpty || value.utf8.count > 65536)
        Button("Copy result") { ClipboardStore.copy(value) }.foregroundStyle(peach).disabled(value.isEmpty)
      }
    }.task(id: request) {
      let snapshot = request
      guard !snapshot.input.isEmpty else { result = nil; finished = nil; return }
      do { try await Task.sleep(for: .milliseconds(95)) } catch { return }
      let response = await snapshot.run()
      guard !Task.isCancelled, snapshot == request else { return }
      result = response
      finished = snapshot
    }
  }
}

@MainActor final class DeveloperDraft: ObservableObject {
  @Published var input = ""
  @Published var action = DeveloperAction.detect
  @Published var count = 10
  @Published var ids = ""
}

struct DeveloperPanel: View {
  @ObservedObject var draft: DeveloperDraft
  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Picker("Conversion", selection: $draft.action) {
          ForEach(DeveloperAction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.menu).buttonStyle(.bordered).frame(width: 194)
        Spacer()
        Text("On this Mac · no uploads").foregroundStyle(secondaryInk).font(.caption)
      }
      if draft.action == .uuid {
        HStack {
          Stepper("\(draft.count) UUIDs", value: $draft.count, in: 1...100)
          Button("Generate") { draft.ids = DeveloperAction.identifiers(draft.count) }.buttonStyle(Chip(selected: true))
          Button("Copy all") { ClipboardStore.copy(draft.ids) }.buttonStyle(Chip()).disabled(draft.ids.isEmpty)
        }
        ScrollView {
          Text(draft.ids).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
        }.background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
      } else {
        PreviewPanel(input: $draft.input, action: draft.action,
          hint: draft.action == .detect ? "Paste JSON, a timestamp,\nBase64 or encoded text" : "Type or paste text here")
      }
    }
  }
}

@MainActor final class CleanupDraft: ObservableObject {
  @Published var input = ""
  @Published var steps = TextStep.defaults
}

struct CleanupPanel: View {
  @ObservedObject var draft: CleanupDraft
  @AppStorage("text.recipes") private var stored = Data()
  @State private var saving = false
  @State private var name = ""
  private var recipes: [TextRecipe] { TextRecipe.decode(stored) }
  private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func write(_ items: [TextRecipe]) {
    if let data = try? JSONEncoder().encode(items), TextRecipe.decode(data) == items { stored = data }
  }
  var body: some View {
    VStack(spacing: 8) {
      if saving {
        HStack {
          TextField("New recipe name", text: $name).textFieldStyle(.roundedBorder)
          Button("Cancel") { saving = false }
          Button("Save steps") {
            write(recipes + [TextRecipe(name: cleanName, steps: draft.steps)])
            saving = false
          }.foregroundStyle(peach).disabled(cleanName.isEmpty || cleanName.utf8.count > 60 ||
            recipes.contains(where: { $0.name == cleanName }) || draft.steps.isEmpty || recipes.count >= 20)
        }
      } else {
        HStack {
          Menu("Add step") {
            ForEach(TextStep.allCases, id: \.self) { step in
              Button(step.rawValue) { if draft.steps.count < TextStep.maxSteps { draft.steps.append(step) } }
            }
          }.menuStyle(.borderlessButton).fixedSize().disabled(draft.steps.count >= TextStep.maxSteps)
          Menu("Recipes") {
            Button("Clean list") { draft.steps = TextStep.defaults }
            Button("Alphabetical list") { draft.steps = TextStep.defaults + [.ascending, .number] }
            Button("Single paragraph") { draft.steps = [.spaces, .blank, .join] }
            Divider()
            ForEach(recipes, id: \.name) { recipe in
              Menu(recipe.name) {
                Button("Apply") { draft.steps = recipe.steps }
                Button("Delete recipe", role: .destructive) { write(recipes.filter { $0.name != recipe.name }) }
              }
            }
          }.menuStyle(.borderlessButton).fixedSize()
          Spacer()
          Button("Save recipe") { name = ""; saving = true }.disabled(draft.steps.isEmpty || recipes.count >= 20)
          Button("Reset") { draft.steps = [] }.disabled(draft.steps.isEmpty)
        }
      }
      ScrollView(.horizontal, showsIndicators: true) {
        HStack(spacing: 5) {
          if draft.steps.isEmpty { Text("Add steps to transform your text in order.").foregroundStyle(secondaryInk) }
          ForEach(draft.steps.indices, id: \.self) { index in
            let step = draft.steps[index]
            Menu("\(index + 1)  \(step.rawValue)") {
              Button("Move left") { move(index, by: -1) }.disabled(index == 0)
              Button("Move right") { move(index, by: 1) }.disabled(index + 1 == draft.steps.count)
              Button("Remove") { if draft.steps.indices.contains(index) { draft.steps.remove(at: index) } }
            }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 8).frame(height: 26)
              .background(peach.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
          }
        }
      }.frame(height: 32)
      PreviewPanel(input: $draft.input, steps: draft.steps, hint: "Paste a list or paragraph")
    }
  }
  private func move(_ i: Int, by delta: Int) {
    if draft.steps.indices.contains(i), draft.steps.indices.contains(i + delta) { draft.steps.swapAt(i, i + delta) }
  }
}
