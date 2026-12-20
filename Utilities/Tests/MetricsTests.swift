// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

// The runner lists every independently selectable suite. A filtered run says
// exactly which suites ran; an unknown or empty selection is an error.
@main
struct MetricsTests {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--detached-descriptor-probe" {
            guard CommandLine.arguments.count == 4, let fd = Int32(CommandLine.arguments[2]), fd >= 3 else {
                exit(64)
            }
            exit(UpdateFeatureTests.detachedDescriptorProbe(fd, path: CommandLine.arguments[3]))
        }
        let suite = TestSuite()
        if Array(CommandLine.arguments.dropFirst()) == ["--finder-run-loop-test"] {
            FinderNewFileTests.checkMainRunLoopWakeup(suite)
            suite.finish()
        }
        let groups: [(String, () -> Void)] = [
            ("orbit-audio", { OrbitAudioRequestTests.run(suite) }),
            ("harness", {
                TestHarnessTests.run(suite)
                PreferenceNamespaceTests.run(suite)
            }),
            ("metrics", {
                MetricsFeatureTests.run(suite)
                DiskCapacityTests.run(suite)
                MenuBarBatteryWarningTests.run(suite)
                ProcessNameContract.run(suite)
                SystemMonitorCPUTests.run(suite)
                SystemMonitorPlanTests.run(suite)
                SystemSectionBreakdownTests.run(suite)
                OrbitMetricsRegressionTests.run(suite)
                OrbitPowerRegressionTests.run(suite)
                OrbitMonitorRegressionTests.run(suite)
                OrbitThermalRegressionTests.run(suite)
                OrbitEnergyRegressionTests.run(suite)
                OrbitCoolingRegressionTests.run(suite)
                OrbitSamplingRegressionTests.run(suite)
                OrbitSensorsRegressionTests.run(suite)
                OrbitReadingsRegressionTests.run(suite)
            }),
            ("clipboard", {
                ClipboardFeatureTests.run(suite)
                OrbitClipboardRefactorTests.run(suite)
                OrbitTransferTests.clipboard(suite)
                PastePlainTests.run(suite)
                ThumbnailCacheTests.run(suite)
                OrbitPasteRegressionTests.run(suite)
                OrbitCopyingRegressionTests.run(suite)
            }),
            ("pointer-input", {
                PointerOnDisplayContract.run(suite)
                PointerInputFeatureTests.run(suite)
                OrbitTransferTests.finder(suite)
                EventTapLifetimeTests.run(suite)
                EventTapInstallationTests.run(suite)
                MainThreadGateTests.run(suite)
                MainHandledTapTests.run(suite)
                MouseNavigationTapTransitionContract.MouseNavigationService.transitionChecks(suite)
                MouseSpacesGestureTapTests.run(suite)
                SmoothScrollRoutingTests.run(suite)
                KeyboardDebounceTapTests.run(suite)
                PointerDisplayLookupContract.run(suite)
                SuperKeyTapContract.run(suite)
                PointerScreenContract.run(suite)
                OrbitInputRegressionTests.run(suite)
                OrbitEventsRegressionTests.run(suite)
                OrbitPointingRegressionTests.run(suite)
                OrbitPieRegressionTests.run(suite)
                OrbitButtonsRegressionTests.run(suite)
            }),
            ("scroll-modifier", {
                ScrollHorizontalModifierTests.run(suite)
                ScrollZoomFocusTests.run(suite)
                DragSelectionWheelTests.run(suite)
                OrbitScrollingRegressionTests.run(suite)
            }),
            ("scroll-speed", { ScrollSpeedTests.run(suite) }),
            ("linear-scroll", { LinearScrollTapTests.run(suite) }),
            ("preferences", {
                PreferencesFeatureTests.run(suite)
                DefaultsChangeObserverTests.run(suite)
                OrbitPreferencesRegressionTests.run(suite)
            }),
            ("app-management", {
                AppManagementFeatureTests.run(suite)
                DiskImageHomebrewTests.run(suite)
                AppUsageMeasurementTests.run(suite)
                OrbitMaintenanceRegressionTests.run(suite)
                OrbitCleanupRegressionTests.run(suite)
            }),
            ("window-layout", {
                WindowLayoutFeatureTests.run(suite)
                OrbitWindowsRefactorTests.run(suite)
                OrbitLayoutRegressionTests.run(suite)
                OrbitRoutingRegressionTests.run(suite)
                OrbitArrangeRegressionTests.run(suite)
                OrbitTilesRegressionTests.run(suite)
                OrbitTilingRegressionTests.run(suite)
            }),
            ("media", {
                MediaFeatureTests.run(suite)
                OrbitStreamRegressionTests.run(suite)
            }),
            ("media-layout", { MediaWorkspaceLayoutTests.run(suite) }),
            ("mixer", {
                MixerRenderContinuityTests.run(suite)
                MixerNativeDragTests.run(suite)
                MixerOutputAdjustmentContract.run(suite)
                MixerHeadphonesDisconnectContract.run(suite)
                MixerLevelCompensationContract.run(suite)
                MixerTapConfigurationTests.run(suite)
                MixerGainRampContract.run(suite)
                SoundOutputSwitchContract.run(suite)
                MixerUniversalRoutingContract.run(suite)
                AirPlayRingBufferContract.run(suite)
                AirPlayRouteContract.run(suite)
                AirPlayMixLimiterContract.run(suite)
                AirPlayStreamRegistryContract.run(suite)
                AirPlayFeedDriverContract.run(suite)
                AirPlayRateChangeContract.run(suite)
                AirPlayPrivateAPIContract.run(suite)
                AirPlayAvailabilityContract.run(suite)
                AirPlayConcurrentLanesContract.run(suite)
                AirPlayBacklogContract.run(suite)
                AirPlayIdleContract.run(suite)
                MixerInputVolumeContract.run(suite)
                MixerPercentKeyTests.run(suite)
                MixerLimiterIdleTests.run(suite)
                MixerFeatureTests.run(suite)
                OrbitMusicRegressionTests.run(suite)
                OrbitMixingRegressionTests.run(suite)
                OrbitMicrophoneRegressionTests.run(suite)
                OrbitFeedbacksRegressionTests.run(suite)
                OrbitDevicesRegressionTests.run(suite)
                OrbitOutputsRegressionTests.run(suite)
                OrbitLevelsRegressionTests.run(suite)
                OrbitSoundRegressionTests.run(suite)
                OrbitVolumesRegressionTests.run(suite)
                OrbitMixerRegressionTests.run(suite)
                OrbitAirplayRegressionTests.run(suite)
            }),
            ("audio-priority", { AudioPriorityTests.run(suite) }),
            ("shelf", {
                ShelfFeatureTests.run(suite)
                OrbitShelfRefactorTests.run(suite)
                OrbitShelvingRegressionTests.run(suite)
                OrbitDrawerRegressionTests.run(suite)
                OrbitStashRegressionTests.run(suite)
                OrbitSharingRegressionTests.run(suite)
            }),
            ("overlays", { OverlayPanelTests.run(suite) }),
            ("updates", {
                UpdateFeatureTests.run(suite)
                LaunchAtLoginSettingsTests.run(suite)
                PostUpdateStatusItemRecoveryTests.run(suite)
                UpdateAdminInstallContract.run(suite)
                UpdateHighlightsTests.run(suite)
                UpdateIntroFlowTests.run(suite)
                ReleaseDigestTests.run(suite)
                OrbitInstallerRegressionTests.run(suite)
                OrbitPackagesRegressionTests.run(suite)
                OrbitUpgradesRegressionTests.run(suite)
            }),
            ("repository", { RepositoryFeatureTests.run(suite) }),
            ("screenshots", {
                ScreenshotClipboardTests.run(suite)
                ScreenshotAutoCopyTests.run(suite)
                ScreenshotCanvasSupportTests.run(suite)
                OrbitCanvasRefactorTests.run(suite)
                ScreenshotImageLayerTests.run(suite)
                ScreenshotImageImportTests.run(suite)
                ScreenshotImageFileTests.run(suite)
                ScreenshotCanvasModelTests.run(suite)
                ScreenTextCompletionTests.run(suite)
                ScreenshotOCRControlTests.run(suite)
                ScreenshotPreviewHoverTests.run(suite)
                ScreenshotWatermarkTests.run(suite)
                ScreenshotFeatureTests.run(suite)
                RecentCapturePanelTests.run(suite)
                ScreenshotSpotlightEditingTests.run(suite)
                ScreenshotShareCompletionTests.run(suite)
                ScreenshotAutoShelfTests.run(suite)
                ScreenshotScrollingCaptureTests.run(suite)
                ScreenshotAttachedCaptureTests.run(suite)
                ScreenCaptureToolPickerTests.run(suite)
                OrbitCaptureRegressionTests.run(suite)
                OrbitImagesRegressionTests.run(suite)
                OrbitPixelsRegressionTests.run(suite)
                OrbitHandoffRegressionTests.run(suite)
                OrbitSelectionRegressionTests.run(suite)
                OrbitSnapshotsRegressionTests.run(suite)
                OrbitPicturesRegressionTests.run(suite)
                OrbitBackdropsRegressionTests.run(suite)
                OrbitDrawingRegressionTests.run(suite)
            }),
            ("recorder", {
                RecorderGIFWriterTests.run(suite)
                RecorderFastGIFWriterTests.run(suite)
                RecorderFeatureTests.run(suite)
                RecorderZoomAimingTests.run(suite)
                RecorderExportSpeedTests.run(suite)
                RecorderExportEncoderTests.run(suite)
                RecorderExportPresetTests.run(suite)
                RecorderCaptureRateTests.run(suite)
                RecorderExportEndingTests.run(suite)
                RecorderExportControlsTests.run(suite)
                RecorderExportRenderingTests.run(suite)
                RecorderFastGIFExportTests.run(suite)
                OrbitTimelineRegressionTests.run(suite)
                OrbitEffectsRegressionTests.run(suite)
                OrbitMoviesRegressionTests.run(suite)
                OrbitEditorsRegressionTests.run(suite)
                OrbitSamplesRegressionTests.run(suite)
                OrbitIngestRegressionTests.run(suite)
                OrbitVideoRegressionTests.run(suite)
                OrbitRecordRegressionTests.run(suite)
                OrbitEncodingRegressionTests.run(suite)
                OrbitStreamsRegressionTests.run(suite)
                OrbitCompositionRegressionTests.run(suite)
                OrbitTapsRegressionTests.run(suite)
            }),
            ("command-bar", {
                CommandBarFeatureTests.run(suite)
                CommandBarSelectionTests.run(suite)
                OrbitCommandsRegressionTests.run(suite)
                OrbitCalculatorRegressionTests.run(suite)
                OrbitLaunchingRegressionTests.run(suite)
                OrbitPaletteRegressionTests.run(suite)
                OrbitBarRegressionTests.run(suite)
                OrbitLookupRegressionTests.run(suite)
                OrbitSearchRegressionTests.run(suite)
                OrbitCatalogRegressionTests.run(suite)
            }),
            ("transient-paste", { TransientPasteTests.run(suite) }),
            ("notch-music", { NotchMusicExtrasTests.run(suite) }),
            ("notch", {
                NotchTests.run(suite)
                OrbitDownloadsRefactorTests.run(suite)
                OrbitCalendarRefactorTests.run(suite)
                OrbitTimerRefactorTests.run(suite)
                NotchCompactTests.run(suite)
                NotchCapsuleTests.run(suite)
                PlainTextLineMoverTests.run(suite)
                NotchVolumeKeyTests.run(suite)
                NotchPresentationProbeArgumentTests.run(suite)
                OrbitActivitiesRegressionTests.run(suite)
                OrbitNotchcoreRegressionTests.run(suite)
                OrbitIslandhostRegressionTests.run(suite)
                OrbitIslandRegressionTests.run(suite)
                OrbitLiveRegressionTests.run(suite)
                OrbitBridgesRegressionTests.run(suite)
                OrbitActivityRegressionTests.run(suite)
                OrbitHoverRegressionTests.run(suite)
                OrbitPlaybackRegressionTests.run(suite)
                OrbitCapsuleRegressionTests.run(suite)
                OrbitNoticesRegressionTests.run(suite)
                OrbitIslandstateRegressionTests.run(suite)
                OrbitGeometryRegressionTests.run(suite)
                OrbitTracksRegressionTests.run(suite)
                OrbitBannersRegressionTests.run(suite)
                OrbitCutoutRegressionTests.run(suite)
                OrbitLyricsRegressionTests.run(suite)
                OrbitWidgetsRegressionTests.run(suite)
            }),
            ("switcher-model", { SwitcherModelFeatureTests.run(suite) }),
            ("notch-level", { NotchSliderEditingTests.run(suite) }),
            ("agents", {
                NotchAgentTests.run(suite)
                OrbitReadersRegressionTests.run(suite)
                OrbitUsageRegressionTests.run(suite)
                OrbitProfilesRegressionTests.run(suite)
                OrbitAccountsRegressionTests.run(suite)
                OrbitProvidersRegressionTests.run(suite)
                OrbitArchivesRegressionTests.run(suite)
            }),
            ("features", {
                FeatureCatalogTests.run(suite)
                MenuPanelSectionGateContract.run(suite)
                StartupGatingTests.run(suite)
            }),
            ("shortcut-clearing", { ShortcutClearingTests.run(suite) }),
            ("utilities", {
                UtilitiesFeatureTests.run(suite)
                OrbitFinderRefactorTests.run(suite)
                TextSnippetExpansionTests.run(suite)
                OrbitSnippetsRefactorTests.run(suite)
                QuickTogglesAlertTests.run(suite)
                MenuPanelHoldContract.run(suite)
                QuickTogglesQuitAllTests.run(suite)
                QuitAppsRuntimeTests.run(suite)
                PortManagerRefreshTests.run(suite)
                OrbitFoundationRegressionTests.run(suite)
                OrbitSystemRegressionTests.run(suite)
                OrbitAppearanceRegressionTests.run(suite)
                OrbitStartupRegressionTests.run(suite)
                OrbitMenusRegressionTests.run(suite)
                OrbitPanelsRegressionTests.run(suite)
                OrbitQuickRegressionTests.run(suite)
                OrbitFilesRegressionTests.run(suite)
                OrbitToolsRegressionTests.run(suite)
                OrbitHistoryRegressionTests.run(suite)
                OrbitTypingRegressionTests.run(suite)
                OrbitBindingsRegressionTests.run(suite)
                OrbitHotkeysRegressionTests.run(suite)
            }),
            ("settings", {
                SettingsFeatureTests.run(suite)
                SettingsSearchCoverageTests.run(suite)
                RadialFilePickerTests.run(suite)
                SettingsWindowTests.run { suite.expect($0, $1) }
                NotchSettingsChoiceTests.run(suite)
                MonitorTokenTests.run(suite)
                OrbitSettingsRegressionTests.run(suite)
                OrbitStatusRegressionTests.run(suite)
                OrbitSystemuiRegressionTests.run(suite)
                OrbitAnchorsRegressionTests.run(suite)
            }),
            ("feature-hub-layout", { FeatureHubLayoutTests.run(suite) }),
            ("display-restoration", {
                DisplayRestorationTests.run(suite)
                BrightnessStepTests.run(suite)
                BrightnessKeyRoutingTests.run(suite)
                OrbitDisplaysRegressionTests.run(suite)
                OrbitBrightnessRegressionTests.run(suite)
                OrbitExternalRegressionTests.run(suite)
                OrbitDimmingRegressionTests.run(suite)
                OrbitLightingRegressionTests.run(suite)
                OrbitScreensRegressionTests.run(suite)
                OrbitLuminanceRegressionTests.run(suite)
            }),
            ("speaker-volume", {
                DisplaySpeakerVolumeTests.run(suite)
                MonitorVolumeKeySettingsTests.run(suite)
            }),
            ("software-dimming", { SoftwareDimmingRouteTests.run { suite.expect($0, $1) } }),
            ("capture", {
                ScreenshotSelectionRefreshContract.run(suite)
                ScreenshotCountdownTests.run(suite)
            }),
            ("keyboard", {
                KeyboardFeatureTests.run(suite)
                AssistiveKeyboardTests.run(suite)
                ScreenshotToolShortcutTests.run(suite)
            }),
            ("storage", {
                RecentCaptureStoreTests.run(suite)
                RecorderPresetImageStoreTests.run(suite)
                StorageFeatureTests.run(suite)
                ScratchpadStoreContractTests.run(suite)
                OrbitStorageRegressionTests.run(suite)
            }),
            ("quit-protection", {
                QuitProtectionHUD.progressChecks(suite)
                QuitProtectionRoutingContract.QuitProtectionService.routingChecks(suite)
                QuitProtectionRoutingContract.QuitProtectionService.tapRecoveryChecks(suite)
                OrbitSessionRegressionTests.run(suite)
            }),
            ("scratchpad", { ScratchpadMarkTests.run { suite.expect($0, $1) } }),
            ("recording", {
                RecorderPreparationTests.run(suite)
                RecorderSampleTimingTests.run(suite)
                RecorderWriterTests.run(suite)
                RecorderExportChipTests.run { suite.expect($0, $1) }
            }),
            ("network", {
                NetworkFeatureTests.run(suite)
                SpeedTestTests.run(suite)
                NetworkAddressTests.run { suite.expect($0, $1) }
            }),
            ("app-updates", {
                AppUpdateHandoffTests.run(suite)
                AppUpdatesContract.run(suite)
                AppUpdateRulesContract.run(suite)
                OrbitUpdatesRegressionTests.run(suite)
            }),
            ("localization", {
                LocalizationTests.run(suite)
                LocalizationFeatureContractTests.run(suite)
                OrbitLanguagesRegressionTests.run(suite)
                OrbitCataloguesRegressionTests.run(suite)
            }),
            ("cleaner", {
                CleanerEligibilityTests.run(suite)
                CleanerLastRunContract.run(suite)
                CleanerScanFlowTests.run(suite)
                CleanerLayoutTests.run(suite)
                CleanerRowPagingTests.run(suite)
            }),
            ("homebrew-filter", { PanelHomebrewFilterPickerTests.run(suite) }),
            ("uninstaller", {
                HomebrewOwnershipTests.run(suite)
                HomebrewOperationLogRetentionTests.run(suite)
                UninstallerFlowTests.run(suite)
                UninstallerTrashTests.run(suite)
                UninstallerBulkSelectionTests.run(suite)
                MixedStateCheckboxTests.run(suite)
                UninstallerCommandBarCleanupTests.run(suite)
                SelfUninstallContract.run(suite)
            }),
            ("force-quit", { ProcessForceQuitTests.run(suite) }),
            ("launcher", { QuickLauncherContract.run(suite) }),
            ("dock-autohide", {
                DockPreviewPositionTests.run(suite)
                DockPreviewScrollTests.run(suite)
                DockAutohideHoldTests.run(suite)
                DockPreviewFrameRestorationTests.run(suite)
                OrbitDockRegressionTests.run(suite)
            }),
            ("spaces-order", { SpacesOrderTests.run(suite) }),
            ("switcher", {
                SwitcherHoverSelectionTests.run(suite)
                SwitcherAllWindowsTests.run(suite)
                AXWindowResolverTests.run(suite)
                SwitcherSearchLayoutTests.run(suite)
                SwitcherScrollContract.run(suite)
                SwitcherActivationTests.run(suite)
                AXHiddenSpaceLookupTests.run(suite)
                SwitcherWindowCloseTests.run(suite)
                WindowServerCaptureContract.run(suite)
                OrbitSwitcherRegressionTests.run(suite)
                OrbitActivationRegressionTests.run(suite)
                OrbitSwitchingRegressionTests.run(suite)
                OrbitFocusRegressionTests.run(suite)
                OrbitWorkspacesRegressionTests.run(suite)
                OrbitInventoryRegressionTests.run(suite)
                OrbitSpacesRegressionTests.run(suite)
            }),
            ("keep-awake", {
                KeepAwakeCatalogContract.run(suite)
                MenuPanelToggleLabelContract.run(suite)
                KeepAwakeLidSleepTests.run { suite.expect($0, $1) }
                KeepAwakeTimerHandoffTests.run { suite.expect($0, $1) }
                OrbitHousekeepingRegressionTests.run(suite)
            }),
            ("wallpaper", {
                WallpaperContract.run(suite)
                WallpaperThumbnailTests.run(suite)
            }),
            ("emoji", { CommandBarEmojiContract.run(suite) }),
        ]
        var selected = Set<String>()
        var listOnly = false
        for argument in CommandLine.arguments.dropFirst() {
            if argument == "--list" {
                listOnly = true
                continue
            }
            guard argument.hasPrefix("--suite="),
                  groups.contains(where: { $0.0 == String(argument.dropFirst(8)) }) else {
                fputs("Unknown test selection: \(argument)\n", stderr)
                exit(2)
            }
            selected.insert(String(argument.dropFirst(8)))
        }
        if listOnly {
            groups.forEach { print($0.0) }
            exit(0)
        }
        // Focused notch subsets already run within notch. Do not repeat their
        // stateful native controls and adapter fixtures in an unfiltered pass.
        for (name, body) in groups where (selected.isEmpty && !["notch-music", "notch-level"].contains(name)) || selected.contains(name) {
            suite.run(name, body)
        }
        suite.finish()
    }
}
