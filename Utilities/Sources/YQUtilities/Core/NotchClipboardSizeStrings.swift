// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

import AppKit

struct NotchClipboardSizeStrings {
    let entrySize: String
    let compact: String
    let comfortable: String
    let hint: String
}

/// How tall a clipboard entry is on the island's page. Compact shows one or
/// two lines and opens up to the full entry when the pointer rests on it.
enum NotchClipboardCardSize: String, CaseIterable, Identifiable {
    case compact, comfortable
    var id: String { rawValue }

    /// The size a stored value names. Anything else, nothing stored included,
    /// is comfortable: the entries the island showed before compact ones, so
    /// nobody gets the new layout without choosing it.
    init(stored: String?) {
        self = stored.flatMap(NotchClipboardCardSize.init(rawValue:)) ?? .comfortable
    }

    /// How long the pointer rests on a compact entry before it opens.
    static let dwell: TimeInterval = 0.7

    /// How long the arrow keys rest on a compact entry before it opens: longer
    /// than the pointer, since keys cross many entries on their way.
    static let keyDwell: TimeInterval = 1.4

    /// An entry opened to show its text goes up to this many lines, then ends in an ellipsis.
    static let maximumOpenLines = 8
    static let openLineHeight: CGFloat = 16
    /// What an open entry needs besides its content: padding, spacing and the row of actions.
    static let openChrome: CGFloat = 48
    /// The extra line an entry's note adds to an open card.
    static let noteLineHeight: CGFloat = 17
    static let maximumOpenImage: CGFloat = 170
    static let minimumOpenImage: CGFloat = 80

    /// The font an open entry draws its text in.
    static let openTextFont = NSFont.systemFont(ofSize: 12)

    /// Lines the text takes in `width`, measured in the entry's font, so wide
    /// glyphs such as Chinese, Japanese or Korean ones wrap as drawn.
    static func openLines(for text: String, width: CGFloat) -> Int {
        let column = width.isFinite ? max(width, 1) : 1
        let bounds = (text as NSString).boundingRect(
            with: NSSize(width: column, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: openTextFont]
        )
        let rows = bounds.height / NSLayoutManager().defaultLineHeight(for: openTextFont)
        guard rows.isFinite else { return maximumOpenLines }
        return Int(min(CGFloat(maximumOpenLines), max(1, ceil(rows))))
    }

    static func openHeight(text: String, width: CGFloat) -> CGFloat {
        let rows = openLines(for: text, width: width)
        return openChrome + openLineHeight * CGFloat(rows)
    }

    // Keep just the last layout per entry. Edits replace the old text and
    // memory pressure can reclaim measurements without clearing the history.
    private final class Layout {
        let text: String
        let width: CGFloat
        let height: CGFloat

        init(text: String, width: CGFloat, height: CGFloat) {
            self.text = text
            self.width = width
            self.height = height
        }
    }

    private static let layouts: NSCache<NSUUID, Layout> = {
        let cache = NSCache<NSUUID, Layout>()
        cache.countLimit = 512
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    static func openHeight(text: String, width: CGFloat, id: UUID) -> CGFloat {
        let key = id as NSUUID
        if let previous = layouts.object(forKey: key), previous.width == width, previous.text == text {
            return previous.height
        }
        let result = openHeight(text: text, width: width)
        let cost = text.utf8.count
        if cost <= layouts.totalCostLimit {
            layouts.setObject(Layout(text: text, width: width, height: result), forKey: key, cost: cost)
        } else {
            layouts.removeObject(forKey: key)
        }
        return result
    }

    static func openHeight(aspectRatio: CGFloat?, width: CGFloat) -> CGFloat {
        let ratio = max(0.2, aspectRatio ?? 1.5)
        let height = max(1, width) / ratio
        return openChrome + min(maximumOpenImage, max(minimumOpenImage, height))
    }

    static func current(in defaults: UserDefaults = .standard) -> NotchClipboardCardSize {
        NotchClipboardCardSize(stored: defaults.string(forKey: DefaultsKey.notchClipboardCardSize))
    }
}

extension FeatureStrings {
    static func notchClipboardSize(_ language: AppLanguage) -> NotchClipboardSizeStrings {
        NotchClipboardSizeStrings.translation(for: language)
    }
}

extension NotchClipboardSizeStrings: OrbitLanguageCatalog {
    static let enUS = NotchClipboardSizeStrings(
        entrySize: "Entry size",
        compact: "Compact",
        comfortable: "Comfortable",
        hint: "Compact entries show one or two lines and open up when the pointer rests on them.")
    static let nl = NotchClipboardSizeStrings(
        entrySize: "Grootte vermeldingen",
        compact: "Compact",
        comfortable: "Ruim",
        hint: "Compacte vermeldingen tonen één of twee regels en klappen uit als de aanwijzer erop rust.")
    static let ptBR = NotchClipboardSizeStrings(
        entrySize: "Tamanho das entradas",
        compact: "Compacto",
        comfortable: "Confortável",
        hint: "As entradas compactas mostram uma ou duas linhas e se expandem quando o ponteiro fica sobre elas.")
    static let es = NotchClipboardSizeStrings(
        entrySize: "Tamaño de las entradas",
        compact: "Compacto",
        comfortable: "Cómodo",
        hint: "Las entradas compactas muestran una o dos líneas y se amplían cuando el puntero se detiene sobre ellas.")
    static let ca = NotchClipboardSizeStrings(
        entrySize: "Mida de les entrades",
        compact: "Compacta",
        comfortable: "Còmoda",
        hint: "Les entrades compactes mostren una o dues línies i s’amplien quan el punter s’hi atura.")
    static let sk = NotchClipboardSizeStrings(
        entrySize: "Veľkosť položiek",
        compact: "Kompaktná",
        comfortable: "Pohodlná",
        hint: "Kompaktné položky zobrazujú jeden alebo dva riadky a rozbalia sa, keď sa na nich zastaví ukazovateľ.")
    static let cs = NotchClipboardSizeStrings(
        entrySize: "Velikost položek",
        compact: "Kompaktní",
        comfortable: "Pohodlná",
        hint: "Kompaktní položky zobrazují jeden nebo dva řádky a rozbalí se, když se na nich zastaví ukazatel.")
    static let de = NotchClipboardSizeStrings(
        entrySize: "Größe der Einträge",
        compact: "Kompakt",
        comfortable: "Großzügig",
        hint: "Kompakte Einträge zeigen eine oder zwei Zeilen und öffnen sich, wenn der Zeiger darauf verweilt.")
    static let fr = NotchClipboardSizeStrings(
        entrySize: "Taille des entrées",
        compact: "Compacte",
        comfortable: "Confortable",
        hint: "Les entrées compactes montrent une ou deux lignes et s’agrandissent quand le pointeur s’y arrête.")
    static let it = NotchClipboardSizeStrings(
        entrySize: "Dimensione delle voci",
        compact: "Compatta",
        comfortable: "Comoda",
        hint: "Le voci compatte mostrano una o due righe e si espandono quando il puntatore vi si sofferma.")
    static let ru = NotchClipboardSizeStrings(
        entrySize: "Размер записей",
        compact: "Компактный",
        comfortable: "Свободный",
        hint: "Компактные записи показывают одну-две строки и раскрываются, если задержать на них указатель.")
    static let tr = NotchClipboardSizeStrings(
        entrySize: "Girdi boyutu",
        compact: "Kompakt",
        comfortable: "Rahat",
        hint: "Kompakt girdiler bir veya iki satır gösterir ve imleç üzerinde durunca genişler.")
    static let ja = NotchClipboardSizeStrings(
        entrySize: "項目のサイズ",
        compact: "コンパクト",
        comfortable: "ゆったり",
        hint: "コンパクトな項目は1〜2行を表示し、ポインタを重ねたままにすると広がります。")
    static let ko = NotchClipboardSizeStrings(
        entrySize: "항목 크기",
        compact: "컴팩트",
        comfortable: "여유",
        hint: "컴팩트 항목은 한두 줄을 보여 주며 포인터를 잠시 올려 두면 확장됩니다.")
    static let uk = NotchClipboardSizeStrings(
        entrySize: "Розмір записів",
        compact: "Компактний",
        comfortable: "Просторий",
        hint: "Компактні записи показують один-два рядки й розгортаються, якщо затримати на них вказівник.")
    static let zhHans = NotchClipboardSizeStrings(
        entrySize: "条目大小",
        compact: "紧凑",
        comfortable: "宽松",
        hint: "紧凑条目显示一到两行，指针停留时会展开。")
    static let zhTW = NotchClipboardSizeStrings(
        entrySize: "項目大小",
        compact: "精簡",
        comfortable: "寬鬆",
        hint: "精簡項目顯示一到兩行，指標停留時會展開。")
    static let zhHK = NotchClipboardSizeStrings(
        entrySize: "項目大小",
        compact: "精簡",
        comfortable: "寬鬆",
        hint: "精簡項目顯示一到兩行，指標停留時會展開。")
}
