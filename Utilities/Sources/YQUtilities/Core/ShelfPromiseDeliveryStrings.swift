// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

/// User-facing copy when an incoming file fails to finish saving
/// or cannot fit on the shelf after it was accepted.
struct ShelfPromiseDeliveryStrings {
    let failedTitle: String
    let failedBody: String
    let fullTitle: String
    let fullBody: String
    let okButton: String

    static func localized(_ language: AppLanguage) -> ShelfPromiseDeliveryStrings {
        ShelfPromiseDeliveryStrings.translation(for: language)
    }
}

extension ShelfPromiseDeliveryStrings: OrbitLanguageCatalog {
    static let enUS = ShelfPromiseDeliveryStrings(
            failedTitle: "Couldn’t add attachment",
            failedBody: "The file never finished saving to the shelf.",
            fullTitle: "Shelf is full",
            fullBody: "The attachment finished saving but there is no room left on the shelf.",
            okButton: "OK")
    static let nl = ShelfPromiseDeliveryStrings(
            failedTitle: "Bijlage toevoegen mislukt",
            failedBody: "Het bestand is niet volledig op de bestandsplank bewaard.",
            fullTitle: "Bestandsplank is vol",
            fullBody: "De bijlage is volledig bewaard, maar de bestandsplank heeft geen ruimte meer.",
            okButton: "OK")
    static let ptBR = ShelfPromiseDeliveryStrings(
            failedTitle: "Não foi possível adicionar o anexo",
            failedBody: "O arquivo não terminou de ser salvo na prateleira.",
            fullTitle: "Prateleira cheia",
            fullBody: "O anexo terminou de ser salvo, mas não há espaço na prateleira.",
            okButton: "OK")
    static let tr = ShelfPromiseDeliveryStrings(
            failedTitle: "Eklenemedi",
            failedBody: "Dosya rafa kaydedilirken tamamlanmadı.",
            fullTitle: "Raf dolu",
            fullBody: "Ek kaydedildi ancak rafta yer kalmadı.",
            okButton: "Tamam")
    static let ru = ShelfPromiseDeliveryStrings(
            failedTitle: "Не удалось добавить вложение",
            failedBody: "Файл так и не закончил сохраняться на полку.",
            fullTitle: "Полка заполнена",
            fullBody: "Вложение сохранилось, но на полке больше нет места.",
            okButton: "OK")
    static let es = ShelfPromiseDeliveryStrings(
            failedTitle: "No se pudo añadir el adjunto",
            failedBody: "El archivo no terminó de guardarse en la bandeja.",
            fullTitle: "Bandeja llena",
            fullBody: "El adjunto terminó de guardarse, pero no queda sitio en la bandeja.",
            okButton: "OK")
    static let ca = ShelfPromiseDeliveryStrings(
            failedTitle: "No s’ha pogut afegir l’adjunt",
            failedBody: "L’arxiu no s’ha acabat de desar al prestatge.",
            fullTitle: "El prestatge és ple",
            fullBody: "L’adjunt s’ha acabat de desar, però no queda espai al prestatge.",
            okButton: "D’acord")
    static let sk = ShelfPromiseDeliveryStrings(
            failedTitle: "Nepodarilo sa pridať prílohu",
            failedBody: "Ukladanie súboru na policu sa nedokončilo.",
            fullTitle: "Polica je plná",
            fullBody: "Príloha sa uložila, no na polici už nie je miesto.",
            okButton: "OK")
    static let cs = ShelfPromiseDeliveryStrings(
            failedTitle: "Nepodařilo se přidat přílohu",
            failedBody: "Ukládání souboru na polici se nedokončilo.",
            fullTitle: "Police je plná",
            fullBody: "Příloha se uložila, ale na polici už není místo.",
            okButton: "OK")
    static let de = ShelfPromiseDeliveryStrings(
            failedTitle: "Anhang konnte nicht hinzugefügt werden",
            failedBody: "Die Datei wurde nicht vollständig im Ablagefach gespeichert.",
            fullTitle: "Ablagefach voll",
            fullBody: "Der Anhang wurde gespeichert, aber im Ablagefach ist kein Platz mehr.",
            okButton: "OK")
    static let fr = ShelfPromiseDeliveryStrings(
            failedTitle: "Impossible d’ajouter la pièce jointe",
            failedBody: "Le fichier n’a pas fini d’être enregistré sur l’étagère.",
            fullTitle: "Étagère pleine",
            fullBody: "La pièce jointe a fini d’être enregistrée, mais il n’y a plus de place.",
            okButton: "OK")
    static let it = ShelfPromiseDeliveryStrings(
            failedTitle: "Impossibile aggiungere l’allegato",
            failedBody: "Il file non ha finito di salvarsi sullo scaffale.",
            fullTitle: "Scaffale pieno",
            fullBody: "L’allegato si è salvato, ma sullo scaffale non c’è più spazio.",
            okButton: "OK")
    static let ja = ShelfPromiseDeliveryStrings(
            failedTitle: "添付ファイルを追加できませんでした",
            failedBody: "ファイルのシェルフへの保存が完了しませんでした。",
            fullTitle: "シェルフがいっぱいです",
            fullBody: "保存は完了しましたが、シェルフに空きがありません。",
            okButton: "OK")
    static let ko = ShelfPromiseDeliveryStrings(
            failedTitle: "첨부 파일을 추가할 수 없음",
            failedBody: "파일이 선반에 완전히 저장되지 않았습니다.",
            fullTitle: "선반이 가득 참",
            fullBody: "첨부가 저장되었지만 선반에 남은 공간이 없습니다.",
            okButton: "확인")
    static let zhHans = ShelfPromiseDeliveryStrings(
            failedTitle: "无法添加附件",
            failedBody: "文件未能完成保存到临时搁板。",
            fullTitle: "临时搁板已满",
            fullBody: "附件已保存，但临时搁板已没有空间。",
            okButton: "好")
    static let zhTW = ShelfPromiseDeliveryStrings(
            failedTitle: "無法加入附件",
            failedBody: "檔案未能完成儲存到暫存架。",
            fullTitle: "暫存架已滿",
            fullBody: "附件已儲存，但暫存架已沒有空間。",
            okButton: "好")
    static let zhHK = zhTW
    static let uk = ShelfPromiseDeliveryStrings(
            failedTitle: "Не вдалося додати вкладення",
            failedBody: "Файл так і не завершив зберігання на полицю.",
            fullTitle: "Полиця заповнена",
            fullBody: "Вкладення збереглося, але на полиці більше немає місця.",
            okButton: "OK")
}
