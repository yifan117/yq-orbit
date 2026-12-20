// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

/// Each feature supplies one lazily initialised value per supported locale.
/// Keep routing exhaustive so adding a language surfaces missing translations.
protocol OrbitLanguageCatalog {
    static var enUS: Self { get }
    static var nl: Self { get }
    static var ptBR: Self { get }
    static var tr: Self { get }
    static var ru: Self { get }
    static var es: Self { get }
    static var sk: Self { get }
    static var cs: Self { get }
    static var de: Self { get }
    static var fr: Self { get }
    static var it: Self { get }
    static var ja: Self { get }
    static var ko: Self { get }
    static var uk: Self { get }
    static var zhHans: Self { get }
    static var zhTW: Self { get }
    static var zhHK: Self { get }
    static var ca: Self { get }
}

extension OrbitLanguageCatalog {
    static func translation(for language: AppLanguage) -> Self {
        switch language {
        case .enUS: return enUS
        case .nl: return nl
        case .ptBR: return ptBR
        case .tr: return tr
        case .ru: return ru
        case .es: return es
        case .sk: return sk
        case .cs: return cs
        case .de: return de
        case .fr: return fr
        case .it: return it
        case .ja: return ja
        case .ko: return ko
        case .uk: return uk
        case .zhHans: return zhHans
        case .zhTW: return zhTW
        case .zhHK: return zhHK
        case .ca: return ca
        }
    }
}
