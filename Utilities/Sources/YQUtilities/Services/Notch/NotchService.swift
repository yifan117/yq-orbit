// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions. Reworked presentation, display handoff and event routing.

// YQ Software Solutions, 20 December 2026. Updated activity visibility, menu spacing and gesture handling.
import AppKit
import Combine
import IOKit.ps
import SwiftUI

struct NotchNotice: Equatable {
    let event: NotchEvent
    let title: String
    let detail: String
    let symbol: String
    var accessibilityDetail: String? = nil
    var level: Double? = nil
    var notification: NotchNotificationContent? = nil
    var notificationID: UUID? = nil
    /// The agent an AI notice is about, which tints its mark.
    var agent: AgentProvider? = nil
    /// With the companion on, it takes the symbol's place in the notice and
    /// plays this, so the notice itself is its reaction.
    var mascot: NotchMascotReaction? = nil
    /// A banner that replaces one still on screen keeps at least its wings,
    /// so a burst of messages does not resize the island with each one.
    var minimumWings = NotchNoticeWings.zero
    /// A centered preview must still cover the point on the banner that opened it.
    var minimumPreviewWidth: CGFloat = 0

    enum ClickTarget: Hashable {
        case event(NotchEvent, title: String, detail: String?)
        case notification(UUID)
    }

    /// A new reading can keep the same action. Each mirrored message has its own.
    var clickTarget: ClickTarget {
        if let notificationID { return .notification(notificationID) }
        return .event(event, title: title, detail: level == nil ? detail : nil)
    }

    /// Track notices keep equal wings; other notices fit each side independently.
    var preferredWings: NotchNoticeWings { preferredWings(wrapsMessage: false) }

    /// The sides this notice takes beside a camera, as its strip draws them.
    func wings(in geometry: NotchGeometry) -> NotchNoticeWings {
        geometry.noticeWings(preferredWings(
            wrapsMessage: NotchNotificationBannerLayout.messageLines(stripHeight: geometry.stripHeight) > 1))
    }

    func preferredWings(wrapsMessage: Bool) -> NotchNoticeWings {
        if let notification {
            let fitted = NotchNotificationBannerLayout.wings(for: notification, wrapsMessage: wrapsMessage)
            return NotchNoticeWings(leading: max(minimumWings.leading, fitted.leading),
                                    trailing: max(minimumWings.trailing, fitted.trailing))
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        func measured(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        let reading = measured(level == nil ? title : detail)
        // A level's wings are as wide as its mark and its widest reading, so
        // the island holds still as the value gains or loses a digit; the
        // meter takes the same width on the other side.
        if level != nil, event != .accessory {
            let leading = max(reading, measured("100%"))
            let wing = ceil(Self.levelInset + 18 + 8 + leading)
            return NotchNoticeWings(leading: wing, trailing: wing)
        }
        // Long accessory names still use bounded truncation.
        let maximum: CGFloat = event == .track ? Self.trackMaximumWing
            : event == .accessory && level == nil ? 160 : 240
        func fitted(_ content: CGFloat) -> CGFloat { min(maximum, max(Self.minimumWing, ceil(content) + 16 + cameraGap)) }
        // An empty title leaves the mark alone, without the space after it.
        let mark = fitted(reading > 0 ? reading + 18 + 8 : 18)
        guard level == nil else { return NotchNoticeWings(leading: mark, trailing: mark) }
        let trailing = fitted(measured(detail))
        if event == .track {
            let wing = max(mark, trailing)
            return NotchNoticeWings(leading: wing, trailing: wing)
        }
        return NotchNoticeWings(leading: mark, trailing: trailing)
    }

    /// The wider side, for what still takes one width for both.
    var preferredWingWidth: CGFloat { preferredWings.widest }

    /// The narrowest side a text notice keeps: its curved end and some air.
    static let minimumWing: CGFloat = 36

    /// Includes the artwork, padding and camera clearance on each side.
    static let trackMaximumWing: CGFloat = 160

    /// Room a level keeps inside its curved ends, as wide as its wings had
    /// when they were a fixed 80 pt.
    static let levelInset: CGFloat = 13

    /// Two lines of text sit at the island's two ends, each as far from its
    /// curved edge, so a short one leaves its spare room beside the camera
    /// rather than at one end. Levels and banners keep their own layout.
    var readsFromEnds: Bool { level == nil && notification == nil }

    /// Room text keeps from the camera; battery labels need breathing room
    /// at both the curved edge and the camera.
    var cameraGap: CGFloat { event == .battery ? 16 : readsFromEnds ? 6 : 0 }

    var accessibilityText: String {
        notification?.accessibilityText ?? [title, accessibilityDetail ?? detail].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Room a closed notice keeps inside its curved ends, which a side as
    /// narrow as its content still clears; only a display too narrow for a
    /// side's content takes some of it.
    func inset(wing: CGFloat) -> CGFloat {
        level != nil && event != .accessory ? Self.levelInset : min(NotchNotificationBannerLayout.inset, wing / 2)
    }

    /// Where the companion stands in this notice, as an offset of its centre
    /// from the camera's: at the leading end, past the inset, since a notice
    /// that carries it reads from the ends.
    func mascotOffset(in geometry: NotchGeometry) -> CGFloat {
        let wing = wings(in: geometry).leading
        return -(geometry.noticeCameraGap / 2 + wing) + inset(wing: wing) + NotchMascotSupport.noticeSize / 2
    }

    func previewContentHeight(width: CGFloat) -> CGFloat {
        guard let notification else { return 0 }
        return NotchNotificationPreviewLayout.contentHeight(for: notification, width: width)
    }
}

/// Owns presentation only. Clipboard, files, captures, audio and metrics keep
/// their original owners, gates and privacy rules.
final class NotchService: ObservableObject {
    static let shared = NotchService()
    static let fullscreenVisibilityDidChange = Notification.Name("NotchFullscreenVisibilityDidChange")

    @Published private(set) var geometry = NotchGeometry(
        screen: CGRect(x: 0, y: 0, width: 1440, height: 900), safeAreaTop: 0, cameraWidth: 0)
    @Published private(set) var expanded = false
    @Published private(set) var showsKeyboardFocus = false
    /// True when macOS refused the island's own shortcut, so Settings can say so.
    @Published private(set) var shortcutRegistrationFailed = false
    private let hotkey = QuickToolHotkey(id: 81)
    @Published private(set) var peeking = false
    @Published private(set) var dragPlaceholder = false
    weak var directMediaDropWorkspace: MediaWorkspaceSelection?
    @Published private(set) var choosingFileDropDestination = false
    @Published private(set) var targetsMediaDrop = false
    @Published private(set) var selectedMetric: MetricDetailKind?
    private var menuBarReading: MenuBarMetric?
    @Published private(set) var captureControls: ScreenCaptureSelectionOptions?
    @Published private(set) var captureControlsCollapsed = false
    @Published private(set) var captureSelectionInProgress = false
    @Published var pinned = false
    @Published private(set) var selected: NotchModule = .controls
    @Published private(set) var showingAppPanel = false
    @Published private(set) var showingSections = false
    @Published private(set) var sectionQuery = ""
    @Published var highlightedSection: NotchModule? { didSet { revealHighlightedSection() } }
    /// The gallery's first visible row; the rows above it have stepped away.
    @Published private(set) var sectionRow = 0
    @Published private(set) var modules: [NotchModule] = []
    @Published private(set) var notice: NotchNotice?
    @Published private(set) var noticeExpanded = false
    /// A compact notice stays drawn while the island closes around it.
    @Published private(set) var departingNotice: NotchNotice?
    @Published private(set) var departingMusic: NotchCompactMusicSnapshot?
    /// The compact track on screen when a new song arrives, kept while the
    /// song's notice waits for playback to settle, so the notice rather than
    /// the strip is where the new song first appears.
    @Published private(set) var heldMusic: NotchCompactMusicSnapshot?
    @Published private(set) var captureActions: AnyView?
    /// The clipboard page keeps its filter here, and the top row's magnifier
    /// asks it to open the search, so both can sit in the row and not in the page.
    /// The filter lasts one opening, as it did while the page kept it.
    @Published var clipboardPinnedOnly = false
    @Published private(set) var clipboardSearchRequest = 0
    func requestClipboardSearch() { clipboardSearchRequest += 1 }
    @Published private(set) var captureContent: AnyView?
    /// Bumped when Command-W asks the Scratchpad page to close its selected
    /// pad, so the confirmation stays in the page as it does in the floating pad.
    @Published private(set) var scratchpadCloseSerial = 0
    /// Find runs against the island's own text view, which the page holds;
    /// the key arrives here, so it is passed on the way Command-W already is.
    @Published private(set) var scratchpadFindSerial = 0
    private(set) var scratchpadFindAction = NSTextFinder.Action.showFindInterface
    /// The last ⌘1–⌘9 pressed on the Clipboard page, which the page turns
    /// into a paste of the entry at that place.
    @Published private(set) var clipboardPastePress: NotchClipboardPastePress?
    /// Whether the island panel holds the keyboard. Opened by hover, or left
    /// open while another app is active, it does not, and its shortcuts then
    /// reach the app in front instead.
    @Published private(set) var panelIsKey = false
    @Published private var captureContentHeight: CGFloat?
    /// Kept after closing, so the next Fan Control detail opens at its size.
    @Published private var fanDetailHeight: CGFloat?
    @Published private(set) var power = PowerReading()
    @Published private var musicDetailVisible = false
    /// Set by the open island while a level reading shows below its page.
    @Published private var levelRowVisible = false

    private var windowHost: NotchWindowHost?
    private var panel: NotchPanel? { windowHost?.panel }
    private var captureControlsCancel: (() -> Void)?
    private var captureControlsSubscription: AnyCancellable?
    private var captureControlsWork: DispatchWorkItem?
    private var heldDrag = false
    /// Closes the island once a shelf tile dragged out of it stays out.
    private var shelfDragExitWork: DispatchWorkItem?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var subscriptions = Set<AnyCancellable>()
    private var eventMonitors: [Any] = []
    private var screenEdgeClickMonitors: [Any] = []
    private var screenEdgePress: (area: CGRect, point: CGPoint, notice: NotchNotice?)?
    private var captureControlsMonitors: [Any] = []
    private var hiddenHoverMonitors: [Any] = []
    private var hoverExitMonitors: [Any] = []
    private var hoverWork: DispatchWorkItem?
    /// Set by a notice that replaces one of its own kind, for the refresh it
    /// triggers, so the island eases to the new width rather than springing.
    private var noticeFitsInPlace = false
    private var noticeWork: DispatchWorkItem?
    private var departureWork: DispatchWorkItem?
    private var musicDepartureWork: DispatchWorkItem?
    private var presentedMusic: NotchCompactMusicSnapshot?
    private var trackWork: DispatchWorkItem?
    /// A new song with no strip song to keep in its place stays out of the
    /// closed island until its notice, as scheduleTrackNotice() explains.
    private var awaitsTrackNotice = false
    private var powerSource: CFRunLoopSource?
    private var powerSampler: PowerSampler?
    private var captureID: UUID?
    private var captureFallback: (() -> Void)?
    private var captureClose: (() -> Void)?
    private var captureDismiss: (() -> Void)?
    private var captureHover: ((Bool) -> Void)?
    private var captureClosesOnCollapse = false
    private var inside = false {
        didSet { windowHost?.setPointerOver(inside) }
    }
    private var hoverEmphasized = false
    private var activitySelection = NotchActivitySelection()
    private var activityPickerMenuOpen = false
    private var hoverState = NotchHoverState()
    private var openedByHover = false
    /// A click inside the open island, which may be what brings another app forward.
    private var clickedSinceOpening = false
    /// Whether the open detail was reached from inside the island, so Escape
    /// steps back to its page as the Back button does. A detail the island
    /// opened on, from the menu bar for instance, has nothing behind it and
    /// closes like the menu panel.
    private var detailHasPage = false
    /// What a page shows over its own content, such as the mixer's options or
    /// the month grid, and how to close it; Escape closes it before the page.
    private var pageLayers: [NotchModule: () -> Void] = [:]
    private var trackingMenu = false
    /// The home page's controls as the preferences last saved them, read with
    /// the preferences: the open page's geometry is read on every layout pass.
    private var homeControls: [NotchControlItem] = []
    private var fileInteractionActive = false
    /// A screenshot preview stays when the pointer leaves or another app
    /// activates. It leaves on its own timer or on a click elsewhere.
    private var keepsWorkingSurface: Bool { keepsSurfaceOnClick || showsCapturePreview }
    private var keepsSurfaceOnClick: Bool {
        pinned || trackingMenu || NSApp.modalWindow != nil || panel?.attachedSheet != nil
            || NotchLyricsService.shared.isImporting
            // Like the lyrics chooser, these panels stand beside the island
            // instead of hanging from it; a click in them is not a click away.
            || (expanded && MediaWorkspaceView.panelModalActive)
            || (expanded && selected == .downloads && NotchDownloadService.shared.isChoosingFolder)
            || (expanded && selected == .scratchpad && ScratchpadService.shared.modalInteractionActive)
            || (expanded && showingAppPanel && WallpaperService.shared.isChoosingSource)
            || (expanded && !showingSections && selected == .calendar && Permissions.shared.keepsCalendarPrompt)
            || (expanded && !showingSections && selected == .files && fileInteractionActive)
            || CameraPreviewService.shared.keepsNotchPermissionPrompt
            || (expanded && !showingSections && selected == .tools && (QuickLauncherService.shared.activeUtility != nil || QuickLauncherService.shared.isEditing))
    }
    private var showsCapturePreview: Bool {
        expanded && !showingSections && selected == .captures && captureContent != nil
    }
    /// Up and measuring its display. Settings previews read the island's
    /// size only then.
    private(set) var running = false
    private var session = NotchSessionState()
    private var suspended: Bool { !session.canPresent }
    @Published private(set) var hiddenInFullscreen = false {
        didSet {
            guard hiddenInFullscreen != oldValue else { return }
            NotificationCenter.default.post(name: Self.fullscreenVisibilityDidChange, object: self,
                                            userInfo: ["hidden": hiddenInFullscreen])
        }
    }
    private struct EventSettings: Equatable {
        let routes: [Bool]
        let idle: NotchIdleContent
        let music: Bool
        let awake: Bool
        let pages: [NotchModule]
        let fans: Bool
        let shelf: Bool
        let drag: Bool
        let capture: Bool
        let mascot: Bool
    }
    private var settingsSignature: EventSettings?
    private var gesture = NotchGestureSupport()
    private var sectionScroll = NotchSectionScroll()
    private var volumeBaseline: Double?
    private var muteBaseline: Bool?
    private var volumeDeviceUID: String?
    private struct NativeVolumeKey {
        let lifetime: UUID
        let generation: Int
        let expiresAt: TimeInterval
    }
    private var pendingNativeVolumeKey: NativeVolumeKey?
    /// System uptime until which a level change counts as the island's own,
    /// for the output volume and the keyboard light each.
    private var ownLevelAdjustmentUntil: [NotchEvent: TimeInterval] = [:]
    /// When the output last moved its own level, so the rest of that ramp
    /// stays quiet with it.
    private var lastVolumeRide: TimeInterval = -.infinity
    /// The source the layout notice last read, so a repeated announcement of
    /// the same source, and the one the system posts at launch, say nothing.
    private var inputSourceID: String?
    /// The accepted Command Bar selection awaiting its source-change reading.
    private var ownInputSourceID: String?
    private var notchNeedsMonitor = false
    private var menuSpaceTimer: Timer?
    /// The CG-only check for status items under an idle island, between the
    /// slower AX measurements, while the pointer is on it or it is aside.
    private var statusItemOverlapTimer: Timer?
    private var hostedStatusTimer: Timer?
    private var readingHostedStatusItems = false
    private var hostedStatusGeneration = 0
    private var lastHostedStatusRead: TimeInterval = -.infinity
    private var hostedStatusFrames: [CGDirectDisplayID: [CGRect]] = [:]
    /// The status windows the CG check last found over the resting footprint.
    private var cgStatusItems: [CGRect] = []
    private var cgStatusItemOverlap: Bool { !cgStatusItems.isEmpty }
    private var checkedStatusItemFrame: CGRect?
    /// Follow the pointer only while a status item lies under the resting
    /// island and the pointer is on the island or on the item it left to.
    private var statusItemPointerMonitors: [Any] = []
    /// A release put the island back under the pointer. Its next move can
    /// start a fresh hover even if AppKit reports no new entry.
    private var awaitingStatusItemMove = false
    private var appFullscreenTimer: Timer?
    private var appFullscreenDisplays: Set<CGDirectDisplayID> = []
    /// Whether a full-screen Space, not an app's own full screen, hides the island.
    private var hiddenByFullscreenSpace = false
    /// Set while an app's own full screen ends, so the hidden island returns with motion.
    private var revealingFromAppFullscreen = false
    private var menuSpaceReading = false
    private var menuSpaceGeneration = 0
    /// The last room a measurement, or the cover-menus fallback, asked for,
    /// before a status item under the pointer temporarily hides the island.
    private var menuSpaceRoom: CGFloat?
    /// The resting island has stepped aside for a status item the pointer is
    /// on. An item lying under it with the pointer elsewhere changes nothing:
    /// a menu bar that stays full would keep the island away for good.
    private var statusItemOverlap = false
    /// The footprint the island left when it stepped aside. The island
    /// shrinks once hidden, so clearing against its new size would flip back
    /// and forth while the pointer stays on the item.
    private var statusItemOverlapHold: CGRect?
    /// The display the held footprint was taken on. With separate Spaces the
    /// island can follow the pointer elsewhere while the item stays behind;
    /// the rectangle then no longer describes this island.
    private var statusItemOverlapScreen: CGRect?
    private var menuBarMeasurements = NotchMenuBarMeasurements()
    private var screenRefreshWork: DispatchWorkItem?
    private var preferenceSyncWork: DispatchWorkItem?
    private let menuSpaceQueue = DispatchQueue(label: "com.yqsoftware.utilities.notch-menu-space", qos: .utility)
    /// Set while the live window is on its way to another display, so the copy
    /// there stays up until that window has been drawn for it and ordered in.
    private var mirrorHeldForArrival: CGDirectDisplayID?
    /// Bumped on every move, so a reveal queued for the display just left does
    /// not order the window in after a newer move, or after the island stops.
    private var relocationTicket = 0
    /// The display the island is on. The pointer choice keeps it there until
    /// the island rests, so a preference sync never moves an open island.
    private var displayID: CGDirectDisplayID?
    private var followsPointer = false
    /// Every other display shows a copy of the closed island.
    private var showsOnAllDisplays = false
    /// A capsule names a song only for a moment as it starts.
    @Published private(set) var capsuleMusicTitleShown = false
    /// The part of the closed music strip under the pointer, as the strip reports it.
    @Published private(set) var musicStripPointer: NotchMusicStripPart?
    /// The calendar Join icon under the pointer on a floating capsule, where
    /// the activation button covers the whole strip and must join instead of
    /// opening Calendar.
    @Published private(set) var calendarJoinHovered = false
    /// The pointer rested on the strip's cover, so the strip names the song
    /// until the pointer leaves the island.
    @Published private(set) var musicStripNamed = false
    /// What a click on the strip's button asked for, shown at once while a
    /// player the island writes to directly answers. It gives way to the
    /// player's word, or after a moment to a player that never answers.
    @Published private(set) var musicStripRequest: Bool?
    /// A song paused from the strip's button stays on the island while the
    /// pointer does, so the same button can play it again. Held by its player
    /// and recording, so no other song paused meanwhile takes its place.
    private var musicStripHeldSong: NotchPlaybackContext?
    /// The held song as its strip last showed it, which a player can drop for
    /// a moment and give back as a new recording.
    private var musicStripHeldMusic: NotchCompactMusicSnapshot?
    private var musicNamingWork: DispatchWorkItem?
    private var musicRequestWork: DispatchWorkItem?
    /// The next refresh fits the strip to its name, or back, without a swing.
    private var musicStripFitsInPlace = false
    /// The companion's stroll through the closed island, or its moment out
    /// over what the island shows.
    @Published private(set) var mascotVisit: NotchMascotVisit? {
        didSet { noteMascotStirred() }
    }
    /// What the island shows steps aside while the companion is out over it,
    /// and comes back as a cameo heads home behind the camera.
    @Published private(set) var mascotStepsAside = false
    private var mascotStepBackWork: DispatchWorkItem?
    private var mascotVisitWork: DispatchWorkItem?
    private var nextMascotVisitWork: DispatchWorkItem?
    /// Visits were on at the last preference sync, so turning them on is greeted.
    private var mascotVisitsWereOn = false
    /// How often it visited as of the last preference sync.
    private var mascotFrequencyAtSync: NotchMascotVisitFrequency?
    /// Whether the companion was on at the last preference sync, nil before the first.
    private var mascotWasEnabled: Bool?
    /// The side it rested on at the last preference sync, nil before the first.
    private var mascotSideAtSync: NotchMascotSide?
    /// Whether it hid in the island when idle at the last preference sync,
    /// nil before the first.
    private var mascotHidesAtSync: Bool?
    /// Hidden in the island: the closed island keeps its own size without
    /// it, and it comes out only to visit or to react.
    @Published private(set) var mascotTucked = false
    /// When it last did something, or came to rest, on the media clock.
    private var mascotStirred: CFTimeInterval = -.infinity
    private var mascotTuckWork: DispatchWorkItem?
    /// The last reaction published for the companion to play where it rests.
    @Published private(set) var mascotReaction: NotchMascotReactionEvent? {
        didSet { noteMascotStirred() }
    }
    /// A reaction waiting for the companion to show, until its deadline, and
    /// not before its time when it was asked to wait.
    private var pendingMascotReaction: (reaction: NotchMascotReaction, deadline: CFTimeInterval,
                                        notBefore: CFTimeInterval)?
    private var mascotReactionFlushWork: DispatchWorkItem?
    private var mascotReactionGate = NotchMascotReactionGate()
    /// When music last brought it out, on the media clock.
    private var lastMascotGroove: CFTimeInterval = -.infinity
    /// Whether Keep Awake held the Mac up when the companion last looked,
    /// nil before it first did.
    private var mascotSawKeepAwake: Bool?
    /// Whether an AI agent was at work when the companion last looked, nil
    /// before it first did, and when it last handed the island to one.
    private var mascotSawAgents: Bool?
    /// The calendar countdown the island showed when the companion last looked.
    private var mascotSawCountdown: NotchCalendarCountdown?
    private var lastMascotAgentStart: CFTimeInterval = -.infinity
    /// The companion is out in the Command Bar's drop, and the island rests without it.
    @Published private(set) var mascotInBar = false
    /// The companion stands in the window's own layer while it steps into a
    /// notice or back out, and the strip and the notice leave theirs out.
    @Published private(set) var mascotBridging = false
    private var mascotBridgeWork: DispatchWorkItem?
    /// Where the stand-in is headed: the island at rest or a notice.
    private enum MascotBridgeTarget: Equatable { case rest, notice(NotchNotice) }
    private var mascotBridgeTarget: MascotBridgeTarget?
    /// How high the stand-in hops for a reaction, as the strip it stands for does.
    private var mascotBridgeLift: CGFloat = 0
    /// The closed island showed the companion at rest as of the last refresh.
    /// Activities arrive on live state before the next one runs, so the
    /// island can still tell the companion was there and crossfade from it.
    private(set) var mascotRestedInView = false {
        didSet {
            if oldValue, !mascotRestedInView { mascotLeftRest = CACurrentMediaTime() }
            if !oldValue, mascotRestedInView {
                mascotBackAtRest = CACurrentMediaTime()
                noteMascotStirred()
                mascotReturnedToRest()
                // A reaction asked for as it came back waits for it to show.
                if pendingMascotReaction != nil { flushMascotReaction() }
            }
        }
    }
    private var mascotLeftRest: CFTimeInterval = -.infinity
    /// When the island last drew it back at rest, crossfading in.
    private var mascotBackAtRest: CFTimeInterval = -.infinity
    /// At rest in view as of the last refresh, or until a moment ago, since
    /// another refresh can run between an activity arriving and the island
    /// drawing it: what arrives crossfades from the companion, and a reaction
    /// asked for with it plays where the companion stood.
    var mascotJustRested: Bool { mascotRestedInView || CACurrentMediaTime() - mascotLeftRest < 0.35 }

    /// It stays where it rested to react as an activity takes its place.
    var mascotLingers: Bool {
        if case .linger = mascotVisit?.kind { return true }
        return false
    }
    /// The Command Bar open inside the island, in place of its pages.
    @Published private(set) var showingCommandBar = false
    @Published private var commandBarHeight: CGFloat?
    /// The bar's height as SwiftUI measured it, until the next turn of the main loop.
    private var measuredCommandBarHeight: CGFloat?
    private var musicTitleWork: DispatchWorkItem?
    private static let musicTitleDuration: TimeInterval = 4
    private var mirrors: [CGDirectDisplayID: NotchMirror] = [:]
    /// Displays in full screen, a Space or an app's own, read as it changes.
    private var fullscreenDisplays: Set<CGDirectDisplayID> = []
    /// The part of `fullscreenDisplays` that shows a full-screen Space.
    private var fullscreenSpaceDisplays: Set<CGDirectDisplayID> = []
    /// Copies an app's own full screen hid with motion, so they return with it.
    private var mirrorsHiddenByApp: Set<CGDirectDisplayID> = []
    private var pointerMonitors: [Any] = []
    private var pointerFollowWork: DispatchWorkItem?
    /// How long the pointer stays on another display before the island
    /// follows, so passing over a display edge does not move it.
    private static let pointerFollowDelay: TimeInterval = 0.2

    private init() {
        hotkey.onPress = { [weak self] in self?.toggleFromShortcut() }
    }

    private var hiddenUntilHover: Bool {
        !hiddenInFullscreen && UserDefaults.standard.bool(forKey: DefaultsKey.notchHideUntilHover)
            && UserDefaults.standard.bool(forKey: DefaultsKey.notchOpenOnHover)
            && !expanded && !peeking && !dragPlaceholder && captureControls == nil
            // Set to show activity, it comes into sight while one runs or a
            // notice shows. Closed beside a simulated cutout with no room
            // from the menus, it draws no activity, so it keeps waiting for
            // the pointer to reach its place.
            && !(NotchSupport.hiddenShowsActivity() && (notice != nil
                || compactActivity != nil && (geometry.isNotched || geometry.compactSideRoom != nil)))
    }

    /// Full screen keeps a clickable black cutout until the user opens it.
    var fullscreenCompact: Bool {
        hiddenInFullscreen && !expanded && !peeking
    }

    /// A simulated cutout covers no camera, so in full screen it stays out
    /// of the picture until the configured hover or a shortcut opens it.
    private var hiddenAtRestInFullscreen: Bool {
        fullscreenCompact && !geometry.isNotched
    }

    /// Full-screen hover is opt-in independently of the opening mode used
    /// on the desktop. Hiding full-screen content alone never enables it.
    private var hoverOpeningEnabled: Bool {
        hiddenInFullscreen ? UserDefaults.standard.bool(forKey: DefaultsKey.notchHoverInFullscreen)
            : UserDefaults.standard.bool(forKey: DefaultsKey.notchOpenOnHover)
    }

    private var closesAfterClick: Bool {
        !UserDefaults.standard.bool(forKey: DefaultsKey.notchOpenOnHover)
            && UserDefaults.standard.bool(forKey: DefaultsKey.notchCloseOnPointerExit)
    }

    /// Out of sight at rest, the island has no window for the pointer to
    /// enter, so hover follows the pointer over its place instead.
    private var watchesHiddenHover: Bool {
        hiddenUntilHover || (hiddenAtRestInFullscreen && !dragPlaceholder && captureControls == nil
            && hoverOpeningEnabled)
    }

    /// A Mac without a battery has no charge to show, so a saved battery
    /// choice rests empty there; playing music still shows as before.
    var idleContent: NotchIdleContent {
        let content = NotchSupport.visibleIdleContent(isPlaying: !awaitsTrackNotice && NotchMusicService.shared.playback?.isPlaying == true)
        return content == .battery && !PowerSampler.hasInternalBattery ? .none : content
    }

    /// The companion as the island last synced its preferences. The views
    /// read this rather than the live preference, so switching it off takes
    /// it away only once its farewell is set up, with no frame between where
    /// it is simply gone.
    var mascotOn: Bool { mascotWasEnabled ?? false }

    /// The camera side it rests on, as the island last synced it, so a side
    /// changed in Settings moves it only together with the stroll across.
    var mascotSide: NotchMascotSide { mascotSideAtSync ?? NotchMascotSupport.side() }

    /// The companion rests in the closed island when nothing else is there,
    /// unless it hides in the island.
    var mascotAtRest: Bool { mascotOn && idleContent == .none && !mascotInBar && !mascotTucked }

    /// The face it keeps at rest: wide awake while Keep Awake holds the Mac up.
    var mascotRestingMood: NotchMascotMood { KeepAwakeManager.shared.isActive ? .alert : .idle }

    /// Whether the closed island on `geometry` draws the companion: resting,
    /// or strolling through, where its wings fit beside the camera. A capsule
    /// holds it inside, as it holds the charge.
    func mascotShows(on geometry: NotchGeometry) -> Bool {
        // Resting means the island has no live activity to occupy its place.
        // Visits remain visible over content as intentional, temporary reactions.
        (mascotRestsInView || mascotVisit != nil) && (geometry.floats || geometry.restingWingWidth > 0)
    }

    /// The companion needs the menu bar measured to know where its wings fit.
    private var mascotWantsRoom: Bool { NotchMascotSupport.isEnabled() }

    var hasTimerActivity: Bool {
        NotchTimerSupport.showsActivity(NotchTimerService.shared.session)
    }

    var hasWatchActivity: Bool {
        NotchWatchSupport.isEnabled() && NotchWatchService.shared.isActive
    }

    var hasDownloadActivity: Bool {
        NotchSupport.routes(.download)
            && NotchDownloadService.shared.items.contains { $0.active && !$0.completed }
    }

    var hasMusicActivity: Bool {
        let playback = NotchMusicService.shared.playback
        // A song paused from the strip's button counts as playing while the pointer stays.
        let held = playback.map { musicStripHolds(context: $0.commandContext, player: $0.track.appPID) } ?? false
        return NotchSupport.showsMusicActivity(isPlaying: held || playback?.isPlaying == true)
    }

    var hasAgentActivity: Bool {
        NotchAgentSupport.showsLiveActivity() && !AgentUsageService.shared.snapshot.live.isEmpty
    }

    var hasCalendarActivity: Bool {
        let calendar = NotchCalendarService.shared
        guard let countdown = calendar.countdown,
              NotchCalendarSupport.follows(countdown, chosen: calendar.isChosen(countdown.event))
        else { return false }
        return countdown.isShown(at: Date(), leadTime: calendar.countdownLeadTime,
                                 joinsThroughEnd: NotchCalendarSupport.showsJoinButton())
    }

    var hasKeepAwakeActivity: Bool {
        NotchKeepAwakeSupport.showsActivity() && KeepAwakeManager.shared.isActive
    }

    var compactActivity: NotchCompactActivity? {
        // A new song waiting for its notice is not drawn yet.
        activitySelection.current(available: awaitsTrackNotice ? compactActivities.filter { $0 != .music } : compactActivities)
    }

    var compactActivities: [NotchCompactActivity] {
        NotchSupport.compactActivities(timer: hasTimerActivity, watch: hasWatchActivity, downloads: hasDownloadActivity,
                                      agents: hasAgentActivity, calendar: hasCalendarActivity,
                                      music: hasMusicActivity, keepAwake: hasKeepAwakeActivity)
    }

    var showsCompactActivityPicker: Bool {
        (inside || activityPickerMenuOpen) && !hiddenInFullscreen && !hiddenUntilHover && !expanded && !peeking
            && !dragPlaceholder && notice == nil && captureControls == nil
            && compactActivities.count > 1
    }

    var compactActivityPickerLayout: NotchActivityPickerLayout {
        let activities = compactActivities
        let language = L10n.shared.language
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let labelWidth = activities.reduce(CGFloat.zero) { widest, activity in
            let label = activity.title(language) as NSString
            return max(widest, label.size(withAttributes: [.font: font]).width)
        }

        // Width and height may come from different choices. Reserve both so
        // switching strips never moves a picker button under the pointer.
        let pairs = compactActivityCombinations
        var bounds = CGSize.zero
        func include(_ size: CGSize) {
            bounds.width = max(bounds.width, size.width)
            bounds.height = max(bounds.height, size.height)
        }
        for activity in activities { include(compactStripSize(for: activity)) }
        for pair in pairs { include(compactStripSize(for: pair.primary, companion: pair.companion)) }
        if activities.isEmpty && pairs.isEmpty {
            bounds = CGSize(width: geometry.cameraWidth, height: geometry.stripHeight)
        }
        return NotchActivityPickerLayout(count: activities.count, labelWidth: labelWidth, stripSize: bounds,
                                         screenWidth: geometry.screen.width, hasCombinations: !pairs.isEmpty)
    }

    func selectCompactActivity(_ activity: NotchCompactActivity) {
        guard compactActivities.contains(activity) else { return }
        hoverWork?.cancel(); hoverWork = nil
        switchCompactSelection {
            activitySelection.select(activity, available: compactActivities)
        }
    }

    /// The picker keeps its size whatever is chosen, so the choice moves inside
    /// the surface, the highlight sliding and the strip changing in place,
    /// instead of the whole content fading through the host.
    private func switchCompactSelection(_ change: () -> Void) {
        let animation: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil : .smooth(duration: 0.26)
        withAnimation(animation) {
            objectWillChange.send()
            change()
        }
        // A song chosen away is not music disappearing, which the host would
        // fade out through the whole picker as another activity takes its place.
        presentedMusic = nil
        refreshPresentation()
    }

    func selectCompactCombination(_ combination: NotchActivityCombination) {
        let companions = compactCompanions(of: combination.primary)
        guard companions.contains(combination.companion) else { return }
        hoverWork?.cancel(); hoverWork = nil
        switchCompactSelection {
            activitySelection.select(combination.primary, companion: combination.companion,
                                     available: compactActivities, companions: companions)
        }
    }

    /// The pairs `primary` supports now.
    func compactCompanions(of primary: NotchCompactActivity) -> [NotchCompactActivity] {
        NotchSupport.compactCompanions(of: primary, timer: hasTimerActivity,
                                       running: NotchTimerService.shared.session.isRunning,
                                       downloads: hasDownloadActivity, agents: hasAgentActivity,
                                       calendar: hasCalendarActivity, music: hasMusicActivity)
    }

    /// Every pair the picker offers, in the activities' own order.
    var compactActivityCombinations: [NotchActivityCombination] {
        compactActivities.flatMap { primary in
            compactCompanions(of: primary).map { NotchActivityCombination(primary: primary, companion: $0) }
        }
    }

    /// A single activity never borrows another activity's wing implicitly.
    var compactCompanion: NotchCompactActivity? {
        guard let activity = compactActivity, activity == activitySelection.preferred else { return nil }
        return activitySelection.companion(available: compactCompanions(of: activity))
    }

    private var compactActivityIsVisible: Bool {
        !fullscreenCompact && !expanded && !peeking && !dragPlaceholder && notice == nil && captureControls == nil
            && compactActivity != nil
    }

    private var compactMusicIsVisible: Bool { compactActivityIsVisible && compactActivity == .music }

    /// The song the closed island drew at its last refresh, for the frames
    /// between the music stopping and the refresh that lets it depart. The
    /// view reads playback live, so it kept drawing what rests under the
    /// song for that frame: the companion flashed there.
    var lingeringMusic: NotchCompactMusicSnapshot? {
        guard let presentedMusic, departingMusic == nil, compactActivity == nil, !expanded, !peeking,
              notice == nil, !dragPlaceholder, captureControls == nil else { return nil }
        return heldMusic ?? presentedMusic
    }

    var compactActivityGeometry: NotchGeometry {
        compactGeometry(for: compactActivity, companion: compactCompanion)
    }

    /// On the island's own display unless `base` is another display's.
    private func compactGeometry(for activity: NotchCompactActivity?, companion: NotchCompactActivity? = nil,
                                 base: NotchGeometry? = nil) -> NotchGeometry {
        // Only the local picker needs a margin around its wings.
        func localGeometry() -> NotchGeometry {
            var local = geometry
            guard showsCompactActivityPicker else { return local }
            let available = local.screen.width - 24 - NotchActivityPickerLayout.horizontalInset * 2 - local.cameraWidth
            local.compactSideRoom = min(local.compactSideRoom ?? 0, max(0, available / 2))
            return local
        }

        let strip = base ?? localGeometry()
        guard let activity else { return strip }
        switch activity {
        case .timer, .keepAwake:
            // Both countdowns share a layout. Only a timer can pair with a download.
            let timer = activity == .timer
            let wing = timer ? timerStripWing(for: companion, in: strip) : keepAwakeStripWing(in: strip)
            return strip.compactTimerGeometry(showsDownloads: timer && companion == .downloads, wing: wing)
        case .calendar:
            let join = calendarStripShowsJoin
            let width = calendarStripWing(for: companion, in: strip, showsJoin: join)
            return strip.compactCalendarGeometry(wing: width, paired: companion != nil, showsJoin: join)
        case .downloads:
            let name = NotchDownloadService.shared.items.first { $0.active && !$0.completed }?.name
            let width = NotchDownloadSupport.compactWing(for: name, in: strip)
            return strip.compactDownloadGeometry(wing: width)
        case .music:
            return strip.compactMusicGeometry
        case .watch:
            return strip.compactWatchGeometry(wing: watchStripWing(in: strip))
        case .agents:
            return strip.compactAgentGeometry(wing: agentStripWing(in: strip))
        }
    }

    /// The wider side: the eye at the left end, or the reading, or the
    /// area's own picture when it has no text, with air beside the camera.
    private func watchStripWing(in geometry: NotchGeometry) -> CGFloat {
        let provisional = geometry.compactWatchGeometry(wing: NotchWatchSupport.stripWingRange.lowerBound)
        let watch = NotchWatchService.shared
        let size = NotchTimerSupport.stripTextSize(height: provisional.compactActivityContentHeight)
        let reading = watch.showsThumbnail ? NotchWatchSupport.thumbnailWidth
            : (watch.headline as NSString).size(withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
            ]).width.rounded(.up)
        let inset = provisional.compactActivityEdgeInset(boxHeight: size * 0.72, radius: 0)
        return reading + inset + NotchTimerSupport.stripCameraGap
    }

    private func keepAwakeStripWing(in geometry: NotchGeometry) -> CGFloat {
        NotchKeepAwakeSupport.stripWing(until: KeepAwakeManager.shared.endDate, now: Date(),
                                        locale: Locale(identifier: L10n.shared.language.rawValue), in: geometry)
    }

    private var calendarStripShowsJoin: Bool {
        NotchCalendarSupport.showsJoinButton(for: NotchCalendarService.shared.countdown)
    }

    /// The wider of the two sides, measured with the strip's fonts and its
    /// clearance from the curve: alone, the event's title or its clock and
    /// the time beside it; paired, the event's dot and clock or the mark of
    /// what shares the island, with air beside the camera.
    private func calendarStripWing(for companion: NotchCompactActivity?, in geometry: NotchGeometry,
                                   showsJoin: Bool) -> CGFloat {
        guard let countdown = NotchCalendarService.shared.countdown else {
            return NotchGeometry.calendarWingRange.upperBound
        }
        // Measured at the narrowest wing the strip may take.
        let provisional = geometry.compactCalendarGeometry(wing: 0, paired: companion != nil, showsJoin: showsJoin)
        let inset = provisional.compactActivityEdgeInset(boxHeight: 9, radius: 0)
        if let companion {
            let join = showsJoin
                ? NotchCalendarSupport.stripJoinSpacing + NotchCalendarSupport.stripJoinWidth
                : 0
            let sides = max(inset + calendarClockWidth + join, companionMarkWidth(companion, in: provisional))
                + NotchTimerSupport.stripCameraGap
            // A download keeps room for its percentage, as beside a timer.
            return companion == .downloads ? max(80, sides) : sides
        }
        func width(_ text: String, _ font: NSFont) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        }
        let language = L10n.shared.language
        let trimmed = countdown.event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? FeatureStrings.notchCalendar(language).untitled : trimmed
        let titleSide = NotchCalendarSupport.stripDotWidth + NotchCalendarSupport.stripTitleSpacing
            + width(title, .systemFont(ofSize: 11, weight: .semibold))
        // The widest clock the selected lead can show, so the island keeps its size
        // while the minutes count down.
        let clockSide = width(calendarClockShape, .monospacedDigitSystemFont(ofSize: 13, weight: .medium))
            + NotchCalendarSupport.stripClockSpacing
            + width(NotchCalendarSupport.timeText(countdown, locale: language.formattingLocale()),
                    .monospacedDigitSystemFont(ofSize: 11, weight: .medium))
        let joinSide = showsJoin
            ? NotchCalendarSupport.stripJoinSpacing + NotchCalendarSupport.stripJoinWidth
            : 0
        return inset + max(titleSide, clockSide + joinSide)
    }

    /// The wider of the two sides, the timer's reading or what shares the
    /// island with it, drawn as the strip draws them, with the clearance
    /// from the silhouette's curve and air beside the camera.
    private func timerStripWing(for companion: NotchCompactActivity?, in geometry: NotchGeometry) -> CGFloat {
        let provisional = geometry.compactTimerGeometry(showsDownloads: false,
                                                        wing: NotchTimerSupport.stripWingRange.lowerBound)
        let height = provisional.compactActivityContentHeight
        let timer = NotchTimerService.shared
        let size = NotchTimerSupport.stripTextSize(height: height)
        let text = NotchTimerSupport.compactText(for: timer.session, at: timer.now,
                                                 locale: Locale(identifier: L10n.shared.language.rawValue))
        let reading = (NotchAgentSupport.readingShape(text) as NSString).size(withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
        ]).width.rounded(.up) + provisional.compactActivityEdgeInset(boxHeight: size * 0.72, radius: 0)
        return max(reading, companionMarkWidth(companion, in: provisional)) + NotchTimerSupport.stripCameraGap
    }

    /// The width of the mark at a strip's left end, the timer's own without a
    /// companion, drawn as `NotchCompanionMark` draws it, with its clearance
    /// from the silhouette's curve.
    private func companionMarkWidth(_ companion: NotchCompactActivity?, in provisional: NotchGeometry) -> CGFloat {
        let height = provisional.compactActivityContentHeight
        switch companion {
        case .music:
            return provisional.compactMusicArtworkSide + provisional.compactMusicArtworkInset
        case .agents:
            let working = Set(AgentUsageService.shared.snapshot.live.map(\.provider)).count
            let side = NotchTimerSupport.stripAgentMarkSize(height: height, working: working)
            return CGFloat(max(1, working)) * (side * 1.45 + 1) + CGFloat(max(0, working - 1))
                + provisional.compactActivityEdgeInset(boxHeight: side + 4, radius: (side + 4) / 2)
        case .calendar:
            return provisional.compactActivityEdgeInset(boxHeight: 9, radius: 0) + calendarClockWidth
        default:
            // Every mark the strip shows is about a square of its point size.
            let side = NotchTimerSupport.stripIconSize(height: height)
            return side + provisional.compactActivityEdgeInset(boxHeight: side, radius: side / 2)
        }
    }

    private var calendarClockShape: String {
        NotchCalendarSupport.countdownShape(leadTime: NotchCalendarService.shared.countdownLeadTime)
    }

    /// An event's dot and the widest clock its selected lead can show, so the island
    /// keeps its size while the minutes count down.
    private var calendarClockWidth: CGFloat {
        NotchCalendarSupport.stripDotWidth + NotchCalendarSupport.stripClockSpacing
            + (calendarClockShape as NSString).size(withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            ]).width.rounded(.up)
    }

    /// The wider of the two sides, the reading or the working agents' marks,
    /// with the clearance from the silhouette's curve that the strip keeps
    /// and air beside the camera.
    private func agentStripWing(in geometry: NotchGeometry) -> CGFloat {
        let provisional = geometry.compactAgentGeometry(wing: NotchAgentSupport.stripWingRange.lowerBound)
        let size = NotchAgentSupport.stripTextSize(height: provisional.compactActivityContentHeight)
        let shape = NotchAgentSupport.readingShape(NotchAgentSupport.stripReading(
            AgentUsageService.shared.snapshot, readout: NotchAgentSupport.readout(),
            display: NotchAgentSupport.limitDisplay(), focus: NotchAgentSupport.limitFocus(), now: Date()))
        let width = (shape as NSString).size(withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
        ]).width
        let reading = width.rounded(.up) + provisional.compactActivityEdgeInset(boxHeight: size * 0.72, radius: 0)
        // The marks on the other side, drawn as the strip draws them: two
        // working agents share a smaller size, each in a frame wider than it.
        let working = Set(AgentUsageService.shared.snapshot.live.map(\.provider)).count
        let mark = CGFloat(working > 1 ? 11 : 14)
        let frame = mark * 1.45 + 1
        let marks = CGFloat(max(1, working)) * frame + CGFloat(max(0, working - 1))
            + provisional.compactActivityEdgeInset(boxHeight: mark + 4, radius: (mark + 4) / 2)
        return max(reading, marks) + NotchAgentSupport.stripCameraGap
    }

    var musicShowsVolume: Bool { NotchSupport.showsMusicVolume() }

    /// The open island, with the row a level reading takes below the page
    /// while it shows there.
    var expandedSize: CGSize {
        expandedSize(for: pageExpandedSize)
    }

    func expandedSize(for page: CGSize) -> CGSize {
        var size = page
        size.height += NotchLayout.levelRowHeight(shown: levelRowVisible, event: notice?.event, hasLevel: notice?.level != nil,
                                                  pageHeight: page.height, limit: levelRowLimit)
        return size
    }

    /// Whether the island can grow by a level row within the display and a
    /// custom height, as the page itself does. Where it cannot, the reading
    /// keeps the top row and the page keeps its size.
    func levelRowFits(pageHeight: CGFloat) -> Bool {
        NotchLayout.levelRowFits(pageHeight: pageHeight, limit: levelRowLimit)
    }

    /// The display, or a custom height, bounds the open island.
    private var levelRowLimit: CGFloat {
        let limit = geometry.screen.height - 48 - geometry.quickAccessBottomInset
        return geometry.layout == .custom ? min(limit, geometry.customHeight) : limit
    }

    var pageExpandedSize: CGSize {
        if showingSections {
            return geometry.sectionPickerSize(count: filteredSections.count)
        }
        let musicExtras = NotchLyricsSupport.isEnabled() || NotchQueueSupport.isEnabled()
        let launcher = QuickLauncherService.shared
        return pageSize(in: expandedGeometry, module: showingAppPanel ? .tools : selected,
                        detail: selectedMetric != nil, panel: showingAppPanel,
                        detailHeight: selectedMetric == .fan ? fanDetailHeight : nil,
                        musicExtraHeight: musicExtras && musicDetailVisible ? geometry.musicExtrasHeight : 0,
                        fileMediaHeight: !choosingFileDropDestination && AppFeature.mediaTools.isAvailable
                            && NotchFileToolsService.shared.mediaPresented ? NotchFileToolsService.shared.mediaContentHeight : nil,
                        toolCount: launcher.isEditing || launcher.activeUtility != nil ? nil : launcher.visibleItems.count,
                        capturePreviewHeight: captureContent == nil ? nil : captureContentHeight)
    }

    /// The open island as Settings previews a section: at rest, with no
    /// detail, app panel, capture or media editor in front of the page.
    func previewSize(for module: NotchModule) -> CGSize {
        pageSize(in: previewGeometry(for: module), module: module, detail: false, panel: false, detailHeight: nil, musicExtraHeight: 0,
                 fileMediaHeight: nil, toolCount: QuickLauncherService.shared.visibleItems.count, capturePreviewHeight: nil)
    }

    /// The island around a previewed section, with the top row its page has.
    /// Settings previews the island while it is off too, when the floating
    /// buttons are not read for it, so a preview reads them as it draws.
    func previewGeometry(for module: NotchModule) -> NotchGeometry {
        var result = geometry.page(module, controls: NotchSupport.controls(),
                                   sectionsButton: !NotchQuickAccessConfiguration.current().actions.contains(.explore))
        if result.pageTop == .wrapsCamera { result.pageTrailingControls = playerToggleCount }
        return result
    }

    /// The lyrics and queue toggles the player hands its row while a song
    /// plays, read as the page reads them.
    private var playerToggleCount: Int {
        guard NotchMusicService.shared.playback != nil else { return 0 }
        let defaults = UserDefaults.standard
        var count = 0
        if defaults.bool(forKey: DefaultsKey.notchLyricsEnabled), AppFeature.notchLyrics.isAvailable { count += 1 }
        if defaults.bool(forKey: DefaultsKey.notchQueueEnabled), AppFeature.notchQueue.isAvailable { count += 1 }
        return count
    }

    /// The tallest island a preview can show: a page that fills the budget
    /// below its row.
    var previewLargestSize: CGSize { previewGeometry(for: .calendar).expandedSize(module: .calendar) }

    private func pageSize(in geometry: NotchGeometry, module: NotchModule, detail: Bool, panel: Bool,
                          detailHeight: CGFloat?, musicExtraHeight: CGFloat, fileMediaHeight: CGFloat?, toolCount: Int?,
                          capturePreviewHeight: CGFloat?) -> CGSize {
        let controls = NotchSupport.controls()
        let sliders = controls.filter(\.isLevel).count
        let shortcuts = controls.filter { !$0.isLevel && $0 != .music }.count
        return geometry.expandedSize(module: module, detail: detail, panel: panel, detailHeight: detailHeight,
                                     shortcutCount: shortcuts,
                                     sliderCount: sliders, controlsHaveMusic: controls.contains(.music), musicHasContent: NotchMusicService.shared.playback != nil,
                                     musicShowsVolume: musicShowsVolume,
                                     musicExtraHeight: musicExtraHeight, fileMediaHeight: fileMediaHeight,
                                     systemCards: NotchSupport.systemCardCount(hasBattery: PowerSampler.hasInternalBattery,
                                                                               fans: SystemMonitor.shared.snapshot.fanSpeeds.count),
                                     toolCount: toolCount, capturePreviewHeight: capturePreviewHeight,
                                     timerHasSession: NotchTimerService.shared.session.hasSession,
                                     timerMode: NotchTimerService.shared.session.hasSession
                                        ? NotchTimerService.shared.session.mode : NotchTimerSupport.savedMode(),
                                     agentsHeight: module == .agents && !detail && !panel
                                        ? agentsContentHeight(width: geometry.contentWidth) : nil)
    }

    /// The AI page is as tall as the cards it shows; nil while the logs are
    /// first read, when the page fills the island with its progress.
    private func agentsContentHeight(width: CGFloat) -> CGFloat? {
        let usage = AgentUsageService.shared.snapshot
        // Added Codex accounts have cards before, or without, any log.
        let accounts = NotchAgentSupport.showsCodexAccounts() ? CodexProfileLimitsService.shared.states.map(\.id) : []
        let claudeProfile = AgentUsageService.shared.claudeProfile
        let claudeAccount = claudeProfile.isDefault ? nil : claudeProfile.id
        guard usage.loaded || !accounts.isEmpty else { return nil }
        let providers = NotchAgentSupport.pageProviders(snapshot: usage, hasCodexAccounts: !accounts.isEmpty,
                                                        hasClaudeAccount: claudeAccount != nil)
        guard !providers.isEmpty else { return 0 }
        return NotchAgentSupport.contentHeight(NotchAgentSupport.rows(
            NotchAgentSupport.tiles(cards: NotchAgentSupport.cards(), providers: providers, codexAccounts: accounts,
                                    claudeAccount: claudeAccount, snapshot: usage),
            width: width))
    }
    var expandedGeometry: NotchGeometry {
        var result = geometry
        // Capture editing has a full toolbar whose actions must stay reachable.
        result.requiresFullWidthHeader = selected == .captures && captureActions != nil
            && !showingSections && !showingAppPanel && selectedMetric == nil
        result.pageTop = expandedPageTop
        if result.pageTop == .wrapsCamera { result.pageTrailingControls = playerToggleCount }
        // Under a preset each page takes the width it needs, up to the
        // preset's; the gallery, details and the empty island keep the chosen
        // width, and lead their row with their own way back instead of the
        // sections.
        if !showingSections, !showingAppPanel, selectedMetric == nil, !modules.isEmpty {
            result.pageContentWidth = NotchLayout.naturalContentWidth(selected, controls: homeControls,
                                                                      within: geometry.contentWidth)
        } else {
            result.sectionsButtonInRow = false
        }
        return result
    }
    /// The gallery keeps its search in the top row and a detail its way
    /// back; with no sections the island shows only how to add them.
    private var expandedPageTop: NotchPageTop {
        if showingSections || showingAppPanel || selectedMetric != nil { return .row }
        return modules.isEmpty ? .none : selected.pageTop
    }
    /// A detail's title, the app panel's, or the island's own with no sections.
    var detailTitle: String {
        if showingAppPanel { return AppInfo.name }
        let language = L10n.shared.language
        guard let metric = selectedMetric else { return FeatureStrings.notch(language).title }
        // The fan card opens Fan Control, so its page shares that title.
        return metric == .fan ? FeatureStrings.fanControl(language).title : metric.title(L10n.shared.s)
    }
    var contentSize: CGSize { expandedGeometry.contentSize(for: pageExpandedSize) }
    var usesGlassSurface: Bool {
        // The Command Bar keeps the island black, as its drop is: it changes
        // height with every keystroke, and the glass is drawn a frame behind
        // the shape, which showed rows outside it for that frame.
        (expanded && !showingCommandBar) || peeking || dragPlaceholder || noticeExpanded
            || (captureControls != nil && !captureControlsCollapsed)
    }

    /// The open capture controls, measured with their title's font.
    var captureControlsLayout: NotchCaptureControlsLayout {
        NotchCaptureControlsLayout(
            geometry: geometry,
            titleWidth: NotchCaptureControlsLayout.titleWidth(FeatureStrings.screenshot(L10n.shared.language).screenCaptureTitle),
            capturesAudio: captureControls?.selectedTool.capturesAudio == true)
    }

    var surfaceSize: CGSize {
        if let capsule = capsuleSurfaceSize { return capsule }
        if fullscreenCompact { return geometry.bareCutout }
        if captureControls != nil {
            if captureControlsCollapsed {
                return CGSize(width: geometry.cameraWidth + 56, height: geometry.stripHeight)
            }
            return captureControlsLayout.size
        }
        if expanded { return showingCommandBar ? commandBarSurfaceSize : expandedSize }
        if dragPlaceholder { return CGSize(width: geometry.peek.width, height: geometry.safeContentTop + 66) }
        if let notice {
            guard noticeExpanded else { return geometry.noticeSize(wings: notice.wings(in: geometry)) }
            return geometry.notificationPreviewSize(minimumWidth: notice.minimumPreviewWidth,
                                                    contentHeight: notice.previewContentHeight)
        }
        if peeking { return geometry.peek }
        if showsCompactActivityPicker { return compactActivityPickerLayout.size }
        var resting: CGSize
        var reach: CGFloat = 0
        if compactActivity == nil {
            resting = geometry.restingSize(showsContent: idleContent != .none || mascotShows(on: geometry))
        } else {
            resting = compactActivityGeometry.compactActivitySize
            if let wings = namedMusicWings {
                let extra = wings.leading - wings.trailing
                resting.width += extra
                reach = extra / 2
            }
        }
        guard hoverEmphasized else { return resting }
        return NotchHoverEmphasis.size(from: resting, geometry: geometry, reach: reach)
    }

    /// How far the island's centre sits right of the camera's. Only a closed
    /// notice beside a camera, or the music strip naming its song, reaches
    /// further toward its wider side. A capsule runs its strips end to end.
    var surfaceShift: CGFloat {
        guard !geometry.floats, !fullscreenCompact, captureControls == nil, !expanded, !dragPlaceholder else { return 0 }
        if let notice { return noticeExpanded ? 0 : geometry.noticeShift(notice.wings(in: geometry)) }
        return namedMusicWings.map { ($0.trailing - $0.leading) / 2 } ?? 0
    }

    /// The open island around the Command Bar: the bar's width within the
    /// island's margins, and its height below the camera.
    var commandBarSurfaceSize: CGSize {
        let width = max(geometry.cameraWidth + 80, CommandBarView.width + NotchLayout.horizontalInset * 2)
        let height = geometry.safeContentTop + (commandBarHeight ?? CommandBarView.fieldHeight) + NotchLayout.bottomInset
        return CGSize(width: min(geometry.screen.width - 24, width), height: min(geometry.screen.height - 48, height))
    }

    /// A floating capsule's closed strips run from one round end to the
    /// other and are as wide as what they show. Open, peeking or choosing an
    /// activity, it takes the island's own sizes. Nil when the island hangs.
    private var capsuleSurfaceSize: CGSize? {
        guard geometry.floats, !fullscreenCompact, !expanded, !dragPlaceholder else { return nil }
        // Capture owns the surface even if a banner is still queued underneath.
        switch (captureControls, notice) {
        case (.some, _):
            guard captureControlsCollapsed else { return nil }
            return NotchCapsuleLayout.captureSurface(geometry: geometry)
        case (_, let banner?):
            guard !noticeExpanded else { return nil }
            return capsuleNoticeSize(banner)
        case (nil, nil):
            guard !peeking, !showsCompactActivityPicker else { return nil }
            let strip = compactActivity.map { capsuleStripSize(for: $0, companion: compactCompanion) }
                ?? geometry.restingSize(showsContent: false)
            return hoverEmphasized ? NotchHoverEmphasis.size(from: strip, geometry: geometry) : strip
        }
    }

    /// The last banner's capsule. A banner replacing it keeps at least its
    /// width, so a burst of messages does not resize the island with each one.
    private var bannerCapsuleWidth: CGFloat = 0

    private func capsuleNoticeSize(_ notice: NotchNotice) -> CGSize {
        var size = capsuleNoticeSurface(notice)
        guard notice.notification != nil else { return size }
        if notice.minimumWings != .zero { size.width = max(size.width, bannerCapsuleWidth) }
        bannerCapsuleWidth = size.width
        return size
    }

    /// A notice's own capsule, which it keeps while the island closes around it.
    func capsuleNoticeSurface(_ notice: NotchNotice) -> CGSize {
        let layout = NotchCapsuleLayout.self
        guard let content = notice.notification else {
            return layout.surface(content: layout.noticeContent(title: notice.title, detail: notice.detail,
                                                                level: notice.level != nil),
                                  maximum: layout.Maximum.notice, geometry: geometry)
        }
        return layout.surface(content: layout.notificationContent(title: content.compactTitle, message: content.compactDetail,
                                                                 geometry: geometry),
                              maximum: layout.Maximum.notification, geometry: geometry)
    }

    /// The closed strip an activity takes on its own: a capsule as wide as
    /// what it shows, or the hanging strip around the camera.
    func compactStripSize(for activity: NotchCompactActivity, companion: NotchCompactActivity? = nil) -> CGSize {
        geometry.floats ? capsuleStripSize(for: activity, companion: companion)
            : compactGeometry(for: activity, companion: companion).compactActivitySize
    }

    /// Measured from what the capsule's views show, with their own measures,
    /// on the island's display unless `geometry` is another display's.
    private func capsuleStripSize(for activity: NotchCompactActivity, companion: NotchCompactActivity?,
                                  geometry: NotchGeometry? = nil) -> CGSize {
        let display = geometry ?? self.geometry
        let layout = NotchCapsuleLayout.self
        let language = L10n.shared.language
        let download = NotchDownloadService.shared.items.first { $0.active && !$0.completed }
        let working = Set(AgentUsageService.shared.snapshot.live.map(\.provider)).count
        switch activity {
        case .music:
            // Only the interactive strip can name a song on hover or stand
            // in for an unnamed reading. A held transition spans all copies.
            guard capsuleMusicTitleShown || (geometry == nil && musicStripNamesSong) else {
                return layout.musicSurface(title: nil, geometry: display)
            }
            let live = NotchMusicService.shared.playback
            let snapshot = heldMusic ?? (geometry == nil ? musicStripStandIn(for: live) : nil)
            let title = (snapshot?.playback ?? live)?.track.title ?? FeatureStrings.radialMenu(language).mediaNowPlaying
            return layout.musicSurface(title: title, geometry: display)
        case .timer:
            let clock = NotchTimerService.shared
            let reading = NotchTimerSupport.compactText(for: clock.session, at: clock.now,
                                                       locale: Locale(identifier: language.rawValue))
            return layout.timerSurface(reading: reading, companion: companion, workingAgents: working,
                                       downloadPercent: download?.fraction != nil, geometry: display, language: language,
                                       calendarLeadTime: NotchCalendarService.shared.countdownLeadTime)
        case .calendar:
            let calendar = NotchCalendarService.shared
            guard let event = calendar.countdown else { return display.restingSize(showsContent: false) }
            let join = NotchCalendarSupport.showsJoinButton(for: event)
            let lead = calendar.countdownLeadTime
            guard let companion else {
                let title = layout.calendarTitle(event, language: language)
                let time = NotchCalendarSupport.timeText(event, locale: language.formattingLocale())
                return layout.calendarSurface(title: title, time: time, geometry: display,
                                              calendarLeadTime: lead, showsJoin: join)
            }
            return layout.calendarPairSurface(companion: companion, workingAgents: working,
                                              downloadPercent: download?.fraction != nil, geometry: display,
                                              language: language, calendarLeadTime: lead, showsJoin: join)
        case .downloads:
            let name = download?.name ?? FeatureStrings.notchFiles(language).downloadsTitle
            return layout.downloadSurface(name: name, hasProgress: download?.fraction != nil,
                                          geometry: display, language: language)
        case .agents:
            let agents = NotchAgentSupport.self
            let reading = agents.stripReading(AgentUsageService.shared.snapshot, readout: agents.readout(),
                                              display: agents.limitDisplay(), focus: agents.limitFocus(), now: Date())
            return layout.agentSurface(reading: reading, working: working, geometry: display)
        case .watch:
            let feed = NotchWatchService.shared
            return layout.watchSurface(reading: feed.headline, thumbnail: feed.showsThumbnail, geometry: display)
        case .keepAwake:
            guard let end = KeepAwakeManager.shared.endDate else {
                return layout.keepAwakeSurface(reading: nil, geometry: display)
            }
            let remaining = NotchKeepAwakeSupport.compactText(until: end, now: Date(),
                                                             locale: Locale(identifier: language.rawValue))
            return layout.keepAwakeSurface(reading: remaining, geometry: display)
        }
    }

    var presentationWindow: NSPanel? { panel }
    /// User actions can open the island even when automatic full-screen feedback is hidden.
    var acceptsUserInteraction: Bool {
        running && !suspended && panel != nil
            && windowHost?.isConcealedForMissionControl != true
    }
    var acceptsSystemFeedback: Bool {
        acceptsUserInteraction && !hiddenInFullscreen
    }
    var showsSystemFeedback: Bool {
        acceptsSystemFeedback && (!hiddenUntilHover || NotchSupport.hiddenShowsActivity())
    }

    var protectedWindowIDs: Set<CGWindowID> {
        islandWindowIDs.subtracting(captureVisibleWindowIDs)
    }

    var captureVisibleWindowIDs: Set<CGWindowID> {
        ScreenshotCapturePolicy.islandCaptureWindowIDs(
            islandWindowIDs: islandWindowIDs,
            mainWindowID: panel.flatMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil },
            showsInCaptures: NotchSupport.showsInCaptures(),
            showsCaptureTool: captureControls != nil || captureID.map(isCaptureVisible(id:)) == true)
    }

    /// The island's window and its copies on other displays, as shown.
    private var islandWindowIDs: Set<CGWindowID> {
        let panels: [NotchPanel?] = [panel] + mirrors.values.map { $0.host.panel }
        return Set(panels.compactMap { panel -> CGWindowID? in
            guard let panel, panel.isVisible, panel.windowNumber > 0 else { return nil }
            return CGWindowID(panel.windowNumber)
        })
    }

    /// Every island window, whatever the "show in captures" preference says.
    /// Watch keeps them all out while it chooses and reads an area, since
    /// what it watches must never be the island itself.
    var captureChromeWindowIDs: Set<CGWindowID> {
        running ? islandWindowIDs : []
    }

    func syncWithPreferences() {
        preferenceSyncWork?.cancel(); preferenceSyncWork = nil
        guard NotchSupport.isEnabled() else { stop(); return }
        if !running {
            running = true
            installObservers()
        }
        syncShortcut()
        if !NotchTimerSupport.isEnabled() { NotchTimerService.shared.stop() }
        // A watch keeps reading while the island is away, as on the lock
        // screen, and says so with a notification if it cannot show itself.
        NotchWatchService.shared.syncWithPreferences()
        // Requested file work can continue while locked, but disabling its
        // feature must still cancel it before presentation resumes.
        NotchFileToolsService.shared.syncWithPreferences()
        if !NotchFileToolsService.shared.offersMediaDrop { endFileDrop() }
        // Paused while the island is away, the section still stops at once
        // when it is turned off.
        if !NotchAgentSupport.isEnabled() { AgentUsageService.shared.stop() }
        guard !suspended else {
            if session.canRunTimer { NotchTimerService.shared.syncWithPreferences() }
            else { NotchTimerService.shared.suspend() }
            NotchLockScreenService.shared.sync(session)
            return
        }
        // No display means no presentation observers or page readers.
        guard screenIndex(in: NSScreen.screens) != nil else { withdrawFromMissingScreen(); return }
        syncDisplayAndModules()
        refreshEventBindings()
        reconcileCaptureRoutes()
        syncNoticeWithPreferences()
        syncVisibleConsumers()
        refreshCompanionPreferences()
        // A page may change its controls without changing its measured size.
        objectWillChange.send()
        if AppFeature.mixer.isAvailable { PreciseVolumeRollerService.shared.syncWithPreferences() }
        if AppFeature.brightness.isAvailable { BrightnessService.shared.syncWithPreferences() }
    }

    private func syncDisplayAndModules() {
        refreshModules()
        homeControls = NotchSupport.controls()
        NotchDownloadService.shared.syncWithPreferences()
        NotchCalendarService.shared.syncWithPreferences()
        NotchNotificationService.shared.syncWithPreferences()
        NotchAudioLevelService.shared.syncWithPreferences()
        AgentUsageService.shared.syncWithPreferences()
        let preference = displayPreference
        followsPointer = preference == .pointer || preference == .all
        showsOnAllDisplays = preference == .all
        updateFullscreenDisplays()
        updateScreen()
        syncAppFullscreenMonitoring()
        syncPointerFollowing()
        syncGestures()
        NotchTimerService.shared.syncWithPreferences()
        NotchAccessoryService.shared.syncWithPreferences()
    }

    private func reconcileCaptureRoutes() {
        if !NotchSupport.routes(.capture), captureContent != nil {
            let fallback = captureFallback
            clearCapture()
            fallback?()
        }
        if captureControls != nil && !NotchSupport.routesCaptureControls() { cancelCaptureControls() }
    }

    private func refreshCompanionPreferences() {
        let enabled = NotchMascotSupport.isEnabled()
        let changed = mascotWasEnabled.map { $0 != enabled } ?? false
        mascotWasEnabled = enabled
        let hidingChanged = syncMascotHiding(switchedOn: changed && enabled)
        // A closed island grows or folds the wings when the companion changes.
        if changed && !expanded { stageMascotEntrance(arriving: enabled) }
        refreshPresentation(animated: !expanded && (changed || hidingChanged))
        syncMascotVisits()
        syncMascotSide()
    }

    /// Like a click on the closed island, the shortcut expands the capture
    /// controls while they are up and otherwise toggles the island. The controls
    /// cover the open page and hold collapsing off, so a plain toggle there
    /// would mark the island open behind them.
    func toggleFromShortcut() {
        guard acceptsUserInteraction else { return }
        if captureControls != nil { expandCaptureControls(); return }
        toggle()
    }

    /// Registered whenever the island runs, including while it is away, so the
    /// shortcut's state does not flicker with the lid or the lock screen;
    /// `open` already refuses while the island is suspended. Any defaults write
    /// syncs again, so it also waits while another shortcut field is recording,
    /// as the window layout keys do.
    private func syncShortcut() {
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.notchShortcut, fallback: .notchDefault)
        let failed = !hotkey.sync(enabled: NotchSupport.holdsShortcut() && !ShortcutCapture.isCapturing,
                                  shortcut: shortcut, storageKey: DefaultsKey.notchShortcut)
        if failed != shortcutRegistrationFailed { shortcutRegistrationFailed = failed }
    }

    private func refreshModules() {
        let updated = NotchSupport.modules()
        if modules != updated { modules = updated }
        let selection = modules.contains(selected) ? selected : modules.first ?? .controls
        if selected != selection { selected = selection }
        if let selectedMetric, !metricIsAvailable(selectedMetric) { self.selectedMetric = nil }
    }

    private func metricIsAvailable(_ metric: MetricDetailKind) -> Bool {
        MenuBarMetric.allCases.contains { $0.detailKind == metric && $0.feature.isAvailable }
    }

    func stop(restoreCapture: Bool = true) {
        // These listeners can be active even if the island never started.
        preferenceSyncWork?.cancel(); preferenceSyncWork = nil
        hotkey.unregister()
        if shortcutRegistrationFailed { shortcutRegistrationFailed = false }
        NotchLyricsService.shared.stop()
        NotchFileToolsService.shared.stop()
        AgentUsageService.shared.stop()

        guard running else { return }
        running = false
        NotchTimerService.shared.stop()
        NotchAccessoryService.shared.stop()
        NotchWatchService.shared.stop()

        let finishCapture = detachCaptureForStop(restore: restoreCapture)
        tearDownPresentation()
        NotchLockScreenService.shared.close()
        for (center, token) in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
        session = NotchSessionState()
        resumeStandaloneTools()
        finishCapture?()
    }

    // Cancelling selection can replace the preview. Take its callback afterwards
    // and let the caller invoke it once the island has relinquished the screen.
    private func detachCaptureForStop(restore: Bool) -> (() -> Void)? {
        let cancel = captureControlsCancel
        endCaptureControls()
        cancel?()
        let finish = restore ? captureFallback : captureClose
        clearCapture()
        return finish
    }

    private func resumeStandaloneTools() {
        if AppFeature.mixer.isAvailable { PreciseVolumeRollerService.shared.syncWithPreferences() }
        if AppFeature.brightness.isAvailable { BrightnessService.shared.syncWithPreferences() }
        if AppFeature.shelf.isAvailable { ShelfService.shared.syncWithPreferences() }
    }

    private func tearDownPresentation() {
        cancelRelocation()
        screenRefreshWork?.cancel(); screenRefreshWork = nil
        stopAppFullscreenMonitoring()
        nextMascotVisitWork?.cancel(); nextMascotVisitWork = nil
        mascotVisitWork?.cancel(); mascotVisitWork = nil
        mascotStepBackWork?.cancel(); mascotStepBackWork = nil
        mascotVisit = nil
        // Hiding when idle counts its quiet while again once the island is back.
        mascotTuckWork?.cancel(); mascotTuckWork = nil
        mascotStepsAside = false
        mascotInBar = false
        commandBarHeight = nil
        if showingCommandBar {
            showingCommandBar = false
            commandBarDidClose()
        }
        captureControlsWork?.cancel(); captureControlsWork = nil
        musicDetailVisible = false
        levelRowVisible = false
        pageLayers.removeAll()
        clipboardPinnedOnly = false
        panel?.handleScroll = nil
        gesture = NotchGestureSupport()
        sectionScroll = NotchSectionScroll()
        stopMenuSpaceMonitoring()
        stopHostedStatusMonitoring()
        menuSpaceRoom = nil
        geometry.compactSideRoom = nil
        hoverWork?.cancel(); hoverWork = nil
        noticeWork?.cancel(); noticeWork = nil
        endDeparture()
        finishMusicDeparture()
        presentedMusic = nil
        trackWork?.cancel(); trackWork = nil
        heldMusic = nil
        awaitsTrackNotice = false
        subscriptions.removeAll()
        stopPower()
        NotchMusicService.shared.stop()
        NotchAudioLevelService.shared.stop()
        CameraPreviewService.shared.hideEmbedded()
        NotchAccessoryService.shared.suspend()
        NotchDownloadService.shared.stop()
        NotchCalendarService.shared.stop()
        NotchNotificationService.shared.stop()
        AgentUsageService.shared.pause()
        settingsSignature = nil
        expanded = false
        peeking = false
        dragPlaceholder = false
        endFileDrop()
        fileInteractionActive = false
        heldDrag = false
        shelfDragExitWork?.cancel(); shelfDragExitWork = nil
        selectedMetric = nil
        pinned = false
        notice = nil
        noticeExpanded = false
        showingAppPanel = false
        showingSections = false
        sectionQuery = ""
        highlightedSection = nil
        sectionRow = 0
        inside = false
        _ = endMusicStripHover(leaving: true)
        endMusicStripRequest()
        calendarJoinHovered = false
        hoverEmphasized = false
        activitySelection = NotchActivitySelection()
        activityPickerMenuOpen = false
        hoverState = NotchHoverState()
        openedByHover = false
        removeEventMonitors()
        removeScreenEdgeClickMonitors()
        removeCaptureControlsClickThrough()
        removeHiddenHoverMonitors()
        removeHoverExitMonitors()
        removeStatusItemPointerMonitors()
        removePointerMonitors()
        releaseMonitor()
        musicTitleWork?.cancel(); musicTitleWork = nil
        capsuleMusicTitleShown = false
        closeMirrors()
        windowHost?.close()
        windowHost = nil
        // Shown again, an island that follows the pointer starts on its display.
        displayID = nil
        syncPanelKey()
        hiddenInFullscreen = false
        hiddenByFullscreenSpace = false
    }

    /// Opening without a page shows what the closed island is already
    /// presenting: a mirrored banner, or an activity unless the user turned
    /// that off. Otherwise the reopening preference decides.
    var reopeningDestination: (module: NotchModule, appPanel: Bool, sections: Bool) {
        let current = (selected, false, false)
        guard !expanded else { return current }
        let prefs = UserDefaults.standard
        let followsActivity = prefs.object(forKey: DefaultsKey.notchOpensActivity) as? Bool ?? true
        let activity: NotchModule? = notice?.notificationID != nil ? .notifications
            : (followsActivity ? compactActivity?.module : nil)
        if let activity, modules.contains(activity) { return (activity, false, false) }
        guard prefs.bool(forKey: DefaultsKey.notchReturnHome) else { return current }
        let saved = prefs.string(forKey: DefaultsKey.notchHomeModule) ?? ""
        let destination = NotchReopeningDestination(rawValue: saved)
        if destination == .explore { return (selected, false, true) }
        let home: NotchModule = destination == .appPanel ? .controls : NotchModule(rawValue: saved) ?? .controls
        let page = modules.contains(home) ? home : modules.first ?? .controls
        return (page, destination == .appPanel, false)
    }

    var reopeningModule: NotchModule {
        reopeningDestination.module
    }

    /// A compact strip opens its activity's page, as opening the island does:
    /// unless the user turned off opening the visible activity, in which case
    /// the reopening choice decides here too.
    func openActivity(_ module: NotchModule) {
        let opensActivity = UserDefaults.standard.object(forKey: DefaultsKey.notchOpensActivity) as? Bool ?? true
        if opensActivity { open(module) } else { open() }
    }

    /// Opens the Calendar page scrolled to the countdown's event.
    func openCountdownEvent() {
        let calendar = NotchCalendarService.shared
        calendar.revealing = calendar.countdown?.event.id
        openActivity(.calendar)
        // Explore or an app panel opened in the page's place keeps no event
        // for a later visit to Calendar.
        if !expanded || selected != .calendar || showingSections || showingAppPanel { calendar.revealing = nil }
    }

    /// Opens a Teams, Zoom or Google Meet link from the countdown event.
    func joinCountdownMeeting() {
        guard let url = NotchCalendarService.shared.countdown?.event.meetingURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// A floating capsule's Join icon is under the pointer, and the countdown
    /// still has a meeting link to open.
    var calendarStripJoinsOnActivate: Bool {
        calendarJoinHovered && NotchCalendarSupport.showsJoinButton(for: NotchCalendarService.shared.countdown)
    }

    /// The capsule strip reports the pointer resting on its Join icon, or leaving it.
    func hoverCalendarJoin(entered: Bool) {
        if calendarJoinHovered != entered { calendarJoinHovered = entered }
    }

    /// Passing nil for focus navigates an already open island without changing
    /// keyboard ownership or whether a pointer exit dismisses it.
    func open(_ module: NotchModule? = nil, pinned: Bool = false, takeFocus: Bool? = true,
              appPanel: Bool = false, metric: MetricDetailKind? = nil, feedback: Bool = true, sections: Bool = false,
              menuBarReading: MenuBarMetric? = nil) {
        guard NotchSupport.isEnabled(), !suspended else { return }
        // The capture controls cover the open page and hold collapsing off, so
        // an island opened now would wait behind them and open by itself once
        // they end. Like a click on the closed island, opening expands them.
        if captureControls != nil { expandCaptureControls(); return }
        if !running || self.panel == nil { syncWithPreferences() }
        else { refreshModules() }
        guard let panel else { return }
        // Only an unqualified opening restores the saved surface. An
        // unavailable explicit page still falls back to the reopening module.
        let fallback = reopeningDestination
        let restore = !expanded && module == nil && metric == nil && !appPanel && !sections
        let destination: NotchModule
        if let module, modules.contains(module) { destination = module }
        else { destination = fallback.module }
        let panelPage = restore ? fallback.appPanel : appPanel
        let gallery = restore ? fallback.sections : sections
        if restore {
            if panelPage { MenuPanelFocus.shared.showNormalPanel() }
            if gallery {
                sectionQuery = ""
                sectionRow = 0
                highlightedSection = destination
            }
        }
        let detail = metric.flatMap { metricIsAvailable($0) ? $0 : nil }
        let closesCommandBar = showingCommandBar
        let current = (selected, showingAppPanel, showingSections, selectedMetric)
        let requested = (destination, panelPage, gallery, detail)
        let changesPresentation = !expanded || closesCommandBar || requested != current
        if changesPresentation && destination == .tools && !panelPage && !gallery && detail == nil {
            QuickLauncherService.shared.prepareForPresentation()
        }
        (NSApp.delegate as? AppDelegate)?.closePopover(preservingNotch: true)
        if !expanded, modules.contains(.clipboard) { ClipboardHistoryService.shared.rememberPasteTarget() }
        panel.acceptsKeyFocus = true
        hoverState.open()
        hoverWork?.cancel()
        // Only entering a detail from another page adds a back destination.
        let transition: NotchContentTransition
        if expanded {
            if !showingAppPanel, selectedMetric == nil, panelPage || detail != nil { detailHasPage = true }
            transition = changesPresentation
                ? pageSlide(to: destination, appPanel: panelPage, metric: detail, sections: gallery) : .none
        } else {
            detailHasPage = false
            showsKeyboardFocus = false
            removeHoverExitMonitors()
            transition = changesPresentation ? .reveal : .none
        }
        mutatePresentation(transitionContent: transition) {
            showingCommandBar = false
            showingAppPanel = panelPage
            showingSections = gallery
            if selected != destination { selected = destination }
            if pinned { self.pinned = true }
            selectedMetric = detail
            self.menuBarReading = menuBarReading
            peeking = false
            if let takeFocus { openedByHover = !takeFocus }
            expanded = true
            // The open island covers a mirrored banner, and the inbox keeps
            // the message; a held one must not reappear after collapsing.
            if notice?.notificationID != nil { noticeWork?.cancel(); noticeWork = nil; notice = nil; noticeExpanded = false }
        }
        inside = windowHost?.containsHover(NSEvent.mouseLocation) == true
        installEventMonitors()
        syncVisibleConsumers()
        if takeFocus == true { panel.makeKey() }
        if feedback, changesPresentation { provideHapticFeedback() }
        if closesCommandBar { commandBarDidClose() }
    }

    func collapse() {
        guard captureControls == nil, !heldDrag else { return }
        let closeCapture = detachCaptureIfClosingOnCollapse()
        let closesCommandBar = showingCommandBar
        hoverState.close(pointerInside: windowHost?.containsHover(NSEvent.mouseLocation) == true)
        pinned = false
        clipboardPinnedOnly = false
        hoverWork?.cancel(); hoverWork = nil
        if noticeExpanded { noticeWork?.cancel(); noticeWork = nil }
        mutatePresentation(transitionContent: expanded || peeking || noticeExpanded ? .dismiss : .none) {
            if noticeExpanded { notice = nil; noticeExpanded = false }
            expanded = false
            openedByHover = false
            peeking = false
            selectedMetric = nil
            showingAppPanel = false
            showingSections = false
            showingCommandBar = false
            sectionQuery = ""
            highlightedSection = nil
            sectionRow = 0
        }
        panel?.acceptsKeyFocus = false
        resignPanelKey()
        if closesCommandBar { commandBarDidClose() }
        removeEventMonitors()
        syncVisibleConsumers()
        closeCapture?()
    }

    func toggle() { expanded ? collapse() : open() }

    /// The island stays on screen, so only a manual resign takes its keyboard.
    /// While YQUtilities stays the active app (its Settings window is open, for
    /// example), that clears just the panel's own flag: AppKit keeps the island
    /// as its key window, typing still lands there, and a later makeKey()
    /// changes nothing, so a reopened Scratchpad gets no caret. The keyboard
    /// goes back to the app's frontmost regular window on this Space, as
    /// closing a window does.
    func resignPanelKey() {
        guard let panel else { return }
        panel.resignKey()
        guard NSApp.keyWindow === panel,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
              let next = NSApp.orderedWindows.first(where: {
                  $0 !== panel && $0.isVisible && $0.isOnActiveSpace && $0.canBecomeMain
              })
        else { return }
        next.makeKey()
    }

    func setMusicDetailsVisible(_ visible: Bool) {
        guard visible != musicDetailVisible else { return }
        mutatePresentation { musicDetailVisible = visible }
    }

    /// A level reading below the page takes a row of its own, and the island
    /// grows by it while the reading shows.
    func setLevelRowVisible(_ visible: Bool) {
        guard visible != levelRowVisible else { return }
        mutatePresentation { levelRowVisible = visible }
    }

    /// The Pomodoro's readouts add a row to the timer's page, so choosing a
    /// mode can change the open island's height. The new mode fades in as a
    /// new page does while the island springs to its size. Left to the
    /// preference sync, the open island jumped there a moment later.
    func selectTimerMode(_ mode: NotchTimerMode) {
        guard mode != NotchTimerSupport.savedMode() else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: DefaultsKey.notchTimerMode)
        refreshPresentation(transitionContent: .replace)
    }

    @discardableResult
    func showClipboard(toggle: Bool = false) -> Bool {
        guard acceptsUserInteraction, NotchSupport.routesClipboardWindow() else { return false }
        if toggle, expanded, selected == .clipboard, !showingAppPanel, !showingSections, !showingCommandBar { collapse() }
        else { open(.clipboard) }
        return true
    }

    func hover(_ entered: Bool, afterIslandDrag: Bool = false) {
        guard running, !suspended, !hiddenAtRestInFullscreen || watchesHiddenHover else { removeHoverExitMonitors(); return }
        let point = NSEvent.mouseLocation
        let wasInside = inside
        let showedPicker = showsCompactActivityPicker
        if watchesHiddenHover {
            inside = geometry.contains(point, in: geometry.collapsed) && windowHost?.isConcealedForMissionControl == false
        } else {
            inside = windowHost?.containsHover(point) == true || pointerOverChildWindow(point)
        }
        hoverState.update(pointerInside: inside)
        let crossed = inside != wasInside
        let released = crossed && endMusicStripHover(leaving: !inside)
        if crossed && !inside { calendarJoinHovered = false }

        // A direct expansion skips emphasis. A picker still highlights the strip.
        let expands = hoverOpeningEnabled && UserDefaults.standard.bool(forKey: DefaultsKey.notchHoverExpands)
            && !showsCompactActivityPicker
        let resting = inside && !hiddenInFullscreen && !hiddenUntilHover && !expanded && !peeking
            && !dragPlaceholder && notice == nil && captureControls == nil
        let highlight = resting && !expands && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if released || highlight != hoverEmphasized || showedPicker != showsCompactActivityPicker {
            hoverEmphasized = highlight
            if released { syncMenuSpaceMonitoring() }
            refreshPresentation()
        }
        defer { syncHoverExitMonitoring(entered: entered, point: point) }
        // Out of sight, hidden until hover or kept out of full screen, the
        // island hears every move on screen. A timed capture still attached
        // to it hears only the pointer reaching the island's place or leaving
        // it: each move told as an entry would hold its dismissal off for as
        // long as the island stays out of sight.
        if !watchesHiddenHover { captureHover?(entered) }
        else if inside != wasInside { captureHover?(inside) }
        if captureControls != nil {
            updateCaptureControlsHover(wasInside: wasInside)
            return
        }
        guard !pinned, !heldDrag, !keepsWorkingSurface else {
            hoverWork?.cancel(); hoverWork = nil
            // A dialog or menu keeps the island, not a banner the pointer left.
            if !inside { releaseNotification() }
            // Nothing opens from here, but an item under the closed island
            // still takes its place from the pointer that reaches it.
            if inside, !heldDrag { updateStatusItemOverlap() }
            return
        }
        // Duplicate tracking reports keep the first deadline. Crossing the
        // boundary supersedes both a pending opening and a banner hold.
        let pending = hoverWork?.isCancelled == false
        if inside == wasInside && pending { return }
        let banner = pending && wasInside && !inside ? notice?.notificationID : nil
        hoverWork?.cancel()
        hoverWork = nil
        guard !showsCompactActivityPicker else { return }
        if compactActivity == nil {
            if inside { startStatusItemOverlapMonitoring() }
            else if !statusItemOverlap { stopStatusItemOverlapMonitoring() }
        }

        let opening = inside
        let delay: TimeInterval
        if opening {
            if holdsNotification, let id = notice?.notificationID {
                _ = holdNotification(id)
                return
            }
            guard !hoverState.suppressed, notice == nil || hiddenUntilHover, !expanded, !peeking,
                  !dragPlaceholder, hoverOpeningEnabled else { return }
            if !hiddenInFullscreen, compactActivity != nil, compactActivityGeometry.compactActivityWingWidth > 0,
               !UserDefaults.standard.bool(forKey: DefaultsKey.notchHoverExpands) { return }
            let preference = UserDefaults.standard.double(forKey: DefaultsKey.notchHoverDelay)
            delay = NotchSupport.sanitizedHoverDelay(preference)
        } else {
            guard holdsNotification || NotchSupport.closesOnPointerExit(
                expanded: expanded, peeking: peeking, openedByHover: openedByHover,
                closeAfterClick: (wasInside || afterIslandDrag) && closesAfterClick) else { return }
            delay = expanded || noticeExpanded ? NotchSupport.closeDelay() : 0.12
        }

        // Recheck the live pointer and surface after the delay. A menu,
        // capture or child window may now own this interaction.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hoverWork = nil
            guard self.running, !self.suspended, self.inside == opening else { return }
            if !opening {
                guard self.windowHost?.containsHover(NSEvent.mouseLocation) != true,
                      !self.pointerOverChildWindow(NSEvent.mouseLocation) else { return }
                self.releaseNotification(restarting: banner)
                guard !self.pinned, !self.heldDrag, !self.keepsWorkingSurface, self.captureControls == nil,
                      !AssistiveKeyboard.ownsCocoaPoint(NSEvent.mouseLocation),
                      NotchSupport.closesOnPointerExit(expanded: self.expanded, peeking: self.peeking,
                          openedByHover: self.openedByHover, closeAfterClick: self.closesAfterClick) else { return }
                self.collapse()
                return
            }

            guard !self.hoverState.suppressed, !self.expanded, !self.peeking, !self.pinned, !self.heldDrag,
                  !self.keepsWorkingSurface, !self.showsCompactActivityPicker, self.captureControls == nil,
                  self.notice == nil || self.hiddenUntilHover, !self.dragPlaceholder, self.hoverOpeningEnabled,
                  !self.statusItemOverlap, !self.restingMenuItemOwnsPoint(NSEvent.mouseLocation),
                  self.windowHost?.blocksHoverReveal() == false,
                  self.geometry.contains(NSEvent.mouseLocation, in: self.watchesHiddenHover ? self.geometry.collapsed : self.surfaceSize) else { return }
            self.removeHoverExitMonitors()
            if UserDefaults.standard.bool(forKey: DefaultsKey.notchHoverExpands) {
                self.open(takeFocus: false)
            } else {
                self.mutatePresentation(transitionContent: .reveal) { self.peeking = true }
                self.provideHapticFeedback()
            }
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// AppKit reports hover from the mouse moves it receives, and those can
    /// stop while the pointer crosses the transparent margin around the
    /// floating controls. One can even carry another window's coordinates.
    /// An exit can then arrive with the pointer still in that margin and be
    /// the last report. From such an exit until AppKit reports the pointer
    /// again, every move is checked here, so leaving still closes the island.
    /// The closed island's hover emphasis has the same gap, and worse: a fast
    /// pass up through the top edge to a display above can report its exit
    /// while the pointer still touches the island, or no exit at all. So while
    /// the emphasis shows or hover waits for an opening or reentry after an
    /// explicit close, moves are followed. A pointer at rest costs nothing.
    private func syncHoverExitMonitoring(entered: Bool, point: CGPoint) {
        // A timed capture stays attached to the closed island until its timer
        // ends, and each followed move would tell it the pointer left, which
        // restarts its dismissal under a pointer that came back to reopen it.
        let followsClosedHover = inside && !expanded && !peeking && notice == nil
            && (hoverWork?.isCancelled == false
                || hoverState.suppressed && hoverOpeningEnabled)
        // The music strip's name, or a song paused from its button, lasts
        // until the pointer leaves, with or without an emphasis to follow.
        let keepsMusicStrip = musicStripNamed || musicStripHeldSong != nil
        let watching = ((hoverEmphasized || followsClosedHover || keepsMusicStrip) && captureHover == nil
                || !entered && NotchSupport.closesOnPointerExit(expanded: expanded, peeking: peeking, openedByHover: openedByHover,
                    closeAfterClick: closesAfterClick))
            && captureControls == nil && !pinned && !heldDrag && !hiddenUntilHover && !keepsWorkingSurface
            // Once watching, a pointer that leaves and slips back unreported is still seen.
            && (!hoverExitMonitors.isEmpty || windowHost?.containsHover(point) == true)
        guard watching else { removeHoverExitMonitors(); return }
        guard hoverExitMonitors.isEmpty else { return }
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let token = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            self?.hover(false)
        }) { hoverExitMonitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.hover(false)
            return event
        }) { hoverExitMonitors.append(token) }
    }

    private func removeHoverExitMonitors() {
        hoverExitMonitors.forEach(NSEvent.removeMonitor)
        hoverExitMonitors.removeAll()
    }

    /// A mirrored banner the pointer can hold: on screen and not covered.
    /// Hidden mode keeps its notices out of reach, as the surface is not shown.
    private var holdsNotification: Bool {
        notice?.notificationID != nil && noticeCanPresent && !hiddenUntilHover
    }

    private var canOpenNotificationOnHover: Bool {
        !hoverState.suppressed && !pinned && !heldDrag && !keepsWorkingSurface
            && UserDefaults.standard.bool(forKey: DefaultsKey.notchOpenOnHover)
            && windowHost?.containsHover(NSEvent.mouseLocation) == true
    }

    /// An open preview stays under the pointer. Until it actually opens, the
    /// banner keeps a dismissal even if its pending hover is cancelled.
    @discardableResult
    private func holdNotification(_ id: UUID) -> Bool {
        if noticeExpanded { return true }
        guard canOpenNotificationOnHover, let banner = notice else { return false }

        // A centred card needs room for both shoulders and one point of
        // clearance beyond the pointer, including the capsule's rounded end.
        func previewWidth(at point: CGPoint, in layout: NotchGeometry) -> CGFloat {
            let offset = abs(point.x - layout.screen.midX)
            let edge = NotchLayout.shoulder + (layout.floats ? NotchLayout.maximumCapsuleRadius : 0)
            return ceil(2 * (offset + edge + 1))
        }

        // Leave dismissal armed while hover is pending. Only the original
        // banner may cancel it, using the pointer and display at reveal time.
        scheduleNoticeDismissal(after: banner.event.duration)
        let reveal = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hoverWork = nil
            guard self.running, !self.suspended, self.inside, self.holdsNotification else { return }
            guard self.notice?.notificationID == id, !self.noticeExpanded, self.canOpenNotificationOnHover else { return }

            self.noticeWork?.cancel()
            self.noticeWork = nil
            let width = previewWidth(at: NSEvent.mouseLocation, in: self.geometry)
            self.mutatePresentation(transitionContent: .reveal) {
                self.notice?.minimumPreviewWidth = width
                self.peeking = false
                self.noticeExpanded = true
            }
            self.provideHapticFeedback()
        }
        hoverWork = reveal
        let preference = UserDefaults.standard.double(forKey: DefaultsKey.notchHoverDelay)
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchSupport.sanitizedHoverDelay(preference), execute: reveal)
        return true
    }

    /// Leaving closes an opened preview; a banner that was only held gets its
    /// full time again, so a quick pass over it never cuts it short.
    private func releaseNotification(restarting pendingID: UUID? = nil) {
        guard let notice, let id = notice.notificationID, pendingID == nil || pendingID == id else { return }
        if noticeExpanded { dismissNotice() }
        else if noticeWork == nil || pendingID != nil { scheduleNoticeDismissal(after: notice.event.duration) }
    }

    private func syncNoticeWithPreferences() {
        guard let notice else { return }
        if !NotchSupport.routes(notice.event) || (notice.notificationID != nil && hiddenUntilHover) {
            dismissNotice()
        }
    }

    private func scheduleNoticeDismissal(after duration: TimeInterval) {
        noticeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismissNotice() }
        noticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    var filteredSections: [NotchModule] {
        NotchSupport.filteredModules(modules, query: sectionQuery) { module in
            let language = L10n.shared.language
            let music = module == .music ? FeatureStrings.notch(language).music : ""
            return [module.title(language), module.rawValue, music].joined(separator: " ")
        }
    }

    func searchSections(_ query: String) {
        guard sectionQuery != query else { return }
        mutatePresentation {
            sectionQuery = query
            highlightedSection = filteredSections.first
        }
    }

    func toggleSections() {
        guard captureControls == nil, !heldDrag else { return }
        if showingSections {
            open(appPanel: showingAppPanel, metric: selectedMetric)
        } else {
            sectionQuery = ""
            // The gallery opens from its top, stepping only as far as the
            // current section's row.
            sectionRow = 0
            highlightedSection = selected
            open(appPanel: showingAppPanel, metric: selectedMetric, sections: true)
        }
    }

    private var sectionRowLimits: (rows: Int, visible: Int) {
        let count = filteredSections.count
        return (NotchSectionPaging.rows(count: count, columns: geometry.sectionColumns), geometry.sectionRows(count: count))
    }

    /// Keyboard moves and search results keep the highlighted tile's row in
    /// view, moving the gallery no further than that row needs.
    private func revealHighlightedSection() {
        guard let target = highlightedSection, let index = filteredSections.firstIndex(of: target) else { return }
        let limits = sectionRowLimits
        let row = NotchSectionPaging.revealing(row: index / max(1, geometry.sectionColumns), first: sectionRow,
                                               rows: limits.rows, visible: limits.visible)
        if row != sectionRow { sectionRow = row }
    }

    /// Rest the gallery on `row`, within the rows it has.
    func showSectionRow(_ row: Int) {
        let limits = sectionRowLimits
        let next = NotchSectionPaging.clamped(row, rows: limits.rows, visible: limits.visible)
        guard next != sectionRow else { return }
        sectionRow = next
        provideHapticFeedback()
    }

    func scrollSections(by rows: Int) { showSectionRow(sectionRow + rows) }

    private func handleSectionKey(_ event: NSEvent) -> Bool {
        guard showingSections, (panel?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.keyCode
        guard flags.isEmpty || (key == 48 && flags == .shift) else { return false }

        // Tab always wraps. A search turns the vertical arrows into the same
        // navigation, leaving horizontal movement to the text field.
        if key == 48 || (!sectionQuery.isEmpty && (key == 125 || key == 126)) {
            let matches = filteredSections
            if key == 48 || !matches.isEmpty {
                highlightedSection = NotchSupport.adjacentModule(to: highlightedSection, modules: matches,
                                                                 backwards: flags == .shift || key == 126)
            }
            return true
        }
        if key == 36 || key == 76 {
            if let target = highlightedSection, filteredSections.contains(target) { select(target) }
            return true
        }
        guard sectionQuery.isEmpty else { return false }
        let direction: QuickToolsSupport.GridDirection
        switch key {
        case 123: direction = .left
        case 124: direction = .right
        case 125: direction = .down
        case 126: direction = .up
        default: return false
        }
        let grid = filteredSections
        guard !grid.isEmpty else { return true }
        let origin = highlightedSection.flatMap { grid.firstIndex(of: $0) } ?? 0
        let destination = QuickToolsSupport.gridIndex(after: origin, count: grid.count,
                                                     columns: geometry.sectionColumns, direction: direction)
        highlightedSection = grid[destination]
        return true
    }

    /// The floating pad's tab shortcuts work on its page too. With one pad
    /// left, Command-W closes the island the way it hides the pad.
    private func handleScratchpadKey(_ event: NSEvent) -> Bool {
        guard selected == .scratchpad, !showingAppPanel, !showingSections, selectedMetric == nil else { return false }
        let flags = event.modifierFlags
        guard flags.intersection([.command, .control, .option]) == .command else { return false }

        let key = event.charactersIgnoringModifiers
        let shifted = flags.contains(.shift)
        let pad = ScratchpadService.shared
        let action = ScratchpadFocusedShortcut.action(charactersIgnoringModifiers: key, commandOnly: true,
                                                       shift: shifted, canCreatePad: pad.canCreatePad,
                                                       canClosePad: pad.canClosePad)
        switch action {
        case .createPad:
            pad.createPad(defaultName: FeatureStrings.scratchpad(L10n.shared.language).pageTitle)
        case .closeSelectedPad: scratchpadCloseSerial += 1
        case .hidePad: collapse()
        case .find: requestScratchpadFind(.showFindInterface)
        case .findNext: requestScratchpadFind(.nextMatch)
        case .findPrevious: requestScratchpadFind(.previousMatch)
        case nil:
            // Command-T remains reserved at the tab limit.
            return !shifted && key?.lowercased() == "t"
        }
        return true
    }

    /// The editor lives in the view, so the request goes out as a serial and
    /// the view reads which of the finder's actions it was for.
    private func requestScratchpadFind(_ action: NSTextFinder.Action) {
        scratchpadFindAction = action
        scratchpadFindSerial += 1
    }

    private func handleClipboardPasteKey(_ event: NSEvent) -> Bool {
        guard selected == .clipboard, !showingAppPanel, !showingSections, selectedMetric == nil else { return false }
        let commandOnly = event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
        guard let index = NotchClipboardPastePress.index(keyCode: event.keyCode, commandOnly: commandOnly)
        else { return false }
        clipboardPastePress = NotchClipboardPastePress(serial: (clipboardPastePress?.serial ?? 0) &+ 1, index: index)
        return true
    }

    func activateQuickAction(_ action: NotchQuickAction) {
        guard NotchSupport.isEnabled(), action.isAvailable() else { return }
        switch action {
        case .explore: toggleSections()
        case .settings: openSettings()
        case .pin: pinned.toggle()
        case .module(let module): select(module)
        case .control(let item):
            switch item {
            case .keepAwake: KeepAwakeManager.shared.toggle()
            case .microphone: MicMuteService.shared.toggle()
            case .screenshot: perform { ScreenshotService.shared.capture() }
            case .recording: perform { ScreenRecorderService.shared.toggle() }
            case .speedTest: showMetric(.network)
            case .panel: openAppPanel()
            case .mixer: select(.mixer)
            case .music: select(.music)
            case .timer: select(.timer)
            case .calendar: select(.calendar)
            case .commandBar: perform { CommandBarService.shared.show() }
            case .scratchpad: openScratchpad()
            case .volume, .brightness, .keyboardLight: select(.controls)
            }
        }
    }

    func select(_ module: NotchModule) {
        guard modules.contains(module) else { return }
        open(module)
    }

    /// The pad lives in the island when its page is on; otherwise the
    /// shortcut opens the floating pad as it always did.
    func openScratchpad() {
        if !showScratchpad() { perform { ScratchpadService.shared.show() } }
    }

    @discardableResult
    func showScratchpad(toggle: Bool = false) -> Bool {
        guard NotchSupport.routesScratchpad(), acceptsUserInteraction else { return false }
        // Without a regular window to take the keyboard back, resignPanelKey()
        // leaves AppKit keeping the island as its key window while the panel's
        // own flag is clear. AppKit's record still means the island has the keyboard.
        if toggle, expanded, selected == .scratchpad, !showingAppPanel, !showingSections, !showingCommandBar,
           selectedMetric == nil, let panel, panel.isKeyWindow || NSApp.keyWindow === panel { collapse() }
        else { open(.scratchpad) }
        return true
    }

    func openAppPanel(toggle: Bool = false) {
        if toggle, expanded, showingAppPanel, !showingSections, !showingCommandBar { collapse(); return }
        MenuPanelFocus.shared.showNormalPanel()
        open(.controls, appPanel: true)
        // The toggling route is the menu bar's. Opened from there, the panel
        // has nothing behind it and closes on Escape, like the menu panel.
        if toggle { detailHasPage = false }
    }

    func openQuickPanel(toggle: Bool = false) -> Bool {
        guard NotchSupport.routesQuickPanel(), acceptsUserInteraction else { return false }
        if toggle, expanded, selected == .tools, !showingSections, !showingCommandBar { collapse() }
        else { open(.tools) }
        return true
    }

    func openShelf(toggle: Bool = false) -> Bool {
        guard NotchSupport.routesShelf(), acceptsUserInteraction else { return false }
        if toggle, expanded, selected == .files, !showingSections, !showingCommandBar { collapse() }
        else { open(.files) }
        return true
    }

    func showMetric(_ metric: MetricDetailKind, fromMenuBar reading: MenuBarMetric? = nil) {
        guard metricIsAvailable(metric) else { return }
        if let reading, expanded, selectedMetric == metric, menuBarReading == reading,
           !showingSections, !showingCommandBar { collapse(); return }
        open(.system, metric: metric, menuBarReading: reading)
        // A metric opened from its menu bar item closes on Escape, like the popover.
        if reading != nil { detailHasPage = false }
    }

    /// Fan Control is a single card, so its detail fits the card instead of
    /// opening a tall, mostly empty page. A taller card still scrolls in it.
    func updateFanDetailHeight(_ height: CGFloat) {
        guard expanded, selectedMetric == .fan, !showingAppPanel, !showingSections,
              height.isFinite, height > 0 else { return }
        let measured = ceil(height)
        guard fanDetailHeight != measured else { return }
        fanDetailHeight = measured
        refreshPresentation()
    }

    func goBack() {
        let changesPresentation = selectedMetric != nil || showingAppPanel
        mutatePresentation(transitionContent: changesPresentation ? .replace : .none) { selectedMetric = nil; showingAppPanel = false }
        syncVisibleConsumers()
        if changesPresentation { provideHapticFeedback() }
    }

    /// Escape steps back one level: a detail returns to its page as the Back
    /// button does, a page closes the layer it shows, and the island closes
    /// once nothing lies behind.
    private func stepBack() {
        guard captureControls == nil, !heldDrag else { return }
        let inDetail = showingAppPanel || selectedMetric != nil
        if inDetail && detailHasPage {
            goBack()
        } else if !inDetail, let closeLayer = pageLayers[selected] {
            closeLayer()
        } else {
            collapse()
        }
    }

    /// A page reports the layer it shows over its content with how to close
    /// it, and nil once the layer or the page is gone.
    func setPageLayer(_ module: NotchModule, close: (() -> Void)?) {
        pageLayers[module] = close
    }

    func provideHapticFeedback() {
        guard acceptsUserInteraction, panel?.isVisible == true, NotchSupport.usesHapticFeedback() else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    func fileDragChanged(_ active: Bool, internalDrag: Bool = false) {
        guard running, !suspended, internalDrag || NotchSupport.routesShelf() else { return }
        let wasHeld = heldDrag
        heldDrag = internalDrag && active
        if !heldDrag {
            shelfDragExitWork?.cancel()
            shelfDragExitWork = nil
        }

        guard active else {
            if dragPlaceholder { mutatePresentation { dragPlaceholder = false } }
            inside = windowHost?.containsHover(NSEvent.mouseLocation) == true
            // An exit reported during our own drag was deferred until the drop.
            if !pinned && !inside { hover(false, afterIslandDrag: internalDrag && wasHeld) }
            return
        }

        if !internalDrag, NotchSupport.revealsShelfDrag(), !expanded, peeking || !dragPlaceholder {
            mutatePresentation {
                dragPlaceholder = true
                peeking = false
            }
        }
        if dragPlaceholder, NotchMascotSupport.isEnabled() {
            NotificationCenter.default.post(name: .notchMascotDragMoved, object: nil)
        }
    }

    /// A tile dragged out of the island's shelf is usually headed for
    /// something the open island covers, such as a browser's tabs. Once it
    /// stays out for the close delay, the island closes for the rest of the
    /// drag, unless it is pinned; coming back in first keeps it open.
    func shelfDragMoved(to point: CGPoint) {
        // Use the drag event for arming the timer. Re-entry disarms it even
        // when no subsequent move arrives before the original deadline.
        var needsExitDelay: Bool {
            guard heldDrag, expanded, !pinned, windowHost?.containsHover(point) != true,
                  !pointerOverChildWindow(point) else { return false }
            return !keepsWorkingSurface
        }

        guard needsExitDelay else {
            shelfDragExitWork?.cancel()
            shelfDragExitWork = nil
            return
        }
        guard shelfDragExitWork == nil else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.shelfDragExitWork = nil
            // AppKit can finish the drag or move the pointer without another drag event.
            guard self.heldDrag, self.expanded, !self.pinned, !self.keepsWorkingSurface,
                  self.windowHost?.containsHover(NSEvent.mouseLocation) != true,
                  !self.pointerOverChildWindow(NSEvent.mouseLocation) else { return }
            self.heldDrag = false
            self.collapse()
        }
        shelfDragExitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchSupport.closeDelay(), execute: work)
    }

    func presentCaptureControls(_ options: ScreenCaptureSelectionOptions, cancel: @escaping () -> Void) {
        guard acceptsSystemFeedback else { cancel(); return }
        let closeCapture = detachCaptureIfClosingOnCollapse()
        pinned = false
        captureControlsCancel = cancel
        captureControls = options
        // The controls wait compact around the camera, clear of what is being
        // captured, and open while the pointer rests on them.
        captureControlsCollapsed = true
        captureSelectionInProgress = false
        options.onSelectionProgressChange = { [weak self, weak options] active in
            guard let self, let options, self.captureControls === options else { return }
            self.setCaptureSelectionInProgress(active)
        }
        captureControlsSubscription = options.$selectedTool.dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.objectWillChange.send()
                self?.refreshPresentation()
                self?.updateCaptureControlsClickThrough()
                self?.scheduleCaptureControlsCollapse()
            }
        // A Command Bar open in the island closes with it, or it would keep
        // the island's keys while the controls are up.
        let closesCommandBar = showingCommandBar
        showingCommandBar = false
        expanded = false
        showingSections = false
        peeking = false
        notice = nil
        noticeExpanded = false
        hoverWork?.cancel()
        if closesCommandBar { commandBarDidClose() }
        removeEventMonitors()
        panel?.acceptsKeyFocus = true
        panel?.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        refreshPresentation()
        // A pointer already resting there has not hovered them; it leaves and
        // comes back before they open.
        hoverState.close(pointerInside: windowHost?.containsHover(NSEvent.mouseLocation) == true)
        panel?.orderFrontRegardless()
        panel?.makeKey()
        installCaptureControlsClickThrough()
        syncVisibleConsumers()
        closeCapture?()
    }

    func collapseCaptureControls() {
        guard captureControls != nil else { return }
        captureControlsWork?.cancel(); captureControlsWork = nil
        hoverWork?.cancel(); hoverWork = nil
        hoverState.close(pointerInside: windowHost?.containsHover(NSEvent.mouseLocation) == true)
        captureControls?.hasFocusedControl = false
        captureControlsCollapsed = true
        refreshPresentation(animated: !captureSelectionInProgress)
        updateCaptureControlsClickThrough()
    }

    func expandCaptureControls() {
        guard captureControls != nil, !captureSelectionInProgress else { return }
        hoverWork?.cancel(); hoverWork = nil
        hoverState.open()
        captureControlsCollapsed = false
        refreshPresentation()
        panel?.makeKey()
        updateCaptureControlsClickThrough()
    }

    private func setCaptureSelectionInProgress(_ active: Bool) {
        guard captureControls != nil else { return }
        captureSelectionInProgress = active
        if active { collapseCaptureControls() }
        else {
            refreshPresentation()
            updateCaptureControlsClickThrough()
        }
    }

    /// Open controls close soon after the pointer leaves them. Opened with the
    /// pointer elsewhere, from the keyboard, they wait long enough for a
    /// control to take focus, which then keeps them open.
    func scheduleCaptureControlsCollapse(after delay: TimeInterval = 3) {
        captureControlsWork?.cancel()
        captureControlsWork = nil
        guard let options = captureControls else { return }

        // Check the same control state at both ends of the delay. At expiry
        // the host has a fresher pointer position than the last entry event.
        let idle = { [weak self, weak options] in
            guard let self, let options else { return false }
            return !self.captureControlsCollapsed && !self.captureSelectionInProgress && !options.hasFocusedControl
        }
        guard idle(), !inside else { return }
        let work = DispatchWorkItem { [weak self, weak options] in
            guard let self, let options, self.captureControls === options else { return }
            self.captureControlsWork = nil
            guard idle(), !self.trackingMenu, self.panel?.attachedSheet == nil,
                  self.windowHost?.containsHover(NSEvent.mouseLocation) != true else { return }
            self.collapseCaptureControls()
        }
        captureControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func updateCaptureControlsHover(wasInside: Bool) {
        guard !captureSelectionInProgress, let options = captureControls else { return }
        switch (captureControlsCollapsed, inside) {
        case (false, true):
            captureControlsWork?.cancel()
            captureControlsWork = nil
        case (false, false) where wasInside:
            scheduleCaptureControlsCollapse(after: NotchQuickAccessLayout.hoverExitDelay)
        case (false, false):
            if captureControlsWork == nil { scheduleCaptureControlsCollapse() }
        case (true, _) where wasInside == inside && hoverWork?.isCancelled == false:
            // Repeated samples must not restart the dwell timer.
            return
        case (true, _):
            hoverWork?.cancel()
            hoverWork = nil
            guard inside, !hoverState.suppressed else { return }

            let expand = DispatchWorkItem { [weak self, weak options] in
                guard let self, let options, self.captureControls === options else { return }
                self.hoverWork = nil
                guard self.captureControlsCollapsed, !self.captureSelectionInProgress, !self.hoverState.suppressed,
                      self.windowHost?.containsHover(NSEvent.mouseLocation) == true else { return }
                self.expandCaptureControls()
            }
            hoverWork = expand
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: expand)
        }
    }

    /// The capture-controls window covers the top center of the screen, over
    /// the selection surface. Only its visible controls should catch the
    /// mouse; everywhere else the click falls through to the selection beneath,
    /// so a region under the notch can still be dragged or a window clicked.
    private func updateCaptureControlsClickThrough() {
        guard let panel, captureControls != nil else { return }
        let point = NSEvent.mouseLocation
        // A collapsing animation still reserves the old window frame. Only
        // the compact target should own clicks while that space is released.
        let overControls = !captureSelectionInProgress && windowHost?.contains(point) == true
            && (!captureControlsCollapsed || windowHost?.containsHover(point) == true)
        windowHost?.setMouseEventsIgnored(!overControls)
        // While the panel catches the mouse it is the window under the pointer
        // across its whole frame, transparent parts included, so it must be the
        // one reporting the move that leaves the controls; otherwise the next
        // click there would be swallowed. Away from the controls the selection
        // surface reports every move itself, and the panel stays quiet.
        if panel.acceptsMouseMovedEvents != overControls { panel.acceptsMouseMovedEvents = overControls }
        hover(overControls)
    }

    private func installCaptureControlsClickThrough() {
        guard captureControlsMonitors.isEmpty else { return }
        // The selection surface below is this app's own window and already
        // tracks the pointer, so a local monitor sees every move that could
        // reach a control. A global monitor would add a second, system-wide
        // stream of every move at the mouse's full rate, and asking the key
        // panel for moved events on top of that starved the selector: with
        // both installed it received fewer events and trailed the pointer.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged,
                                            .rightMouseDragged, .otherMouseDragged]
        if let token = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.updateCaptureControlsClickThrough(); return event
        }) { captureControlsMonitors.append(token) }
        updateCaptureControlsClickThrough()
    }

    private func removeCaptureControlsClickThrough() {
        captureControlsMonitors.forEach(NSEvent.removeMonitor)
        captureControlsMonitors.removeAll()
        windowHost?.setMouseEventsIgnored(false)
        panel?.acceptsMouseMovedEvents = false
    }

    private func missionControlDidRestore() {
        if captureControls != nil { updateCaptureControlsClickThrough() }
        else { hover(windowHost?.containsHover(NSEvent.mouseLocation) == true) }
        // A pointer that crossed displays during Mission Control is followed now.
        schedulePointerFollow()
    }

    func endCaptureControls() {
        guard captureControls != nil else { return }
        captureControlsWork?.cancel(); captureControlsWork = nil
        hoverWork?.cancel(); hoverWork = nil
        captureControls?.onSelectionProgressChange = nil
        geometry.compactSideRoom = nil
        captureControls = nil
        captureControlsCollapsed = false
        captureSelectionInProgress = false
        captureControlsSubscription = nil
        captureControlsCancel = nil
        removeCaptureControlsClickThrough()
        panel?.level = NotchPanel.normalLevel
        panel?.acceptsKeyFocus = false
        resignPanelKey()
        refreshPresentation()
        syncVisibleConsumers()
    }

    func cancelCaptureControls() { captureControlsCancel?() }

    func openSettings() {
        openSettings(showing: nil)
    }

    func openSettings(showing module: NotchModule?) {
        collapse()
        let destination = module.map { FeatureSettingsDestination(notch: .module($0)) }
        SettingsRouter.shared.request(destination ?? FeatureSettingsDestination(.notch))
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    func perform(_ action: @escaping () -> Void) {
        collapse()
        if let windowHost { windowHost.whenSettled(action) }
        else { DispatchQueue.main.async(execute: action) }
    }

    func canAcceptFileDrop(_ pasteboard: NSPasteboard) -> Bool {
        // Leave file drags to the open media card as they cross the island's
        // edge. The Files page keeps its own Shelf / Optimize destination.
        acceptsUserInteraction && captureControls == nil && modules.contains(.files)
            && !(directMediaDropWorkspace != nil && pasteboard.types?.contains(.fileURL) == true)
            && AppFeature.shelf.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.shelfEnabled)
    }

    func beginFileDrop(_ pasteboard: NSPasteboard) {
        guard canAcceptFileDrop(pasteboard) else { return }
        choosingFileDropDestination = NotchFileToolsService.shared.mediaDropContent(for: pasteboard) != nil
        targetsMediaDrop = false
        open(.files, takeFocus: false)
    }

    @discardableResult
    func updateFileDrop(at point: CGPoint) -> Bool {
        let targeted = choosingFileDropDestination
            && NotchFileToolsSupport.mediaDropArea(in: expandedGeometry, size: surfaceSize).contains(point)
        if targetsMediaDrop != targeted { targetsMediaDrop = targeted }
        return !targeted || NotchFileToolsService.shared.canAcceptMediaDrop
    }

    func endFileDrop() {
        let changed = choosingFileDropDestination
        if changed { choosingFileDropDestination = false }
        if targetsMediaDrop { targetsMediaDrop = false }
        if changed, acceptsUserInteraction { refreshPresentation() }
    }

    func keepFileInteractionOpen(_ active: Bool) {
        fileInteractionActive = active
        hover(false)
    }

    func accept(_ pasteboard: NSPasteboard) -> Bool {
        defer { endFileDrop() }
        guard canAcceptFileDrop(pasteboard) else { return false }
        let optimize = choosingFileDropDestination && targetsMediaDrop
        let accepted = optimize
            ? NotchFileToolsService.shared.openMediaDrop(pasteboard)
            : ShelfService.shared.acceptDrop(pasteboard: pasteboard)
        if accepted {
            heldDrag = false
            dragPlaceholder = false
            if !optimize { NotchFileToolsService.shared.hideMedia() }
            open(.files)
            // A little hop for the file it watched come in, once the island rests again.
            reactMascot(.celebrate, patience: 30)
        }
        return accepted
    }

    @discardableResult
    func show(_ incoming: NotchNotice) -> Bool {
        guard showsSystemFeedback, NotchSupport.routes(incoming.event) else { return false }
        let previous = notice
        guard NotchSupport.shouldReplace(previous?.event, with: incoming.event, held: noticeExpanded) else { return false }

        func cancelPendingHover() {
            hoverWork?.cancel()
            hoverWork = nil
        }
        // An old tracking exit may still be in transit when the banner changes.
        if inside && holdsNotification && !noticeExpanded { cancelPendingHover() }
        noticeWork?.cancel()
        noticeWork = nil

        var next = incoming
        let visible = noticeCanPresent
        let preview = noticeExpanded && incoming.notificationID != nil
            && windowHost?.containsHover(NSEvent.mouseLocation) == true
        if let previous {
            if preview {
                next.minimumPreviewWidth = previous.minimumPreviewWidth
            } else if visible && !noticeExpanded && previous.notification != nil && next.notification != nil {
                next.minimumWings = previous.wings(in: geometry)
            }
        }

        // Repeated readings resize in place. A covered notice has no visible transition.
        let repeats = visible && !noticeExpanded && previous?.event == next.event
        let transition: NotchContentTransition
        switch (visible, previous, repeats) {
        case (false, _, _), (_, _, true): transition = .none
        case (_, nil, _): transition = .reveal
        default: transition = .replace
        }
        let bridge = mascotNoticeBridgeStart(for: next)
        noticeFitsInPlace = repeats
        mutatePresentation(transitionContent: transition) {
            notice = next
            noticeExpanded = preview
        }
        if let bridge { bridgeMascotIntoNotice(next, from: bridge) }

        // Hit-test again against the new bounds. Only a successful hold owns dismissal.
        if let id = next.notificationID, holdsNotification, windowHost?.containsHover(NSEvent.mouseLocation) == true {
            cancelPendingHover()
            inside = true
            if holdNotification(id) { return true }
        }
        scheduleNoticeDismissal(after: next.event.duration)
        return true
    }

    /// The strip keeps its outgoing button until another notice or page takes its place.
    var stripNotice: NotchNotice? {
        notice ?? (expanded || peeking ? nil : departingNotice)
    }

    func activateNotice(_ selectedNotice: NotchNotice, fromEdgePress: Bool = false) {
        guard acceptsSystemFeedback, noticeCanPresent, NotchSupport.routes(selectedNotice.event) else { return }
        let target = selectedNotice.clickTarget
        if let visible = stripNotice {
            guard visible.clickTarget == target else { return }
        } else if !fromEdgePress {
            return
        }

        if let id = selectedNotice.notificationID {
            let notifications = NotchNotificationService.shared
            guard notifications.openingID == nil else { return }
            // Keep the pointer left over the banner from opening the island.
            settleNotificationHover()
            notifications.open(id) { [weak self] result in
                guard let self, self.acceptsSystemFeedback, self.noticeCanPresent,
                      NotchSupport.routes(selectedNotice.event) else { return }
                if let visible = self.stripNotice, visible.notificationID != id { return }
                if self.notice?.notificationID == id { self.dismissNotice() }
                if result == .unavailable || result == .uncertain { self.open(.notifications) }
            }
            return
        }

        let destination: NotchModule
        switch selectedNotice.event {
        case .download: destination = .downloads
        case .timer: destination = .timer
        case .accessory: destination = .system
        case .systemNotification: destination = .notifications
        case .clipboard: destination = .clipboard
        case .agents: destination = .agents
        case .track: destination = .music
        case .microphone: destination = .mixer
        case .watch: destination = .watch
        case .volume, .brightness, .battery, .capture, .keyboardLight, .inputSource: destination = .controls
        }
        open(destination)
        // Opening may already have replaced the banner.
        if expanded, (notice ?? departingNotice)?.clickTarget == target { dismissNotice() }
    }

    /// Skipping through songs, or a title that lands before its artist, shows
    /// one notice for where playback settles. Until then the compact strip
    /// keeps the song it showed.
    private func scheduleTrackNotice() {
        trackWork?.cancel()
        holdEndingTrack()
        if heldMusic == nil { awaitsTrackNotice = true }

        // Read the final title and artist together, only once the debounce expires.
        func currentTrackNotice() -> NotchNotice? {
            guard let playback = NotchMusicService.shared.playback, playback.isPlaying,
                  let title = playback.track.title, !title.isEmpty else { return nil }
            return NotchNotice(event: .track, title: title, detail: playback.track.artist ?? "",
                               symbol: "music.note")
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.trackWork = nil
            if !self.expanded, !self.peeking, !self.dragPlaceholder, self.captureControls == nil,
               let notice = currentTrackNotice() {
                self.show(notice)
            }
            self.releaseTrackHold()
        }
        trackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// The reading that ends the song names nothing, another player's song or
    /// the next one paused. Held, the strip leaves as the song it showed, and
    /// its hiding ends the hold.
    private func holdEndingTrack() {
        if heldMusic == nil, let presentedMusic { heldMusic = presentedMusic }
    }

    /// The closed island turns to the live song. A song that waited for its
    /// notice appears now, unless a notice covers it, and the menu room is
    /// read again for the strip it brings.
    private func releaseTrackHold() {
        if heldMusic != nil {
            heldMusic = nil
            // A strip naming the song it held names the live one.
            fitNamedMusicStrip()
        }
        guard awaitsTrackNotice else { return }
        awaitsTrackNotice = false
        syncMenuSpaceMonitoring()
        if notice == nil { refreshPresentation() }
    }

    func showBrightness(_ level: Double) -> Bool {
        let text = FeatureStrings.notch(L10n.shared.language)
        return show(NotchNotice(event: .brightness, title: text.brightness,
                                detail: "\(BrightnessSupport.wholePercent(level))%",
                                symbol: "sun.max.fill", level: level))
    }

    @discardableResult
    func showKeyboardLight(_ level: Double) -> Bool {
        guard level.isFinite, (0...1).contains(level) else { return false }
        if ownsLevelAdjustment(.keyboardLight) { return true }
        return show(NotchNotice(event: .keyboardLight,
                                title: FeatureStrings.brightness(L10n.shared.language).keyboardLight,
                                detail: "\(BrightnessSupport.wholePercent(level))%",
                                symbol: "keyboard", level: level))
    }

    /// The microphone switch reports here the way the volume does: its mark
    /// on one side of the camera, what happened on the other. False leaves
    /// the confirmation to its own panel.
    @discardableResult
    func showMicrophone(muted: Bool) -> Bool {
        // Only the closed island draws this notice. While it is open or busy
        // the floating confirmation keeps the job.
        guard noticeCanPresent else { return false }
        let text = L10n.shared.s
        return show(NotchNotice(event: .microphone, title: "",
                                detail: muted ? text.micMutedHUD : text.micUnmutedHUD,
                                symbol: muted ? "mic.slash.fill" : "mic.fill", mascot: muted ? .hush : .perk))
    }

    /// A partial result is confirmed by the floating panel alone, so the
    /// notice left by the press before it must not contradict the warning.
    func retractMicrophoneNotice() {
        guard notice?.event == .microphone else { return }
        dismissNotice()
    }

    /// The close button of a held preview also takes the message out of the
    /// inbox, like the close button of the inbox row.
    func dismissNotification(_ selectedNotice: NotchNotice) {
        guard notice == selectedNotice, let id = selectedNotice.notificationID else { return }
        settleNotificationHover()
        NotchNotificationService.shared.dismiss(id)
        dismissNotice()
    }

    private func settleNotificationHover() {
        hoverWork?.cancel(); hoverWork = nil
        hoverState.close(pointerInside: windowHost?.containsHover(NSEvent.mouseLocation) == true)
    }

    private func dismissNotice() {
        noticeWork?.cancel(); noticeWork = nil
        endDeparture()
        let transition: NotchContentTransition = notice == nil || !noticeCanPresent ? .none
            : noticeExpanded ? .dismiss : .depart
        let departing = transition == .depart ? notice : nil
        let mascotBack = mascotNoticeBridgeBackStart(from: departing)
        mutatePresentation(transitionContent: transition) {
            departingNotice = departing
            notice = nil
            noticeExpanded = false
        }
        if let mascotBack { bridgeMascotHome(from: mascotBack) }
        guard departingNotice != nil else { return }
        // Without motion the host hides the content at once; so does the view.
        guard windowHost?.departsContent == true else { endDeparture(restoringClicks: true); return }
        let work = DispatchWorkItem { [weak self] in self?.endDeparture(restoringClicks: true) }
        departureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchMotion.departureHidden, execute: work)
    }

    private func endDeparture(restoringClicks: Bool = false) {
        departureWork?.cancel(); departureWork = nil
        guard departingNotice != nil else { return }
        departingNotice = nil
        windowHost?.finishDeparture()
        if restoringClicks { refreshPresentation() }
    }

    private var noticeCanPresent: Bool {
        !expanded && !dragPlaceholder && captureControls == nil
    }

    func presentCapture(id: UUID, content: AnyView, actions: AnyView? = nil, height: CGFloat,
                        takeFocus: Bool, closeOnCollapse: Bool, fallback: @escaping () -> Void,
                        close: @escaping () -> Void, dismiss: @escaping () -> Void,
                        hover: @escaping (Bool) -> Void) -> Bool {
        guard acceptsSystemFeedback, NotchSupport.routes(.capture) else { return false }
        let keepOpen = expanded && pinned
        captureID = id
        captureContentHeight = height
        captureContent = content
        captureActions = actions
        captureFallback = fallback
        captureClose = close
        captureDismiss = dismiss
        captureHover = hover
        captureClosesOnCollapse = closeOnCollapse
        open(.captures, pinned: keepOpen,
             takeFocus: takeFocus, feedback: false)
        captureHover?(inside)
        return true
    }

    func updateCaptureHeight(id: UUID, height: CGFloat) {
        guard captureID == id, captureContent != nil, height.isFinite, height > 0,
              captureContentHeight != height else { return }
        captureContentHeight = height
        refreshPresentation()
    }

    func isCaptureVisible(id: UUID) -> Bool {
        acceptsSystemFeedback && expanded && selected == .captures
            && !showingAppPanel && !showingSections && !showingCommandBar && selectedMetric == nil
            && captureControls == nil && captureID == id && captureContent != nil
    }

    func removeCapture(id: UUID) {
        guard captureID == id else { return }
        clearCapture()
        if expanded, selected == .captures, !showingSections, !showingCommandBar {
            if pinned { refreshPresentation() }
            else { collapse() }
        }
    }

    private func clearCapture() {
        captureID = nil
        captureContent = nil
        captureActions = nil
        captureContentHeight = nil
        captureFallback = nil
        captureClose = nil
        captureDismiss = nil
        captureHover = nil
        captureClosesOnCollapse = false
    }

    /// Persistent captures must detach before their close callback runs so a
    /// replaced island surface cannot be collapsed again by that callback.
    /// Timed captures remain attached to their existing dismissal timer.
    private func detachCaptureIfClosingOnCollapse() -> (() -> Void)? {
        guard captureClosesOnCollapse else { return nil }
        let close = captureClose
        clearCapture()
        return close
    }

    private func mutatePresentation(transitionContent: NotchContentTransition = .none, _ change: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
        refreshPresentation(transitionContent: transitionContent)
    }

    private func finishMusicDeparture() {
        musicDepartureWork?.cancel(); musicDepartureWork = nil
        guard departingMusic != nil else { return }
        departingMusic = nil
        if windowHost?.departsContent == true { windowHost?.finishDeparture() }
    }

    private func compactMusicTransition(_ requested: NotchContentTransition, animated: Bool) -> NotchContentTransition {
        let visible = compactMusicIsVisible
        let activity = visible ? nil : compactActivity
        let bareStrip = !visible && activity == nil && !expanded && !peeking
            && notice == nil && !dragPlaceholder && captureControls == nil
        var allowsDeparture: Bool {
            requested == .none && animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        if departingMusic != nil {
            guard !bareStrip || !allowsDeparture else { return .none }
            musicDepartureWork?.cancel()
            musicDepartureWork = nil
            departingMusic = nil
            // Replace the forward-filled mask even for an implicit refresh.
            if requested != .none { return requested }
            return animated ? .reveal : .replace
        }

        guard allowsDeparture, panel?.isVisible == true, let presentedMusic, !visible else { return requested }
        if bareStrip {
            departingMusic = heldMusic ?? presentedMusic
            return .depart
        }
        guard !expanded, !peeking, activity != nil, notice == nil else { return requested }
        return .replace
    }

    private func rememberPresentedMusic(playback: NotchPlayback?, artwork: NSImage?, tint: NotchArtworkTint?) {
        guard compactMusicIsVisible, panel?.isVisible == true, let playback else {
            presentedMusic = nil
            // Whatever hid the strip ends the hold; it comes back with the live song.
            if heldMusic != nil { heldMusic = nil }
            return
        }
        // A strip naming its song leaves with its name, and a held song with
        // what it showed through a reading without one.
        var shown = musicStripSnapshot(for: NotchCompactMusicSnapshot(playback: playback, artwork: artwork,
                                                                      tint: tint, geometry: compactActivityGeometry))
        shown.namedWing = namedMusicWings?.leading
        shown.namesSong = musicStripNamesSong
        presentedMusic = shown
    }

    func refreshPresentation(animated: Bool = true, transitionContent: NotchContentTransition = .none) {
        // Consume one-shot width requests before any callbacks can re-enter.
        let fitsInPlace = (noticeFitsInPlace && notice != nil && !noticeExpanded)
            || (musicStripFitsInPlace && compactMusicIsVisible)
        noticeFitsInPlace = false
        musicStripFitsInPlace = false

        func releaseOffscreenControls() -> Bool {
            // SwiftUI may remove a control without reporting a pointer exit.
            guard !compactMusicIsVisible else { return false }
            musicNamingWork?.cancel()
            musicNamingWork = nil
            if musicStripPointer != nil { musicStripPointer = nil }
            if inside, windowHost?.containsHover(NSEvent.mouseLocation) == true { return false }
            return endMusicStripHover(leaving: true)
        }
        let released = releaseOffscreenControls()
        if calendarJoinHovered && compactActivity != .calendar { calendarJoinHovered = false }
        defer {
            schedulePointerFollow()
            syncMirrors()
            flushMascotReaction()
            mascotRestedInView = mascotRestsInView && !expanded && !hiddenUntilHover
            // A remeasurement can itself request another presentation.
            if released { syncMenuSpaceMonitoring() }
        }
        syncMascotKeepAwake()
        syncMascotAgents()
        activitySelection.reconcile(available: compactActivities)
        if fullscreenCompact {
            finishMusicDeparture()
            presentedMusic = nil
        }
        syncHiddenHoverMonitoring()
        syncHostedStatusMonitoring()
        // A selector needs a clear screen immediately. Every other withdrawal
        // can honour the requested content transition, even at rest.
        let hidden = hiddenUntilHover
        let selecting = !hidden && captureControls != nil && captureSelectionInProgress
        let open = expanded || peeking || notice != nil || dragPlaceholder || captureControls != nil
        let noRest = !open && (hiddenAtRestInFullscreen || (!geometry.isNotched && geometry.compactSideRoom == nil))
        if hidden || selecting || noRest {
            finishMusicDeparture()
            presentedMusic = nil
            if heldMusic != nil { heldMusic = nil }
            if selecting && !hiddenUntilHover { windowHost?.hide(animated: false) }
            else { windowHost?.hide(animated: animated, transitionContent: transitionContent) }
            removeScreenEdgeClickMonitors()
            return
        }

        // Only a bare camera may rise above hosted menu items. Revalidate
        // the panel, display and cutout after a closing animation.
        func prepareLevel() -> (() -> Void)? {
            guard captureControls == nil else { return nil }
            let resting = restingMenuSpaceFrame
            if hiddenInFullscreen && !geometry.isNotched && !NotchSupport.coversMenus() {
                panel?.setPresentationLevel(NotchPanel.fullscreenLevel)
                return nil
            }
            guard #available(macOS 27, *), let camera = geometry.physicalCamera, resting == camera,
                  hoverOpeningEnabled, displayHasMenuBar, let displayID, let host = windowHost else {
                panel?.setPresentationLevel(resting == nil ? NotchPanel.normalLevel : NotchPanel.restingLevel)
                return nil
            }
            if !host.panel.isVisible || !host.restsAtCamera(camera) {
                host.panel.setPresentationLevel(NotchPanel.restingLevel)
            }
            return { [weak self, weak host] in
                guard let self, let host, self.windowHost === host, self.running, !self.suspended,
                      self.displayID == displayID, self.hoverOpeningEnabled, !self.hiddenUntilHover,
                      self.displayHasMenuBar, self.restingMenuSpaceFrame == camera,
                      self.geometry.physicalCamera == camera, host.restsAtCamera(camera) else { return }
                host.panel.setPresentationLevel(NotchPanel.normalLevel)
            }
        }

        let access = NotchQuickAccessConfiguration.current()
        let size = surfaceSize
        let contentTransition = compactMusicTransition(transitionContent, animated: animated)
        let checkCameraHover = prepareLevel()
        // Preferences can change computed dimensions without publishing a
        // service property. Update SwiftUI's layout along with the native host.
        if let windowHost, windowHost.targetSize != size { objectWillChange.send() }
        windowHost?.setOutline(enabled: !fullscreenCompact && UserDefaults.standard.bool(forKey: DefaultsKey.notchOutlineEnabled),
                               color: compactActivityIsVisible && compactActivity == .timer ? .systemOrange : .white)
        windowHost?.setRestingGlass(NotchRestingGlass.drawn(enabled: NotchRestingGlass.isEnabled(),
                                                            commandBarOpen: expanded && showingCommandBar))
        // Something else took the place the stand-in was headed for, as music
        // arriving while the island closes: it goes now rather than stand
        // over what came instead.
        if mascotBridging, !mascotBridgeTargetShows { endMascotBridgeNow(fading: true) }
        // An activity takes the companion's place at rest: it fades out ahead
        // of the strip coming in, unless it stays to react over the strip.
        if mascotRestedInView, compactActivity != nil, !mascotLingers,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NotificationCenter.default.post(name: .notchMascotRestYields, object: nil)
        }
        var presented = expanded ? expandedGeometry : geometry
        presented.surfaceShift = surfaceShift
        let controls = expanded && captureControls == nil && !showingCommandBar && !access.buttons.isEmpty
        let reveal = !hiddenInFullscreen && captureControls == nil && (revealingFromAppFullscreen ||
            UserDefaults.standard.bool(forKey: DefaultsKey.notchHideUntilHover)
            && UserDefaults.standard.bool(forKey: DefaultsKey.notchOpenOnHover))
        windowHost?.present(size: size, geometry: presented, animated: animated, transitionContent: contentTransition,
                            quickAccess: controls ? access : nil, revealFromHidden: reveal,
                            usesGlass: !fullscreenCompact && usesGlassSurface, steady: fitsInPlace)
        if let host = windowHost, let checkCameraHover {
            if host.isAnimating { host.whenSettled(checkCameraHover) }
            else { checkCameraHover() }
        }
        syncRestingMousePolicy()
        // The selector lives in a separate full-screen panel. A floating
        // capsule may sit below the display edge, so publish the island's
        // actual bottom inset as the controls collapse or reopen.
        captureControls?.onCaptureControlsSurfaceChange?(
            geometry.screen, geometry.floatingDrop + size.height)
        // Closing can shrink the island away from a pointer that has not moved,
        // with no boundary crossing to report it. Only a pointer still over the
        // island may keep its next approach from opening it.
        if windowHost?.containsHover(NSEvent.mouseLocation) != true { hoverState.update(pointerInside: false) }
        func activationArea() -> CGRect {
            if captureControls != nil { return captureControlsCollapsed ? CGRect(origin: .zero, size: size) : .zero }
            guard stripNotice == nil && !dragPlaceholder else { return .zero }
            if showsCompactActivityPicker {
                let layout = compactActivityGeometry
                let strip = layout.compactActivitySize
                let area = layout.activationArea(in: strip, hasHeader: false, compactActivity: true)
                return area.offsetBy(dx: (size.width - strip.width) / 2, dy: 0)
            }
            let layout: NotchGeometry
            if expanded { layout = expandedGeometry }
            else if compactActivityIsVisible { layout = compactActivityGeometry }
            else { layout = geometry }
            // Centre the header target on the camera even on a lopsided strip.
            let area = layout.activationArea(in: size, hasHeader: expanded || peeking,
                                             compactActivity: compactActivityIsVisible, expandedHeader: expanded)
            return area.offsetBy(dx: -surfaceShift, dy: 0)
        }

        let activationRect = activationArea()
        let text = FeatureStrings.notch(L10n.shared.language)
        windowHost?.setActivationArea(activationRect, title: expanded ? text.collapse : text.open,
            willPress: { [weak self] in
                guard let self else { return }
                self.hoverWork?.cancel()
                if self.geometry.floats && (self.musicStripShowsControl || self.calendarStripJoinsOnActivate) { return }
                self.hoverState.close(pointerInside: true)
            }, activate: { [weak self] in
                guard let self else { return }
                // Resolve at click time because the activity may have changed.
                if self.captureControls != nil { self.expandCaptureControls(); return }
                if self.geometry.floats {
                    if self.musicStripShowsControl { self.toggleMusicStripSong(); return }
                    if self.calendarStripJoinsOnActivate { self.joinCountdownMeeting(); return }
                }
                if !self.expanded && self.compactActivity == .calendar { self.openCountdownEvent() }
                else { self.toggle() }
            })
        // A move between displays brings the window back on the next turn, once
        // what it shows has been drawn for the display it landed on. Ordering
        // it in here would flash the shape it had on the display it left.
        if panel?.isVisible != true, mirrorHeldForArrival == nil { panel?.orderFrontRegardless() }
        let music = NotchMusicService.shared
        rememberPresentedMusic(playback: music.playback, artwork: music.artwork, tint: music.artworkTint)
        if contentTransition == .depart {
            if windowHost?.departsContent == true {
                let work = DispatchWorkItem { [weak self] in self?.finishMusicDeparture() }
                musicDepartureWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + NotchMotion.departureHidden, execute: work)
            } else { finishMusicDeparture() }
        }
        syncScreenEdgeClicks()
    }

    private func syncHiddenHoverMonitoring() {
        if fullscreenCompact && !hoverOpeningEnabled {
            hoverWork?.cancel()
            hoverWork = nil
            removeHoverExitMonitors()
        }
        guard running, !suspended, watchesHiddenHover, windowHost != nil else {
            removeHiddenHoverMonitors()
            return
        }
        guard hiddenHoverMonitors.isEmpty else { return }

        // An ordered-out window has no tracking area. Both event streams
        // drive the same entry check and leave local events untouched.
        let moved: (NSEvent) -> Void = { [weak self] _ in self?.hover(true) }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: moved)
        let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            moved(event)
            return event
        }
        hiddenHoverMonitors = [global, local].compactMap { $0 }
    }

    private func removeHiddenHoverMonitors() {
        hiddenHoverMonitors.forEach(NSEvent.removeMonitor)
        hiddenHoverMonitors.removeAll()
    }

    /// Movement is watched only while the island can follow the pointer to
    /// another display, and each event only checks whether it left the
    /// island's display; nothing polls at rest.
    private func syncPointerFollowing() {
        guard running, !suspended, followsPointer, windowHost != nil, NSScreen.screens.count > 1 else {
            removePointerMonitors()
            return
        }
        guard pointerMonitors.isEmpty else { return }
        // A drag moves the pointer without mouse-moved events.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let token = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            self?.schedulePointerFollow()
        }) { pointerMonitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.schedulePointerFollow()
            return event
        }) { pointerMonitors.append(token) }
    }

    private func removePointerMonitors() {
        pointerMonitors.forEach(NSEvent.removeMonitor)
        pointerMonitors.removeAll()
        pointerFollowWork?.cancel(); pointerFollowWork = nil
    }

    /// Only a closed island moves. A file dragged toward it brings the drop
    /// area along, so the file can land on either display; an open page, a
    /// notice or a drag out of the island stays where it is.
    private var canFollowPointer: Bool {
        // A song held for its New track notice keeps its old display's geometry.
        !expanded && !peeking && notice == nil && captureControls == nil && !heldDrag
            && !choosingFileDropDestination && !keepsWorkingSurface && heldMusic == nil
    }

    private func schedulePointerFollow() {
        guard followsPointer, windowHost != nil else { return }
        guard !NSMouseInRect(NSEvent.mouseLocation, geometry.screen, false) else {
            pointerFollowWork?.cancel(); pointerFollowWork = nil
            return
        }
        guard pointerFollowWork == nil, canFollowPointer else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pointerFollowWork = nil
            // A closing island finishes on the display it closed on.
            self.windowHost?.whenSettled { [weak self] in self?.followPointer() }
        }
        pointerFollowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pointerFollowDelay, execute: work)
    }

    private func followPointer() {
        // Mission Control spans the displays; the island moves once it is back.
        guard running, !suspended, followsPointer, canFollowPointer,
              windowHost?.isConcealedForMissionControl == false,
              let screen = NSScreen.withMouse, screen.notchDisplayID != displayID else { return }
        move(to: screen)
    }

    private func move(to screen: NSScreen) {
        guard let host = windowHost else { return }
        let destination = screen.notchDisplayID
        screenEdgePress = nil
        let reveal = host.canRelocateOnScreen()
        relocationTicket += 1
        let ticket = relocationTicket
        let origin = displayID
        displayID = destination
        mirrorHeldForArrival = reveal ? destination : nil

        // Installing a copy or updating the screen can synchronously start
        // another move. Only the current host and ticket may continue.
        func current() -> Bool { relocationTicket == ticket && windowHost === host }
        if reveal {
            syncMirrors()
            guard current() else { return }
            if let origin { holdMusicWave(on: origin) }
            _ = host.orderOutForRelocation()
        } else { releaseMusicWave() }
        guard current() else { return }
        updateScreen()
        guard current() else { return }
        if reveal { mirrorHeldForArrival = displayID }
        invalidateMenuSpace()
        syncVisibleConsumers()
        refreshPresentation(animated: false)
        guard reveal && current() else { return }

        // On the next turn the new content has been drawn out of sight.
        // Revalidate the selected display in case it disappeared mid-move.
        let arrival = displayID
        let work = DispatchWorkItem { [weak self, weak host] in
            guard let self, let host else { return }
            func ownsMove() -> Bool { self.relocationTicket == ticket && self.windowHost === host }
            guard ownsMove() else { return }
            guard self.running && !self.suspended else {
                self.cancelRelocation()
                host.hide(animated: false)
                host.cancelRelocation()
                self.syncMirrors()
                return
            }
            let connected = NSScreen.screens.contains { $0.notchDisplayID == self.displayID }
            if !connected {
                self.updateScreen()
                guard ownsMove() else { return }
                self.invalidateMenuSpace()
                self.syncVisibleConsumers()
            }
            if !connected || self.displayID != arrival {
                self.mirrorHeldForArrival = self.displayID
                self.refreshPresentation(animated: false)
                guard ownsMove() else { return }
            }

            // Hand the equalizer pose to the live panel before releasing
            // the copy underneath it. Each step may supersede this ticket.
            self.matchMusicWave()
            guard ownsMove() else { return }
            host.orderFrontForRelocation()
            guard ownsMove() else { return }
            self.mirrorHeldForArrival = nil
            self.keepMusicWave()
            self.syncMirrors()
            guard ownsMove() else { return }
            self.releaseMusicWave()
            self.syncScreenEdgeClicks()
        }
        DispatchQueue.main.async(execute: work)
    }

    private func cancelRelocation() {
        relocationTicket += 1
        mirrorHeldForArrival = nil
        releaseMusicWave()
    }

    /// The copy on `id` draws the wave before it is uncovered. A newer move
    /// takes the hold over; this one lets it go.
    private func holdMusicWave(on id: CGDirectDisplayID) {
        guard let mirror = mirrors[id], mirror.model.shown else { return }
        mirror.host.holdWave()
    }

    /// The window that is about to cover this display repeats the bars the
    /// copy there is already showing.
    private func matchMusicWave() {
        guard let id = displayID, let mirror = mirrors[id], mirror.model.shown else { return }
        windowHost?.matchWave(from: mirror.host.panel.contentView)
    }

    /// The copy about to leave this display keeps its bars through the hide.
    private func keepMusicWave() {
        guard let id = displayID, let mirror = mirrors[id] else { return }
        mirror.host.keepWave()
    }

    private func releaseMusicWave() {
        for mirror in mirrors.values { mirror.host.releaseWave() }
    }

    /// A new song's title shows in the capsule for a few seconds, then the
    /// capsule keeps only the cover and the bars.
    private func nameCapsuleSong() {
        // The song held for the next one's notice is the one that ended; the
        // next song is named once the notice lets it go.
        guard heldMusic == nil else { return }
        musicTitleWork?.cancel()
        capsuleMusicTitleShown = true
        refreshCapsuleMusic()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.musicTitleWork = nil
            self.capsuleMusicTitleShown = false
            self.refreshCapsuleMusic()
        }
        musicTitleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.musicTitleDuration, execute: work)
    }

    /// A capsule is as wide as what it shows of the song, here or on another display.
    private func refreshCapsuleMusic() {
        guard compactActivity == .music,
              geometry.floats || mirrors.values.contains(where: { $0.model.geometry.floats }) else { return }
        refreshPresentation()
    }

    // MARK: The closed music strip under the pointer

    /// Whether the closed music strip answers the pointer on `part` itself.
    /// Hovering must not open the island over it, which would show the song
    /// and its buttons anyway. The activity picker, which takes the place of
    /// that opening while several activities run, keeps the bars' button, but
    /// the strip at its top has no room to name the song.
    func musicStripAnswers(_ part: NotchMusicStripPart) -> Bool {
        guard compactMusicIsVisible, !hiddenUntilHover else { return false }
        if showsCompactActivityPicker { return part == .bars }
        guard UserDefaults.standard.bool(forKey: DefaultsKey.notchOpenOnHover) else { return true }
        // A preview opens over a strip without wings, as a capsule's is where
        // the menus leave it little room.
        return !UserDefaults.standard.bool(forKey: DefaultsKey.notchHoverExpands)
            && compactActivityGeometry.compactActivityWingWidth > 0
    }

    /// The strip shows the song's name for the pointer resting on its cover.
    var musicStripNamesSong: Bool {
        musicStripNamed && musicStripAnswers(.cover)
    }

    /// Beside a camera, the sides of a strip naming its song: the words and
    /// the cover on the camera's left, the bars alone on its right. Nil while
    /// it shows only the cover and the bars, or already shows the song.
    var namedMusicWings: NotchNoticeWings? {
        guard musicStripNamesSong, !geometry.floats else { return nil }
        // The song the strip shows, which may still be the one a skip left.
        let live = NotchMusicService.shared.playback
        let track = (heldMusic ?? musicStripStandIn(for: live))?.playback.track ?? live?.track
        return NotchMusicStripLayout.namedWings(title: track?.title, artist: track?.artist, geometry: compactActivityGeometry,
                                                room: geometry.compactSideRoom ?? 0)
    }

    /// Whether a reading is the song paused from the strip's button, or one
    /// from its player without a name, which some players send for a moment.
    private func musicStripHolds(context: NotchPlaybackContext?, player: Int32?) -> Bool {
        guard let held = musicStripHeldSong else { return false }
        return context.map { $0 == held } ?? (player == held.pid)
    }

    /// The held song, which the strip shows whole in place of a reading from
    /// its player without a name, so neither its words, cover nor width change.
    func musicStripStandIn(for playback: NotchPlayback?) -> NotchCompactMusicSnapshot? {
        guard let playback, playback.commandContext == nil,
              musicStripHolds(context: nil, player: playback.track.appPID) else { return nil }
        return musicStripHeldMusic
    }

    /// What the strip shows for `reading`. The held song's own readings keep
    /// what stands in for it current.
    private func musicStripSnapshot(for reading: NotchCompactMusicSnapshot) -> NotchCompactMusicSnapshot {
        guard let held = musicStripHeldSong else { return reading }
        if reading.playback.commandContext == held { musicStripHeldMusic = reading }
        return musicStripStandIn(for: reading.playback) ?? reading
    }

    /// A strip beside a camera naming its song fits the name it shows now in place.
    private func fitNamedMusicStrip() {
        guard musicStripNamesSong, !geometry.floats else { return }
        musicStripFitsInPlace = true
        refreshPresentation()
    }

    /// The bars show the play or pause button: the pointer rests on them, the
    /// strip shows the song playing now, and its player takes the command.
    var musicStripShowsControl: Bool {
        musicStripPointer == .bars && musicStripAnswers(.bars) && heldMusic == nil && musicStripCanToggle
    }

    /// A command still on its way keeps the button, and a click then waits for it.
    private var musicStripCanToggle: Bool {
        let music = NotchMusicService.shared
        return music.canPerform(.toggle) || music.commandPending
    }

    /// The strip reports the pointer resting on its cover or its bars, or
    /// leaving them. A rest on the cover names the song after a moment.
    func hoverMusicStrip(_ part: NotchMusicStripPart, entered: Bool) {
        guard !entered || musicStripAnswers(part) else { return }
        // An exit can arrive after the other part has already taken the pointer.
        let wasOverPart = musicStripPointer == part
        if wasOverPart != entered { musicStripPointer = entered ? part : nil }

        switch (part, entered) {
        case (.bars, _):
            return
        case (.cover, false):
            musicNamingWork?.cancel()
            musicNamingWork = nil
            return
        case (.cover, true):
            guard musicNamingWork == nil, !musicStripNamed else { return }
        }

        let reveal = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.musicNamingWork = nil
            guard self.inside, self.musicStripPointer == .cover, self.musicStripAnswers(.cover) else { return }

            self.musicStripNamed = true
            self.musicStripFitsInPlace = true
            if self.geometry.floats {
                self.refreshCapsuleMusic()
            } else {
                self.refreshPresentation()
            }
            self.syncHoverExitMonitoring(entered: true, point: NSEvent.mouseLocation)
        }
        musicNamingWork = reveal
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchMusicStripLayout.namingDelay, execute: reveal)
    }

    /// Leaving the island, or the strip giving way while the pointer is off
    /// the island, takes back what the strip showed for the pointer and lets a
    /// song paused from its button go, as any paused song goes. So does tearing
    /// the island down. A name left from an earlier visit goes as the pointer
    /// returns. True when the strip changes, for the caller's refresh to fit it.
    private func endMusicStripHover(leaving: Bool) -> Bool {
        var changed = false
        if leaving {
            musicNamingWork?.cancel(); musicNamingWork = nil
            if musicStripPointer != nil { musicStripPointer = nil }
            if musicStripHeldSong != nil { musicStripHeldSong = nil; musicStripHeldMusic = nil; changed = true }
        }
        if musicStripNamed { musicStripNamed = false; changed = true }
        return changed
    }

    /// A click on the strip's bars while they show the button plays or pauses
    /// the song in place. Anywhere else it opens the island on the song.
    func activateMusicStrip() {
        guard musicStripShowsControl else { openActivity(.music); return }
        toggleMusicStripSong()
    }

    /// Plays or pauses the strip's song where it stands. False when its
    /// player cannot take the command.
    @discardableResult
    func toggleMusicStripSong() -> Bool {
        let music = NotchMusicService.shared
        guard heldMusic == nil, musicStripCanToggle, let playback = music.playback else { return false }
        let playing = musicStripRequest ?? playback.isPlaying
        // A command still on its way keeps the button, and a click meanwhile only waits for it.
        guard music.send(.toggle, context: playback.commandContext) else { return music.commandPending }
        // Paused under the pointer, the song stays for the button to play it
        // again, and it keeps staying while the player takes the word back.
        if playing && inside {
            musicStripHeldSong = playback.commandContext
            musicStripHeldMusic = presentedMusic
            syncHoverExitMonitoring(entered: true, point: NSEvent.mouseLocation)
        }
        // Only a player the island writes to directly answers fast enough to
        // show its word early. A slower path waits for the player.
        guard playback.canSendCommandsDirectly else { return true }
        musicStripRequest = !playing
        musicRequestWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endMusicStripRequest() }
        musicRequestWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        return true
    }

    private func endMusicStripRequest() {
        musicRequestWork?.cancel(); musicRequestWork = nil
        if musicStripRequest != nil { musicStripRequest = nil }
    }

    /// Another song or player takes over: what a click asked of the last one,
    /// and its hold on the island, end with it. A player can drop the song's
    /// name for a moment, which reads as no recording, and give the same song
    /// back as a new one, which keeps the hold.
    private func endMusicStripSong(_ playback: NotchPlayback?) {
        endMusicStripRequest()
        guard let held = musicStripHeldSong, playback?.commandContext != held else { return }
        if let playback, playback.track.appPID == held.pid {
            guard let context = playback.commandContext else { return }
            let shown = musicStripHeldMusic?.playback.track
            if playback.track.title == shown?.title, playback.track.artist == shown?.artist {
                musicStripHeldSong = context
                return
            }
        }
        musicStripHeldSong = nil
        musicStripHeldMusic = nil
        syncMenuSpaceMonitoring()
        refreshPresentation()
    }

    // MARK: Every display

    /// The closed island as another display draws it, in a window of its own.
    private struct NotchMirror {
        let host: NotchWindowHost
        let model: NotchMirrorModel

        init(host: NotchWindowHost, model: NotchMirrorModel) {
            self.host = host
            self.model = model
            // A copy only changes its own glass. Opening or moving the island
            // belongs to its activation button.
            host.setHoverHandler { [weak host, weak model] entered in
                host?.setPointerOver(entered && model?.shown == true)
            }
        }

        func markHidden() {
            model.shown = false
            host.setPointerOver(false)
        }

        func close() {
            markHidden()
            host.close()
        }
    }

    /// With the island on every display, it follows the pointer as it does
    /// when it only follows it, and each other display shows a copy of what
    /// it shows closed. The copies are drawn for their own displays, a
    /// capsule or a notch, and they do not open on hover or receive notices.
    private func syncMirrors() {
        guard showsOnAllDisplays, running, !suspended, windowHost != nil else { closeMirrors(); return }
        let screens = NSScreen.screens
        let connected = Set(screens.map(\.notchDisplayID))
        for (id, mirror) in mirrors where !connected.contains(id) {
            mirror.close()
            mirrors.removeValue(forKey: id)
            mirrorsHiddenByApp.remove(id)
        }
        let activity = compactActivity
        let hidesAtRest = NotchSupport.hidesUntilHover() && (activity == nil || !NotchSupport.hiddenShowsActivity())
        let outline = UserDefaults.standard.bool(forKey: DefaultsKey.notchOutlineEnabled)

        func layout(on screen: NSScreen) -> NotchGeometry? {
            let id = screen.notchDisplayID
            guard !hidesAtRest, !fullscreenDisplays.contains(id),
                  id != displayID || id == mirrorHeldForArrival else { return nil }
            var base = baseGeometry(for: screen)
            base.compactSideRoom = mirrorSideRoom(on: screen, geometry: base)
            if activity == nil {
                let frame = base.frame(for: mirrorSurface(on: base, activity: nil).size)
                if hostedStatusItemOverlaps(frame, geometry: base, displayID: id) { base.compactSideRoom = nil }
            }
            return base.isNotched || base.compactSideRoom != nil ? base : nil
        }

        func withdraw(_ id: CGDirectDisplayID) {
            let covered = id != displayID && fullscreenDisplays.contains(id) && !fullscreenSpaceDisplays.contains(id)
            if !covered { mirrorsHiddenByApp.remove(id) }
            guard let mirror = mirrors[id] else { return }
            if covered { mirrorsHiddenByApp.insert(id) }
            guard mirror.model.shown else { return }
            mirror.markHidden()
            mirror.host.hide(animated: covered)
        }

        for screen in screens {
            let id = screen.notchDisplayID
            guard let base = layout(on: screen) else { withdraw(id); continue }
            // The destination keeps its last frame until the live panel arrives.
            if id == mirrorHeldForArrival { continue }
            let (strip, size) = mirrorSurface(on: base, activity: activity)
            let copy = mirrors[id] ?? makeMirror(geometry: base, size: size)
            mirrors[id] = copy
            let host = copy.host
            let model = copy.model
            host.panel.setPresentationLevel(activity == nil ? NotchPanel.restingLevel : NotchPanel.normalLevel)
            let timer = activity == .timer
            if model.outline != outline || model.timerOutline != timer {
                model.outline = outline
                model.timerOutline = timer
                host.setOutline(enabled: outline, color: timer ? .systemOrange : .white)
            }
            host.setRestingGlass(NotchRestingGlass.isEnabled())
            let sharing: NSWindow.SharingType = NotchSupport.showsInCaptures() ? .readOnly : .none
            if host.panel.sharingType != sharing { host.panel.sharingType = sharing }

            let wasVisible = model.shown
            let returning = !wasVisible && mirrorsHiddenByApp.remove(id) != nil
            let replace = wasVisible && model.activity != activity
            let changed = model.update(geometry: base, strip: strip, size: size, activity: activity)
            if changed || !wasVisible {
                model.shown = true
                host.present(size: size, geometry: base, animated: wasVisible || returning,
                             transitionContent: replace ? .replace : .none, revealFromHidden: returning)
                host.setActivationArea(CGRect(origin: .zero, size: size),
                                       title: FeatureStrings.notch(L10n.shared.language).open,
                                       willPress: {}, activate: { [weak self] in self?.bringIsland(to: id) })
                if !host.panel.isVisible {
                    if activity != nil, mirrorHeldForArrival != nil,
                       let live = windowHost?.panel, live.isVisible, live.windowNumber > 0 {
                        host.panel.order(.below, relativeTo: live.windowNumber)
                    } else { host.panel.orderFrontRegardless() }
                }
                if !wasVisible { host.setPointerOver(host.containsHover(NSEvent.mouseLocation)) }
            }
            // A status item may have moved even if the surface did not.
            if activity == nil {
                host.yieldToHostedStatusItems(overlaps: {
                    hostedStatusItemOverlaps($0, geometry: base, displayID: id)
                }, recheck: { [weak self] in self?.syncMirrors() })
            } else { host.setMouseEventsIgnored(false) }
        }
    }

    private func mirrorSurface(on base: NotchGeometry, activity: NotchCompactActivity?) -> (strip: NotchGeometry, size: CGSize) {
        guard let activity else {
            return (base, base.restingSize(showsContent: !base.floats && (idleContent != .none || mascotShows(on: base))))
        }
        let companion = compactCompanion
        if base.floats { return (base, capsuleStripSize(for: activity, companion: companion, geometry: base)) }
        let strip = compactGeometry(for: activity, companion: companion, base: base)
        return (strip, strip.compactActivitySize)
    }

    /// Another display's menus are never measured. A copy covers them when
    /// the island may, or where there are none, and otherwise gives way.
    private func mirrorSideRoom(on screen: NSScreen, geometry: NotchGeometry) -> CGFloat? {
        let hasMenuBar = NSScreen.screensHaveSeparateSpaces || NSScreen.withMenuBar == screen
        guard NotchSupport.coversMenus() || !hasMenuBar else { return nil }
        return NotchMenuBarLayout.sideRoom(screen: geometry.screen, cameraWidth: geometry.cameraWidth,
                                           barHeight: geometry.menuBarHeight, occupied: [])
    }

    private func makeMirror(geometry: NotchGeometry, size: CGSize) -> NotchMirror {
        let model = NotchMirrorModel(geometry: geometry, size: size)
        let host = NotchWindowHost(content: AnyView(NotchMirrorView(service: self, mirror: model)),
                                   geometry: geometry, size: size,
                                   background: { AnyView(NotchWindowBackground(presentation: $0)) })
        host.panel.title = FeatureStrings.notch(L10n.shared.language).title
        return NotchMirror(host: host, model: model)
    }

    private func closeMirrors() {
        guard !mirrors.isEmpty else { return }
        mirrors.values.forEach { $0.close() }
        mirrors.removeAll()
        mirrorsHiddenByApp.removeAll()
    }

    /// Whether another display shows a copy of the closed island now.
    private var showsCopies: Bool { mirrors.values.contains { $0.model.shown } }

    /// Only the copies ask which displays are in full screen, and only when
    /// the island hides there; the island asks for its own display.
    private func updateFullscreenDisplays() {
        guard showsOnAllDisplays, UserDefaults.standard.bool(forKey: DefaultsKey.notchHideInFullscreen)
        else { fullscreenDisplays = []; fullscreenSpaceDisplays = []; return }
        let covered = NotchAppFullscreen.coveredDisplays()
        guard let topology = SpaceWindowBridge.topology() else {
            fullscreenDisplays = covered
            fullscreenSpaceDisplays = []
            return
        }
        let separate = NSScreen.screensHaveSeparateSpaces
        let connected = Set(NSScreen.screens.map(\.notchDisplayID))
        fullscreenSpaceDisplays = connected.filter { topology.isFullscreen(on: $0, separateSpaces: separate) }
        fullscreenDisplays = connected.intersection(covered).union(fullscreenSpaceDisplays)
    }

    /// A click on a copy brings the island to its display, open, closing it
    /// on the display it was open on.
    private func bringIsland(to id: CGDirectDisplayID) {
        guard running, !suspended, showsOnAllDisplays, id != displayID else { return }

        // Resolve the screen only after the old host settles. Moving can
        // change the active strip, so choose its destination page last.
        let transfer: () -> Void = { [weak self] in
            guard let self, self.running, !self.suspended, self.canFollowPointer else { return }
            guard let destination = NSScreen.screens.first(where: { $0.notchDisplayID == id }) else { return }
            self.move(to: destination)
            switch self.compactActivity {
            case .calendar: self.openCountdownEvent()
            default: self.open()
            }
        }

        if expanded || peeking { collapse() }
        windowHost?.whenSettled(transfer)
    }

    private var screenEdgeClickArea: CGRect? {
        guard running, !suspended, !expanded, captureControls == nil, !noticeExpanded,
              !dragPlaceholder, !heldDrag else { return nil }
        guard let panel, panel.isVisible, !panel.ignoresMouseEvents else { return nil }

        func clickRect(in layout: NotchGeometry) -> CGRect? {
            // A banner can draw over a simulated cutout even when menus own that space.
            guard layout.isNotched || layout.compactSideRoom != nil else { return nil }
            var size = surfaceSize
            if layout.floats {
                size.width = min(size.width, NotchCapsuleLayout.availableWidth(layout))
            }
            let strip = compactActivityIsVisible || stripNotice != nil
            let hit = layout.activationArea(in: size, hasHeader: peeking, compactActivity: strip)
            guard !hit.isEmpty else { return nil }

            // Convert from a top-left origin to AppKit screen coordinates.
            let frame = layout.frame(for: size)
            let origin = CGPoint(x: frame.minX + hit.minX, y: frame.maxY - hit.maxY)
            return CGRect(origin: origin, size: hit.size)
        }

        return clickRect(in: compactActivityIsVisible ? compactActivityGeometry : geometry)
    }

    private func syncScreenEdgeClicks() {
        guard screenEdgeClickArea != nil else {
            removeScreenEdgeClickMonitors()
            return
        }
        // Validate the pending press even when the monitors are already live.
        if let pressed = screenEdgePress?.notice?.clickTarget, let current = stripNotice?.clickTarget,
           pressed != current {
            screenEdgePress = nil
        }
        guard screenEdgeClickMonitors.isEmpty else { return }
        // The menu bar owns the first row. Observe both streams without
        // consuming clicks or requesting an event tap.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        let handle: (NSEvent) -> Void = { [weak self] event in self?.handleScreenEdgeEvent(event) }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle)
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            handle(event)
            return event
        }
        screenEdgeClickMonitors = [global, local].compactMap { $0 }
    }

    private func handleScreenEdgeEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown || screenEdgePress != nil else { return }
        guard event.modifierFlags.intersection([.shift, .control, .option, .command, .function]).isEmpty,
              event.clickCount <= 1 else { screenEdgePress = nil; return }
        guard let location = event.cgEvent?.location, let primary = NSScreen.withMenuBar else {
            screenEdgePress = nil
            return
        }
        handleScreenEdgeClick(event.type, at: CGPoint(x: location.x, y: primary.frame.maxY - location.y),
                              isNotchWindow: event.window === panel)
    }

    private func handleScreenEdgeClick(_ type: NSEvent.EventType, at point: CGPoint, isNotchWindow: Bool) {
        guard let area = screenEdgeClickArea else { screenEdgePress = nil; return }
        switch type {
        case .leftMouseDown:
            screenEdgePress = nil
            guard !isNotchWindow && !keepsWorkingSurface else { return }
            let edge = CGRect(x: 0, y: 0, width: area.width, height: 1 + (geometry.floatingGap ?? 0))
            let offset = CGPoint(x: point.x - area.minX, y: area.maxY - point.y)
            guard edge.contains(offset), windowHost?.containsDestination(point) == true,
                  !restingMenuItemOwnsPoint(point) else { return }
            screenEdgePress = (area, point, stripNotice)
            hoverWork?.cancel()
            hoverWork = nil
            hoverState.close(pointerInside: true)

        case .leftMouseDragged:
            // A drag at the screen edge can report zero movement. Keep the
            // press while either the old or new shape still covers the point.
            if NotchSupport.screenEdgeArea(area, contains: point) { return }
            if let press = screenEdgePress, NotchSupport.screenEdgeArea(press.area, contains: point) { return }
            screenEdgePress = nil

        case .leftMouseUp:
            guard let press = screenEdgePress else { return }
            screenEdgePress = nil
            guard !keepsWorkingSurface, !restingMenuItemOwnsPoint(press.point),
                  !restingMenuItemOwnsPoint(point) else { return }
            if press.notice == nil && stripNotice?.notificationID != nil { return }

            let expired = geometry.floats && press.notice != nil && notice == nil && press.point == point
            if expired {
                // The original action can outlive a shrinking capsule, but
                // only within the width still available between menus.
                let strip = CGSize(width: NotchCapsuleLayout.availableWidth(geometry), height: geometry.stripHeight)
                guard geometry.contains(point, in: strip) else { return }
            } else {
                if !NotchSupport.screenEdgeArea(area, contains: point) {
                    guard stripNotice == nil, NotchSupport.screenEdgeArea(press.area, contains: point) else { return }
                }
                guard windowHost?.containsDestination(point) == true else { return }
            }
            if let original = press.notice { activateNotice(original, fromEdgePress: true); return }
            if compactActivity == .calendar { openCountdownEvent() } else { open() }
        default:
            return
        }
    }

    private func removeScreenEdgeClickMonitors() {
        screenEdgeClickMonitors.forEach(NSEvent.removeMonitor)
        screenEdgeClickMonitors.removeAll()
        screenEdgePress = nil
    }

    private func stopMenuSpaceTimer() {
        menuSpaceTimer?.invalidate()
        menuSpaceTimer = nil
        menuSpaceGeneration += 1
    }

    private func stopStatusItemOverlapMonitoring() {
        statusItemOverlapTimer?.invalidate()
        statusItemOverlapTimer = nil
        // Monitoring can stop while the island is aside for an item — entering
        // full screen, for example. The flag has to stop with it, or a hover
        // opening stays refused with no timer left to clear it.
        resetStatusItemOverlap()
        syncStatusItemPointerMonitoring()
    }

    private func stopMenuSpaceMonitoring() {
        stopMenuSpaceTimer()
        stopStatusItemOverlapMonitoring()
    }

    /// Displays that share Spaces show the menu bar on the main one only.
    private var displayHasMenuBar: Bool {
        NSScreen.screensHaveSeparateSpaces || NSScreen.withMenuBar?.frame == geometry.screen
    }

    private func syncMenuSpaceMonitoring() {
        syncHostedStatusMonitoring()
        guard running, !suspended, !hiddenInFullscreen else { stopMenuSpaceMonitoring(); return }
        let hasBar = displayHasMenuBar
        let monitorOverlap = hasBar && restingMenuSpaceFrame != nil && !hiddenUntilHover
        if !monitorOverlap {
            clearStatusItemOverlap()
            stopStatusItemOverlapMonitoring()
        } else if inside || cgStatusItemOverlap {
            startStatusItemOverlapMonitoring()
        }
        // A display without a menu owner needs no AX query. A hosted
        // status item can still claim its own clicks through the panel.
        if NotchSupport.coversMenus() || !hasBar {
            stopMenuSpaceTimer()
            let room = NotchMenuBarLayout.sideRoom(screen: geometry.screen, cameraWidth: geometry.cameraWidth,
                                                   barHeight: geometry.menuBarHeight, occupied: [])
            applyMenuSpace(room)
            return
        }
        let wanted = running && !suspended && (!hiddenUntilHover || NotchSupport.hiddenShowsActivity())
        guard wanted, !expanded, captureControls == nil,
              idleContent != .none || compactActivity != nil || !geometry.isNotched || mascotWantsRoom else {
            stopMenuSpaceTimer()
            return
        }
        guard AXIsProcessTrusted() else {
            stopMenuSpaceTimer()
            applyMenuSpace(nil)
            return
        }
        guard menuSpaceTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.readMenuSpace() }
        timer.tolerance = 0.2
        menuSpaceTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        readMenuSpace()
    }

    private func invalidateMenuSpace() {
        menuSpaceGeneration += 1
        // Keep a settled layout during a brief remeasurement; a slow read withdraws the old clearance.
        readMenuSpace()
    }

    private func screenParametersDidChange() {
        screenEdgePress = nil
        guard running, !suspended else { return }
        screenRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.screenRefreshWork = nil
            guard self.running, !self.suspended else { return }
            self.invalidateMenuSpace()
            self.syncWithPreferences()
        }
        screenRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func readMenuSpace() {
        guard menuSpaceTimer != nil, !menuSpaceReading else { return }

        // An accessory can take focus without taking over the menus. Only
        // fall back to our own process while Orbit itself is active.
        func menuOwner() -> pid_t? {
            if let owner = NSWorkspace.shared.menuBarOwningApplication { return owner.processIdentifier }
            return NSApp.isActive ? getpid() : nil
        }
        guard let owner = menuOwner() else {
            applyMenuSpace(nil)
            return
        }

        let generation = menuSpaceGeneration
        let display = geometry
        let top = NSScreen.screens.first?.frame.maxY ?? display.screen.maxY
        let excludedWindow = panel?.windowNumber ?? -1
        menuSpaceReading = true

        // Withdraw stale clearance on timeout, but keep the read in flight.
        // A late, still-current measurement can restore it.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.menuSpaceReading, self.menuSpaceTimer != nil,
                  generation == self.menuSpaceGeneration else { return }
            self.applyMenuSpace(nil)
        }
        let finish: (CGFloat?) -> Void = { [weak self] room in
            timeout.cancel()
            guard let self else { return }
            self.menuSpaceReading = false
            guard self.menuSpaceTimer != nil else { return }
            if generation == self.menuSpaceGeneration && owner == menuOwner() {
                self.applyMenuSpace(room)
            } else {
                self.readMenuSpace()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: timeout)
        menuSpaceQueue.async {
            let room = NotchMenuBarSpace.measure(pid: owner, geometry: display, primaryTop: top, ownWindow: excludedWindow)
            DispatchQueue.main.async { finish(room) }
        }
    }

    private func applyMenuSpace(_ room: CGFloat?) {
        menuSpaceRoom = room
        applyEffectiveMenuSpace(statusItemOverlap ? nil : room)
    }

    private func applyEffectiveMenuSpace(_ room: CGFloat?) {
        guard geometry.compactSideRoom != room else { return }
        let previousSize = surfaceSize
        let grows = (room ?? 0) > (geometry.compactSideRoom ?? 0)
        geometry.compactSideRoom = room
        // Losing a safe center must also hide an unchanged bare cutout.
        if previousSize != surfaceSize || panel?.isVisible != true || room == nil {
            refreshPresentation(animated: grows)
        } else { syncScreenEdgeClicks() }
    }

    // MARK: - Status Item Overlap

    /// The island's clickable footprint while it rests, or nil when it is
    /// open, peeking, or showing something that must not be yanked away.
    private var restingMenuSpaceFrame: CGRect? {
        guard !expanded, !peeking, !showsCompactActivityPicker, notice == nil,
              captureControls == nil, !dragPlaceholder, !fullscreenCompact,
              compactActivity == nil else { return nil }
        // Measure the surface the island is presenting, not the window that
        // carries it: during a transition the window still spans the size it
        // is leaving, and latching that frame would keep the footprint marked
        // as covered long after the item has gone.
        let size = surfaceSize
        guard size.width > 0, size.height > 0 else { return nil }
        return geometry.frame(for: size)
    }

    /// Modern macOS hosts status items behind one menu-bar window. Sampling
    /// just that AX host also gives every passive copy its display's slots.
    private func syncHostedStatusMonitoring() {
        let hasSamples = !hostedStatusFrames.isEmpty
        guard needsHostedStatusItems else {
            stopHostedStatusMonitoring()
            guard hasSamples else { return }
            updateStatusItemOverlap()
            syncRestingMousePolicy()
            syncMirrors()
            return
        }

        // Reproject cached slots after a move or size change, even if the
        // existing timer will continue sampling the same menu bar.
        if hasSamples { updateStatusItemOverlap() }
        guard hostedStatusTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.readHostedStatusItems()
        }
        timer.tolerance = 0.25
        hostedStatusTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        readHostedStatusItems()
    }

    private var needsHostedStatusItems: Bool {
        guard #available(macOS 27, *), running, !suspended, AXIsProcessTrusted(), compactActivity == nil else {
            return false
        }
        if restingMenuSpaceFrame != nil, !hiddenInFullscreen, !hiddenUntilHover, displayHasMenuBar { return true }
        // A passive copy may still need its slots when the live island is hidden.
        return showsOnAllDisplays && !NotchSupport.hidesUntilHover()
    }

    private func stopHostedStatusMonitoring() {
        if let timer = hostedStatusTimer {
            timer.invalidate()
            hostedStatusTimer = nil
            hostedStatusGeneration += 1
        }
        lastHostedStatusRead = -.infinity
        hostedStatusFrames.removeAll()
    }

    private var hostedMenuBars: [CGDirectDisplayID: CGRect] {
        var bars: [CGDirectDisplayID: CGRect] = [:]
        for screen in NSScreen.screens where screen.notchDisplayID == displayID || showsOnAllDisplays {
            guard NSScreen.screensHaveSeparateSpaces || NSScreen.withMenuBar == screen else { continue }
            let frame = screen.frame
            let height = menuBarMeasurements.height(displayID: screen.notchDisplayID, frame: frame,
                visibleTop: screen.visibleFrame.maxY, scale: screen.backingScaleFactor, statusBarThickness: NSStatusBar.system.thickness)
            bars[screen.notchDisplayID] = CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
        }
        return bars
    }

    private func readHostedStatusItems() {
        guard !readingHostedStatusItems, hostedStatusTimer != nil else { return }
        guard AXIsProcessTrusted() else {
            syncHostedStatusMonitoring()
            return
        }

        let bars = hostedMenuBars
        guard !bars.isEmpty, let primaryTop = NSScreen.screens.first?.frame.maxY else {
            applyHostedStatusItems([:])
            return
        }

        // Only the interval between the fast and idle deadlines depends on the pointer.
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastHostedStatusRead
        guard elapsed >= 0.25 else { return }
        if elapsed < 5 {
            let pointer = NSEvent.mouseLocation
            guard bars.values.contains(where: { $0.insetBy(dx: 0, dy: -8).contains(pointer) }) else { return }
        }

        lastHostedStatusRead = now
        readingHostedStatusItems = true
        menuSpaceQueue.async { [weak self, generation = hostedStatusGeneration] in
            let items = NotchMenuBarSpace.hostedStatusItems(bars: bars, primaryTop: primaryTop)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingHostedStatusItems = false
                // A stopped monitor or a changed display layout invalidates the entire sample.
                if self.hostedStatusTimer != nil, self.hostedStatusGeneration == generation,
                   self.hostedMenuBars == bars {
                    self.applyHostedStatusItems(items)
                }
            }
        }
    }

    private func applyHostedStatusItems(_ frames: [CGDirectDisplayID: [CGRect]]) {
        guard hostedStatusFrames != frames else { return }
        hostedStatusFrames = frames
        updateStatusItemOverlap()
        syncRestingMousePolicy()
        syncMirrors()
    }

    private func hostedStatusItemOverlaps(_ frame: CGRect, geometry: NotchGeometry, displayID: CGDirectDisplayID) -> Bool {
        NotchMenuBarLayout.statusItemOverlaps(frame, statusItems: hostedStatusFrames[displayID] ?? [],
                                              cutout: geometry.restingCutout)
    }

    private func restingStatusItemCovers(_ point: CGPoint, on displayID: CGDirectDisplayID) -> Bool {
        guard hostedStatusFrames[displayID]?.contains(where: { $0.contains(point) }) == true,
              let screen = NSScreen.screens.first(where: { $0.notchDisplayID == displayID }) else { return false }
        return baseGeometry(for: screen).physicalCamera?.contains(point) != true
    }

    private func startStatusItemOverlapMonitoring() {
        // The pointer has reached the island: from here its moves decide
        // whether an item under the island needs its place.
        defer { syncStatusItemPointerMonitoring() }
        // Only a resting island has a footprint to protect. While it is open,
        // peeking, or showing a notice there is nothing to compare, and a
        // timer started there would never see a frame to clear itself with.
        guard statusItemOverlapTimer == nil, let frame = restingMenuSpaceFrame,
              checkedStatusItemFrame != frame else { return }
        checkedStatusItemFrame = frame
        readHostedStatusItems()
        // Sample once on arrival. Only a confirmed CG item needs further
        // checks, to follow it while the menu manager moves it about.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.readStatusItemOverlap()
        }
        timer.tolerance = 0.1
        statusItemOverlapTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        readStatusItemOverlap()
    }

    private func readStatusItemOverlap() {
        guard statusItemOverlapTimer != nil else { return }
        guard let live = restingMenuSpaceFrame, displayHasMenuBar, !hiddenUntilHover, !hiddenInFullscreen else {
            clearStatusItemOverlap()
            stopStatusItemOverlapMonitoring()
            return
        }
        if let previous = statusItemOverlapScreen, previous != geometry.screen {
            resetStatusItemOverlap()
        }

        let footprint = statusItemOverlapHold ?? live
        let display = geometry
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? display.screen.maxY
        cgStatusItems = NotchMenuBarSpace.coveringStatusItems(
            footprint, screen: display.screen, barHeight: display.menuBarHeight, primaryTop: primaryTop,
            ownWindow: panel?.windowNumber ?? -1, physicalCamera: display.physicalCamera,
            cutout: display.restingCutout) ?? []
        updateStatusItemOverlap()

        // The last CG sample ends polling only. Keep the checked footprint
        // and any pointer tracking still needed for hosted items.
        guard !cgStatusItemOverlap else { return }
        statusItemOverlapTimer?.invalidate()
        statusItemOverlapTimer = nil
    }

    /// The status items lying under `frame`, the island's resting footprint:
    /// the host's slots on modern systems, and the windows the CG check found.
    private func statusItemsCovering(_ frame: CGRect) -> [CGRect] {
        let hosted = displayID.flatMap { hostedStatusFrames[$0] } ?? []
        return NotchMenuBarLayout.coveringStatusItems(frame, statusItems: hosted + cgStatusItems,
                                                      cutout: geometry.restingCutout)
    }

    private func updateStatusItemOverlap() {
        defer { syncStatusItemPointerMonitoring() }
        guard let live = restingMenuSpaceFrame, displayHasMenuBar, !hiddenInFullscreen, !hiddenUntilHover else {
            clearStatusItemOverlap()
            return
        }
        let frame = statusItemOverlapHold ?? live
        // An item under the island takes its place only while the pointer is
        // on it. With the pointer elsewhere the island rests as it is set to,
        // over the menus or in the room they leave.
        let overlapping = NotchMenuBarLayout.yieldsToStatusItem(
            pointer: NSEvent.mouseLocation, footprint: frame, covering: statusItemsCovering(frame),
            cutout: geometry.restingCutout, yielding: statusItemOverlap, pressed: NSEvent.pressedMouseButtons != 0,
            screenTop: geometry.screen.maxY)
        if overlapping, statusItemOverlapHold == nil {
            statusItemOverlapHold = frame
            statusItemOverlapScreen = geometry.screen
        } else if !overlapping {
            statusItemOverlapHold = nil
            statusItemOverlapScreen = nil
        }
        setStatusItemOverlap(overlapping)
    }

    private func syncStatusItemPointerMonitoring() {
        // The flags first: a hidden island hears every move on screen, and
        // its footprint is not worth working out for each one.
        let followingItem = statusItemOverlap || awaitingStatusItemMove
        guard running, !suspended, followingItem || inside,
              let frame = statusItemOverlapHold ?? restingMenuSpaceFrame,
              followingItem || !statusItemsCovering(frame).isEmpty else {
            removeStatusItemPointerMonitors()
            return
        }
        guard statusItemPointerMonitors.isEmpty else { return }
        // A drag can end without another move or any change to the host's slots.
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .rightMouseUp, .otherMouseUp]
        let handle: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            if event.type == .mouseMoved || event.type == .leftMouseDragged {
                self.statusItemPointerMoved()
                return
            }
            // A release may finish an exit. It cannot begin a new hover.
            guard self.statusItemOverlap else { return }
            let pending = self.hoverWork
            self.updateStatusItemOverlap()
            guard !self.statusItemOverlap, !self.watchesHiddenHover else { return }
            guard self.windowHost?.containsHover(NSEvent.mouseLocation) == true else {
                if self.inside { self.hover(false) }
                return
            }
            guard self.displayHasMenuBar, self.restingMenuSpaceFrame != nil else { return }
            // Cancel only the entry pending before the overlap changed.
            if let pending, pending === self.hoverWork {
                pending.cancel()
                self.hoverWork = nil
            }
            self.awaitingStatusItemMove = true
            self.syncStatusItemPointerMonitoring()
        }
        if let token = NSEvent.addGlobalMonitorForEvents(matching: events, handler: handle) {
            statusItemPointerMonitors.append(token)
        }
        if let token = NSEvent.addLocalMonitorForEvents(matching: events, handler: { event in
            handle(event)
            return event
        }) { statusItemPointerMonitors.append(token) }
    }

    private func removeStatusItemPointerMonitors() {
        awaitingStatusItemMove = false
        statusItemPointerMonitors.forEach(NSEvent.removeMonitor)
        statusItemPointerMonitors.removeAll()
    }

    private func statusItemPointerMoved() {
        let returnedOnRelease = awaitingStatusItemMove
        // A second drag can start before the growing wing takes clicks.
        // Keep checking items, but wait for an unpressed move or an exit.
        awaitingStatusItemMove = returnedOnRelease && NSEvent.pressedMouseButtons != 0
            && windowHost?.containsHover(NSEvent.mouseLocation) == true
        let wasAside = statusItemOverlap
        updateStatusItemOverlap()
        guard !awaitingStatusItemMove, !statusItemOverlap, !watchesHiddenHover else { return }
        // A window ordered out, or back in under the pointer, reports neither
        // an exit nor an entry. Where the pointer is now decides both, so the
        // island that returned opens on hover and these moves stop being read.
        let over = windowHost?.containsHover(NSEvent.mouseLocation) == true
        if over != inside || (over && (wasAside || returnedOnRelease)) { hover(over) }
    }

    private func syncRestingMousePolicy() {
        guard captureControls == nil, let host = windowHost else { return }
        guard restingMenuSpaceFrame != nil, let displayID else {
            host.setMouseEventsIgnored(false)
            return
        }
        // A hosted item shares the menu bar's background window. Once the
        // island steps aside for the one under the pointer, give it the native
        // click even if a bare physical cutout stays visible. In motion the
        // window still spans the bounds it started from; closing, those of
        // the open island. A pointer already off the island's resting place
        // reaches the items under that frame as well.
        // The refresh that started a motion over an item synced the clicks
        // at the screen edge while the window passed its own on, which ends
        // them. The settled island takes both back.
        let passesClicks = statusItemOverlap || host.isAnimating && !host.containsHover(NSEvent.mouseLocation)
        host.yieldToHostedStatusItems(overlaps: {
            passesClicks && hostedStatusItemOverlaps($0, geometry: geometry, displayID: displayID)
        }, recheck: { [weak self] in
            self?.syncRestingMousePolicy()
            self?.syncScreenEdgeClicks()
        })
    }

    /// The global screen-edge monitor also hears native clicks on other
    /// windows. A resting island leaves such an item and its gesture alone.
    private func restingMenuItemOwnsPoint(_ point: CGPoint) -> Bool {
        guard restingMenuSpaceFrame != nil, let displayID else { return false }
        // At the top screen row, test just inside the bar's half-open frame.
        let barPoint = CGPoint(x: point.x, y: min(point.y, geometry.screen.maxY - 0.5))
        if restingStatusItemCovers(barPoint, on: displayID) { return true }
        return NotchMenuBarSpace.statusItem(at: barPoint, screen: geometry.screen,
            barHeight: geometry.menuBarHeight,
            primaryTop: NSScreen.screens.first?.frame.maxY ?? geometry.screen.maxY,
            ownWindow: panel?.windowNumber ?? -1, physicalCamera: geometry.physicalCamera) != nil
    }

    private func setStatusItemOverlap(_ overlapping: Bool) {
        guard overlapping != statusItemOverlap else { return }
        statusItemOverlap = overlapping

        // Keep monitoring a stationary pointer in case a different item moves under it.
        if !overlapping && (!inside || restingMenuSpaceFrame == nil) {
            stopStatusItemOverlapMonitoring()
        }

        let targetRoom = overlapping ? nil : menuSpaceRoom
        if targetRoom != geometry.compactSideRoom {
            applyEffectiveMenuSpace(targetRoom)
        } else {
            // The overlap itself changes visibility even when the width is unchanged.
            refreshPresentation(animated: false)
        }
        if !overlapping { readMenuSpace() }
        syncRestingMousePolicy()
    }

    private func resetStatusItemOverlap() {
        let wasAside = statusItemOverlap
        awaitingStatusItemMove = false
        checkedStatusItemFrame = nil
        cgStatusItems = []
        statusItemOverlap = false
        statusItemOverlapHold = nil
        statusItemOverlapScreen = nil
        // The window stops handing its clicks over with the yield, even on a
        // path that brings no refresh after it.
        if wasAside { syncRestingMousePolicy() }
    }

    private func clearStatusItemOverlap() {
        guard statusItemOverlap else { return }
        stopStatusItemOverlapMonitoring()
        applyEffectiveMenuSpace(menuSpaceRoom)
        syncRestingMousePolicy()
    }

    /// Only a laptop reports its lid, and only a laptop can lose its
    /// built-in screen while it keeps running.
    private static let hasLid = BrightnessService.lidClosed() != nil

    private var displayPreference: NotchDisplay {
        NotchDisplay(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.notchDisplay) ?? "") ?? .automatic
    }

    /// The displays as the choice of display reads them: which are built in,
    /// which have a camera housing, and which one has the menu bar.
    private static func displayLayout(_ screens: [NSScreen]) -> (builtIn: [Bool], notched: [Bool], main: Int) {
        (screens.map { CGDisplayIsBuiltin($0.notchDisplayID) != 0 },
         screens.map { $0.safeAreaInsets.top > 0 },
         screens.firstIndex(where: { $0 === NSScreen.withMenuBar }) ?? 0)
    }

    private func screenIndex(in screens: [NSScreen]) -> Int? {
        let preference = displayPreference
        var pointer: Int?
        if preference == .pointer || preference == .all {
            // The island stays on its display until it can follow the pointer.
            let mouse = NSEvent.mouseLocation
            pointer = screens.firstIndex { $0.notchDisplayID == displayID }
                ?? screens.firstIndex { NSMouseInRect(mouse, $0.frame, false) }
        }
        let layout = Self.displayLayout(screens)
        return NotchSupport.screenIndex(preference: preference, builtIn: layout.builtIn, notched: layout.notched,
                                        main: layout.main, pointer: pointer, hasLid: Self.hasLid)
    }

    /// Whether `preference` lets the island reach a connected display without
    /// a notch, so the shape chosen for those displays shows somewhere.
    static func reachesDisplayWithoutNotch(_ preference: NotchDisplay) -> Bool {
        let layout = displayLayout(NSScreen.screens)
        return NotchSupport.reachesDisplayWithoutNotch(preference: preference, builtIn: layout.builtIn,
                                                       notched: layout.notched, main: layout.main, hasLid: hasLid)
    }

    /// With the chosen display away, as the built-in one with the lid closed,
    /// nothing keeps working for an island that cannot show. The Mac is still
    /// in use elsewhere, so a capture preview moves to its own window, and a
    /// finished timer waits to ring until the island can be dismissed again.
    private func withdrawFromMissingScreen() {
        let cancelCapture = captureControlsCancel
        endCaptureControls()
        cancelCapture?()
        let fallback = captureFallback
        clearCapture()
        tearDownPresentation()
        NotchTimerService.shared.suspend()
        // The keys go back to the system while nothing can show them.
        if AppFeature.mixer.isAvailable { PreciseVolumeRollerService.shared.syncWithPreferences() }
        if AppFeature.brightness.isAvailable { BrightnessService.shared.syncWithPreferences() }
        fallback?()
    }

    private func updateScreen() {
        let screens = NSScreen.screens
        menuBarMeasurements.retainDisplays(screens.map(\.notchDisplayID))
        guard let index = screenIndex(in: screens) else { withdrawFromMissingScreen(); return }
        let screen = screens[index]
        displayID = screen.notchDisplayID
        var next = baseGeometry(for: screen)
        let sameMenuBar = next.hasSameMenuBar(as: geometry)
        if sameMenuBar { next.compactSideRoom = geometry.compactSideRoom }
        let access = NotchQuickAccessConfiguration.current()
        next.quickAccessBottomInset = access.hasBottom ? NotchQuickAccessLayout.gutter : 0
        // Read with the floating buttons rather than on every layout pass,
        // which would decode them each time.
        next.sectionsButtonInRow = !access.actions.contains(.explore)
        if next != geometry { menuSpaceGeneration += 1; geometry = next }
        // A new camera or bar, such as a notch fit being adjusted, measures the
        // menus again at once rather than leaving the wings off until the timer.
        if !sameMenuBar {
            resetStatusItemOverlap()
            menuSpaceRoom = nil
            updateStatusItemOverlap()
            readMenuSpace()
        }
        if windowHost == nil {
            windowHost = NotchWindowHost(content: AnyView(NotchView(service: self)), geometry: geometry, size: surfaceSize,
                                        background: { AnyView(NotchWindowBackground(presentation: $0)) },
                                        quickAccess: { AnyView(NotchQuickAccessView(service: self, motion: $0, backdrop: $1)) })
            windowHost?.missionControlDidRestore = { [weak self] in self?.missionControlDidRestore() }
            windowHost?.setHoverHandler { [weak self] in self?.hover($0) }
            panel?.title = FeatureStrings.notch(L10n.shared.language).title
        }
        windowHost?.setFileDropActions(fileDropActions())
        panel?.sharingType = NotchSupport.showsInCaptures() ? .readOnly : .none
        updateFullscreenVisibility(displayID: screen.notchDisplayID)
    }

    private func fileDropActions() -> NotchFileDropActions? {
        guard modules.contains(.files), AppFeature.shelf.isAvailable else { return nil }
        return NotchFileDropActions(
            canAccept: { [weak self] board in
                guard self?.canAcceptFileDrop(board) == true else { return false }
                let shelf = ShelfService.shared
                return !shelf.isInternalDragActive && shelf.canAcceptPasteboard(board)
            },
            enter: { [weak self] in self?.beginFileDrop($0) },
            accept: { [weak self] in self?.accept($0) == true },
            exit: { [weak self] in
                guard let self else { return }
                self.endFileDrop()
                self.hover(self.windowHost?.contains(NSEvent.mouseLocation) == true)
            },
            update: { [weak self] in self?.updateFileDrop(at: $0) == true })
    }

    /// The island's geometry on a display, before its menus are measured.
    private func baseGeometry(for screen: NSScreen) -> NotchGeometry {
        let cameraWidth: CGFloat
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            cameraWidth = max(0, right.minX - left.maxX)
        } else { cameraWidth = 0 }
        return NotchGeometry(screen: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                             cameraWidth: cameraWidth, physicalCameraX: screen.auxiliaryTopLeftArea?.maxX,
                             layout: NotchSize(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.notchSize) ?? "") ?? .spacious,
                             menuBarHeight: menuBarMeasurements.height(
                                displayID: screen.notchDisplayID, frame: screen.frame,
                                visibleTop: screen.visibleFrame.maxY, scale: screen.backingScaleFactor,
                                statusBarThickness: NSStatusBar.system.thickness),
                             customWidth: UserDefaults.standard.double(forKey: DefaultsKey.notchCustomWidth),
                             customHeight: UserDefaults.standard.double(forKey: DefaultsKey.notchCustomHeight),
                             cameraFit: NotchCameraFit.current(), silhouette: NotchSilhouette.current(),
                             capsuleFit: NotchCapsuleFit.current(),
                             hideMenuBarGap: UserDefaults.standard.bool(forKey: DefaultsKey.notchHideMenuBarGap),
                             outline: UserDefaults.standard.bool(forKey: DefaultsKey.notchOutlineEnabled),
                             barEdge: 1 / max(1, screen.backingScaleFactor))
    }

    private func updateFullscreenVisibility(displayID: CGDirectDisplayID) {
        func coverage() -> (space: Bool, hidden: Bool) {
            guard UserDefaults.standard.bool(forKey: DefaultsKey.notchHideInFullscreen) else { return (false, false) }
            if SpaceWindowBridge.topology()?.isFullscreen(
                on: displayID, separateSpaces: NSScreen.screensHaveSeparateSpaces) == true {
                return (true, true)
            }
            // A game can cover the desktop without switching Spaces.
            return (false, NotchAppFullscreen.coveredDisplays().contains(displayID))
        }

        let next = coverage()
        // Crossing from a covering app to a full-screen Space changes only the reason.
        hiddenByFullscreenSpace = next.space
        guard next.hidden != hiddenInFullscreen else { return }
        hiddenInFullscreen = next.hidden
        if next.hidden {
            hoverWork?.cancel()
            hoverWork = nil
            hoverEmphasized = false
            heldDrag = false
            dragPlaceholder = false
            cancelCaptureControls()
            noticeWork?.cancel()
            noticeWork = nil
            endDeparture()
            notice = nil
            noticeExpanded = false
            collapse()
        }
        // Space changes bypass the normal preference sync. Reassign key
        // routing on both edges, after the presentation has settled.
        if AppFeature.mixer.isAvailable { PreciseVolumeRollerService.shared.syncWithPreferences() }
        if AppFeature.brightness.isAvailable { BrightnessService.shared.syncWithPreferences() }
    }

    private func fullscreenEnvironmentDidChange() {
        // Only the opt-in option depends on Spaces and the active app.
        guard running, !suspended,
              hiddenInFullscreen || UserDefaults.standard.bool(forKey: DefaultsKey.notchHideInFullscreen)
        else { return }
        let wasHidden = hiddenInFullscreen
        let wasBySpace = hiddenByFullscreenSpace
        updateScreen()
        // Each copy follows full screen on its own display.
        updateFullscreenDisplays()
        syncMirrors()
        // An unchanged state must not cut short a transition on screen, such
        // as the island closing after a click in another app.
        guard hiddenInFullscreen != wasHidden else { return }
        syncVisibleConsumers()
        // A full-screen Space already slides the screen, so the island hides and
        // returns at once there. An app's own full screen changes nothing else
        // on screen, so the island eases away and back as it does at any hide.
        let bySpace = wasBySpace || hiddenByFullscreenSpace
        revealingFromAppFullscreen = !bySpace && !hiddenInFullscreen
        refreshPresentation(animated: !bySpace)
        revealingFromAppFullscreen = false
    }

    /// A game can enter or leave its own full screen while it stays
    /// frontmost, with no Space or app change to announce it. A light poll
    /// follows that only while the island hides in full screen.
    private func syncAppFullscreenMonitoring() {
        guard running, !suspended, UserDefaults.standard.bool(forKey: DefaultsKey.notchHideInFullscreen) else {
            stopAppFullscreenMonitoring()
            return
        }
        appFullscreenDisplays = NotchAppFullscreen.coveredDisplays()
        guard appFullscreenTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.readAppFullscreen() }
        timer.tolerance = 0.3
        appFullscreenTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopAppFullscreenMonitoring() {
        appFullscreenTimer?.invalidate()
        appFullscreenTimer = nil
        appFullscreenDisplays = []
    }

    /// Only a change reevaluates the island, so a steady game costs one
    /// window list read per second.
    private func readAppFullscreen() {
        let covered = NotchAppFullscreen.coveredDisplays()
        guard covered != appFullscreenDisplays else { return }
        appFullscreenDisplays = covered
        fullscreenEnvironmentDidChange()
    }

    private func installObservers() {
        observe(.default, NSMenu.didBeginTrackingNotification) { [weak self] in
            guard let self else { return }
            self.activityPickerMenuOpen = self.showsCompactActivityPicker
            self.trackingMenu = true
            self.hoverWork?.cancel()
        }
        observe(.default, NSMenu.didEndTrackingNotification) { [weak self] in
            guard let self else { return }
            self.trackingMenu = false
            self.activityPickerMenuOpen = false
            self.hover(self.windowHost?.contains(NSEvent.mouseLocation) == true)
            self.refreshPresentation()
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in
            self?.screenParametersDidChange()
        }
        // A background defaults write must never wait for the main queue.
        let syncPreferences: () -> Void = { [weak self] in self?.schedulePreferenceSync() }
        observers.append((.default, DefaultsChangeObserver.observe(syncPreferences)))
        observe(.default, .menuPanelWillShow) { [weak self] in self?.collapse() }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observe(.default, name) { [weak self] in self?.syncPanelKey() }
        }

        session.onConsole = SessionActivity.shared.isActive
        let flags = CGSessionCopyCurrentDictionary() as? [String: Any]
        session.locked = flags?["CGSSessionScreenIsLocked"] as? Bool ?? false
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, action: syncPreferences)
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in
            self?.screenEdgePress = nil
            self?.fullscreenEnvironmentDidChange()
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observe(workspace, name) { [weak self] in
                guard let self, self.menuSpaceTimer != nil else { return }
                self.applyMenuSpace(nil)
                self.invalidateMenuSpace()
            }
        }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.applicationDidActivate() }
        observeSessionChanges(workspace)
    }

    private func observeSessionChanges(_ workspace: NotificationCenter) {
        func on(_ center: NotificationCenter, _ name: Notification.Name,
                _ change: @escaping (inout NotchSessionState) -> Void) {
            observe(center, name) { [weak self] in self?.updateSession(change) }
        }

        on(workspace, NSWorkspace.willSleepNotification) { $0.sleeping = true }
        on(workspace, NSWorkspace.didWakeNotification) {
            // Sleep ends a screen saver even when its stop goes unannounced.
            $0.sleeping = false
            $0.screenSaverRunning = false
        }
        on(workspace, NSWorkspace.screensDidSleepNotification) { $0.displaysSleeping = true }
        on(workspace, NSWorkspace.screensDidWakeNotification) { $0.displaysSleeping = false }
        on(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.onConsole = false }
        on(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.onConsole = true }

        let distributed = DistributedNotificationCenter.default()
        on(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { [weak self] in
            self?.updateSession {
                $0.locked = false
                $0.screenSaverRunning = false
            }
            self?.reactMascot(.wakeUp)
        }
        on(distributed, Notification.Name("com.apple.screensaver.didstart")) { $0.screenSaverRunning = true }
        on(distributed, Notification.Name("com.apple.screensaver.didstop")) { $0.screenSaverRunning = false }
    }

    /// AppStorage can notify during drawing. A preference import or a group
    /// of edits only needs one deferred pass over the final saved settings.
    private func schedulePreferenceSync() {
        guard running, preferenceSyncWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.preferenceSyncWork = nil
            guard self.running else { return }
            self.syncWithPreferences()
        }
        preferenceSyncWork = work
        DispatchQueue.main.async(execute: work)
    }

    private func applicationDidActivate() {
        guard !suspended else { return }
        fullscreenEnvironmentDidChange()
        invalidateMenuSpace()
        let identifier = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard identifier != Bundle.main.bundleIdentifier, identifier != AssistiveKeyboard.bundleID else { return }
        panel?.resignKey()
        if expanded, modules.contains(.clipboard) { ClipboardHistoryService.shared.rememberPasteTarget() }
        if expanded, !pinned, !keepsWorkingSurface, captureControls == nil,
           NotchSupport.closesOnActivation(openedByHover: openedByHover, clicked: clickedSinceOpening,
                                           pointerInside: windowHost?.containsHover(NSEvent.mouseLocation) == true) {
            collapse()
        }
    }

    private func syncPanelKey() {
        let isKey = panel?.isKeyWindow == true
        if panelIsKey != isKey { panelIsKey = isKey }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in action() }
        observers.append((center, token))
    }

    private func updateSession(_ change: (inout NotchSessionState) -> Void) {
        guard running else { return }
        let previous = session
        change(&session)

        if session.locked != previous.locked {
            // An unlock can arrive before the display wakes.
            let audible = session.locked ? session.hearsLockChange : session.onConsole
            if audible && NotchLockScreenSupport.playsSounds() {
                NotchLockScreenService.shared.playSound(locking: session.locked)
            }
            // Start dismissing the lock screen before rebuilding the island.
            if !session.locked { NotchLockScreenService.shared.sync(session) }
        }

        switch (previous.canPresent, session.canPresent) {
        case (false, true):
            syncWithPreferences()
        case (true, false):
            let cancel = captureControlsCancel
            endCaptureControls()
            cancel?()
            captureClose?()
            clearCapture()
            tearDownPresentation()
            if AppFeature.mixer.isAvailable { PreciseVolumeRollerService.shared.syncWithPreferences() }
            if AppFeature.brightness.isAvailable { BrightnessService.shared.syncWithPreferences() }
        default:
            break
        }

        // Reconcile shared sources after either window has given them up.
        NotchLockScreenService.shared.sync(session)
        // While the display is dark the timer follows console and sleep changes
        // separately. A visible island already reconciles it with preferences.
        guard !session.canPresent else { return }
        switch (previous.canRunTimer, session.canRunTimer) {
        case (true, false): NotchTimerService.shared.suspend()
        case (false, true): NotchTimerService.shared.syncWithPreferences()
        default: break
        }
    }

    private func installEventMonitors() {
        guard eventMonitors.isEmpty else { return }
        clickedSinceOpening = false
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let token = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.clickedElsewhere()
        }) { eventMonitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] event in
            guard let self else { return event }
            // Opening by pointer may assign a control focus automatically.
            // Restore its visible indicator before handling any keyboard input.
            // Mouse ownership and keyboard routing are disjoint. A key in
            // another window must never move focus into the island.
            guard event.type == .keyDown else {
                if clicks.contains(NSEvent.EventTypeMask(rawValue: 1 << event.type.rawValue)) {
                    if self.ownsWindow(event.window) { self.clickedSinceOpening = true }
                    else { self.clickedElsewhere() }
                }
                return event
            }
            guard event.window === self.panel else { return event }
            if !self.showsKeyboardFocus { self.showsKeyboardFocus = true }
            let escape = event.keyCode == 53
            if escape, (self.panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            guard !self.showingCommandBar else { return event }

            if self.captureControls == nil {
                let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                let key = event.charactersIgnoringModifiers ?? ""
                if flags == .command && key.lowercased() == "k" {
                    self.toggleSections()
                    return nil
                }
                if flags == .command && key == "," {
                    self.openSettings()
                    return nil
                }
                let page: NotchModule?
                if flags == [.command, .option] {
                    page = NotchSupport.moduleShortcut(key, modules: self.modules)
                } else if event.keyCode == 48 && (flags == .control || flags == [.control, .shift]) {
                    page = NotchSupport.adjacentModule(to: self.selected, modules: self.modules,
                                                       backwards: flags.contains(.shift))
                } else {
                    page = nil
                }
                if let page { self.select(page); return nil }
                if escape && self.showingSections { self.toggleSections(); return nil }
                if self.handleSectionKey(event) || self.handleScratchpadKey(event)
                    || self.handleClipboardPasteKey(event) { return nil }
            }

            if self.selected == .tools && !self.showingAppPanel && !self.showingSections {
                let tools = QuickLauncherService.shared
                let flow: QuickToolsSupport.GridFlow = tools.isEditing
                    ? .rows(columns: NotchSupport.toolColumns)
                    : self.expandedGeometry.toolFlow(count: tools.visibleItems.count)
                return tools.handlePanelKey(event, flow: flow)
            }
            guard escape else { return event }
            if let editor = self.panel?.firstResponder as? NSTextView, editor.isFieldEditor,
               (editor.delegate as AnyObject?) is MixerPercentNativeTextField { return event }
            guard !PlainTextEditor.findBarHasKeyboard(in: self.panel) else { return event }
            self.stepBack()
            return nil
        }) { eventMonitors.append(token) }
    }

    /// A screenshot preview closes through its controller, which keeps it
    /// while a share link is still being made.
    private func clickedElsewhere() {
        guard !keepsSurfaceOnClick else { return }
        // Resolve ownership against one point even if the pointer is moving.
        let point = NSEvent.mouseLocation
        if windowHost?.contains(point) == true { return }
        for mirror in mirrors.values where mirror.model.shown {
            if mirror.host.contains(point) { return }
        }
        guard (NSApp.delegate as? AppDelegate)?.isOverStatusItem(point) != true,
              !AssistiveKeyboard.ownsCocoaPoint(point) else { return }

        if showsCapturePreview {
            captureDismiss?()
            return
        }
        collapse()
    }

    /// The panel and what hangs from it: a SwiftUI popover opened in the
    /// island is a child window, so a click in it is not a click away.
    private func ownsWindow(_ window: NSWindow?) -> Bool {
        guard let window, let panel else { return false }
        return sequence(first: window, next: { $0.parent }).contains { $0 === panel }
    }

    private func pointerOverChildWindow(_ point: CGPoint) -> Bool {
        panel?.childWindows?.contains { $0.isVisible && $0.frame.contains(point) } == true
    }

    private func syncGestures() {
        if !NotchGestureSupport.isEnabled() { gesture = NotchGestureSupport() }
        panel?.handleScroll = { [weak self] event in self?.handleScroll(event) ?? false }
    }

    /// The gallery steps its rows from the wheel; every other scroll over the
    /// island is a gesture candidate.
    private func handleScroll(_ event: NSEvent) -> Bool {
        handleSectionScroll(event) || handleGesture(event)
    }

    private func handleSectionScroll(_ event: NSEvent) -> Bool {
        func targetsBody() -> Bool {
            guard running, !suspended, expanded, showingSections, let panel, !trackingMenu,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
            let point = panel.convertPoint(toScreen: event.locationInWindow)
            guard windowHost?.containsSurface(point) == true else { return false }
            let header = expandedGeometry
            return panel.frame.maxY - point.y > header.headerTopInset + header.headerRowHeight
        }

        // Discard partial rows whenever another surface takes the gesture.
        guard targetsBody() else {
            sectionScroll = NotchSectionScroll()
            return false
        }
        let phase = event.phase
        let rows = sectionScroll.steps(deltaY: Double(event.scrollingDeltaY), timestamp: event.timestamp,
                                       precise: event.hasPreciseScrollingDeltas, hasPhase: !phase.isEmpty,
                                       began: phase.contains(.began), ended: !phase.intersection([.ended, .cancelled]).isEmpty,
                                       momentum: !event.momentumPhase.isEmpty)
        if rows != 0 { scrollSections(by: rows) }
        return true
    }

    private func handleGesture(_ event: NSEvent) -> Bool {
        func abandon() -> Bool {
            gesture = NotchGestureSupport()
            return false
        }
        guard running, !suspended, NotchGestureSupport.isEnabled(), let panel,
              !trackingMenu, captureControls == nil, !heldDrag,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            return abandon()
        }
        let location = event.locationInWindow
        let point = panel.convertPoint(toScreen: location)
        guard windowHost?.contains(point) == true else { return abandon() }

        // Pages without a header reserve their top padding for swipes.
        let header: (top: CGFloat, height: CGFloat)
        if expanded {
            let page = expandedGeometry
            header = page.headerRowHeight > 0 ? (page.headerTopInset, page.headerRowHeight) : (0, page.pageTopInset)
        } else {
            header = (geometry.safeContentTop, NotchLayout.headerHeight)
        }
        let inHeader = NotchSupport.gestureIsOverHeader(expanded: expanded, peeking: peeking,
                                                       fromTop: panel.frame.maxY - point.y,
                                                       safeTop: header.top, height: header.height)
        let hit = NotchGestureSupport.nativeInteraction(at: panel.contentView?.hitTest(location))
        let pageVisible = expanded && !showingAppPanel && !showingSections && !showingCommandBar
        let player = modules.contains(.music) && (compactMusicIsVisible || (pageVisible && selected == .music))
        let canPage = pageVisible && !peeking && selectedMetric == nil && modules.count > 1
        let tracks = player && !inHeader
        let panels = canPage && !tracks
        let vertical = NotchGestureSupport.allowsVertical(expanded: expanded, inHeader: inHeader,
                                                          musicSurface: player, control: hit.control, scroll: hit.scroll)
        let precise = event.hasPreciseScrollingDeltas
        func movement(_ delta: CGFloat) -> Double {
            NotchGestureSupport.movement(Double(delta), precise: precise, inverted: event.isDirectionInvertedFromDevice)
        }
        let phase = event.phase
        let action = gesture.handle(x: movement(event.scrollingDeltaX), y: movement(event.scrollingDeltaY),
                                    timestamp: event.timestamp, began: phase.contains(.began),
                                    ended: !phase.intersection([.ended, .cancelled]).isEmpty,
                                    momentum: !event.momentumPhase.isEmpty, precise: precise, hasPhase: !phase.isEmpty,
                                    allowVertical: vertical, allowHorizontal: (tracks || panels) && !hit.control && !hit.scroll,
                                    panels: panels, expanded: expanded)
        // A phased gesture retains its initial target even when the pointer moves.
        switch action {
        case nil: return false
        case .open: open()
        case .close: collapse()
        case .nextTrack, .previousTrack:
            guard player else { return abandon() }
            NotchMusicService.shared.skipFromGesture(forward: action == .nextTrack)
        case .nextPanel, .previousPanel:
            guard canPage else { return abandon() }
            stepPanel(backwards: action == .previousPanel)
        }
        return true
    }

    /// Spaces stop at the first and last desktop; the swipe does too, and the
    /// keyboard's Control-Tab keeps the wrapping cycle.
    private func stepPanel(backwards: Bool) {
        guard let next = NotchSupport.steppedItem(from: selected, in: modules, backwards: backwards),
              next != selected else {
            windowHost?.bumpContent(forward: !backwards)
            return
        }
        open(next, takeFocus: nil)
    }

    /// One open page giving way to another slides along the page order;
    /// anything else entering or leaving, such as a detail or the gallery, fades.
    private func pageSlide(to destination: NotchModule, appPanel: Bool, metric: MetricDetailKind?,
                           sections: Bool) -> NotchContentTransition {
        guard destination != selected, !showingCommandBar, !showingAppPanel, !appPanel, selectedMetric == nil,
              metric == nil, !showingSections, !sections,
              let from = modules.firstIndex(of: selected), let to = modules.firstIndex(of: destination) else {
            return .replace
        }
        return to > from ? .slideNext : .slidePrevious
    }

    private func removeEventMonitors() {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors.removeAll()
    }

    func showUpdate() {
        guard running, !suspended, expanded, case .available = UpdateService.shared.state else { return }
        collapse()
        appDelegate()?.showUpdatePreview()
    }

    private func refreshEventBindings() {
        let settings = EventSettings(
            routes: NotchEvent.allCases.map { NotchSupport.routes($0) },
            idle: NotchSupport.idleContent(), music: NotchSupport.watchesMusicActivity(),
            awake: NotchKeepAwakeSupport.showsActivity(), pages: modules,
            fans: AppFeature.fanControl.isAvailable, shelf: NotchSupport.routesShelf(),
            drag: NotchSupport.revealsShelfDrag(), capture: NotchSupport.routesCaptureControls(),
            mascot: NotchMascotSupport.isEnabled())
        guard settingsSignature != settings else { return }
        settingsSignature = settings
        bindEvents()
        if AppFeature.shelf.isAvailable { ShelfService.shared.syncWithPreferences() }
    }

    // Each source keeps its own duplicate filtering and initial delivery.
    // Only changes that can alter a closed strip share this refresh path.
    private func observeActivity<P: Publisher>(_ stream: P, calendar: Bool = false) where P.Failure == Never {
        stream.receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            if calendar { self.syncMascotCalendar() }
            self.syncMenuSpaceMonitoring()
            self.objectWillChange.send()
            self.refreshPresentation()
        }.store(in: &subscriptions)
    }

    private func bindEvents() {
        subscriptions.removeAll()
        if modules.contains(.timer) { observeActivity(NotchTimerService.shared.$session.removeDuplicates()) }
        if modules.contains(.watch) {
            let watch = NotchWatchService.shared
            observeActivity(Publishers.CombineLatest3(
                watch.$state.removeDuplicates(), watch.$headline.removeDuplicates(),
                watch.$preview.map { $0 != nil }.removeDuplicates()))
        }
        if modules.contains(.music) { bindMusic() }
        if NotchSupport.routes(.track) {
            // Hold the outgoing song before the publisher advances the strip.
            NotchMusicService.shared.trackChanges.sink { [weak self] in
                self?.scheduleTrackNotice()
            }.store(in: &subscriptions)
        }
        bindPageChanges()
        bindActivitySources()
        bindSystemNotices()
    }

    private func bindMusic() {
        let music = NotchMusicService.shared
        music.$playback.combineLatest(music.$artwork, music.$artworkTint)
            .sink { [weak self] playback, artwork, tint in
                // @Published sends before storing the new value. Keep the last
                // visible track and cover before playback disappears.
                guard playback != nil else { return }
                self?.rememberPresentedMusic(playback: playback, artwork: artwork, tint: tint)
            }.store(in: &subscriptions)
        // Received at once, before the reading that ends the song is
        // published, so the strip leaves as its own song, cover included.
        music.trackEnds
            .sink { [weak self] in self?.holdEndingTrack() }
            .store(in: &subscriptions)
        let visibility = music.$playback.map { ($0 != nil, $0?.isPlaying == true) }
        observeActivity(visibility.removeDuplicates { $0 == $1 })
        music.$playback.map { [$0?.track.title, $0?.track.artist] }.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.fitNamedMusicStrip() }
            .store(in: &subscriptions)
        // The strip's button shows what a click asked for until the player
        // says the same, or moves on to another song.
        music.$playback.map { $0?.isPlaying }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] playing in
                if let self, self.musicStripRequest == playing { self.endMusicStripRequest() }
            }.store(in: &subscriptions)
        // Received once the reading of the song or player taking over is
        // stored, so the island refreshes for that one.
        music.$playback.removeDuplicates(by: NotchPlayback.sameRecording).receive(on: DispatchQueue.main)
            .sink { [weak self] playback in self?.endMusicStripSong(playback) }
            .store(in: &subscriptions)
        // Music starting, not music already playing when the island came up.
        music.$playback.map { $0?.isPlaying == true }
            .removeDuplicates().dropFirst().filter { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.mascotHearsMusic() }
            .store(in: &subscriptions)
        // A capsule names each new song for a moment: the song playing,
        // or the next one once the notice releases the song it held.
        music.$playback.map { $0?.track.title }.removeDuplicates().map { _ in () }
            .merge(with: $heldMusic.map { $0?.playback.track.title }.removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.nameCapsuleSong() }
            .store(in: &subscriptions)
    }

    private func bindPageChanges() {
        if modules.contains(.tools) {
            // The tools page is a rail sized by its tiles; editing or a
            // hosted utility turns it into a page.
            let launcher = QuickLauncherService.shared
            launcher.$isEditing.map { _ in () }
                .merge(with: launcher.$activeUtility.map { _ in () }, launcher.$hiddenItemsRaw.map { _ in () })
                .dropFirst(3).receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    guard let self, self.expanded, self.selected == .tools, !self.showingAppPanel, !self.showingSections else { return }
                    self.refreshPresentation()
                }.store(in: &subscriptions)
        }
        if modules.contains(.system), AppFeature.fanControl.isAvailable {
            // The fan card only exists once the page's first sample lands; the
            // strip that was sized without it reserves its row again.
            SystemMonitor.shared.$snapshot.map { $0.fanSpeeds.isEmpty }.removeDuplicates().dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.expanded, self.selected == .system, self.selectedMetric == nil,
                          !self.showingAppPanel, !self.showingSections else { return }
                    self.refreshPresentation()
                }.store(in: &subscriptions)
        }
    }

    private func bindActivitySources() {
        if NotchSupport.routes(.download) {
            observeActivity(NotchDownloadService.shared.$items)
            NotchDownloadService.shared.onArrival = { [weak self] item in
                self?.show(NotchNotice(event: .download,
                    title: FeatureStrings.notchFiles(L10n.shared.language).completed,
                    detail: item.name, symbol: "arrow.down.circle.fill", mascot: .celebrate))
                self?.reactMascot(.celebrate)
            }
            NotchDownloadService.shared.onFailure = { [weak self] in self?.reactMascot(.confused) }
        }
        if modules.contains(.agents) {
            // Only what changes the island's size or strip: a turn starting or
            // ending, the first read landing, which agents have cards, and
            // which are working, since each one's mark widens the strip.
            let summary = AgentUsageService.shared.$snapshot.map {
                ($0.loaded, $0.live.isEmpty, $0.seen, $0.cursorProjectsFound, Set($0.live.map(\.provider)))
            }
            observeActivity(summary.removeDuplicates(by: ==))
            CodexProfileLimitsService.shared.$states
                .map { $0.map(\.id) }
                .removeDuplicates()
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.selected == .agents else { return }
                    self.objectWillChange.send()
                    self.refreshPresentation()
                }.store(in: &subscriptions)
        }
        if modules.contains(.calendar) {
            observeActivity(NotchCalendarService.shared.$countdown.removeDuplicates(), calendar: true)
        }
        // The companion is wide awake while Keep Awake holds the Mac up, and
        // yawns as it lets go.
        KeepAwakeManager.shared.$isActive.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncMascotKeepAwake() }
            .store(in: &subscriptions)
        if NotchKeepAwakeSupport.showsActivity() {
            // A session starting or ending, or its end moving, which can
            // change the reading and the wings it needs.
            let awake = KeepAwakeManager.shared
            let session = awake.$isActive.combineLatest(awake.$endDate)
            observeActivity(session.removeDuplicates { $0 == $1 })
        }
        if NotchSupport.routes(.agents) {
            AgentUsageService.shared.events.receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.showAgentEvent($0) }
                .store(in: &subscriptions)
        }
    }

    private func bindSystemNotices() {
        stopPower()
        if NotchSupport.routes(.volume) {
            bindVolumeEvents()
        }
        if NotchSupport.routes(.inputSource) {
            // The layout labels already refresh on every source change and
            // post when they do, including once at launch; the current source
            // is read now so that first post announces nothing.
            ownInputSourceID = nil
            inputSourceID = InputSourceSelection.currentReading()?.id
            NotificationCenter.default.publisher(for: GlobalShortcut.keyboardLayoutDidChange)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.inputSourceChanged() }
                .store(in: &subscriptions)
        }
        if NotchSupport.routes(.systemNotification) {
            NotchNotificationService.shared.received.sink { [weak self] item in
                guard let self else { return }
                let shown = self.show(NotchNotice(event: .systemNotification, title: item.content.title,
                                                 detail: item.content.body, symbol: "bell.fill", notification: item.content, notificationID: item.id))
                if shown, !self.expanded, self.captureControls == nil, !self.dragPlaceholder {
                    NotchNotificationService.shared.hideNative(item.id)
                }
            }.store(in: &subscriptions)
        }
        if NotchSupport.routes(.clipboard) {
            let history = ClipboardHistoryService.shared
            history.capturedEntry.receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                let text = FeatureStrings.clipboard(L10n.shared.language)
                self.show(NotchNotice(event: .clipboard, title: text.copied,
                                      detail: text.title, symbol: "doc.on.clipboard"))
            }.store(in: &subscriptions)
        }
        // The companion loves being plugged in, so it listens for the charger too.
        if NotchSupport.routes(.battery) || idleContent == .battery || NotchMascotSupport.isEnabled() { startPower() }
    }

    private func showAgentEvent(_ event: AgentUsageEvent) {
        let language = L10n.shared.language
        let text = FeatureStrings.notchAgents(language)
        let locale = language.formattingLocale()
        func limitTitle(_ provider: AgentProvider, _ limit: AgentLimitWindow) -> String {
            let label: String
            switch limit.kind {
            case .session: label = text.session
            case .weekly: label = limit.scope.map { "\(text.weekly) · \($0)" } ?? text.weekly
            case .other:
                label = limit.minutes.map { AgentFormat.duration(TimeInterval($0) * 60, locale: locale, units: 1) }
                    ?? text.readoutLimit
            }
            return "\(provider.displayName) · \(label)"
        }

        let banner: NotchNotice
        let celebrate: Bool
        switch event {
        case .finished(let provider, let duration, let cost, _, _):
            var readings = [AgentFormat.duration(duration, locale: locale)]
            if cost > 0 { readings.append(AgentFormat.cost(cost)) }
            banner = NotchNotice(event: .agents, title: text.finished(provider.displayName),
                                 detail: readings.filter { !$0.isEmpty }.joined(separator: " · "),
                                 symbol: provider.symbol, agent: provider)
            celebrate = true
        case .limitWarning(let provider, let limit):
            banner = NotchNotice(event: .agents, title: limitTitle(provider, limit),
                                 detail: NotchAgentSupport.limitShare(limit, display: NotchAgentSupport.limitDisplay(),
                                                                      text: text),
                                 symbol: "exclamationmark.triangle.fill", agent: provider)
            celebrate = false
        case .limitReset(let provider, let limit):
            banner = NotchNotice(event: .agents, title: limitTitle(provider, limit), detail: text.limitRenewed,
                                 symbol: "arrow.clockwise", agent: provider, mascot: .celebrate)
            celebrate = true
        case .budgetReached(let spent, _, let partial):
            let amount = AgentFormat.cost(spent, partial: partial)
            banner = NotchNotice(event: .agents, title: text.budgetTitle, detail: amount, symbol: "dollarsign.circle.fill",
                                 accessibilityDetail: text.costDescription(amount, partial: partial))
            celebrate = false
        }
        show(banner)
        if celebrate { reactMascot(.celebrate) }
    }

    /// Shows the output's current level. False when there is no level to show.
    @discardableResult
    func showCurrentVolume() -> Bool {
        pendingNativeVolumeKey = nil
        let mixer = AppVolumeMixer.shared
        guard let volume = mixer.systemOutputVolume else { return false }
        return showVolume(volume, muted: mixer.systemOutputMuted)
    }

    /// The island's own output and keyboard light controls already show the
    /// level they set. Their changes, and the device's reading or the
    /// keyboard's write that follows a moment later, leave the open island's
    /// top row in view instead of covering it with the same level.
    func noteOwnLevelAdjustment(_ event: NotchEvent) {
        if event == .volume { pendingNativeVolumeKey = nil }
        ownLevelAdjustmentUntil[event] = ProcessInfo.processInfo.systemUptime + 1
    }

    private func ownsLevelAdjustment(_ event: NotchEvent) -> Bool {
        expanded && ProcessInfo.processInfo.systemUptime < ownLevelAdjustmentUntil[event, default: 0]
    }

    private func bindVolumeEvents() {
        pendingNativeVolumeKey = nil
        let mixer = AppVolumeMixer.shared
        volumeDeviceUID = mixer.currentOutputDeviceUID
        volumeBaseline = mixer.systemOutputVolume
        muteBaseline = mixer.systemOutputMuted
        mixer.$systemOutputVolume.combineLatest(mixer.$systemOutputMuted, mixer.$currentOutputDeviceUID)
            .handleEvents(receiveOutput: { [weak self] _, _, deviceUID in
                guard let self, deviceUID != self.volumeDeviceUID else { return }
                self.volumeDeviceUID = deviceUID
                self.volumeBaseline = nil
                self.muteBaseline = nil
                self.pendingNativeVolumeKey = nil
            })
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak mixer] _ in
                guard let mixer else { return }
                // Published fields arrive separately and before assignment. Read
                // the settled device and controls together on the main queue.
                self?.volumeChanged(mixer.systemOutputVolume, muted: mixer.systemOutputMuted)
            }
            .store(in: &subscriptions)
    }

    /// A press handed to macOS is answered by macOS's own volume HUD, so the
    /// island stays out of the levels it moves. A held key, quick presses and
    /// an output that reports one step in parts publish after the key, and
    /// not once for each press. Every reading therefore counts as the key's
    /// until a moment after the last press.
    func noteNativeVolumeKey(_ key: PreciseVolumeMediaKey) {
        pendingNativeVolumeKey = nil
        let mixer = AppVolumeMixer.shared
        guard key != .play, volumeBaseline != nil, let device = volumeDeviceUID,
              device == mixer.currentOutputDeviceUID, mixer.systemOutputVolume?.isFinite == true else { return }
        pendingNativeVolumeKey = NativeVolumeKey(lifetime: mixer.currentOutputControlLifetime,
                                                generation: mixer.currentOutputKeyGeneration,
                                                expiresAt: ProcessInfo.processInfo.systemUptime + 1)
    }

    /// A slider write or a reconnected output ends the press's claim at once.
    private func followsNativeVolumeKey() -> Bool {
        guard let press = pendingNativeVolumeKey else { return false }
        let mixer = AppVolumeMixer.shared
        guard mixer.currentOutputControlLifetime == press.lifetime,
              mixer.currentOutputKeyGeneration == press.generation,
              ProcessInfo.processInfo.systemUptime < press.expiresAt else {
            pendingNativeVolumeKey = nil
            return false
        }
        return true
    }

    private func volumeChanged(_ volume: Double?, muted: Bool?) {
        // Even a reading claimed by another HUD becomes the next reference.
        defer { (volumeBaseline, muteBaseline) = (volume, muted) }
        guard let previous = volumeBaseline, let current = volume, volumeDeviceUID != nil else {
            pendingNativeVolumeKey = nil
            return
        }

        // Learning the initial mute flag is silent. Losing a known flag is a change.
        let changedMute = muteBaseline.map { $0 != muted } ?? false
        guard changedMute || current != previous else { return }
        if followsNativeVolumeKey() {
            if notice?.event == .volume { dismissNotice() }
            return
        }
        guard !ownsLevelAdjustment(.volume) else { return }

        // Mute transitions interrupt even a continuous adaptive volume ramp.
        let origin = changedMute ? .announces : NotchSupport.volumeChangeOrigin(
            from: previous, to: current, sinceRide: ProcessInfo.processInfo.systemUptime - lastVolumeRide)
        switch origin {
        case .rides:
            lastVolumeRide = ProcessInfo.processInfo.systemUptime
        case .announces:
            lastVolumeRide = -.infinity
            showVolume(current, muted: muted)
        }
    }

    /// Levels set outside the island, like Command Bar's, report here
    /// too. The observer skips a level that matches the current one and a new
    /// output's first reading. False leaves the confirmation to the caller.
    @discardableResult
    func showVolume(_ volume: Double, muted: Bool? = nil) -> Bool {
        guard volume.isFinite else { return false }
        let explicitlyMuted = muted == true
        let level = explicitlyMuted ? 0 : min(1, max(0, volume))
        let mixer = AppVolumeMixer.shared
        let uid = mixer.currentOutputDeviceUID
        let output = mixer.outputDevices.first { $0.uid == uid }

        // Headphones keep their identity at zero. A monitor's minimum is
        // only a mute when the control actually reported one.
        let symbol: String
        if let output, output.isHeadphones {
            symbol = NotchAccessorySupport.symbol(for: .audio, name: output.name)
        } else if explicitlyMuted || (!mixer.outputIsMonitorSpeakers && level == 0) {
            symbol = "speaker.slash.fill"
        } else {
            symbol = "speaker.wave.2.fill"
        }

        let language = L10n.shared.language
        let percent = Int((level * 100).rounded())
        let spoken = explicitlyMuted ? FeatureStrings.brightness(language).mutedVolumeDescription(percent: percent) : nil
        return show(NotchNotice(event: .volume, title: FeatureStrings.notch(language).volume, detail: "\(percent)%",
                                symbol: symbol, accessibilityDetail: spoken, level: level))
    }

    /// The Command Bar borrows a Latin layout while it is up and gives it
    /// back on close. Neither switch is news the typist asked for, so each
    /// one marks itself as the app's own.
    func noteOwnInputSourceSwitch(to sourceID: String) {
        ownInputSourceID = sourceID
    }

    private func inputSourceChanged() {
        guard let reading = InputSourceSelection.currentReading(), reading.id != inputSourceID else { return }
        inputSourceID = reading.id
        let isOwnSwitch = reading.id == ownInputSourceID
        ownInputSourceID = nil
        guard !isOwnSwitch else { return }
        // Like the volume reading, the code takes the value's place and the
        // source's own name stands where the meter would.
        show(NotchNotice(event: .inputSource, title: reading.code, detail: reading.name, symbol: "keyboard"))
    }

    private func startPower() {
        guard PowerSampler.hasInternalBattery else { return }
        powerSampler = PowerSampler(smc: nil)
        power = powerSampler?.sample() ?? PowerReading()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let owner = Unmanaged<NotchService>.fromOpaque(context).takeUnretainedValue()
            owner.powerChanged()
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func stopPower() {
        if let source = powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        powerSource = nil
        powerSampler = nil
    }

    private func powerChanged() {
        guard running, !suspended, let sampler = powerSampler else { return }
        let previous = power
        let reading = sampler.sample()
        power = reading

        // A missing percentage on either side cannot establish a crossing.
        let low: Bool
        if let from = previous.chargePercent, let to = reading.chargePercent {
            low = from > 20 && to <= 20
        } else {
            low = false
        }
        let switched = previous.externalConnected != reading.externalConnected
        let finished = previous.isCharging && !reading.isCharging && reading.chargePercent == 100
        guard switched || low || finished else { return }

        let text = FeatureStrings.notch(L10n.shared.language)
        let title: String
        switch (low, reading.externalConnected, reading.isCharging, reading.chargePercent) {
        case (true, _, _, _): title = text.lowBattery
        case (_, false, _, _): title = text.onBattery
        case (_, _, true, _): title = text.charging
        case (_, _, _, 100): title = text.charged
        default: title = L10n.shared.s.powerPluggedIn
        }
        let reaction = NotchMascotSupport.powerReaction(pluggedIn: switched && reading.externalConnected,
                                                       charged: finished && reading.externalConnected, low: low)
        show(NotchNotice(event: .battery, title: title, detail: reading.chargePercent.map { "\($0)%" } ?? "",
                         symbol: reading.externalConnected ? "battery.100percent.bolt" : "battery.25percent",
                         mascot: reaction))
        if let reaction { reactMascot(reaction) }
    }

    private func syncVisibleConsumers() {
        syncMenuSpaceMonitoring()
        guard running, !suspended else {
            releaseMonitor()
            return
        }

        // The main display can be reduced to its cutout while a copy still plays music.
        let compact = fullscreenCompact
        let page = expanded && !showingSections && !showingCommandBar
        if compact || !NotchCameraSupport.canPresent(expanded: page, selected: selected,
                                                      appPanel: showingAppPanel, captureControls: captureControls != nil) {
            CameraPreviewService.shared.hideEmbedded()
        }

        var playerOnPage: Bool {
            guard page, !showingAppPanel else { return false }
            switch selected {
            case .music: return true
            case .controls: return NotchSupport.controls().contains(.music)
            default: return false
            }
        }
        let wantsPlayback = compact ? showsCopies && NotchSupport.watchesMusicActivity()
            : modules.contains(.music) && (playerOnPage
                || ((!hiddenUntilHover || NotchSupport.hiddenShowsActivity())
                    && (NotchSupport.watchesMusicActivity() || NotchSupport.routes(.track))))
        if wantsPlayback { NotchMusicService.shared.start() } else { NotchMusicService.shared.stop() }

        // Detail pages request their own samples independently of the System overview.
        guard !compact, expanded, !showingSections else {
            releaseMonitor()
            return
        }
        let overview = selectedMetric == nil && selected == .system && modules.contains(.system)
            && !showingAppPanel && !showingCommandBar
        var samples = selectedMetric?.monitorNeeds ?? .none
        if overview {
            samples.disk = AppFeature.monitorDisk.isAvailable
            samples.fanSpeed = AppFeature.fanControl.isAvailable
            samples.connectedDevices = AppFeature.connectedDevices.isAvailable
        }
        SystemMonitor.shared.setNotchDetailNeeds(samples)
        guard notchNeedsMonitor != overview else { return }
        notchNeedsMonitor = overview
        SystemMonitor.shared.setNotchVisible(overview)
    }

    private func releaseMonitor() {
        SystemMonitor.shared.setNotchDetailNeeds(.none)
        guard notchNeedsMonitor else { return }
        notchNeedsMonitor = false
        SystemMonitor.shared.setNotchVisible(false)
    }
}

// MARK: - Companion

extension NotchService {
    /// Visits come every few minutes while the island rests. One is set up at
    /// a time, minutes ahead. Nothing ticks in between, and the stroll itself
    /// is Core Animation's to draw.
    fileprivate func syncMascotVisits() {
        let enabled = running && NotchMascotSupport.visits()
        let pace = NotchMascotSupport.visitFrequency()
        defer {
            mascotVisitsWereOn = enabled
            mascotFrequencyAtSync = pace
        }

        switch (mascotVisitsWereOn, enabled) {
        case (_, false):
            nextMascotVisitWork?.cancel()
            nextMascotVisitWork = nil
            // Changing a preference leaves the current animation alone.
            guard !running, let current = mascotVisit, current.kind != .farewell else { return }
            endMascotVisit()
        case (false, true):
            // The entrance already greets the user.
            guard mascotVisit?.kind != .arrive else { return }
            scheduleMascotVisit(after: NotchMascotSupport.welcomeDelay, greeting: .wink)
        case (true, true):
            guard mascotVisit == nil else { return }
            if nextMascotVisitWork == nil || mascotFrequencyAtSync != pace {
                scheduleMascotVisit(after: NotchMascotSupport.nextVisitDelay(pace))
            }
        }
    }

    fileprivate func scheduleMascotVisit(after delay: TimeInterval, greeting: NotchMascotMood? = nil) {
        nextMascotVisitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.beginMascotVisit(greeting: greeting) }
        nextMascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// `asked` is a hello Settings asked for, which comes whatever the visits.
    private func beginMascotVisit(greeting: NotchMascotMood?, asked: Bool = false) {
        nextMascotVisitWork = nil
        guard asked || NotchMascotSupport.visits() else { return }

        // A Settings greeting bypasses the power preference, but still
        // needs an available island and must not overlap a current visit.
        guard canHostMascotVisit(), mascotVisit == nil, asked || !ProcessInfo.processInfo.isLowPowerModeEnabled else {
            scheduleMascotVisit(after: NotchMascotSupport.nextVisitDelay())
            return
        }
        let atRest = mascotRestsInView
        let emptyStrip = !atRest && mascotTucked && idleContent == .none && compactActivity == nil
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !atRest && !emptyStrip {
            // A stationary visitor would obscure content for the whole visit.
            if asked {
                beginMascotCameo(.celebrate)
            } else {
                scheduleMascotVisit(after: NotchMascotSupport.nextVisitDelay())
            }
            return
        }

        let visit = NotchMascotVisit(id: UUID(), kind: atRest ? .lap : .pass,
                                     greeting: greeting ?? NotchMascotSupport.greeting(), start: CACurrentMediaTime())
        setMascotVisit(visit)
        let finish = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = finish
        DispatchQueue.main.asyncAfter(deadline: .now() + visit.duration, execute: finish)
    }

    fileprivate func endMascotVisit() {
        mascotVisitWork?.cancel()
        mascotVisitWork = nil
        guard let finished = mascotVisit else { return }

        if let next = followUpVisit(after: finished) {
            setMascotVisit(next)
            scheduleVisitEnd(at: .now() + next.duration)
            return
        }

        setMascotVisit(nil)
        if mascotSideAtSync != NotchMascotSupport.side() {
            syncMascotSide()
            guard mascotVisit == nil else { return } // Crossing sides owns the next deadline.
        }
        guard running, NotchMascotSupport.visits() else { return }
        scheduleMascotVisit(after: NotchMascotSupport.nextVisitDelay())
    }

    private func followUpVisit(after visit: NotchMascotVisit) -> NotchMascotVisit? {
        // A completed reaction may have disappeared behind the camera while
        // the activity under it left. Limit catch-up to a tenth of a second.
        if visit.kind.reaction != nil, mascotRestsInView {
            let finish = visit.start + visit.duration
            if CACurrentMediaTime() >= finish - 0.05, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let start = max(finish, CACurrentMediaTime() - 0.1)
                return NotchMascotVisit(id: UUID(), kind: .arrive, greeting: .idle, start: start)
            }
        }

        // A disabled companion says goodbye once, from a visible resting place.
        guard running, !NotchMascotSupport.isEnabled(), !visit.kind.endsOutOfSight, visit.kind != .farewell,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              idleContent == .none, compactActivity == nil, !mascotInBar, canHostMascotVisit() else { return nil }
        return NotchMascotVisit(id: UUID(), kind: .farewell, greeting: .happy, start: CACurrentMediaTime())
    }

    private func scheduleVisitEnd(at deadline: DispatchTime) {
        let work = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: work)
    }

    /// Back at rest in view while it reacted over an activity that has gone
    /// meanwhile: standing in its place, or on its way there, it stays once
    /// its reaction is over instead of going behind the camera.
    fileprivate func mascotReturnedToRest() {
        guard let visit = mascotVisit, let reaction = visit.kind.reaction else { return }
        let landed = visit.start + (visit.kind == .linger(reaction) ? 0 : NotchMascotMotion.cameoArrival)
        let now = CACurrentMediaTime()
        // Already on its way behind the camera, it comes back out once gone.
        guard now < landed + NotchMascotMotion.cameoHold(reaction) - 0.05 else { return }
        // It ends where it landed, its reaction playing on there.
        let wait = max(0, landed + 0.05 - now)
        mascotVisitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mascotVisit?.id == visit.id else { return }
            if self.mascotRestsInView { self.endMascotVisit(); return }
            // Something took its place again: it leaves as it came for.
            let leave = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
            self.mascotVisitWork = leave
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, visit.start + visit.duration - CACurrentMediaTime()),
                                          execute: leave)
        }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Turned on while the closed island rests with nothing else to show, it
    /// hops out from behind the camera as its wings open, or into a capsule
    /// at its near end, and so it does when it stops hiding in the island.
    /// Turned off there, it gives a glad hop and goes behind the camera, and
    /// the wings fold once it is gone, since the farewell keeps it drawn
    /// until then. Hidden in the island, it is gone already.
    fileprivate func stageMascotEntrance(arriving: Bool) {
        // A stroll under way when it is turned off finishes first and says
        // goodbye after. One turned back on mid-farewell comes out from where it went.
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, idleContent == .none,
              compactActivity == nil, !mascotInBar, arriving || !mascotTucked, canHostMascotVisit(),
              arriving ? mascotVisit == nil || mascotVisit?.kind == .farewell : mascotVisit == nil else { return }
        let visit = NotchMascotVisit(id: UUID(), kind: arriving ? .arrive : .farewell,
                                     greeting: arriving ? .wink : .happy, start: CACurrentMediaTime())
        mascotVisitWork?.cancel()
        mascotStepBackWork?.cancel(); mascotStepBackWork = nil
        mascotVisit = visit
        mascotStepsAside = false
        // The wings fold the moment a farewell is out of sight.
        let work = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + visit.duration, execute: work)
    }

    // MARK: Hiding when idle

    /// Hiding in the island when idle, as Settings has it. At launch it starts
    /// hidden, and switched on it comes out to say hello and hides a quiet
    /// while later. Turned on, it goes in at once, and turned off, it comes
    /// back out to rest. True when that changes what the closed island holds.
    fileprivate func syncMascotHiding(switchedOn: Bool) -> Bool {
        let hides = NotchMascotSupport.hidesWhenIdle()
        let previous = mascotHidesAtSync
        mascotHidesAtSync = hides

        // Reconcile the timer after any entrance, immediate tuck or busy retry.
        defer {
            if !hides {
                mascotTuckWork?.cancel()
                mascotTuckWork = nil
            } else if !mascotTucked, mascotTuckWork == nil {
                scheduleMascotTuck(after: NotchMascotSupport.hideDelay)
            }
        }

        guard let previous else {
            mascotTucked = hides
            return false
        }
        guard !switchedOn else {
            mascotTucked = false
            return false
        }
        guard previous != hides, mascotOn else { return false }
        if hides {
            if !stageMascotTuck() {
                scheduleMascotTuck(after: NotchMascotSupport.hideRetry, now: true)
            }
        } else {
            untuckMascot()
        }
        return true
    }

    /// Something happened where it is, or it came to rest: hiding when idle,
    /// it waits a whole quiet while from now before it goes into the island.
    fileprivate func noteMascotStirred() {
        mascotStirred = CACurrentMediaTime()
    }

    /// `now` hides it as soon as it is free, without waiting for quiet.
    private func scheduleMascotTuck(after delay: TimeInterval, now: Bool = false) {
        mascotTuckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.tuckMascotIfQuiet(now: now) }
        mascotTuckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// A quiet while after it last did anything, it goes into the island,
    /// which takes back its own size. Anything it does meanwhile starts the
    /// while over, and so one check is planned at a time, never a tick.
    private func tuckMascotIfQuiet(now: Bool) {
        mascotTuckWork = nil
        guard running, mascotHidesAtSync == true, !mascotTucked else { return }
        let quiet = CACurrentMediaTime() - mascotStirred
        if !now, quiet < NotchMascotSupport.hideDelay - 0.05 {
            scheduleMascotTuck(after: NotchMascotSupport.hideDelay - quiet)
            return
        }
        // The pointer on it looks at it or pets it, and it stays meanwhile.
        if !now, mascotRestsInView, windowHost?.containsHover(NSEvent.mouseLocation) == true {
            scheduleMascotTuck(after: NotchMascotSupport.hideRetry)
            return
        }
        guard stageMascotTuck() else {
            scheduleMascotTuck(after: NotchMascotSupport.hideRetry, now: now)
            return
        }
        refreshPresentation()
    }

    /// Hides it in the island. Where the closed island shows it at rest, it
    /// yawns and hops in behind the camera, or walks out at a capsule's far
    /// end, and the wings fold once it is gone. Anywhere else it is simply
    /// in there when the island rests again. False while it is busy with a
    /// visit, a reaction, the Command Bar or the island opening around it.
    private func stageMascotTuck() -> Bool {
        // A reaction still waiting to be seen comes first. One past its time never will be.
        let reacting = pendingMascotReaction.map { CACurrentMediaTime() <= $0.deadline } ?? false
        guard mascotVisit == nil, !reacting, !mascotBridging, !mascotInBar else { return false }
        let shown = mascotRestsInView && canHostMascotVisit()
        mascotTucked = true
        mascotTuckWork?.cancel(); mascotTuckWork = nil
        guard shown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return true }
        let tuck = NotchMascotVisit(id: UUID(), kind: NotchMascotSupport.hideAway, greeting: .idle,
                                    start: CACurrentMediaTime())
        mascotVisitWork?.cancel()
        mascotStepBackWork?.cancel(); mascotStepBackWork = nil
        mascotVisit = tuck
        // An activity arriving as it yawns finds its wing covered, as for any
        // reaction it stays to play, and has it back as the companion goes
        // behind the camera, timed as setMascotVisit times every reaction.
        mascotStepsAside = true
        if let handBack = NotchMascotMotion.handBack(of: tuck.kind, floats: geometry.floats) {
            let back = DispatchWorkItem { [weak self] in
                self?.mascotStepBackWork = nil
                self?.mascotStepsAside = false
            }
            mascotStepBackWork = back
            DispatchQueue.main.asyncAfter(deadline: .now() + handBack, execute: back)
        }
        let work = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + tuck.duration, execute: work)
        return true
    }

    /// Hiding turned off: it comes back out to rest, as when switched on.
    private func untuckMascot() {
        guard mascotTucked else { return }
        mascotTucked = false
        if !expanded { stageMascotEntrance(arriving: true) }
    }

    /// Settings asks it to say hello now: a stroll where it rests or over
    /// what the closed island shows. False when the island has no room for
    /// it at the moment.
    @discardableResult
    func greetMascot() -> Bool {
        guard NotchMascotSupport.isEnabled(), mascotVisit == nil else { return false }
        guard canHostMascotVisit() else { return false }
        nextMascotVisitWork?.cancel()
        beginMascotVisit(greeting: .wink, asked: true)
        return mascotVisit != nil
    }

    /// A visit needs the closed island on screen with room for the companion,
    /// whatever it shows. The companion coming back from the bar is not out in it.
    private func canHostMascotVisit(returning: Bool = false) -> Bool {
        showsSystemFeedback && !hiddenUntilHover && (returning || !mascotInBar) && !expanded && !peeking && !dragPlaceholder && notice == nil
            && captureControls == nil && !showsCompactActivityPicker && !fullscreenCompact
            && panel?.isVisible == true && mascotHasRoom
    }

    /// Whether the closed island has room for the companion: a wing beside
    /// the camera wide enough for it, at rest or in the activity's strip,
    /// or a capsule.
    private var mascotHasRoom: Bool {
        guard let activity = compactActivity else { return geometry.floats || geometry.restingWingWidth > 0 }
        return mascotTrack(overActivityStrip: compactStripSize(for: activity, companion: compactCompanion)) != nil
    }

    /// Where the companion comes out over the activity strip of `size` the
    /// island shows, or nil when that strip has no room for it.
    func mascotTrack(overActivityStrip size: CGSize) -> NotchMascotTrack? {
        // Switched off, a visit under way still plays out over the strip.
        guard mascotOn || mascotVisit != nil else { return nil }
        return NotchMascotSupport.track(overActivity: geometry.floats ? geometry : compactActivityGeometry, size: size,
                                        side: mascotSide)
    }

    /// It rests in the closed island now, rather than only visiting it.
    private var mascotRestsInView: Bool { mascotAtRest && compactActivity == nil }

    // MARK: Command Bar

    /// Where a drop for the Command Bar leaves the closed island: its visible
    /// shape on screen, a capsule without the margins it floats in, or nil
    /// when the island cannot show one. The bar opens on the display the
    /// pointer is on, so the island must be there.
    func commandBarDropSource() -> CGRect? {
        guard acceptsSystemFeedback, !hiddenUntilHover, !fullscreenCompact, !expanded, captureControls == nil,
              panel?.isVisible == true, let frame = windowHost?.visibleFrame, !frame.isEmpty,
              // The top pixel row is the screen's too, where CGRect.contains says no.
              NSMouseInRect(NSEvent.mouseLocation, geometry.screen, false) else { return nil }
        let gap = geometry.floatingGap ?? 0
        return frame.insetBy(dx: 0, dy: min(gap, frame.height / 2 - 1))
    }

    /// Opens the island around the Command Bar and hands over its panel,
    /// which then holds the keyboard. Nil when the island cannot open here.
    func presentCommandBar() -> NSPanel? {
        guard NotchSupport.isEnabled(), acceptsUserInteraction, !hiddenInFullscreen, captureControls == nil,
              !heldDrag, NSMouseInRect(NSEvent.mouseLocation, geometry.screen, false), let panel else { return nil }
        // The keyboard first, before the island changes shape, so keys typed
        // right after the shortcut wait here for the bar's field.
        panel.acceptsKeyFocus = true
        panel.makeKey()
        (NSApp.delegate as? AppDelegate)?.closePopover(preservingNotch: true)
        hoverState.open()
        hoverWork?.cancel()
        if !expanded { removeHoverExitMonitors() }
        mutatePresentation(transitionContent: expanded ? .replace : .reveal) {
            showingCommandBar = true
            showingAppPanel = false
            showingSections = false
            selectedMetric = nil
            peeking = false
            openedByHover = false
            expanded = true
            if notice?.notificationID != nil { noticeWork?.cancel(); noticeWork = nil; notice = nil; noticeExpanded = false }
        }
        inside = windowHost?.containsHover(NSEvent.mouseLocation) == true
        installEventMonitors()
        syncVisibleConsumers()
        panel.makeKey()
        return panel
    }

    /// The companion leaves the island for the Command Bar's drop, and comes
    /// back to rest once the drop has risen into it again. Back from a drop
    /// it saw rise, it hops out from behind the camera to its place,
    /// wearing `homecoming` until it lands, unless it hides in the island.
    func setMascotInBar(_ away: Bool, homecoming: NotchMascotMood? = nil) {
        guard mascotInBar != away else { return }
        if away {
            if mascotVisit != nil { endMascotVisit() }
            mutatePresentation { mascotInBar = true }
            return
        }

        // Only animate a return into a free wing. Commit the location and
        // visit together so a refresh never draws a frame at rest in between.
        let arrival = homecoming.flatMap { homeVisit(greeting: $0) }
        mutatePresentation {
            mascotInBar = false
            if let arrival { mascotVisit = arrival }
        }
        if let arrival {
            mascotVisitWork?.cancel()
            scheduleVisitEnd(at: .now() + arrival.duration + 0.1)
        }
    }

    private func homeVisit(greeting: NotchMascotMood) -> NotchMascotVisit? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, NotchMascotSupport.isEnabled(),
              !mascotTucked, idleContent == .none, compactActivity == nil,
              canHostMascotVisit(returning: true) else { return nil }
        return NotchMascotVisit(id: UUID(), kind: .home, greeting: greeting, start: CACurrentMediaTime())
    }

    /// A notice that carries the companion arrives while it rests in view:
    /// it stays in sight and steps into the notice, from beside the camera
    /// to the notice's end, a little smaller, as the notice comes in. Its
    /// centre's offset from the camera's before, nil when it is not there.
    func mascotNoticeBridgeStart(for incoming: NotchNotice) -> CGFloat? {
        // Another notice in place of the one it stepped into ends its step.
        if mascotBridging, notice != nil { endMascotBridgeNow() }
        guard incoming.mascot != nil, notice == nil, noticeCanPresent, mascotVisit == nil,
              NotchMascotSupport.isEnabled(), geometry.isNotched, !geometry.floats,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              mascotRestsInView, canHostMascotVisit() else { return nil }
        endMascotBridgeNow()
        let from = mascotClosedOffset
        mascotBridgeLift = mascotClosedTrack.hop(0.22)
        showMascotBridge(from: from, to: from, duration: 0)
        mascotBridgeTarget = .notice(incoming)
        mascotBridging = true
        return from
    }

    func bridgeMascotIntoNotice(_ shown: NotchNotice, from: CGFloat) {
        guard notice == shown, let reaction = shown.mascot else { endMascotBridgeNow(); return }
        let scale = mascotNoticeScale
        // As long as the notice takes to come in.
        let duration: TimeInterval = 0.45
        showMascotBridge(from: from, to: shown.mascotOffset(in: geometry), duration: duration, scale: (1, scale),
                         trailsGrowth: true)
        // On the way it plays the notice's reaction, in step with the notice's own.
        if NotchMascotSupport.reacts() {
            windowHost?.reactMascotBridge(NotchMascotReactionEvent(id: UUID(), reaction: reaction,
                                                                   start: CACurrentMediaTime()),
                                          lift: NotchMascotSupport.noticeSize * 0.32 / scale)
        }
        scheduleMascotBridgeEnd(after: duration)
    }

    /// The notice it stood in leaves while it rests in view: it steps back
    /// out to its place beside the camera, growing to its size there. Its
    /// centre's offset in the notice, nil when it was not in one.
    func mascotNoticeBridgeBackStart(from ending: NotchNotice?) -> CGFloat? {
        guard let ending, ending.mascot != nil, NotchMascotSupport.isEnabled(), mascotVisit == nil,
              geometry.isNotched, !geometry.floats, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              mascotRestsInView else { return nil }
        // Where the notice draws it, before the notice starts to leave.
        endMascotBridgeNow()
        let from = ending.mascotOffset(in: geometry)
        let scale = mascotNoticeScale
        mascotBridgeLift = mascotClosedTrack.hop(0.22)
        showMascotBridge(from: from, to: from, duration: 0, scale: (scale, scale))
        mascotBridgeTarget = .rest
        mascotBridging = true
        return from
    }

    func bridgeMascotHome(from: CGFloat) {
        // Only with nothing over the resting island once the notice is gone.
        guard mascotRestsInView, canHostMascotVisit() else { endMascotBridgeNow(); return }
        // The notice fades out, and the resting island back in, meanwhile.
        let duration: TimeInterval = 0.45
        // A little hop home, over the notice's words as they fade.
        showMascotBridge(from: from, to: mascotClosedOffset, duration: duration, scale: (mascotNoticeScale, 1),
                         hop: mascotClosedTrack.hop(0.22))
        scheduleMascotBridgeEnd(after: duration)
    }

    /// How much smaller a notice draws it than its resting place does.
    private var mascotNoticeScale: CGFloat {
        NotchMascotSupport.noticeSize / NotchMascotSupport.size(stripHeight: geometry.stripHeight, floats: false)
    }

    private func showMascotBridge(from: CGFloat, to: CGFloat, duration: TimeInterval,
                                  scale: (from: CGFloat, to: CGFloat) = (1, 1), trailsGrowth: Bool = false,
                                  hop: CGFloat = 0) {
        windowHost?.bridgeMascot(look: NotchMascotSupport.look(),
                                 size: NotchMascotSupport.size(stripHeight: geometry.stripHeight, floats: false),
                                 mood: mascotRestingMood, from: from, to: to,
                                 baseline: geometry.stripHeight / 2 + 0.5, duration: duration, scale: scale,
                                 trailsGrowth: trailsGrowth, hop: hop)
    }

    /// Once the content it stood in for has come in: the strip or notice
    /// beneath shows it again, and a frame later the stand-in goes.
    private func scheduleMascotBridgeEnd(after duration: TimeInterval) {
        mascotBridgeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.mascotBridgeWork = nil
            self.mascotBridging = false
            self.mascotBridgeTarget = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, !self.mascotBridging else { return }
                self.windowHost?.endMascotBridge()
            }
        }
        mascotBridgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// A step under way ends at once, the companion back where it is drawn.
    private func endMascotBridgeNow(fading: Bool = false) {
        mascotBridgeWork?.cancel(); mascotBridgeWork = nil
        mascotBridgeTarget = nil
        if mascotBridging { mascotBridging = false }
        windowHost?.endMascotBridge(fading: fading)
    }

    /// Whether what the stand-in is headed for still draws the companion.
    private var mascotBridgeTargetShows: Bool {
        switch mascotBridgeTarget {
        case .rest: return mascotRestsInView && canHostMascotVisit()
        case .notice(let shown): return notice == shown && !noticeExpanded && noticeCanPresent
        case nil: return true
        }
    }

    /// Where it rests in the closed island.
    private var mascotClosedTrack: NotchMascotTrack {
        NotchMascotSupport.track(stripWidth: geometry.collapsed.width, stripHeight: geometry.stripHeight,
                                 wing: geometry.restingWingWidth, cameraWidth: geometry.cameraWidth,
                                 floats: false, bodyHeight: geometry.stripBodyHeight, side: mascotSide)
    }

    /// Its centre's offset from the camera's where it rests closed.
    private var mascotClosedOffset: CGFloat { mascotClosedTrack.rest - geometry.collapsed.width / 2 }

    /// The companion moved to the camera's other side in Settings: from where
    /// it rested it goes behind the camera, across, and out on the new side.
    private func syncMascotSide() {
        let side = NotchMascotSupport.side()
        let previous = mascotSideAtSync
        // A visit under way finishes on the side it set out on, or its path
        // would turn around mid-way; the side chosen since follows once it
        // is over.
        guard previous == nil || mascotVisit == nil else { return }
        mascotSideAtSync = side
        // Across, behind the camera, where it rests closed.
        guard let previous, previous != side, !geometry.floats,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              mascotRestsInView, canHostMascotVisit() else { return }
        let cross = NotchMascotVisit(id: UUID(), kind: .cross, greeting: .wink, start: CACurrentMediaTime())
        mutatePresentation { mascotVisit = cross }
        mascotVisitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + cross.duration + 0.1, execute: work)
    }

    /// Keep Awake starting or ending. Checked as the island refreshes too: a
    /// timed session sets its end first, and the refresh for that can draw
    /// the session's strip before word of the session itself arrives, too
    /// late for the companion to stay and react where it rested.
    fileprivate func syncMascotKeepAwake() {
        let active = KeepAwakeManager.shared.isActive
        let saw = mascotSawKeepAwake
        // Noted first: the reaction refreshes the island, which looks again.
        mascotSawKeepAwake = active
        // The value it starts with is no news.
        guard let saw, saw != active, NotchMascotSupport.isEnabled() else { return }
        objectWillChange.send()
        reactMascot(active ? .perk : .yawn)
    }

    /// An AI agent getting to work where the companion rests: it stays in its
    /// wing with a ready face as the agent's strip takes its place, then
    /// goes behind the camera and leaves the agent's mark there. Checked as
    /// the island refreshes, before that strip is drawn, at most once in a
    /// while.
    fileprivate func syncMascotAgents() {
        // Agents already at work when the app opens are no news: their logs
        // are read after the island first shows.
        guard AgentUsageService.shared.snapshot.loaded else { return }
        let working = hasAgentActivity
        let saw = mascotSawAgents
        mascotSawAgents = working
        guard saw == false, working, mascotRestedInView, NotchMascotSupport.reacts() else { return }
        let now = CACurrentMediaTime()
        guard now - lastMascotAgentStart > NotchMascotSupport.agentStartInterval else { return }
        lastMascotAgentStart = now
        reactMascot(.ready, patience: 1)
    }

    /// The event the island counted down to begins: the companion bounces,
    /// beside its time left or where it rests.
    fileprivate func syncMascotCalendar() {
        let countdown = NotchCalendarService.shared.countdown
        defer { mascotSawCountdown = countdown }
        guard NotchMascotSupport.eventBegan(from: mascotSawCountdown, to: countdown, at: Date()) else { return }
        reactMascot(.bounce)
    }

    /// Music started: once the song's strip has settled, the companion comes
    /// out to bob along, if the music still plays, at most once in a while.
    fileprivate func mascotHearsMusic() {
        let now = CACurrentMediaTime()
        guard NotchMascotSupport.reacts(), now - lastMascotGroove > NotchMascotSupport.grooveInterval else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchMascotSupport.grooveDelay) { [weak self] in
            guard NotchMusicService.shared.playback?.isPlaying == true else { return }
            self?.reactMascot(.groove, patience: 3)
        }
    }

    /// Something happened the companion can react to. It plays where it
    /// rests, or out from behind the camera over whatever the closed island
    /// shows, now or as soon as the island closes again, if it does soon
    /// enough, and never twice in a row.
    /// `delay` holds it back a moment, so a reaction asked for right after
    /// takes its place, as a command's own does the Command Bar's cheer.
    func reactMascot(_ reaction: NotchMascotReaction, patience: TimeInterval = NotchMascotReactionGate.patience,
                     after delay: TimeInterval = 0) {
        guard NotchMascotSupport.reacts() else { return }
        // A notice on screen that shows the companion plays it there already.
        if notice?.mascot == reaction, noticeCanPresent {
            _ = mascotReactionGate.admits(reaction, at: CACurrentMediaTime())
            return
        }
        let now = CACurrentMediaTime()
        pendingMascotReaction = (reaction, now + delay + patience, now + delay)
        flushMascotReaction()
    }

    /// Hands a waiting reaction to the companion once the closed island shows
    /// with room for it, and no visit is under way. A countdown it watches
    /// ends once the timer's strip is no longer the one the island shows.
    fileprivate func flushMascotReaction() {
        if mascotVisit?.kind.watchesTimer == true && compactActivity != .timer {
            endMascotCountdown(retreating: false)
        }

        while let request = pendingMascotReaction {
            let now = CACurrentMediaTime()
            guard now <= request.deadline && NotchMascotSupport.reacts() else {
                pendingMascotReaction = nil
                return
            }

            guard now >= request.notBefore else {
                mascotReactionFlushWork?.cancel()
                // A later request may replace this one before the wake-up.
                let wake = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.mascotReactionFlushWork = nil
                    self.flushMascotReaction()
                }
                mascotReactionFlushWork = wake
                DispatchQueue.main.asyncAfter(deadline: .now() + (request.notBefore - now), execute: wake)
                return
            }
            guard mascotVisit == nil && canHostMascotVisit() else { return }

            // During a bridge the window already shows the companion. Otherwise
            // wait for its first resting frame and the end of the crossfade.
            if mascotRestsInView && !mascotBridging {
                guard mascotRestedInView else { return }
                let ready = mascotBackAtRest + NotchMascotMotion.restCrossfade
                if now < ready {
                    pendingMascotReaction = (request.reaction, max(request.deadline, ready + 0.5), ready)
                    continue
                }
            }

            let reaction = request.reaction
            pendingMascotReaction = nil
            guard mascotReactionGate.admits(reaction, at: now) else { return }
            if reaction == .groove { lastMascotGroove = now }

            guard mascotRestsInView else {
                let linger = mascotJustRested && compactActivity != nil
                beginMascotCameo(reaction, lingering: linger)
                return
            }
            let event = NotchMascotReactionEvent(id: UUID(), reaction: reaction, start: now)
            mascotReaction = event
            if mascotBridging { windowHost?.reactMascotBridge(event, lift: mascotBridgeLift) }
            return
        }
    }

    /// The last seconds of a countdown the closed island shows: the companion
    /// comes out over the timer's mark and watches the reading run out. A
    /// capsule has no camera to come from, so it stays as it is.
    func watchMascotCountdown(remaining: TimeInterval) {
        guard NotchMascotSupport.reacts(), remaining > 1, mascotVisit == nil, compactActivity == .timer,
              !geometry.floats, canHostMascotVisit() else { return }
        let watch = NotchMascotVisit(id: UUID(), kind: .countdown(remaining), greeting: .idle,
                                     start: CACurrentMediaTime())
        setMascotVisit(watch)
        mascotVisitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + watch.duration, execute: work)
    }

    /// The countdown it watches ran out, stopped or went away. Paused, with
    /// its strip still there, it goes back behind the camera; otherwise the
    /// strip that held it is gone and so is it.
    func endMascotCountdown(retreating: Bool) {
        guard let visit = mascotVisit, case .countdown = visit.kind else { return }
        guard retreating, compactActivity == .timer, !geometry.floats else { endMascotVisit(); return }
        let retreat = NotchMascotVisit(id: UUID(), kind: .retreat, greeting: .idle, start: CACurrentMediaTime())
        setMascotVisit(retreat)
        mascotVisitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retreat.duration, execute: work)
    }

    /// Over what the closed island shows, the companion comes out from behind
    /// the camera, plays `reaction` where it would rest, and goes back.
    private func beginMascotCameo(_ reaction: NotchMascotReaction, lingering: Bool = false) {
        let cameo = NotchMascotVisit(id: UUID(), kind: lingering ? .linger(reaction) : .cameo(reaction), greeting: .idle,
                                     start: CACurrentMediaTime())
        setMascotVisit(cameo)
        mascotVisitWork?.cancel()
        // Its last frame puts it behind the camera, and what it covered comes back.
        let work = DispatchWorkItem { [weak self] in self?.endMascotVisit() }
        mascotVisitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + cameo.duration, execute: work)
    }

    /// A visit starting or ending changes no shape, so what it walks over
    /// steps aside and comes back with its strip's short fade.
    private func setMascotVisit(_ visit: NotchMascotVisit?) {
        mascotStepBackWork?.cancel(); mascotStepBackWork = nil
        mascotVisit = visit
        mascotStepsAside = visit != nil
        refreshPresentation()
        // A cameo hands the strip back on its way home, timed from the
        // visit's own start, which its drawing follows.
        guard let visit, let handBack = NotchMascotMotion.handBack(of: visit.kind, floats: geometry.floats) else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.mascotStepBackWork = nil
            self?.mascotStepsAside = false
        }
        mascotStepBackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, visit.start + handBack - CACurrentMediaTime()),
                                      execute: work)
    }

    /// Puts `window` just under the island's, so what grows out of its edge
    /// comes from behind it, and what rises into it goes behind it.
    func orderBelowIsland(_ window: NSWindow) {
        guard let panel, panel.isVisible else { window.orderFrontRegardless(); return }
        window.order(.below, relativeTo: panel.windowNumber)
    }

    /// The bar closed itself, and the island closes with it.
    func dismissCommandBar() {
        guard showingCommandBar else { return }
        collapse()
    }

    /// The island closed around the bar, from a click away or a page opened
    /// in its place, and the bar closes too.
    fileprivate func commandBarDidClose() {
        commandBarHeight = nil
        measuredCommandBarHeight = nil
        CommandBarService.shared.islandDidClose()
    }

    func updateCommandBarHeight(_ height: CGFloat) {
        guard showingCommandBar, height.isFinite, height > 0 else { return }
        let measured = height.rounded(.up)
        guard (measuredCommandBarHeight ?? commandBarHeight) != measured else { return }
        let waiting = measuredCommandBarHeight != nil
        measuredCommandBarHeight = measured
        guard !waiting else { return }

        // Drain the most recent measurement, including a reversal to the
        // original height. Clear the slot before refresh can measure again.
        func takeMeasurement(_ pending: inout CGFloat?) -> CGFloat? {
            defer { pending = nil }
            return pending
        }

        // SwiftUI must finish laying out the rows before the island resizes.
        DispatchQueue.main.async { [weak self] in
            guard let self, let target = takeMeasurement(&self.measuredCommandBarHeight),
                  self.showingCommandBar, target != self.commandBarHeight else { return }
            self.commandBarHeight = target
            self.refreshPresentation()
        }
    }
}

extension NSScreen {
    var notchDisplayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
