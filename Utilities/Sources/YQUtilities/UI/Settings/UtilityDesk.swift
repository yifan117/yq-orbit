// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
import SwiftUI

enum UtilityPlace: Int, CaseIterable {
    case mine, tasks, find, library, access

    var symbol: String {
        ["square.grid.2x2", "square.stack", "magnifyingglass", "books.vertical", "lock.shield"][rawValue]
    }
}

enum UtilityTask: Int, CaseIterable {
    case calls, writing, files, capture, development, travel

    var symbol: String { ["video", "pencil.line", "folder", "viewfinder", "terminal", "suitcase"][rawValue] }

    var tools: [AppFeature] {
        switch self {
        case .calls: return [.mixer, .micMute, .cameraPreview, .soundOutputSwitcher]
        case .writing: return [.clipboardHistory, .textSnippets, .pastePlain, .scratchpad]
        case .files: return [.shelf, .finderCutPaste, .finderNewFile, .mediaTools]
        case .capture: return [.screenshot, .screenRecorder, .screenOCR, .colorPicker]
        case .development: return [.portManager, .killProcess, .homebrew, .scratchpad]
        case .travel: return [.bluetoothSleep, .monitorPower, .brightness, .audioPriority]
        }
    }

    var heading: String {
        ["Get ready for a call", "Write with less typing", "Organise your files",
         "Share what you see", "Work on a project", "Take your Mac out"][rawValue]
    }

    var missing: [AppFeature] { tools.filter { !$0.isAvailable && $0.installBlockedReason == nil } }
}

enum UtilityWords {
    // Compact navigation is separate from the longer translated catalogue text.
    static func labels(_ language: AppLanguage) -> [String] {
        let line: String
        switch language {
        case .enUS: line = "My tools|By task|Quick find|Video calls|Writing|Files|Capture|Development|Travel"
        case .de: line = "Meine Tools|Aufgaben|Schnellsuche|Videoanrufe|Schreiben|Dateien|Aufnahme|Entwicklung|Reisen"
        case .nl: line = "Mijn tools|Per taak|Snel zoeken|Videobellen|Schrijven|Bestanden|Opnemen|Ontwikkeling|Reizen"
        case .ptBR: line = "Minhas ferramentas|Por tarefa|Busca rápida|Videochamadas|Escrita|Arquivos|Captura|Desenvolvimento|Viagens"
        case .tr: line = "Araçlarım|Göreve göre|Hızlı bul|Görüntülü arama|Yazma|Dosyalar|Kayıt|Geliştirme|Seyahat"
        case .ru: line = "Мои инструменты|По задаче|Быстрый поиск|Видеозвонки|Текст|Файлы|Снимки|Разработка|Поездки"
        case .es: line = "Mis herramientas|Por tarea|Búsqueda rápida|Videollamadas|Escritura|Archivos|Captura|Desarrollo|Viajes"
        case .sk: line = "Moje nástroje|Podľa úloh|Rýchle hľadanie|Videohovory|Písanie|Súbory|Záznam|Vývoj|Cestovanie"
        case .cs: line = "Moje nástroje|Podle úkolů|Rychlé hledání|Videohovory|Psaní|Soubory|Záznam|Vývoj|Cestování"
        case .fr: line = "Mes outils|Par tâche|Recherche rapide|Appels vidéo|Écriture|Fichiers|Capture|Développement|Voyages"
        case .it: line = "I miei strumenti|Per attività|Ricerca rapida|Videochiamate|Scrittura|File|Acquisizione|Sviluppo|Viaggi"
        case .ja: line = "マイツール|目的別|クイック検索|ビデオ通話|執筆|ファイル|キャプチャ|開発|旅行"
        case .ko: line = "내 도구|작업별|빠른 검색|화상 통화|글쓰기|파일|캡처|개발|여행"
        case .uk: line = "Мої інструменти|За завданням|Швидкий пошук|Відеодзвінки|Письмо|Файли|Зйомка|Розробка|Подорожі"
        case .zhHans: line = "我的工具|按任务|快速查找|视频通话|写作|文件|截屏|开发|旅行"
        case .zhTW, .zhHK: line = "我的工具|依任務|快速搜尋|視訊通話|寫作|檔案|擷取|開發|旅行"
        case .ca: line = "Eines|Per tasca|Cerca ràpida|Videotrucades|Escriptura|Fitxers|Captura|Desenvolupament|Viatges"
        }
        return line.components(separatedBy: "|")
    }
}

final class UtilityNavigation: ObservableObject {
    static let shared = UtilityNavigation()
    @Published var place: UtilityPlace = .mine
    @Published var searchRequest = UUID()
    func open(_ target: UtilityPlace) {
        place = target
        if target == .find { searchRequest = UUID() }
        SettingsRouter.shared.request(FeatureSettingsDestination(.features))
    }
}

enum UtilityStyle {
    static let peach = Color(red: 0.98, green: 0.59, blue: 0.36)
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 1, green: 0.71, blue: 0.48, alpha: 1)
        : NSColor(srgbRed: 0.68, green: 0.28, blue: 0.09, alpha: 1)
    })
    static func tint(_ feature: AppFeature) -> Color {
        switch feature.group {
        case .windowsDock: return .teal
        case .clipboardFiles: return .blue
        case .mouseKeyboard, .tools: return .purple
        case .energyDisplay: return .pink
        case .monitor: return .green
        default: return accent
        }
    }
}

/// Static vector art. No display link or animation runs in an idle window.
struct UtilityPlanet: View {
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width / 2.65, size.height)
            context.translateBy(x: size.width * 0.54, y: size.height / 2)
            context.rotate(by: .degrees(-15))
            context.scaleBy(x: unit / 100, y: unit / 100)
            for i in 0...2 {
                let x = 67.0 + 28.0 * Double(i)
                let y = 13.0 + 5.0 * Double(i)
                let ellipse = Path(ellipseIn: CGRect(x: -x, y: -y, width: 2*x, height: 2*y))
                context.stroke(ellipse, with: .color(UtilityStyle.accent.opacity(0.5)),
                               style: StrokeStyle(lineWidth: 0.8, dash: i == 2 ? [2, 3] : []))
            }
            let planet = Path(ellipseIn: CGRect(x: -34, y: -34, width: 68, height: 68))
            context.fill(planet, with: .linearGradient(Gradient(colors: [
                Color(red: 1, green: 0.91, blue: 0.73), UtilityStyle.peach,
                Color(red: 0.68, green: 0.21, blue: 0.18)]),
                startPoint: CGPoint(x: -12, y: -32), endPoint: CGPoint(x: 9, y: 35)))
            var ring = Path()
            ring.move(to: CGPoint(x: -67, y: 0))
            ring.addCurve(to: CGPoint(x: 67, y: 0), control1: CGPoint(x: -67, y: 18),
                          control2: CGPoint(x: 67, y: 18))
            context.stroke(ring, with: .color(.primary.opacity(0.82)), lineWidth: 1.4)
            context.fill(Path(ellipseIn: CGRect(x: -84, y: -14, width: 9, height: 9)), with: .color(UtilityStyle.peach))
            context.fill(Path(ellipseIn: CGRect(x: 60, y: 11, width: 5, height: 5)), with: .color(UtilityStyle.accent))
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct ToolStamp: View {
    let tool: AppFeature
    var side: CGFloat = 36
    var body: some View {
        let tint = UtilityStyle.tint(tool)
        Image(systemName: tool.symbolName)
            .font(.system(size: side * 0.45, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: side * 0.31))
            .accessibilityHidden(true)
    }
}

struct UtilityDesk<Library: View, Access: View, Row: View, Restart: View>: View {
    @ObservedObject var navigation: UtilityNavigation
    @ObservedObject private var runtime = FeatureRuntime.shared
    @ObservedObject private var l10n = L10n.shared
    @State private var task = UtilityTask.calls
    @State private var query = ""
    @State private var selection: AppFeature?
    @State private var inspecting: AppFeature?
    @FocusState private var typing: Bool
    @ViewBuilder let library: () -> Library
    @ViewBuilder let access: () -> Access
    @ViewBuilder let row: (AppFeature, Bool) -> Row
    @ViewBuilder let restart: () -> Restart

    private var hub: FeatureHubStrings { FeatureStrings.hub(l10n.language) }
    private var english: Bool { l10n.language == .enUS }
    private var labels: [String] { UtilityWords.labels(l10n.language) }
    private func title(_ tool: AppFeature) -> String { tool.hubTitle(l10n.s, hub: hub) }
    private func name(_ place: UtilityPlace) -> String {
        switch place {
        case .library: return hub.tabFeatures
        case .access: return hub.tabPermissions
        default: return labels[place.rawValue]
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                tabs(wide: true).fixedSize(horizontal: true, vertical: false)
                tabs(wide: false)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()
            switch navigation.place {
            case .library: library()
            case .find: finder
            default:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if navigation.place == .mine { home }
                        if runtime.needsRestartToUnload { restart() }
                        if navigation.place == .tasks { collections }
                        if navigation.place == .access {
                            Text(hub.tabPermissions).font(.title.bold())
                            Text(hub.permissionsIntro).foregroundStyle(.secondary)
                            access()
                        }
                    }
                    .padding(.horizontal, 22).padding(.bottom, 24)
                    .padding(.top, navigation.place == .mine ? 0 : 21)
                    .frame(maxWidth: 940).frame(maxWidth: .infinity)
                }.id(navigation.place)
            }
        }
        .background(LinearGradient(colors: [UtilityStyle.peach.opacity(0.055), .clear],
                                   startPoint: .topTrailing, endPoint: .center))
        .tint(UtilityStyle.accent)
        .onChange(of: navigation.place) { _, _ in inspecting = nil }
        .onChange(of: runtime.revision) { _, _ in if inspecting?.isAvailable == false { inspecting = nil } }
        .onChange(of: navigation.searchRequest) { _, _ in typing = true }
    }

    private func tabs(wide: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(UtilityPlace.allCases, id: \.self) { place in
                let active = navigation.place == place
                Button {
                    navigation.place = place
                    if place == .find { typing = true }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: place.symbol)
                        if wide || active { Text(name(place)).lineLimit(1) }
                    }
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .padding(.horizontal, 11).frame(height: 32)
                    .background(active ? UtilityStyle.peach.opacity(0.21) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(active ? UtilityStyle.accent : .secondary)
                .accessibilityLabel(name(place))
                .accessibilityAddTraits(active ? .isSelected : [])
                .help(name(place) + (place == .find ? "  ⌘K" : ""))
            }
        }
    }

    @ViewBuilder private var home: some View {
        let mine = AppFeature.allCases.filter(\.isAvailable)
        let suggestions: [AppFeature] = [.mixer, .clipboardHistory, .keepAwake, .windowLayout, .cameraPreview,
                                         .urlCleaner, .screenOCR, .soundOutputSwitcher, .scratchpad, .shelf]
        let ideas = suggestions.filter { !$0.isAvailable && $0.installBlockedReason == nil }
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(name(.mine)).font(.system(size: 30, weight: .bold, design: .rounded))
                Text(String(format: hub.activeCountFormat, mine.count, runtime.installableCount))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            UtilityPlanet().frame(maxWidth: 265).frame(height: 110)
        }
        if mine.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(english ? "What would you like your Mac to do?" : l10n.s.obPurposeTitle).font(.title2.bold())
                Text(english ? "Start with a task, or choose one tool below. You can always change your mind." : hub.intro)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { navigation.place = .tasks } label: { Label(name(.tasks), systemImage: "square.stack") }
                    .buttonStyle(.borderedProminent)
            }.padding(19).frame(maxWidth: .infinity, alignment: .leading)
                .background(UtilityStyle.peach.opacity(0.10), in: RoundedRectangle(cornerRadius: 17))
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                ForEach(mine, id: \.self) { tool in
                    Button { inspecting = tool } label: {
                        HStack(spacing: 12) {
                            ToolStamp(tool: tool)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title(tool)).font(.system(size: 14, weight: .semibold))
                                Text(tool.hubDescription(hub)).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.multilineTextAlignment(.leading)
                            .padding(14).frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.78), in: RoundedRectangle(cornerRadius: 17))
                            .overlay(RoundedRectangle(cornerRadius: 17).stroke(.primary.opacity(0.085)))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .help(tool.hubDescription(hub))
                        .popover(isPresented: Binding(get: { inspecting == tool }, set: { if !$0 { inspecting = nil } })) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack { ToolStamp(tool: tool); Text(title(tool)).font(.title2.bold()) }
                                Text(tool.hubDescription(hub)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                row(tool, true)
                                Text(hub.footerNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                if !tool.permissions.isEmpty {
                                    Divider()
                                    Text(tool.permissions.map { $0.name(hub) }.joined(separator: " · ")).font(.caption)
                                }
                            }.padding(18).frame(width: 445)
                        }
                }
            }
        }
        if !ideas.isEmpty {
            Text(english ? (mine.isEmpty ? "Start here" : "More to try") : hub.tabFeatures).font(.title3.bold())
            SettingsCard { ForEach(ideas.prefix(mine.isEmpty ? 4 : 2), id: \.self) { row($0, false) } }
        }
        Button { navigation.place = .library } label: {
            Label(english ? "Browse all \(AppFeature.allCases.count) tools" : hub.tabFeatures, systemImage: "books.vertical")
        }.buttonStyle(.plain).foregroundStyle(UtilityStyle.accent)
    }

    private var collections: some View {
        let additions = task.missing
        return VStack(alignment: .leading, spacing: 17) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                ForEach(UtilityTask.allCases, id: \.self) { item in
                    Button { task = item } label: {
                        Label(labels[3 + item.rawValue], systemImage: item.symbol)
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(task == item ? UtilityStyle.peach.opacity(0.21) : Color.primary.opacity(0.045),
                                        in: RoundedRectangle(cornerRadius: 12))
                    }.buttonStyle(.plain).accessibilityAddTraits(task == item ? .isSelected : [])
                }
            }
            HStack {
                Text(english ? task.heading : labels[3 + task.rawValue])
                    .font(.system(size: 26, weight: .semibold, design: .serif))
                Spacer()
                Image(systemName: task.symbol).font(.title).foregroundStyle(UtilityStyle.accent).accessibilityHidden(true)
            }
            SettingsCard {
                ForEach(task.tools, id: \.self) { tool in row(tool, false) }
            }
            HStack {
                Text(english ? "Keep your other tools. Set up each addition in My tools." : hub.footerNote)
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                Spacer()
                Button {
                    runtime.setAvailable(task.missing, true, enablingFirstInstalls: false)
                } label: {
                    Label(english ? (additions.isEmpty ? "Added" : (additions.count == 1 ? "Add 1 tool" : "Add \(additions.count) tools")) : hub.installAllButton,
                          systemImage: additions.isEmpty ? "checkmark" : "plus")
                }.disabled(additions.isEmpty).buttonStyle(.borderedProminent)
            }
        }
    }

    private func matches() -> [AppFeature] {
        let query = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppFeature.allCases.filter { tool in
            SettingsSearchSupport.matches(query: query, title: title(tool),
                keywords: [tool.toolCopy.alias, tool.hubDescription(hub), tool.toolCopy.title,
                           tool.group == .sound ? "sound audio music volume" : ""])
        }.sorted { lhs, rhs in
            func rank(_ item: AppFeature) -> Int {
                if query.isEmpty { return item.isAvailable ? 0 : 1 }
                if [title(item), item.toolCopy.alias].contains(where: { $0.localizedCaseInsensitiveCompare(query) == .orderedSame }) { return 0 }
                return title(item).localizedCaseInsensitiveContains(query) ? 1 : 2
            }
            return rank(lhs) < rank(rhs)
        }
    }

    private var finder: some View {
        let results = matches()
        let current = selection.flatMap { results.contains($0) ? $0 : nil } ?? results.first
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(UtilityStyle.accent)
                TextField(hub.searchPlaceholder, text: $query)
                    .textFieldStyle(.plain).font(.system(size: 17)).focused($typing)
                    .onChange(of: query) { _, _ in selection = nil }
                    .onSubmit {
                        if let tool = current, tool.isAvailable, tool.hasNavigableSettingsDestination {
                            SettingsRouter.shared.request(tool.settingsDestination, sidebarFeature: tool)
                        }
                    }
                    .onExitCommand { if query.isEmpty { navigation.place = .mine } else { query = "" } }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(Text(english ? "Clear search" : l10n.s.obBack))
                }
                Text("⌘K").font(.caption.monospaced()).foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            if let current {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 3) {
                                    ForEach(results, id: \.self) { item in
                                        Button { selection = item } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: item.symbolName).frame(width: 20)
                                                Text(title(item)).multilineTextAlignment(.leading)
                                                Spacer(minLength: 0)
                                                if item.isAvailable { Image(systemName: "checkmark").font(.caption) }
                                            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                                .background(current == item ? UtilityStyle.peach.opacity(0.21) : .clear,
                                                            in: RoundedRectangle(cornerRadius: 11))
                                                .contentShape(Rectangle())
                                        }.buttonStyle(.plain).id(item)
                                            .accessibilityAddTraits(current == item ? .isSelected : [])
                                    }
                                }.padding(10)
                            }.onChange(of: current) { _, item in proxy.scrollTo(item) }
                        }.frame(width: max(163, geo.size.width * 0.36))
                        Divider()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack { ToolStamp(tool: current, side: 52); Spacer(); UtilityPlanet().frame(width: 144, height: 60) }
                                Text(title(current)).font(.title.bold())
                                Text(current.hubDescription(hub)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Divider()
                                Text(hub.tabPermissions).font(.headline)
                                if current.permissions.isEmpty {
                                    Text(english ? "No extra access listed." : hub.onboardingNoSelectedPermissions).foregroundStyle(.secondary)
                                } else {
                                    ForEach(current.permissions, id: \.self) { permission in
                                        Label(permission.name(hub), systemImage: permission.symbolName)
                                    }
                                }
                                row(current, true)
                            }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
                        }.id(current)
                    }
                }
            } else {
                Text(FeatureStrings.clipboard(l10n.language).noResults)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(.secondary)
            }
        }
        .onAppear { typing = true }
        .onMoveCommand { direction in
            guard let current, let index = results.firstIndex(of: current),
                  direction == .up || direction == .down else { return }
            selection = results[min(results.count - 1, max(0, index + (direction == .down ? 1 : -1)))]
        }
    }
}
