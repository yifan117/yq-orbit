// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

struct RecorderExportFormatStrings {
    let format: String
    let video: String
    let gifSize: String
    let customSize: String
    let frameRate: String
}

extension FeatureStrings {
    static func recorderExportFormat(_ language: AppLanguage) -> RecorderExportFormatStrings {
        RecorderExportFormatStrings.translation(for: language)
    }
}

extension RecorderExportFormatStrings: OrbitLanguageCatalog {
    static let enUS = RecorderExportFormatStrings(
            format: "Export format",
            video: "Video",
            gifSize: "GIF size",
            customSize: "Custom size",
            frameRate: "Frame rate")
    static let nl = RecorderExportFormatStrings(
            format: "Exportformaat",
            video: "Video",
            gifSize: "GIF-grootte",
            customSize: "Aangepaste grootte",
            frameRate: "Beelden per seconde")
    static let ptBR = RecorderExportFormatStrings(
            format: "Formato de exportação",
            video: "Vídeo",
            gifSize: "Tamanho do GIF",
            customSize: "Tamanho personalizado",
            frameRate: "Taxa de quadros")
    static let tr = RecorderExportFormatStrings(
            format: "Dışa aktarma biçimi",
            video: "Video",
            gifSize: "GIF boyutu",
            customSize: "Özel boyut",
            frameRate: "Kare hızı")
    static let ru = RecorderExportFormatStrings(
            format: "Формат экспорта",
            video: "Видео",
            gifSize: "Размер GIF",
            customSize: "Свой размер",
            frameRate: "Частота кадров")
    static let es = RecorderExportFormatStrings(
            format: "Formato de exportación",
            video: "Vídeo",
            gifSize: "Tamaño del GIF",
            customSize: "Tamaño personalizado",
            frameRate: "Fotogramas por segundo")
    static let sk = RecorderExportFormatStrings(
            format: "Formát exportu",
            video: "Video",
            gifSize: "Veľkosť GIF",
            customSize: "Vlastná veľkosť",
            frameRate: "Snímková frekvencia")
    static let cs = RecorderExportFormatStrings(
            format: "Formát exportu",
            video: "Video",
            gifSize: "Velikost GIF",
            customSize: "Vlastní velikost",
            frameRate: "Snímková frekvence")
    static let de = RecorderExportFormatStrings(
            format: "Exportformat",
            video: "Video",
            gifSize: "GIF-Größe",
            customSize: "Eigene Größe",
            frameRate: "Bildrate")
    static let fr = RecorderExportFormatStrings(
            format: "Format d’exportation",
            video: "Vidéo",
            gifSize: "Taille du GIF",
            customSize: "Taille personnalisée",
            frameRate: "Fréquence d’images")
    static let it = RecorderExportFormatStrings(
            format: "Formato di esportazione",
            video: "Video",
            gifSize: "Dimensioni GIF",
            customSize: "Dimensioni personalizzate",
            frameRate: "Frequenza fotogrammi")
    static let ja = RecorderExportFormatStrings(
            format: "書き出し形式",
            video: "動画",
            gifSize: "GIFサイズ",
            customSize: "カスタムサイズ",
            frameRate: "フレームレート")
    static let ko = RecorderExportFormatStrings(
            format: "내보내기 형식",
            video: "동영상",
            gifSize: "GIF 크기",
            customSize: "사용자 지정 크기",
            frameRate: "프레임 속도")
    static let uk = RecorderExportFormatStrings(
            format: "Формат експорту",
            video: "Відео",
            gifSize: "Розмір GIF",
            customSize: "Власний розмір",
            frameRate: "Частота кадрів")
    static let zhHans = RecorderExportFormatStrings(
            format: "导出格式",
            video: "视频",
            gifSize: "GIF 大小",
            customSize: "自定义大小",
            frameRate: "帧率")
    static let zhTW = RecorderExportFormatStrings(
            format: "匯出格式",
            video: "影片",
            gifSize: "GIF 大小",
            customSize: "自訂大小",
            frameRate: "影格率")
    static let zhHK = RecorderExportFormatStrings(
            format: "匯出格式",
            video: "影片",
            gifSize: "GIF 大小",
            customSize: "自訂大小",
            frameRate: "影格率")
    static let ca = RecorderExportFormatStrings(
            format: "Format d’exportació",
            video: "Vídeo",
            gifSize: "Mida del GIF",
            customSize: "Mida personalitzada",
            frameRate: "Freqüència de fotogrames")
}
