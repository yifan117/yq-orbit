// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 19 December 2026.

import SwiftUI

struct UpdateHighlightsView: View {
    enum Destination: CaseIterable { case mine, tasks, find, orbit }

    @ObservedObject private var l10n = L10n.shared
    var availableSize = NSScreen.pointerVisibleFrame.size
    var onSelect: (Destination) -> Void
    let onFinish: () -> Void

    // Use the same names, task examples and catalogue as the settings window.
    func rows() -> [(destination: Destination, icon: String, title: String, detail: String)] {
        let names = UtilityWords.labels(l10n.language)
        let copy = descriptions
        return [
            (.mine, "square.grid.2x2", names[0], copy.mine),
            (.tasks, "square.stack", names[1], names[3...].joined(separator: " · ")),
            (.find, "magnifyingglass", names[2], l10n.s.obDoneHint),
            (.orbit, "slider.horizontal.3", "Orbit", copy.orbit)
        ]
    }

    private var descriptions: (mine: String, orbit: String) {
        let n = AppFeature.selectable.count
        switch l10n.language {
        case .enUS: return ("Choose from \(n) tools and keep your favourites in the menu bar.", "Customise the notch, pin tabs and browse tools in Orbit.")
        case .ptBR: return ("Escolha entre \(n) ferramentas para a barra de menus.", "Personalize o recorte da tela, fixe abas e explore as ferramentas do Orbit.")
        case .es: return ("Elige entre \(n) herramientas para la barra de menús.", "Personaliza la muesca, fija pestañas y explora las herramientas de Orbit.")
        case .ca: return ("Tria entre \(n) eines per a la barra de menús.", "Personalitza l’osca, fixa pestanyes i explora les eines de l’Orbit.")
        case .de: return ("Wähle aus \(n) Werkzeugen für die Menüleiste.", "Passe die Notch an, hefte Tabs an und durchstöbere die Orbit-Werkzeuge.")
        case .nl: return ("Kies uit \(n) hulpmiddelen voor de menubalk.", "Pas de inkeping aan, zet tabbladen vast en bekijk de Orbit-tools.")
        case .fr: return ("Choisissez parmi \(n) outils pour la barre des menus.", "Personnalisez l’encoche, épinglez des onglets et parcourez les outils d’Orbit.")
        case .it: return ("Scegli tra \(n) strumenti per la barra dei menu.", "Personalizza la tacca, fissa le schede ed esplora gli strumenti di Orbit.")
        case .cs: return ("Vyberte si z \(n) nástrojů pro řádek nabídek.", "Přizpůsobte výřez, připněte karty a prohlédněte si nástroje Orbit.")
        case .sk: return ("Vyberte si zo \(n) nástrojov pre lištu s ponukami.", "Prispôsobte výrez, pripnite karty a prezrite si nástroje Orbit.")
        case .tr: return ("Menü çubuğu için \(n) araç arasından seçim yapın.", "Çentiği özelleştirin, sekmeleri sabitleyin ve Orbit araçlarına göz atın.")
        case .ru: return ("Выберите инструменты для строки меню из \(n) доступных.", "Настройте вырез, закрепите вкладки и изучите инструменты Orbit.")
        case .uk: return ("Виберіть інструменти для смуги меню з \(n) доступних.", "Налаштуйте виріз, закріпіть вкладки й перегляньте інструменти Orbit.")
        case .ja: return ("\(n) 個のツールからメニューバーに表示するものを選べます。", "Orbit でノッチをカスタマイズし、タブを固定したりツールを探したりできます。")
        case .ko: return ("도구 \(n)개 중 메뉴 막대에 표시할 도구를 선택하세요.", "Orbit에서 노치를 설정하고 탭을 고정하거나 도구를 둘러보세요.")
        case .zhHans: return ("从 \(n) 款工具中选择常用工具，放在菜单栏中。", "在 Orbit 中自定义刘海、固定标签页和浏览工具。")
        case .zhTW, .zhHK: return ("從 \(n) 款工具中選擇常用工具，放在選單列中。", "在 Orbit 中自訂瀏海、固定分頁和瀏覽工具。")
        }
    }

    var body: some View {
        let size = UpdateHighlightsLayout.size(in: availableSize)
        VStack(spacing: 12) {
            ScrollView {
                VStack(spacing: 8) {
                    HStack(spacing: 14) {
                        UtilityLogo().frame(width: 74, height: 74)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(l10n.s.highlightsTitle).font(.title2.bold())
                            Text("Orbit Utilities · \(AppInfo.version)").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.padding(.bottom, 6)
                    ForEach(rows(), id: \.destination) { row in
                        Button { onSelect(row.destination) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: row.icon).font(.title3)
                                    .foregroundStyle(UtilityStyle.accent).frame(width: 32)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.title).font(.headline)
                                    Text(row.detail).font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading)
                            .padding(12)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(4)
            }
            HStack {
                Spacer()
                Button(l10n.s.supportIntroDoneButton, action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }.frame(height: 32)
        }
        .tint(UtilityStyle.accent)
        .padding(24)
        .frame(width: size.width, height: size.height)
        .onExitCommand(perform: onFinish)
    }
}

enum UpdateHighlightsLayout {
    static func size(in available: CGSize) -> CGSize {
        CGSize(width: min(600, max(1, available.width - 32)),
               height: min(500, max(1, available.height - 32)))
    }
}
