// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

struct WindowDirectionalStrings {
    let title: String
    let caption: String

    static func localized(_ language: AppLanguage) -> WindowDirectionalStrings {
        WindowDirectionalStrings.translation(for: language)
    }
}

extension WindowDirectionalStrings: OrbitLanguageCatalog {
    static let enUS = WindowDirectionalStrings(title: "Shortcut + pointer layout", caption: "Hold the shortcut, move the pointer toward an edge or corner, then release to place the active window.")
    static let nl = WindowDirectionalStrings(title: "Vensterindeling met sneltoets en aanwijzer", caption: "Houd de sneltoets ingedrukt, beweeg de aanwijzer naar een rand of hoek en laat los om het actieve venster te plaatsen.")
    static let ptBR = WindowDirectionalStrings(title: "Atalho + ponteiro", caption: "Segure o atalho, mova o ponteiro para uma borda ou canto e solte para posicionar a janela ativa.")
    static let tr = WindowDirectionalStrings(title: "Kestirme + işaretçi düzeni", caption: "Kestirmeyi basılı tutun, işaretçiyi bir kenara veya köşeye götürün ve etkin pencereyi yerleştirmek için bırakın.")
    static let ru = WindowDirectionalStrings(title: "Сочетание + указатель", caption: "Удерживайте сочетание, переместите указатель к краю или углу и отпустите, чтобы разместить активное окно.")
    static let es = WindowDirectionalStrings(title: "Atajo + puntero", caption: "Mantén el atajo, mueve el puntero hacia un borde o esquina y suéltalo para colocar la ventana activa.")
    static let ca = WindowDirectionalStrings(title: "Disposició amb drecera + punter", caption: "Mantén premuda la drecera, mou el punter cap a una vora o un angle i deixa-la anar per col·locar la finestra activa.")
    static let sk = WindowDirectionalStrings(title: "Skratka + kurzor", caption: "Podržte skratku, presuňte kurzor k okraju alebo rohu a uvoľnením umiestnite aktívne okno.")
    static let cs = WindowDirectionalStrings(title: "Zkratka + kurzor", caption: "Podržte zkratku, přesuňte kurzor k okraji nebo rohu a uvolněním umístěte aktivní okno.")
    static let de = WindowDirectionalStrings(title: "Kürzel + Zeiger", caption: "Kürzel halten, Zeiger zu einem Rand oder einer Ecke bewegen und loslassen, um das aktive Fenster anzuordnen.")
    static let fr = WindowDirectionalStrings(title: "Raccourci + pointeur", caption: "Maintenez le raccourci, déplacez le pointeur vers un bord ou un coin, puis relâchez pour placer la fenêtre active.")
    static let it = WindowDirectionalStrings(title: "Scorciatoia + puntatore", caption: "Tieni premuta la scorciatoia, sposta il puntatore verso un bordo o angolo e rilascia per posizionare la finestra attiva.")
    static let ja = WindowDirectionalStrings(title: "ショートカット＋ポインタ配置", caption: "ショートカットを押したままポインタを端または角へ動かし、放すとアクティブウインドウを配置します。")
    static let ko = WindowDirectionalStrings(title: "단축키 + 포인터 배치", caption: "단축키를 누른 채 포인터를 가장자리나 모서리로 이동한 다음 놓아 활성 윈도우를 배치합니다.")
    static let zhHans = WindowDirectionalStrings(title: "快捷键 + 鼠标布局", caption: "按住快捷键，将鼠标移向屏幕边缘或角落，松开后摆放当前窗口。")
    static let zhTW = WindowDirectionalStrings(title: "快速鍵 + 滑鼠配置", caption: "按住快速鍵，將滑鼠移向螢幕邊緣或角落，放開後配置目前視窗。")
    static let zhHK = WindowDirectionalStrings(title: "快捷鍵 + 滑鼠配置", caption: "按住快捷鍵，將滑鼠移向螢幕邊緣或角落，放開後配置目前視窗。")
    static let uk = WindowDirectionalStrings(title: "Скорочення + вказівник", caption: "Утримуйте клавіатурне скорочення, перемістіть вказівник до краю або кута екрана та відпустіть, щоб розмістити активне вікно.")
}
