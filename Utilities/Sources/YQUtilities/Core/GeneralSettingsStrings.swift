// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Plain-language copy for the General page: one short line per control and
/// one per panel section, so the page explains itself without paragraphs.
struct GeneralSettingsStrings {
    let pageDescription: String
    let appearanceCaption: String
    let launchAtLoginCaption: String
    let liquidGlassCaption: String
    let liquidGlassOtherWindows: String
    let panelIntro: String
    let panelReorderHint: String
    let menuBarIconTitle: String
    let menuBarIconCaption: String
    let menuBarIconOther: String
    let menuBarIconOtherCaption: String
    let menuBarIconUnknown: String
    let menuBarIconReset: String
    let iconMissingTitle: String
    let iconMissingCaption: String
    let sectionKeepAwake: String
    let sectionDisplays: String
    let sectionMixer: String
    let sectionSystem: String
    let sectionNetwork: String
    let sectionDisks: String
    let sectionPower: String
    let sectionFanControl: String
    let sectionUtilities: String
    let sectionControls: String
    let sectionToggles: String
}

extension FeatureStrings {
    static func generalSettings(_ language: AppLanguage) -> GeneralSettingsStrings {
        switch language {
        case .enUS: return .enUS
        case .nl: return .nl
        case .ptBR: return .ptBR
        case .tr: return .tr
        case .ru: return .ru
        case .es: return .es
        case .ca: return .ca
        case .sk: return .sk
        case .cs: return .cs
        case .de: return .de
        case .fr: return .fr
        case .it: return .it
        case .ja: return .ja
        case .ko: return .ko
        case .uk: return .uk
        case .zhHans: return .zhHans
        case .zhTW: return .zhTW
        case .zhHK: return .zhHK
        }
    }
}

extension GeneralSettingsStrings {
    static let uk = GeneralSettingsStrings(
        pageDescription: "Як запускається Orbit Utilities, який має вигляд і що показує панель на смузі меню.",
        appearanceCaption: "Стосується лише вікон і панелей Orbit Utilities, а не всього Mac.",
        launchAtLoginCaption: "Автоматично відкривається щоразу після запуску Mac.",
        liquidGlassCaption: "Прозорі панелі з ефектом скла.",
        liquidGlassOtherWindows: "Інші вікна й панелі",
        panelIntro: "Натисніть значок Orbit Utilities на смузі меню, щоб відкрити панель. Вкладки розташовані в такому порядку.",
        panelReorderHint: "Перетягуйте, щоб змінити порядок. Вимкніть те, що вам не потрібно.",
        menuBarIconTitle: "Значок на смузі меню",
        menuBarIconCaption: "Виберіть значок, який Orbit Utilities показує на смузі меню.",
        menuBarIconOther: "Інший символ",
        menuBarIconOtherCaption: "Введіть назву будь-якого символу SF Symbols. Залиште поле порожнім, щоб використовувати значок Orbit Utilities.",
        menuBarIconUnknown: "На цьому Mac немає символу з такою назвою.",
        menuBarIconReset: "Використовувати значок Orbit Utilities",
        iconMissingTitle: "Не можете знайти значок?",
        iconMissingCaption: "Переповнена смуга меню може його приховати, особливо на Mac із вирізом.",
        sectionKeepAwake: "Не дає Mac заснути стільки, скільки потрібно.",
        sectionDisplays: "Яскравість екранів.",
        sectionMixer: "Гучність кожної програми на окремому повзунку.",
        sectionSystem: "Процесор, графіка й пам’ять з першого погляду.",
        sectionNetwork: "Швидкість інтернету та програми, що ним користуються.",
        sectionDisks: "Вільне місце й активність дисків.",
        sectionPower: "Акумулятор, заряджання та споживання енергії.",
        sectionFanControl: "Швидкість вентиляторів і власна крива їхньої роботи.",
        sectionUtilities: "Знімки екрана, очищення, оновлення та інші інструменти.",
        sectionControls: "Перемикачі функцій миші, клавіатури й вікон.",
        sectionToggles: "Дії одним натисканням, як-от темний режим і вимкнення мікрофона."
    )

    static let enUS = GeneralSettingsStrings(
        pageDescription: "Choose how Orbit Utilities looks and when it opens.",
        appearanceCaption: "Only changes the windows and menus in Orbit Utilities.",
        launchAtLoginCaption: "Have your tools ready when you sign in to this Mac.",
        liquidGlassCaption: "Let a little of the desktop show through.",
        liquidGlassOtherWindows: "Other windows and panels",
        panelIntro: "Choose the tabs you see when you click the menu bar icon.",
        panelReorderHint: "Drag a row to move it. Turn off a tab to hide it without removing its tools.",
        menuBarIconTitle: "Choose an icon",
        menuBarIconCaption: "Pick a symbol to recognise your menu at a glance.",
        menuBarIconOther: "Custom symbol",
        menuBarIconOtherCaption: "Enter an SF Symbol name or clear the field to restore the Orbit icon.",
        menuBarIconUnknown: "That symbol is unavailable on this Mac.",
        menuBarIconReset: "Use the Orbit icon",
        iconMissingTitle: "Missing from the menu bar?",
        iconMissingCaption: "Bring the icon back into view if space is tight.",
        sectionKeepAwake: "Keep your Mac awake while work finishes.",
        sectionDisplays: "Adjust the brightness of each screen.",
        sectionMixer: "Set a different volume for each app.",
        sectionSystem: "Check processor load and memory pressure.",
        sectionNetwork: "See which apps are sending or receiving data.",
        sectionDisks: "Check drive activity and available space.",
        sectionPower: "Look up battery status and charging speed.",
        sectionFanControl: "Review fan speeds and temperature curves.",
        sectionUtilities: "Reach capture, cleanup and update tools.",
        sectionControls: "Adjust how keys, windows and your pointer behave.",
        sectionToggles: "Mute your mic or switch to dark mode."
    )

    static let nl = GeneralSettingsStrings(
        pageDescription: "Hoe Orbit Utilities start, eruitziet en wat het menubalkpaneel toont.",
        appearanceCaption: "Geldt voor vensters en panelen van Orbit Utilities, niet voor de hele Mac.",
        launchAtLoginCaption: "Opent automatisch telkens wanneer je de Mac aanzet.",
        liquidGlassCaption: "Doorzichtige, glasachtige panelen.",
        liquidGlassOtherWindows: "Andere vensters en panelen",
        panelIntro: "Klik op het Orbit Utilities-symbool in de menubalk om het paneel te openen. De tabbladen staan in deze volgorde.",
        panelReorderHint: "Sleep om de volgorde te wijzigen. Schakel uit wat je niet nodig hebt.",
        menuBarIconTitle: "Menubalksymbool",
        menuBarIconCaption: "Kies het symbool van Orbit Utilities in de menubalk.",
        menuBarIconOther: "Ander symbool",
        menuBarIconOtherCaption: "Typ de naam van een SF Symbol. Laat dit leeg om het Orbit Utilities-symbool te gebruiken.",
        menuBarIconUnknown: "Deze Mac heeft geen symbool met die naam.",
        menuBarIconReset: "Gebruik het Orbit Utilities-symbool",
        iconMissingTitle: "Kun je het symbool niet vinden?",
        iconMissingCaption: "Een volle menubalk kan het verbergen, vooral op Macs met een inkeping.",
        sectionKeepAwake: "Houdt je Mac wakker zolang je wilt.",
        sectionDisplays: "Helderheid van je beeldschermen.",
        sectionMixer: "Volume per app, elk met een eigen schuifknop.",
        sectionSystem: "Processor, grafische processor en geheugen in één oogopslag.",
        sectionNetwork: "Internetsnelheid en welke apps het gebruiken.",
        sectionDisks: "Vrije ruimte en schijfactiviteit.",
        sectionPower: "Batterij, opladen en stroomverbruik.",
        sectionFanControl: "Ventilatorsnelheden en je eigen ventilatorcurve.",
        sectionUtilities: "Schermafbeeldingen, opruimen, updates en andere hulpmiddelen.",
        sectionControls: "Schakelaars voor muis-, toetsenbord- en vensterfuncties.",
        sectionToggles: "Acties met één klik, zoals donkere modus en microfoon uitschakelen."
    )

    static let ptBR = GeneralSettingsStrings(
        pageDescription: "Como o Orbit Utilities inicia, como ele aparece e o que o painel da barra de menus mostra.",
        appearanceCaption: "Vale para as janelas e painéis do Orbit Utilities, não para o Mac inteiro.",
        launchAtLoginCaption: "Abre sozinho toda vez que você liga o Mac.",
        liquidGlassCaption: "Painéis translúcidos, com aparência de vidro.",
        liquidGlassOtherWindows: "Outras janelas e painéis",
        panelIntro: "Clique no ícone do Orbit Utilities na barra de menus para abrir o painel. As abas aparecem nesta ordem.",
        panelReorderHint: "Arraste para reordenar. Desligue o que você não precisa.",
        menuBarIconTitle: "Ícone da barra de menus",
        menuBarIconCaption: "Escolha o ícone que o Orbit Utilities mostra na barra de menus.",
        menuBarIconOther: "Outro símbolo",
        menuBarIconOtherCaption: "Digite o nome de qualquer SF Symbol. Deixe vazio para usar o ícone do Orbit Utilities.",
        menuBarIconUnknown: "Este Mac não tem um símbolo com esse nome.",
        menuBarIconReset: "Usar o ícone do Orbit Utilities",
        iconMissingTitle: "Não encontra o ícone?",
        iconMissingCaption: "Uma barra de menus cheia pode escondê-lo, principalmente em Macs com notch.",
        sectionKeepAwake: "Mantém o Mac acordado pelo tempo que você quiser.",
        sectionDisplays: "Brilho das suas telas.",
        sectionMixer: "Volume de cada app, um controle para cada um.",
        sectionSystem: "Processador, gráficos e memória num relance.",
        sectionNetwork: "Velocidade da internet e quais apps estão usando.",
        sectionDisks: "Espaço livre e atividade dos discos.",
        sectionPower: "Bateria, carregamento e consumo de energia.",
        sectionFanControl: "Velocidade das ventoinhas e sua própria curva.",
        sectionUtilities: "Capturas de tela, limpeza, atualizações e outras ferramentas.",
        sectionControls: "Chaves para recursos de mouse, teclado e janelas.",
        sectionToggles: "Ações de um clique, como modo escuro e silenciar o microfone."
    )

    static let tr = GeneralSettingsStrings(
        pageDescription: "Orbit Utilities’in nasıl başladığı, nasıl göründüğü ve menü çubuğu panelinin neler gösterdiği.",
        appearanceCaption: "Yalnızca Orbit Utilities’in kendi pencereleri ve panelleri için geçerlidir, tüm Mac için değil.",
        launchAtLoginCaption: "Mac’i her açtığınızda kendiliğinden açılır.",
        liquidGlassCaption: "Cam görünümlü, yarı saydam paneller.",
        liquidGlassOtherWindows: "Diğer pencereler ve paneller",
        panelIntro: "Paneli açmak için menü çubuğundaki Orbit Utilities simgesine tıklayın. Sekmeler bu sırayla görünür.",
        panelReorderHint: "Sıralamak için sürükleyin. İhtiyaç duymadıklarınızı kapatın.",
        menuBarIconTitle: "Menü çubuğu simgesi",
        menuBarIconCaption: "Orbit Utilities’in menü çubuğunda gösterdiği simgeyi seçin.",
        menuBarIconOther: "Başka bir sembol",
        menuBarIconOtherCaption: "Herhangi bir SF Symbol adını yazın. Orbit Utilities simgesini kullanmak için boş bırakın.",
        menuBarIconUnknown: "Bu Mac’te bu adda bir sembol yok.",
        menuBarIconReset: "Orbit Utilities simgesini kullan",
        iconMissingTitle: "Simgeyi bulamıyor musunuz?",
        iconMissingCaption: "Dolu bir menü çubuğu simgeyi gizleyebilir; özellikle çentikli Mac’lerde.",
        sectionKeepAwake: "Mac’i istediğiniz süre boyunca uyanık tutar.",
        sectionDisplays: "Ekranlarınızın parlaklığı.",
        sectionMixer: "Her uygulamanın sesi, her biri için ayrı bir sürgü.",
        sectionSystem: "İşlemci, grafik ve bellek bir bakışta.",
        sectionNetwork: "İnternet hızı ve hangi uygulamaların kullandığı.",
        sectionDisks: "Boş alan ve disk etkinliği.",
        sectionPower: "Pil, şarj ve güç kullanımı.",
        sectionFanControl: "Fan hızları ve kendi fan eğriniz.",
        sectionUtilities: "Ekran görüntüleri, temizleyici, güncellemeler ve diğer araçlar.",
        sectionControls: "Fare, klavye ve pencere özellikleri için anahtarlar.",
        sectionToggles: "Karanlık mod ve mikrofonu sessize alma gibi tek tıklık eylemler."
    )

    static let ru = GeneralSettingsStrings(
        pageDescription: "Как Orbit Utilities запускается, как выглядит и что показывает панель в строке меню.",
        appearanceCaption: "Действует только на окна и панели Orbit Utilities, а не на весь Mac.",
        launchAtLoginCaption: "Открывается сам при каждом включении Mac.",
        liquidGlassCaption: "Полупрозрачные панели, похожие на стекло.",
        liquidGlassOtherWindows: "Другие окна и панели",
        panelIntro: "Нажмите значок Orbit Utilities в строке меню, чтобы открыть панель. Вкладки идут в этом порядке.",
        panelReorderHint: "Перетаскивайте, чтобы изменить порядок. Выключите то, что вам не нужно.",
        menuBarIconTitle: "Значок в строке меню",
        menuBarIconCaption: "Выберите значок, который Orbit Utilities показывает в строке меню.",
        menuBarIconOther: "Другой символ",
        menuBarIconOtherCaption: "Введите название любого символа SF Symbols. Оставьте поле пустым, чтобы использовать значок Orbit Utilities.",
        menuBarIconUnknown: "На этом Mac нет символа с таким названием.",
        menuBarIconReset: "Использовать значок Orbit Utilities",
        iconMissingTitle: "Не находите значок?",
        iconMissingCaption: "Переполненная строка меню может его скрыть, особенно на Mac с вырезом.",
        sectionKeepAwake: "Не даёт Mac уснуть столько, сколько вы захотите.",
        sectionDisplays: "Яркость ваших экранов.",
        sectionMixer: "Громкость каждого приложения, свой ползунок для каждого.",
        sectionSystem: "Процессор, графика и память с одного взгляда.",
        sectionNetwork: "Скорость интернета и какие приложения его используют.",
        sectionDisks: "Свободное место и активность дисков.",
        sectionPower: "Батарея, зарядка и энергопотребление.",
        sectionFanControl: "Скорость вентиляторов и ваша собственная кривая.",
        sectionUtilities: "Снимки экрана, очистка, обновления и другие инструменты.",
        sectionControls: "Переключатели для функций мыши, клавиатуры и окон.",
        sectionToggles: "Действия в одно нажатие, например тёмный режим и отключение микрофона."
    )

    static let es = GeneralSettingsStrings(
        pageDescription: "Cómo se inicia Orbit Utilities, cómo se ve y qué muestra el panel de la barra de menús.",
        appearanceCaption: "Solo afecta a las ventanas y paneles de Orbit Utilities, no a todo el Mac.",
        launchAtLoginCaption: "Se abre solo cada vez que enciendes el Mac.",
        liquidGlassCaption: "Paneles translúcidos, con aspecto de cristal.",
        liquidGlassOtherWindows: "Otras ventanas y paneles",
        panelIntro: "Haz clic en el icono de Orbit Utilities en la barra de menús para abrir el panel. Sus pestañas aparecen en este orden.",
        panelReorderHint: "Arrastra para reordenar. Desactiva lo que no necesites.",
        menuBarIconTitle: "Icono de la barra de menús",
        menuBarIconCaption: "Elige el icono que Orbit Utilities muestra en la barra de menús.",
        menuBarIconOther: "Otro símbolo",
        menuBarIconOtherCaption: "Escribe el nombre de cualquier SF Symbol. Déjalo vacío para usar el icono de Orbit Utilities.",
        menuBarIconUnknown: "Este Mac no tiene ningún símbolo con ese nombre.",
        menuBarIconReset: "Usar el icono de Orbit Utilities",
        iconMissingTitle: "¿No encuentras el icono?",
        iconMissingCaption: "Una barra de menús llena puede ocultarlo, sobre todo en Macs con notch.",
        sectionKeepAwake: "Mantiene el Mac despierto todo el tiempo que quieras.",
        sectionDisplays: "Brillo de tus pantallas.",
        sectionMixer: "Volumen de cada app, con un control para cada una.",
        sectionSystem: "Procesador, gráficos y memoria de un vistazo.",
        sectionNetwork: "Velocidad de internet y qué apps la están usando.",
        sectionDisks: "Espacio libre y actividad de los discos.",
        sectionPower: "Batería, carga y consumo de energía.",
        sectionFanControl: "Velocidad de los ventiladores y tu propia curva.",
        sectionUtilities: "Capturas de pantalla, limpieza, actualizaciones y otras herramientas.",
        sectionControls: "Interruptores para funciones de ratón, teclado y ventanas.",
        sectionToggles: "Acciones de un clic, como el modo oscuro y silenciar el micrófono."
    )

    static let ca = GeneralSettingsStrings(
        pageDescription: "Com s’inicia el Orbit Utilities, quin aspecte té i què mostra el tauler de la barra de menús.",
        appearanceCaption: "S’aplica a les finestres i els taulers del Orbit Utilities, no a tot el Mac.",
        launchAtLoginCaption: "S’obre sol cada vegada que engegues el Mac.",
        liquidGlassCaption: "Taulers translúcids, amb aspecte de vidre.",
        liquidGlassOtherWindows: "Altres finestres i taulers",
        panelIntro: "Fes clic a la icona del Orbit Utilities a la barra de menús per obrir el tauler. Les pestanyes apareixen en aquest ordre.",
        panelReorderHint: "Arrossega per reordenar. Desactiva el que no necessitis.",
        menuBarIconTitle: "Icona de la barra de menús",
        menuBarIconCaption: "Tria la icona que el Orbit Utilities mostra a la barra de menús.",
        menuBarIconOther: "Un altre símbol",
        menuBarIconOtherCaption: "Escriu el nom de qualsevol SF Symbol. Deixa-ho en blanc per fer servir la icona del Orbit Utilities.",
        menuBarIconUnknown: "Aquest Mac no té cap símbol amb aquest nom.",
        menuBarIconReset: "Utilitza la icona del Orbit Utilities",
        iconMissingTitle: "No trobes la icona?",
        // No Apple or TERMCAT form exists for the display cutout, and “osca” and “notch” both circulate. “Osca” is in Softcatalà’s dictionary and Viquipèdia, so this first mention gives both; “osca” elsewhere.
        iconMissingCaption: "Una barra de menús plena pot ocultar-la, sobretot als Mac amb osca (notch).",
        sectionKeepAwake: "Manté el Mac actiu tant de temps com vulguis.",
        sectionDisplays: "Brillantor de les pantalles.",
        sectionMixer: "Volum de cada app, amb un regulador per a cadascuna.",
        sectionSystem: "Processador, gràfics i memòria d’un cop d’ull.",
        sectionNetwork: "Velocitat d’internet i quines apps en fan ús.",
        sectionDisks: "Espai lliure i activitat dels discos.",
        sectionPower: "Bateria, càrrega i consum d’energia.",
        sectionFanControl: "Velocitat dels ventiladors i corba de ventilació pròpia.",
        sectionUtilities: "Captures de pantalla, netejador, actualitzacions i altres eines.",
        sectionControls: "Interruptors per a funcions del ratolí, el teclat i les finestres.",
        sectionToggles: "Accions d’un sol clic, com ara el mode fosc o silenciar el micròfon."
    )

    static let sk = GeneralSettingsStrings(
        pageDescription: "Ako sa Orbit Utilities spúšťa, ako vyzerá a čo zobrazuje jeho panel v lište.",
        appearanceCaption: "Platí len pre vlastné okná a panely Orbit Utilities, nie pre celý Mac.",
        launchAtLoginCaption: "Otvorí sa sám vždy, keď zapnete Mac.",
        liquidGlassCaption: "Priehľadné panely v štýle skla.",
        liquidGlassOtherWindows: "Ostatné okná a panely",
        panelIntro: "Kliknutím na ikonu Orbit Utilities v lište otvoríte panel. Jeho karty sa zobrazujú v tomto poradí.",
        panelReorderHint: "Presunutím zmeníte poradie. Vypnite čokoľvek, čo nepotrebujete.",
        menuBarIconTitle: "Ikona v lište s ponukami",
        menuBarIconCaption: "Vyberte ikonu, ktorú Orbit Utilities zobrazuje v lište s ponukami.",
        menuBarIconOther: "Iný symbol",
        menuBarIconOtherCaption: "Zadajte názov ľubovoľného symbolu SF Symbols. Ak chcete použiť ikonu Orbit Utilities, nechajte pole prázdne.",
        menuBarIconUnknown: "Tento Mac nemá symbol s týmto názvom.",
        menuBarIconReset: "Použiť ikonu Orbit Utilities",
        iconMissingTitle: "Nemôžete nájsť ikonu?",
        iconMissingCaption: "Preplnená lišta ju môže skryť, najmä na Macoch s výrezom.",
        sectionKeepAwake: "Udrží váš Mac prebudený tak dlho, ako chcete.",
        sectionDisplays: "Jas vašich obrazoviek.",
        sectionMixer: "Hlasitosť každej aplikácie, každá má vlastný posuvník.",
        sectionSystem: "Procesor, grafika a pamäť na jeden pohľad.",
        sectionNetwork: "Rýchlosť internetu a ktoré aplikácie ho využívajú.",
        sectionDisks: "Voľné miesto a aktivita disku.",
        sectionPower: "Batéria, nabíjanie a spotreba energie.",
        sectionFanControl: "Rýchlosť ventilátorov a vlastná krivka ventilátora.",
        sectionUtilities: "Snímky obrazovky, čistenie, aktualizácie a ďalšie nástroje.",
        sectionControls: "Prepínače pre funkcie myši, klávesnice a okien.",
        sectionToggles: "Akcie na jedno kliknutie, napríklad tmavý režim a stlmenie mikrofónu."
    )

    static let cs = GeneralSettingsStrings(
        pageDescription: "Jak se Orbit Utilities spouští, jak vypadá a co zobrazuje jeho panel na liště.",
        appearanceCaption: "Platí jen pro vlastní okna a panely Orbit Utilities, ne pro celý Mac.",
        launchAtLoginCaption: "Otevře se sám pokaždé, když zapnete Mac.",
        liquidGlassCaption: "Průhledné panely ve stylu skla.",
        liquidGlassOtherWindows: "Ostatní okna a panely",
        panelIntro: "Kliknutím na ikonu Orbit Utilities na liště otevřete panel. Jeho karty se zobrazují v tomto pořadí.",
        panelReorderHint: "Přetažením změníte pořadí. Vypněte cokoli, co nepotřebujete.",
        menuBarIconTitle: "Ikona na řádku nabídek",
        menuBarIconCaption: "Vyberte ikonu, kterou Orbit Utilities zobrazuje na řádku nabídek.",
        menuBarIconOther: "Jiný symbol",
        menuBarIconOtherCaption: "Zadejte název libovolného symbolu SF Symbols. Pokud chcete použít ikonu Orbit Utilities, nechte pole prázdné.",
        menuBarIconUnknown: "Tento Mac nemá symbol s tímto názvem.",
        menuBarIconReset: "Použít ikonu Orbit Utilities",
        iconMissingTitle: "Nemůžete najít ikonu?",
        iconMissingCaption: "Přeplněný řádek nabídek ji může skrýt, zejména na Macích s výřezem.",
        sectionKeepAwake: "Udrží váš Mac probuzený tak dlouho, jak chcete.",
        sectionDisplays: "Jas vašich obrazovek.",
        sectionMixer: "Hlasitost každé aplikace, každá má vlastní posuvník.",
        sectionSystem: "Procesor, grafika a paměť na jeden pohled.",
        sectionNetwork: "Rychlost internetu a které aplikace ho využívají.",
        sectionDisks: "Volné místo a aktivita disku.",
        sectionPower: "Baterie, nabíjení a spotřeba energie.",
        sectionFanControl: "Rychlost ventilátorů a vlastní křivka ventilátoru.",
        sectionUtilities: "Snímky obrazovky, čištění, aktualizace a další nástroje.",
        sectionControls: "Přepínače pro funkce myši, klávesnice a oken.",
        sectionToggles: "Akce na jedno kliknutí, například tmavý režim a ztlumení mikrofonu."
    )

    static let de = GeneralSettingsStrings(
        pageDescription: "Wie Orbit Utilities startet, wie es aussieht und was das Panel in der Menüleiste zeigt.",
        appearanceCaption: "Gilt nur für die Fenster und Panels von Orbit Utilities, nicht für den ganzen Mac.",
        launchAtLoginCaption: "Öffnet sich von selbst, sobald du den Mac einschaltest.",
        liquidGlassCaption: "Durchscheinende Panels wie aus Glas.",
        liquidGlassOtherWindows: "Andere Fenster und Panels",
        panelIntro: "Klicke auf das Orbit Utilities-Symbol in der Menüleiste, um das Panel zu öffnen. Die Tabs erscheinen in dieser Reihenfolge.",
        panelReorderHint: "Zum Umsortieren ziehen. Was du nicht brauchst, einfach ausschalten.",
        menuBarIconTitle: "Menüleistensymbol",
        menuBarIconCaption: "Wähle das Symbol, das Orbit Utilities in der Menüleiste zeigt.",
        menuBarIconOther: "Anderes Symbol",
        menuBarIconOtherCaption: "Gib den Namen eines beliebigen SF Symbols ein. Lass das Feld leer, um das Orbit Utilities-Symbol zu verwenden.",
        menuBarIconUnknown: "Auf diesem Mac gibt es kein Symbol mit diesem Namen.",
        menuBarIconReset: "Orbit Utilities-Symbol verwenden",
        iconMissingTitle: "Symbol nicht zu finden?",
        iconMissingCaption: "Eine volle Menüleiste kann es verbergen, vor allem bei Macs mit Notch.",
        sectionKeepAwake: "Hält den Mac so lange wach, wie du willst.",
        sectionDisplays: "Helligkeit deiner Bildschirme.",
        sectionMixer: "Lautstärke jeder App, mit einem eigenen Regler.",
        sectionSystem: "Prozessor, Grafik und Speicher auf einen Blick.",
        sectionNetwork: "Internetgeschwindigkeit und welche Apps sie nutzen.",
        sectionDisks: "Freier Speicherplatz und Festplattenaktivität.",
        sectionPower: "Batterie, Laden und Stromverbrauch.",
        sectionFanControl: "Lüfterdrehzahlen und deine eigene Lüfterkurve.",
        sectionUtilities: "Bildschirmfotos, Bereinigung, Updates und weitere Werkzeuge.",
        sectionControls: "Schalter für Maus-, Tastatur- und Fensterfunktionen.",
        sectionToggles: "Aktionen mit einem Klick, etwa Dunkelmodus und Mikrofon stummschalten."
    )

    static let fr = GeneralSettingsStrings(
        pageDescription: "Comment Orbit Utilities démarre, à quoi il ressemble et ce que montre le panneau de la barre des menus.",
        appearanceCaption: "Ne concerne que les fenêtres et panneaux de Orbit Utilities, pas tout le Mac.",
        launchAtLoginCaption: "S’ouvre tout seul à chaque démarrage du Mac.",
        liquidGlassCaption: "Panneaux translucides, à l’aspect de verre.",
        liquidGlassOtherWindows: "Autres fenêtres et panneaux",
        panelIntro: "Cliquez sur l’icône de Orbit Utilities dans la barre des menus pour ouvrir le panneau. Ses onglets apparaissent dans cet ordre.",
        panelReorderHint: "Glissez pour réordonner. Désactivez ce dont vous n’avez pas besoin.",
        menuBarIconTitle: "Icône de la barre des menus",
        menuBarIconCaption: "Choisissez l’icône que Orbit Utilities affiche dans la barre des menus.",
        menuBarIconOther: "Autre symbole",
        menuBarIconOtherCaption: "Saisissez le nom de n’importe quel SF Symbol. Laissez vide pour utiliser l’icône de Orbit Utilities.",
        menuBarIconUnknown: "Ce Mac n’a aucun symbole portant ce nom.",
        menuBarIconReset: "Utiliser l’icône de Orbit Utilities",
        iconMissingTitle: "Vous ne trouvez pas l’icône\u{00A0}?",
        iconMissingCaption: "Une barre des menus encombrée peut la masquer, surtout sur les Mac avec encoche.",
        sectionKeepAwake: "Garde le Mac éveillé aussi longtemps que vous voulez.",
        sectionDisplays: "Luminosité de vos écrans.",
        sectionMixer: "Volume de chaque app, avec un curseur pour chacune.",
        sectionSystem: "Processeur, graphismes et mémoire en un coup d’œil.",
        sectionNetwork: "Vitesse d’Internet et apps qui l’utilisent.",
        sectionDisks: "Espace libre et activité des disques.",
        sectionPower: "Batterie, charge et consommation d’énergie.",
        sectionFanControl: "Vitesse des ventilateurs et votre propre courbe.",
        sectionUtilities: "Captures d’écran, nettoyage, mises à jour et autres outils.",
        sectionControls: "Interrupteurs pour les fonctions de souris, clavier et fenêtres.",
        sectionToggles: "Actions en un clic, comme le mode sombre et la coupure du micro."
    )

    static let it = GeneralSettingsStrings(
        pageDescription: "Come si avvia Orbit Utilities, che aspetto ha e cosa mostra il pannello nella barra dei menu.",
        appearanceCaption: "Vale solo per le finestre e i pannelli di Orbit Utilities, non per tutto il Mac.",
        launchAtLoginCaption: "Si apre da solo ogni volta che accendi il Mac.",
        liquidGlassCaption: "Pannelli traslucidi, con l’aspetto del vetro.",
        liquidGlassOtherWindows: "Altre finestre e pannelli",
        panelIntro: "Fai clic sull’icona di Orbit Utilities nella barra dei menu per aprire il pannello. Le sue schede compaiono in questo ordine.",
        panelReorderHint: "Trascina per riordinare. Disattiva ciò che non ti serve.",
        menuBarIconTitle: "Icona della barra dei menu",
        menuBarIconCaption: "Scegli l’icona che Orbit Utilities mostra nella barra dei menu.",
        menuBarIconOther: "Altro simbolo",
        menuBarIconOtherCaption: "Digita il nome di un qualsiasi SF Symbol. Lascia vuoto per usare l’icona di Orbit Utilities.",
        menuBarIconUnknown: "Questo Mac non ha nessun simbolo con questo nome.",
        menuBarIconReset: "Usa l’icona di Orbit Utilities",
        iconMissingTitle: "Non trovi l’icona?",
        iconMissingCaption: "Una barra dei menu affollata può nasconderla, soprattutto sui Mac con notch.",
        sectionKeepAwake: "Tiene il Mac sveglio per tutto il tempo che vuoi.",
        sectionDisplays: "Luminosità dei tuoi schermi.",
        sectionMixer: "Volume di ogni app, con un cursore per ciascuna.",
        sectionSystem: "Processore, grafica e memoria a colpo d’occhio.",
        sectionNetwork: "Velocità di Internet e quali app la stanno usando.",
        sectionDisks: "Spazio libero e attività dei dischi.",
        sectionPower: "Batteria, ricarica e consumo di energia.",
        sectionFanControl: "Velocità delle ventole e la tua curva personale.",
        sectionUtilities: "Istantanee, pulizia, aggiornamenti e altri strumenti.",
        sectionControls: "Interruttori per le funzioni di mouse, tastiera e finestre.",
        sectionToggles: "Azioni con un clic, come la modalità scura e il silenziamento del microfono."
    )

    static let ja = GeneralSettingsStrings(
        pageDescription: "Orbit Utilities の起動方法、外観、メニューバーのパネルに表示する内容。",
        appearanceCaption: "Orbit Utilities のウインドウとパネルにだけ適用され、Mac 全体には影響しません。",
        launchAtLoginCaption: "Mac の電源を入れるたびに自動で開きます。",
        liquidGlassCaption: "ガラスのように透ける半透明のパネル。",
        liquidGlassOtherWindows: "ほかのウインドウとパネル",
        panelIntro: "メニューバーの Orbit Utilities アイコンをクリックするとパネルが開きます。タブはこの順番で表示されます。",
        panelReorderHint: "ドラッグして並べ替え。不要なものはオフにします。",
        menuBarIconTitle: "メニューバーのアイコン",
        menuBarIconCaption: "Orbit Utilities がメニューバーに表示するアイコンを選びます。",
        menuBarIconOther: "ほかのシンボル",
        menuBarIconOtherCaption: "SF Symbols のシンボル名を入力します。空欄にすると Orbit Utilities のアイコンを使います。",
        menuBarIconUnknown: "この Mac にはその名前のシンボルがありません。",
        menuBarIconReset: "Orbit Utilities のアイコンを使用",
        iconMissingTitle: "アイコンが見つからない場合",
        iconMissingCaption: "メニューバーがいっぱいだと隠れることがあります。ノッチのある Mac では特によく起こります。",
        sectionKeepAwake: "好きな時間だけ Mac をスリープさせません。",
        sectionDisplays: "ディスプレイの明るさ。",
        sectionMixer: "アプリごとの音量。それぞれにスライダーがあります。",
        sectionSystem: "プロセッサ、グラフィックス、メモリをひと目で。",
        sectionNetwork: "インターネットの速度と、それを使っているアプリ。",
        sectionDisks: "空き容量とディスクのアクティビティ。",
        sectionPower: "バッテリー、充電、消費電力。",
        sectionFanControl: "ファンの回転数と自分で決めるファンカーブ。",
        sectionUtilities: "スクリーンショット、クリーナー、アップデートなどのツール。",
        sectionControls: "マウス、キーボード、ウインドウ機能のスイッチ。",
        sectionToggles: "ダークモードやマイクのミュートなど、ワンクリックの操作。"
    )

    static let ko = GeneralSettingsStrings(
        pageDescription: "Orbit Utilities가 시작되는 방식, 모습, 그리고 메뉴 막대 패널에 표시되는 내용.",
        appearanceCaption: "Orbit Utilities의 윈도우와 패널에만 적용되며 Mac 전체에는 영향을 주지 않습니다.",
        launchAtLoginCaption: "Mac을 켤 때마다 자동으로 열립니다.",
        liquidGlassCaption: "유리처럼 비치는 반투명 패널.",
        liquidGlassOtherWindows: "다른 윈도우와 패널",
        panelIntro: "메뉴 막대의 Orbit Utilities 아이콘을 클릭하면 패널이 열립니다. 탭은 이 순서로 표시됩니다.",
        panelReorderHint: "드래그하여 순서를 바꾸고, 필요 없는 것은 끄세요.",
        menuBarIconTitle: "메뉴 막대 아이콘",
        menuBarIconCaption: "Orbit Utilities가 메뉴 막대에 표시할 아이콘을 선택하세요.",
        menuBarIconOther: "다른 심볼",
        menuBarIconOtherCaption: "SF Symbols의 심볼 이름을 입력하세요. 비워 두면 Orbit Utilities 아이콘을 사용합니다.",
        menuBarIconUnknown: "이 Mac에는 해당 이름의 심볼이 없습니다.",
        menuBarIconReset: "Orbit Utilities 아이콘 사용",
        iconMissingTitle: "아이콘이 보이지 않나요?",
        iconMissingCaption: "메뉴 막대가 가득 차면 숨겨질 수 있습니다. 노치가 있는 Mac에서 특히 흔합니다.",
        sectionKeepAwake: "원하는 시간만큼 Mac을 깨어 있게 합니다.",
        sectionDisplays: "화면의 밝기.",
        sectionMixer: "앱별 음량, 각각 슬라이더로 조절.",
        sectionSystem: "프로세서, 그래픽, 메모리를 한눈에.",
        sectionNetwork: "인터넷 속도와 이를 사용하는 앱.",
        sectionDisks: "남은 공간과 디스크 활동.",
        sectionPower: "배터리, 충전, 전력 사용량.",
        sectionFanControl: "팬 속도와 직접 만드는 팬 곡선.",
        sectionUtilities: "스크린샷, 클리너, 업데이트 및 기타 도구.",
        sectionControls: "마우스, 키보드, 윈도우 기능 스위치.",
        sectionToggles: "다크 모드, 마이크 음소거 같은 원클릭 동작."
    )

    static let zhHans = GeneralSettingsStrings(
        pageDescription: "Orbit Utilities 的启动方式、外观，以及菜单栏面板显示的内容。",
        appearanceCaption: "仅影响 Orbit Utilities 自己的窗口和面板，不影响整台 Mac。",
        launchAtLoginCaption: "每次开机时自动打开。",
        liquidGlassCaption: "像玻璃一样通透的半透明面板。",
        liquidGlassOtherWindows: "其他窗口和面板",
        panelIntro: "点按菜单栏中的 Orbit Utilities 图标即可打开面板。标签页按此顺序显示。",
        panelReorderHint: "拖动可重新排序。不需要的关掉即可。",
        menuBarIconTitle: "菜单栏图标",
        menuBarIconCaption: "选择 Orbit Utilities 在菜单栏中显示的图标。",
        menuBarIconOther: "其他符号",
        menuBarIconOtherCaption: "输入任意 SF Symbol 的名称。留空则使用 Orbit Utilities 图标。",
        menuBarIconUnknown: "此 Mac 上没有该名称的符号。",
        menuBarIconReset: "使用 Orbit Utilities 图标",
        iconMissingTitle: "找不到图标？",
        iconMissingCaption: "菜单栏太满时图标可能被隐藏，带刘海的 Mac 上尤其常见。",
        sectionKeepAwake: "让 Mac 在你需要的时间内保持唤醒。",
        sectionDisplays: "显示器亮度。",
        sectionMixer: "每个 App 的音量，各有一个滑块。",
        sectionSystem: "处理器、图形和内存一目了然。",
        sectionNetwork: "网速以及正在使用网络的 App。",
        sectionDisks: "可用空间和磁盘活动。",
        sectionPower: "电池、充电和功耗。",
        sectionFanControl: "风扇转速和你自己的风扇曲线。",
        sectionUtilities: "截屏、清理、更新和其他工具。",
        sectionControls: "鼠标、键盘和窗口功能的开关。",
        sectionToggles: "深色模式、静音麦克风等一键操作。"
    )

    static let zhTW = GeneralSettingsStrings(
        pageDescription: "Orbit Utilities 的啟動方式、外觀，以及選單列面板顯示的內容。",
        appearanceCaption: "僅影響 Orbit Utilities 自己的視窗和面板，不影響整台 Mac。",
        launchAtLoginCaption: "每次開機時自動開啟。",
        liquidGlassCaption: "像玻璃一樣通透的半透明面板。",
        liquidGlassOtherWindows: "其他視窗和面板",
        panelIntro: "按一下選單列中的 Orbit Utilities 圖示即可開啟面板。標籤頁會依此順序顯示。",
        panelReorderHint: "拖曳可重新排序。不需要的關掉即可。",
        menuBarIconTitle: "選單列圖示",
        menuBarIconCaption: "選擇 Orbit Utilities 在選單列中顯示的圖示。",
        menuBarIconOther: "其他符號",
        menuBarIconOtherCaption: "輸入任一 SF Symbol 的名稱。留空則使用 Orbit Utilities 圖示。",
        menuBarIconUnknown: "此 Mac 上沒有該名稱的符號。",
        menuBarIconReset: "使用 Orbit Utilities 圖示",
        iconMissingTitle: "找不到圖示？",
        iconMissingCaption: "選單列太滿時圖示可能被隱藏，有瀏海的 Mac 上尤其常見。",
        sectionKeepAwake: "讓 Mac 在你需要的時間內保持喚醒。",
        sectionDisplays: "顯示器亮度。",
        sectionMixer: "每個 App 的音量，各有一個滑桿。",
        sectionSystem: "處理器、圖形和記憶體一目了然。",
        sectionNetwork: "網路速度以及正在使用網路的 App。",
        sectionDisks: "可用空間和磁碟活動。",
        sectionPower: "電池、充電和耗電。",
        sectionFanControl: "風扇轉速和你自訂的風扇曲線。",
        sectionUtilities: "截圖、清理、更新和其他工具。",
        sectionControls: "滑鼠、鍵盤和視窗功能的開關。",
        sectionToggles: "深色模式、將麥克風靜音等一鍵操作。"
    )

    static let zhHK = GeneralSettingsStrings(
        pageDescription: "Orbit Utilities 的啟動方式、外觀，以及選單列面板顯示的內容。",
        appearanceCaption: "只影響 Orbit Utilities 自己的視窗和面板，不影響整部 Mac。",
        launchAtLoginCaption: "每次開機時自動開啟。",
        liquidGlassCaption: "像玻璃一樣通透的半透明面板。",
        liquidGlassOtherWindows: "其他視窗和面板",
        panelIntro: "按一下選單列中的 Orbit Utilities 圖示即可開啟面板。分頁會按此次序顯示。",
        panelReorderHint: "拖曳可重新排序。不需要的關掉即可。",
        menuBarIconTitle: "選單列圖示",
        menuBarIconCaption: "選擇 Orbit Utilities 在選單列中顯示的圖示。",
        menuBarIconOther: "其他符號",
        menuBarIconOtherCaption: "輸入任何 SF Symbol 的名稱。留空則使用 Orbit Utilities 圖示。",
        menuBarIconUnknown: "此 Mac 上沒有該名稱的符號。",
        menuBarIconReset: "使用 Orbit Utilities 圖示",
        iconMissingTitle: "找不到圖示？",
        iconMissingCaption: "選單列太滿時圖示可能被隱藏，有瀏海的 Mac 上尤其常見。",
        sectionKeepAwake: "讓 Mac 在你需要的時間內保持喚醒。",
        sectionDisplays: "顯示器亮度。",
        sectionMixer: "每個 App 的音量，各有一個滑桿。",
        sectionSystem: "處理器、圖像和記憶體一目了然。",
        sectionNetwork: "網絡速度以及正在使用網絡的 App。",
        sectionDisks: "可用空間和磁碟活動。",
        sectionPower: "電池、充電和耗電。",
        sectionFanControl: "風扇轉速和你自訂的風扇曲線。",
        sectionUtilities: "截圖、清理、更新和其他工具。",
        sectionControls: "滑鼠、鍵盤和視窗功能的開關。",
        sectionToggles: "深色模式、將麥克風靜音等一鍵操作。"
    )
}
