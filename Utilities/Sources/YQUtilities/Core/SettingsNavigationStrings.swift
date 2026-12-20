// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

struct SettingsNavigationStrings {
    let go: String
    let back: String
    let forward: String
    /// The names macOS gives its own sidebar command in each language.
    let showSidebar: String
    let hideSidebar: String

    static func localized(_ language: AppLanguage) -> Self {
        SettingsNavigationStrings.translation(for: language)
    }
}

extension SettingsNavigationStrings: OrbitLanguageCatalog {
    static let enUS = SettingsNavigationStrings(go: "Go", back: "Back", forward: "Forward",
                    showSidebar: "Show Sidebar", hideSidebar: "Hide Sidebar")
    static let nl = SettingsNavigationStrings(go: "Ga", back: "Vorige", forward: "Volgende",
                    showSidebar: "Toon navigatiekolom", hideSidebar: "Verberg navigatiekolom")
    static let ptBR = SettingsNavigationStrings(go: "Ir", back: "Voltar", forward: "Avançar",
                    showSidebar: "Mostrar Barra Lateral", hideSidebar: "Ocultar Barra Lateral")
    static let tr = SettingsNavigationStrings(go: "Git", back: "Geri", forward: "İleri",
                    showSidebar: "Kenar Çubuğunu Göster", hideSidebar: "Kenar Çubuğunu Gizle")
    static let ru = SettingsNavigationStrings(go: "Переход", back: "Назад", forward: "Вперёд",
                    showSidebar: "Показать боковое меню", hideSidebar: "Скрыть боковое меню")
    static let es = SettingsNavigationStrings(go: "Ir", back: "Atrás", forward: "Adelante",
                    showSidebar: "Mostrar barra lateral", hideSidebar: "Ocultar barra lateral")
    static let ca = SettingsNavigationStrings(go: "Ves‑hi", back: "Enrere", forward: "Endavant",
                    showSidebar: "Mostra la barra lateral", hideSidebar: "Oculta la barra lateral")
    static let sk = SettingsNavigationStrings(go: "Prejsť", back: "Späť", forward: "Vpred",
                    showSidebar: "Zobraziť postranný panel", hideSidebar: "Skryť postranný panel")
    static let cs = SettingsNavigationStrings(go: "Přejít", back: "Zpět", forward: "Vpřed",
                    showSidebar: "Zobrazit boční panel", hideSidebar: "Skrýt boční panel")
    static let de = SettingsNavigationStrings(go: "Gehe zu", back: "Zurück", forward: "Vorwärts",
                    showSidebar: "Seitenleiste einblenden", hideSidebar: "Seitenleiste ausblenden")
    static let fr = SettingsNavigationStrings(go: "Aller", back: "Précédent", forward: "Suivant",
                    showSidebar: "Afficher la barre latérale", hideSidebar: "Masquer la barre latérale")
    static let it = SettingsNavigationStrings(go: "Vai", back: "Indietro", forward: "Avanti",
                    showSidebar: "Mostra barra laterale", hideSidebar: "Nascondi barra laterale")
    static let ja = SettingsNavigationStrings(go: "移動", back: "戻る", forward: "進む",
                    showSidebar: "サイドバーを表示", hideSidebar: "サイドバーを非表示")
    static let ko = SettingsNavigationStrings(go: "이동", back: "뒤로", forward: "앞으로",
                    showSidebar: "사이드바 보기", hideSidebar: "사이드바 가리기")
    static let uk = SettingsNavigationStrings(go: "Перейти", back: "Назад", forward: "Уперед",
                    showSidebar: "Показати бічну панель", hideSidebar: "Сховати бічну панель")
    static let zhHans = SettingsNavigationStrings(go: "前往", back: "后退", forward: "前进",
                    showSidebar: "显示边栏", hideSidebar: "隐藏边栏")
    static let zhTW = SettingsNavigationStrings(go: "前往", back: "上一頁", forward: "下一頁",
                    showSidebar: "顯示側邊欄", hideSidebar: "隱藏側邊欄")
    static let zhHK = zhTW
}
