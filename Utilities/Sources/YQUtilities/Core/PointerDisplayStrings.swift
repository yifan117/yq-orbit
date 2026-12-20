// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

struct PointerDisplayStrings {
    let title: String
    let caption: String

    static func localized(_ language: AppLanguage) -> PointerDisplayStrings {
        PointerDisplayStrings.translation(for: language)
    }
}

extension PointerDisplayStrings: OrbitLanguageCatalog {
    static let enUS = PointerDisplayStrings(title: "Move pointer to next display", caption: "Puts the pointer in the center of the next display.")
    static let nl = PointerDisplayStrings(title: "Verplaats aanwijzer naar volgend beeldscherm", caption: "Plaatst de aanwijzer in het midden van het volgende beeldscherm.")
    static let ptBR = PointerDisplayStrings(title: "Mover ponteiro para o próximo display", caption: "Coloca o ponteiro no centro do próximo display.")
    static let tr = PointerDisplayStrings(title: "İşaretçiyi sonraki ekrana taşı", caption: "İşaretçiyi sonraki ekranın ortasına götürür.")
    static let ru = PointerDisplayStrings(title: "Переместить указатель на следующий дисплей", caption: "Ставит указатель в центр следующего дисплея.")
    static let es = PointerDisplayStrings(title: "Mover puntero a la siguiente pantalla", caption: "Coloca el puntero en el centro de la siguiente pantalla.")
    static let ca = PointerDisplayStrings(title: "Mou el punter a la pantalla següent", caption: "Col·loca el punter al centre de la pantalla següent.")
    static let sk = PointerDisplayStrings(title: "Presunúť kurzor na ďalší displej", caption: "Umiestni kurzor do stredu ďalšieho displeja.")
    static let cs = PointerDisplayStrings(title: "Přesunout kurzor na další displej", caption: "Umístí kurzor do středu dalšího displeje.")
    static let de = PointerDisplayStrings(title: "Zeiger auf nächstes Display bewegen", caption: "Setzt den Zeiger in die Mitte des nächsten Displays.")
    static let fr = PointerDisplayStrings(title: "Déplacer le pointeur vers l’écran suivant", caption: "Place le pointeur au centre de l’écran suivant.")
    static let it = PointerDisplayStrings(title: "Sposta il puntatore al display successivo", caption: "Porta il puntatore al centro del display successivo.")
    static let ja = PointerDisplayStrings(title: "ポインタを次のディスプレイへ移動", caption: "ポインタを次のディスプレイの中央に移動します。")
    static let ko = PointerDisplayStrings(title: "포인터를 다음 디스플레이로 이동", caption: "포인터를 다음 디스플레이의 가운데로 옮깁니다.")
    static let uk = PointerDisplayStrings(title: "Перемістити вказівник на наступний дисплей", caption: "Ставить вказівник у центр наступного дисплея.")
    static let zhHans = PointerDisplayStrings(title: "将指针移到下一台显示器", caption: "将指针移到下一台显示器的中央。")
    static let zhTW = PointerDisplayStrings(title: "將指標移到下一台顯示器", caption: "將指標移到下一台顯示器的中央。")
    static let zhHK = PointerDisplayStrings(title: "將指標移到下一部顯示器", caption: "將指標移到下一部顯示器的中央。")
}
