// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import SwiftUI

/// Only open the containing Orbit app, including on a Mac with several copies.
enum OrbitIslandLink: String, CaseIterable {
    case appearance, tabs, tools

    var url: URL { URL(string: "orbit-mac://island/" + rawValue)! }

    static func host(for companion: URL) -> URL? {
        let helpers = companion.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let host = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
              host.pathExtension == "app", Bundle(url: host)?.bundleIdentifier == "com.yifan117.Orbit"
        else { return nil }
        return host
    }

    var symbol: String {
        switch self {
        case .appearance: return "slider.horizontal.3"
        case .tabs: return "pin"
        case .tools: return "square.grid.2x2"
        }
    }
}

struct OrbitIslandSettings: View {
    @ObservedObject private var l10n = L10n.shared
    @State private var failure: String?

    private func open(_ destination: OrbitIslandLink) {
        guard let app = OrbitIslandLink.host(for: Bundle.main.bundleURL) else {
            failure = words.unavailable
            return
        }
        failure = nil
        NSWorkspace.shared.open([destination.url], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { failure = error.localizedDescription } }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Orbit").font(.system(size: 26, weight: .bold, design: .rounded))
                        Text(words.intro).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    UtilityLogo().frame(width: 80, height: 80).accessibilityHidden(true)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
                .background(LinearGradient(colors: [UtilityStyle.peach.opacity(0.06),
                                                   UtilityStyle.peach.opacity(0.2)],
                                           startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 18))
                VStack(spacing: 0) {
                    ForEach(OrbitIslandLink.allCases, id: \.self) { link in
                        if link != .appearance { Divider().padding(.leading, 60) }
                        Button { open(link) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: link.symbol).font(.title3)
                                    .foregroundStyle(UtilityStyle.accent)
                                    .frame(width: 34, height: 34)
                                    .background(UtilityStyle.peach.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                                Text(words.title(link)).font(.headline).multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "arrow.up.forward").foregroundStyle(.secondary)
                            }
                            .padding(14).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
                if let failure { Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.primary) }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(22).frame(maxWidth: .infinity)
        }
    }

    private struct Copy {
        let intro, appearance, tabs, tools, unavailable: String
        init(_ intro: String, _ appearance: String, _ tabs: String, _ tools: String, _ unavailable: String) {
            self.intro = intro
            self.appearance = appearance
            self.tabs = tabs
            self.tools = tools
            self.unavailable = unavailable
        }
        func title(_ link: OrbitIslandLink) -> String {
            switch link {
            case .appearance: appearance
            case .tabs: tabs
            case .tools: tools
            }
        }
    }

    private var words: Copy {
        switch l10n.language {
        case .enUS: Copy("These controls open in Orbit at the top of your screen.", "Size, colour and idle animation", "Pin and reorder tabs", "Browse Orbit tools", "Open Utilities from the Orbit app to use these controls.")
        case .nl: Copy("Deze opties openen in Orbit bovenaan je scherm.", "Grootte, kleur en animatie", "Tabbladen vastzetten en ordenen", "Orbit-tools bekijken", "Open Hulpprogramma’s vanuit Orbit.")
        case .ptBR: Copy("Estes controles abrem no Orbit na parte superior da tela.", "Tamanho, cor e animação", "Fixar e ordenar abas", "Ver ferramentas do Orbit", "Abra os utilitários pelo Orbit.")
        case .es: Copy("Estos controles se abren en Orbit en la parte superior de la pantalla.", "Tamaño, color y animación", "Fijar y ordenar pestañas", "Ver herramientas de Orbit", "Abre las utilidades desde Orbit.")
        case .ca: Copy("Aquests controls s’obren a Orbit, a la part superior de la pantalla.", "Mida, color i animació", "Fixa i ordena les pestanyes", "Mostra les eines d’Orbit", "Obre les utilitats des d’Orbit.")
        case .de: Copy("Diese Optionen öffnen sich in Orbit am oberen Bildschirmrand.", "Größe, Farbe und Animation", "Tabs anheften und sortieren", "Orbit-Werkzeuge anzeigen", "Öffne die Dienstprogramme über Orbit.")
        case .fr: Copy("Ces réglages s’ouvrent dans Orbit en haut de l’écran.", "Taille, couleur et animation", "Épingler et organiser les onglets", "Afficher les outils Orbit", "Ouvrez les utilitaires depuis Orbit.")
        case .it: Copy("Questi controlli si aprono in Orbit in alto sullo schermo.", "Dimensioni, colore e animazione", "Fissa e riordina i pannelli", "Sfoglia gli strumenti Orbit", "Apri le utility da Orbit.")
        case .cs: Copy("Tyto volby se otevřou v Orbit nahoře na obrazovce.", "Velikost, barva a animace", "Připnout a seřadit karty", "Procházet nástroje Orbit", "Otevřete utility z aplikace Orbit.")
        case .sk: Copy("Tieto možnosti sa otvoria v Orbit hore na obrazovke.", "Veľkosť, farba a animácia", "Pripnúť a zoradiť karty", "Prehľad nástrojov Orbit", "Otvorte utility z aplikácie Orbit.")
        case .tr: Copy("Bu denetimler ekranın üst kısmında Orbit’te açılır.", "Boyut, renk ve animasyon", "Sekmeleri sabitle ve sırala", "Orbit araçlarını göster", "Yardımcı programları Orbit’ten açın.")
        case .ru: Copy("Эти настройки открываются в Orbit вверху экрана.", "Размер, цвет и анимация", "Закрепить и упорядочить вкладки", "Открыть инструменты Orbit", "Откройте утилиты из Orbit.")
        case .uk: Copy("Ці параметри відкриваються в Orbit угорі екрана.", "Розмір, колір і анімація", "Закріпити й упорядкувати вкладки", "Переглянути інструменти Orbit", "Відкрийте утиліти з Orbit.")
        case .ja: Copy("画面上部のOrbitで設定を開きます。", "サイズ、色、待機時のアニメーション", "タブの固定と並べ替え", "Orbitのツールを表示", "Orbitからユーティリティを開いてください。")
        case .ko: Copy("화면 상단의 Orbit에서 설정을 엽니다.", "크기, 색상 및 애니메이션", "탭 고정 및 순서 변경", "Orbit 도구 보기", "Orbit에서 유틸리티를 여세요.")
        case .zhHans: Copy("这些选项会在屏幕顶部的 Orbit 中打开。", "大小、颜色和待机动画", "固定标签页并调整顺序", "浏览 Orbit 工具", "请从 Orbit 打开实用工具。")
        case .zhTW, .zhHK: Copy("這些選項會在螢幕頂部的 Orbit 中開啟。", "大小、顏色和待機動畫", "釘選分頁並調整順序", "瀏覽 Orbit 工具", "請從 Orbit 開啟工具程式。")
        }
    }
}
