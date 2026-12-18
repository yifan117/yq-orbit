import AppIntents
import Foundation

@main @MainActor struct AudioActionsTests {
    static var checks = 0
    static func expect(_ value: Bool, line: Int = #line) {
        precondition(value, "Audio action failed at line \(line)")
        checks += 1
    }
    static func fails<T: AppIntent>(_ action: T, _ reason: OrbitAudioControlError, line: Int = #line) async {
        do {
            _ = try await action.perform()
            fatalError("Expected \(reason) at line \(line)")
        } catch { expect(error as? OrbitAudioControlError == reason, line: line) }
    }
    static func main() async throws {
        let center = OrbitAudioControlCenter.shared
        let devices = AppVolumeMixer.shared
        let input = AudioInputDeviceManager.shared
        let groups = OrbitAudioGroupManager.shared
        let sources = OrbitGetAudioSourcesIntent()
        expect(try await sources.perform().value == ["app:player", "input", "output"])
        let volume = OrbitSetAudioVolumeIntent()
        volume.source = "output"; volume.percent = 76; volume.operation = .set
        _ = try await volume.perform()
        let read = OrbitGetAudioVolumeIntent()
        read.source = "output"
        expect(try await read.perform().value == 76)
        volume.operation = .increase
        _ = try await volume.perform()
        expect(center.volumes["output"] == 1)
        volume.source = "app:player"; volume.percent = 200
        _ = try await volume.perform()
        expect(center.volumes["app:player"] == 2)
        volume.operation = .decrease
        _ = try await volume.perform()
        expect(center.volumes["app:player"] == 0)
        for bad in [-1, 201, .infinity, .nan] {
            volume.percent = bad
            await fails(volume, .invalid)
        }
        read.source = "app:ignored"
        await fails(read, .unavailable)
        let mute = OrbitSetAudioMuteIntent()
        mute.source = "output"; mute.muted = true
        _ = try await mute.perform()
        expect(center.volumes["output"] == 0)
        mute.muted = false
        _ = try await mute.perform()
        expect(center.volumes["output"] == 0.5)
        let timer = OrbitMuteAudioTimerIntent()
        let cancel = OrbitCancelAudioMuteTimerIntent()
        timer.source = "output"; cancel.source = "output"
        for restore in [true, false] {
            timer.seconds = restore ? 1 : 86400
            _ = try await timer.perform()
            expect(center.volumes["output"] == 0)
            cancel.restoring = restore
            _ = try await cancel.perform()
            expect(center.timed.isEmpty && center.volumes["output"] == (restore ? 0.5 : 0))
        }
        timer.seconds = 0
        await fails(timer, .invalid)

        let list = OrbitGetAudioDevicesIntent()
        let current = OrbitGetCurrentAudioDeviceIntent()
        let set = OrbitSetAudioDeviceIntent()
        for (role, uid, available) in [(OrbitAudioDeviceRole.input,"line",["mic","line"]),
                                      (.output,"phones",["speakers","phones"]), (.sounds,"speakers",["speakers"])] {
            list.role = role; current.role = role; set.role = role; set.uid = uid
            expect(try await list.perform().value == available)
            _ = try await set.perform()
            expect(try await current.perform().value == uid)
            set.uid = "missing"
            await fails(set, .unavailable)
        }
        let original = devices.outputDevices
        devices.outputDevices = []
        Task { @MainActor in
            try await Task.sleep(nanoseconds: 90_000_000)
            devices.outputDevices = original
        }
        list.role = .output
        expect(try await list.perform().value == ["speakers","phones"])
        input.refused = true
        set.role = .input; set.uid = "mic"
        await fails(set, .refused)
        expect(input.currentInputDeviceUID == "line")
        let route = OrbitSetApplicationAudioDeviceIntent()
        route.source = "app:player"
        for dest in ["phones", "default"] {
            route.uid = dest
            _ = try await route.perform()
            expect(devices.route == (dest == "default" ? nil : dest))
        }
        route.source = "app:ignored"
        await fails(route, .unavailable)
        let rate = OrbitSetAudioSampleRateIntent()
        rate.uid = "speakers"; rate.rate = 48000
        _ = try await rate.perform()
        rate.rate = 0
        await fails(rate, .unavailable)

        let toggle = OrbitSetAudioEffectSwitchIntent()
        toggle.source = "output"
        for (key, field) in [(OrbitAudioEffectSwitch.bypass, \OrbitAudioEffectSettings.bypass),
                             (.equalizer, \.eqEnabled), (.metering, \.metering),
                             (.headphones, \.headphoneEnabled), (.pan, \.pan)] {
            toggle.effect = key
            for enabled in [true, false] {
                toggle.enabled = enabled
                _ = try await toggle.perform()
                expect(center.settings[keyPath: field] == enabled)
            }
        }
        let effect = OrbitSetAudioEffectLevelIntent()
        effect.source = "output"
        for (key, field, low, high) in [(OrbitAudioEffectLevel.preamp, \OrbitAudioEffectSettings.preamp, -36.0, 18.0),
                                        (.boost, \.smartBoost, 0, 1), (.overdrive, \.overdrive, 1, 4), (.balance, \.balance, -1, 1)] {
            effect.effect = key
            for value in [low, high] {
                effect.value = value
                _ = try await effect.perform()
                expect(center.settings[keyPath: field] == value)
            }
            for bad in [low - 1, high + 1, .nan] {
                effect.value = bad
                await fails(effect, .invalid)
                expect(center.settings[keyPath: field] == high)
            }
        }
        let eq = OrbitSetAudioEQBandIntent()
        eq.source = "output"
        for band in 1...10 {
            eq.band = band; eq.gain = band.isMultiple(of: 2) ? -24 : 24
            _ = try await eq.perform()
            expect(center.settings.bands[band-1] == eq.gain && center.settings.eqEnabled)
        }
        for bad in [0,11] { eq.band = bad; await fails(eq, .invalid) }
        eq.band = 1; eq.gain = 25
        await fails(eq, .invalid)
        let reset = OrbitResetAudioEQIntent()
        reset.source = "output"
        _ = try await reset.perform()
        expect(center.settings.bands == Array(repeating: 0, count: 10) && center.settings.preamp == 0)
        let meter = OrbitGetAudioMeterIntent()
        meter.source = "output"
        await fails(meter, .unavailable)
        for level: Float in [-1,0,0.25,1,2] {
            center.level = level
            expect(try await meter.perform().value == Double(min(max(0,level),1)))
        }
        center.level = .nan
        await fails(meter, .unavailable)
        let pin = OrbitSetAudioPinIntent()
        pin.source = "app:player"; pin.pinned = true
        _ = try await pin.perform()
        expect(center.pins == ["app:player"])
        center.volumes["app:player"] = nil; pin.pinned = false
        _ = try await pin.perform()
        expect(center.pins.isEmpty)
        pin.source = "output"; pin.pinned = true
        center.pins = (1...12).map(String.init)
        await fails(pin, .invalid)

        let save = OrbitSaveAudioConfigurationIntent()
        let names = OrbitGetAudioConfigurationsIntent()
        let apply = OrbitApplyAudioConfigurationIntent()
        save.name = " Desk "
        _ = try await save.perform()
        for bad in ["desk", " ", String(repeating: "d", count: 81)] { save.name = bad; await fails(save, .invalid) }
        expect(try await names.perform().value == ["Desk"])
        apply.name = " DESK "
        _ = try await apply.perform()
        expect(center.applied == center.configurations.first?.id)
        center.configurations.append((UUID(),"desk"))
        await fails(apply, .unavailable)
        let create = OrbitCreateAudioGroupIntent()
        let groupList = OrbitGetAudioGroupsIntent()
        let member = OrbitSetAudioGroupMemberIntent()
        let select = OrbitSelectAudioGroupIntent()
        create.name = " Studio "
        for invalid in [["phones"],["speakers","missing"],["phones","phones"]] {
            create.uids = invalid
            await fails(create, .invalid)
        }
        create.uids = ["phones","speakers"]
        let id = try await create.perform().value
        expect(id == groups.groups.first?.uid)
        await fails(create, .invalid)
        expect(try await groupList.perform().value == ["Studio"])
        member.name = " STUDIO "; member.uid = "phones"; member.muted = true; member.percent = 43
        _ = try await member.perform()
        expect(groups.groups[0].members[0].muted && groups.groups[0].members[0].level == 0.43)
        member.percent = 101
        await fails(member, .invalid)
        select.name = " studio "
        groups.errors[groups.groups[0].id] = "Unavailable"
        await fails(select, .refused)
        expect(!groups.running)
        groups.errors = [:]
        let pending = Task { try await select.perform() }
        try await Task.sleep(nanoseconds: 75_000_000)
        pending.cancel()
        do { _ = try await pending.value; fatalError("Expected cancellation") }
        catch is CancellationError { expect(!groups.running) }
        devices.outputDevices.append(Device(uid: groups.groups[0].uid))
        devices.refused = true
        await fails(select, .refused)
        expect(!groups.running)
        devices.refused = false
        _ = try await select.perform()
        expect(devices.currentOutputDeviceUID == id && groups.running)
        devices.refused = true
        await fails(select, .refused)
        expect(groups.running)

        // Disabled mixer must block every action, even for valid input.
        AppFeature.enabled = false
        effect.value = 0; eq.gain = 0; volume.percent = 5
        let actions: [any AppIntent] = [sources,volume,read,mute,timer,cancel,list,current,set,route,rate,toggle,
                                        effect,eq,reset,meter,pin,save,names,apply,create,groupList,member,select]
        expect(Set(actions.map { String(describing: type(of: $0)) }).count == 24)
        for action in actions {
            await fails(action, .disabled)
            print("Passed", type(of: action))
        }
        print("All 24 audio actions passed \(checks) checks")
    }
}
