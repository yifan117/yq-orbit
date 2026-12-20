// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

import Foundation

struct RecorderExportStrings {
    let speed: String
    let custom: String
    let duration: String
    let previewNote: String
}

extension FeatureStrings {
    static func recorderExport(_ language: AppLanguage) -> RecorderExportStrings {
        RecorderExportStrings.translation(for: language)
    }
}

extension RecorderExportStrings: OrbitLanguageCatalog {
    static let enUS = RecorderExportStrings(
            speed: "Export speed", custom: "Custom speed", duration: "Export duration",
            previewNote: "Applies to video, GIF and shared links. The editing preview stays at 1×; the original recording is unchanged.")
    static let nl = RecorderExportStrings(
            speed: "Exportsnelheid", custom: "Aangepaste snelheid", duration: "Exportduur",
            previewNote: "Geldt voor video, GIF en gedeelde links. De bewerkingsvoorvertoning blijft op 1×. De oorspronkelijke opname blijft ongewijzigd.")
    static let ptBR = RecorderExportStrings(
            speed: "Velocidade de exportação", custom: "Velocidade personalizada", duration: "Duração exportada",
            previewNote: "Vale para vídeo, GIF e links compartilhados. A prévia de edição continua em 1×; a gravação original não muda.")
    static let tr = RecorderExportStrings(
            speed: "Dışa aktarma hızı", custom: "Özel hız", duration: "Dışa aktarılan süre",
            previewNote: "Video, GIF ve paylaşılan bağlantılara uygulanır. Düzenleme önizlemesi 1× hızında kalır; orijinal kayıt değişmez.")
    static let ru = RecorderExportStrings(
            speed: "Скорость экспорта", custom: "Своя скорость", duration: "Длительность экспорта",
            previewNote: "Применяется к видео, GIF и общим ссылкам. Предпросмотр остаётся на скорости 1×; исходная запись не меняется.")
    static let es = RecorderExportStrings(
            speed: "Velocidad de exportación", custom: "Velocidad personalizada", duration: "Duración exportada",
            previewNote: "Se aplica a vídeos, GIF y enlaces compartidos. La vista previa sigue a 1×; la grabación original no cambia.")
    static let ca = RecorderExportStrings(
            speed: "Velocitat del vídeo", custom: "Velocitat personalitzada", duration: "Durada del vídeo",
            previewNote: "S’aplica als vídeos, als GIF i als enllaços compartits. La previsualització d’edició es manté a 1×; la gravació original no canvia.")
    static let sk = RecorderExportStrings(
            speed: "Rýchlosť exportu", custom: "Vlastná rýchlosť", duration: "Dĺžka exportu",
            previewNote: "Platí pre video, GIF a zdieľané odkazy. Náhľad úprav zostáva na 1×, pôvodná nahrávka sa nemení.")
    static let cs = RecorderExportStrings(
            speed: "Rychlost exportu", custom: "Vlastní rychlost", duration: "Délka exportu",
            previewNote: "Platí pro video, GIF a sdílené odkazy. Náhled úprav zůstává na 1×, původní nahrávka se nemění.")
    static let de = RecorderExportStrings(
            speed: "Exportgeschwindigkeit", custom: "Eigene Geschwindigkeit", duration: "Exportdauer",
            previewNote: "Gilt für Videos, GIFs und geteilte Links. Die Bearbeitungsvorschau bleibt bei 1×; die Originalaufnahme bleibt unverändert.")
    static let fr = RecorderExportStrings(
            speed: "Vitesse d’exportation", custom: "Vitesse personnalisée", duration: "Durée exportée",
            previewNote: "S’applique aux vidéos, GIF et liens partagés. L’aperçu de montage reste à 1× ; l’enregistrement original reste inchangé.")
    static let it = RecorderExportStrings(
            speed: "Velocità di esportazione", custom: "Velocità personalizzata", duration: "Durata esportata",
            previewNote: "Si applica a video, GIF e link condivisi. L’anteprima di modifica resta a 1×; la registrazione originale non cambia.")
    static let ja = RecorderExportStrings(
            speed: "書き出し速度", custom: "カスタム速度", duration: "書き出し後の長さ",
            previewNote: "動画、GIF、共有リンクに適用されます。編集プレビューは1×のままで、元の録画は変更されません。")
    static let ko = RecorderExportStrings(
            speed: "내보내기 속도", custom: "사용자 지정 속도", duration: "내보내기 재생 시간",
            previewNote: "동영상, GIF 및 공유 링크에 적용됩니다. 편집 미리보기는 1×로 유지되며 원본 녹화는 변경되지 않습니다.")
    static let uk = RecorderExportStrings(
            speed: "Швидкість експорту", custom: "Власна швидкість", duration: "Тривалість експорту",
            previewNote: "Застосовується до відео, GIF і спільних посилань. Попередній перегляд під час редагування залишається на швидкості 1×; оригінальний запис не змінюється.")
    static let zhHans = RecorderExportStrings(
            speed: "导出速度", custom: "自定义速度", duration: "导出时长",
            previewNote: "适用于视频、GIF 和分享链接。编辑预览保持 1×，原始录制不会改变。")
    static let zhTW = RecorderExportStrings(
            speed: "匯出速度", custom: "自訂速度", duration: "匯出長度",
            previewNote: "適用於影片、GIF 和分享連結。編輯預覽維持 1×，原始錄影不會變更。")
    static let zhHK = RecorderExportStrings(
            speed: "匯出速度", custom: "自訂速度", duration: "匯出長度",
            previewNote: "適用於影片、GIF 和分享連結。編輯預覽維持 1×，原始錄影不會改變。")
}
