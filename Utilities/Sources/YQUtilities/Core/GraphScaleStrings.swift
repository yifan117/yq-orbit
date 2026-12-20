// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

struct GraphScaleStrings {
    let title: String

    static func localized(_ language: AppLanguage) -> GraphScaleStrings {
        GraphScaleStrings.translation(for: language)
    }
}

extension GraphScaleStrings: OrbitLanguageCatalog {
    static let enUS = GraphScaleStrings(title: "Show graph scale")
    static let nl = GraphScaleStrings(title: "Toon grafiekschaal")
    static let ptBR = GraphScaleStrings(title: "Mostrar escala dos gráficos")
    static let tr = GraphScaleStrings(title: "Grafik ölçeğini göster")
    static let ru = GraphScaleStrings(title: "Показывать шкалу графиков")
    static let es = GraphScaleStrings(title: "Mostrar escala de las gráficas")
    static let ca = GraphScaleStrings(title: "Mostra l’escala dels gràfics")
    static let sk = GraphScaleStrings(title: "Zobraziť mierku grafov")
    static let cs = GraphScaleStrings(title: "Zobrazit měřítko grafů")
    static let de = GraphScaleStrings(title: "Diagrammskala anzeigen")
    static let fr = GraphScaleStrings(title: "Afficher l’échelle des graphiques")
    static let it = GraphScaleStrings(title: "Mostra la scala dei grafici")
    static let ja = GraphScaleStrings(title: "グラフの上限を表示")
    static let ko = GraphScaleStrings(title: "그래프 상한 표시")
    static let uk = GraphScaleStrings(title: "Показувати шкалу графіків")
    static let zhHans = GraphScaleStrings(title: "显示图表上限")
    static let zhTW = GraphScaleStrings(title: "顯示圖表上限")
    static let zhHK = GraphScaleStrings(title: "顯示圖表上限")
}
