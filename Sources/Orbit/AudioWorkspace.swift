import AudioToolbox
import CoreAudio
import SwiftUI

struct OrbitAudioDevice: Identifiable, Equatable {
  let id: UInt32
  let uid: String
  let name: String
  let isInput: Bool
  var volume: Double?
  var muted: Bool?
  var balance: Double?
  let sampleRate: Double?
}

struct OrbitAudioPreset: Codable, Identifiable, Equatable {
  var id = UUID()
  let name: String
  let output: String?
  let input: String?
  let effects: String?
  let outputVolume: Double?
  let inputVolume: Double?
  let balance: Double?

  var isValid: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 60
      && [output, input, effects].allSatisfy { ($0?.count ?? 0) <= 1024 }
      && [outputVolume, inputVolume, balance].allSatisfy { $0 == nil || ($0!.isFinite && (0...1).contains($0!)) }
  }
}

/// Hardware controls only. Observing devices does not capture the microphone
/// or system audio. Per-app taps are owned by the optional audio companion.
enum OrbitAudioHAL {
  static let system = AudioObjectID(kAudioObjectSystemObject)
  static func address(_ selector: AudioObjectPropertySelector, input: Bool = false,
                      element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector,
      mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput, mElement: element)
  }
  static func read<T>(_ id: UInt32, _ address: AudioObjectPropertyAddress, initial: T) -> T? {
    var property = address, result = initial
    var bytes = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &result) {
      AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, UnsafeMutableRawPointer($0))
    }
    return status == noErr ? result : nil
  }
  static func writable(_ id: UInt32, _ address: AudioObjectPropertyAddress) -> Bool {
    var property = address, result = DarwinBoolean(false)
    return AudioObjectIsPropertySettable(id, &property, &result) == noErr && result.boolValue
  }
  static func write<T>(_ id: UInt32, _ address: AudioObjectPropertyAddress, value: T) -> Bool {
    guard writable(id, address) else { return false }
    var property = address, result = value
    return withUnsafePointer(to: &result) {
      AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(MemoryLayout<T>.size), UnsafeRawPointer($0)) == noErr
    }
  }
  static func string(_ id: UInt32, _ selector: AudioObjectPropertySelector) -> String? {
    var property = AudioDevices.address(selector), value: Unmanaged<CFString>?
    var bytes = UInt32(MemoryLayout<CFString>.size)
    guard AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, &value) == noErr else { return nil }
    return value?.takeRetainedValue() as String?
  }
  static func channels(_ id: UInt32, input: Bool) -> Int {
    var property = address(kAudioDevicePropertyStreamConfiguration, input: input), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr,
          size >= MemoryLayout<AudioBufferList>.size, size <= 65536 else { return 0 }
    let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { memory.deallocate() }
    guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, memory) == noErr else { return 0 }
    return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self))
      .reduce(0) { $0 + Int($1.mNumberChannels) }
  }
  static func volumeAddresses(_ id: UInt32, input: Bool) -> [AudioObjectPropertyAddress] {
    let main = address(kAudioDevicePropertyVolumeScalar, input: input)
    let virtual = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, input: input)
    if writable(id, virtual) { return [virtual] }
    if writable(id, main) { return [main] }
    let count = channels(id, input: input)
    guard (1...64).contains(count) else { return [] }
    let channelProperties = (1...count).map { address(kAudioDevicePropertyVolumeScalar, input: input, element: UInt32($0)) }
    // A partial channel write must never be presented as a master fader.
    return channelProperties.allSatisfy { writable(id, $0) } ? channelProperties : []
  }
  static func device(_ id: UInt32, input: Bool) -> OrbitAudioDevice? {
    guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
    let addresses = volumeAddresses(id, input: input)
    let levels = addresses.compactMap { read(id, $0, initial: Float32(0)) }
      .filter { $0.isFinite && (0...1).contains($0) }
    let mute = address(kAudioDevicePropertyMute, input: input)
    let balance = address(kAudioHardwareServiceDeviceProperty_VirtualMainBalance, input: input)
    let position = writable(id, balance) ? read(id, balance, initial: Float32(0.5)).map(Double.init) : nil
    let rate = read(id, AudioDevices.address(kAudioDevicePropertyNominalSampleRate), initial: Float64(0))
    return OrbitAudioDevice(id: id, uid: uid, name: AudioDevices.name(id), isInput: input,
      volume: !levels.isEmpty && levels.count == addresses.count
        ? Double(levels.reduce(0, +)) / Double(levels.count) : nil,
      muted: writable(id, mute) ? read(id, mute, initial: UInt32(0)).map { $0 != 0 } : nil,
      balance: position.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil },
      sampleRate: rate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
  }
}

@MainActor final class OrbitAudioModel: ObservableObject {
  static let shared = OrbitAudioModel()
  @Published private(set) var outputs = [OrbitAudioDevice]()
  @Published private(set) var inputs = [OrbitAudioDevice]()
  @Published private(set) var outputID: UInt32 = 0
  @Published private(set) var inputID: UInt32 = 0
  @Published private(set) var effectsID: UInt32 = 0
  @Published private(set) var message = ""
  @Published private(set) var presets = [OrbitAudioPreset]()
  private let preferences: UserDefaults
  private var users = 0
  private var pending: DispatchWorkItem?
  private var observations = [(UInt32, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)]()
  var output: OrbitAudioDevice? { outputs.first { $0.id == outputID } }
  var input: OrbitAudioDevice? { inputs.first { $0.id == inputID } }
  var effects: OrbitAudioDevice? { outputs.first { $0.id == effectsID } }

  init(preferences: UserDefaults = .standard) {
    self.preferences = preferences
    if let data = preferences.data(forKey: "audioDevicePresets"), data.count <= 65536,
      let decoded = try? JSONDecoder().decode([OrbitAudioPreset].self, from: data) {
      var ids = Set<UUID>()
      presets = Array(decoded.filter { $0.isValid && ids.insert($0.id).inserted }.prefix(20))
    }
  }
  func start() {
    users += 1
    guard users == 1 else { return }
    reload()
    observeDevices()
  }
  func stop() {
    users = max(0, users - 1)
    guard users == 0 else { return }
    pending?.cancel(); pending = nil
    removeObservers()
  }
  private func removeObservers() {
    for (id, address, block) in observations {
      var address = address
      AudioObjectRemovePropertyListenerBlock(id, &address, .main, block)
    }
    observations.removeAll()
  }
  private func observe(_ id: UInt32, _ address: AudioObjectPropertyAddress) {
    var address = address
    guard AudioObjectHasProperty(id, &address) else { return }
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { @MainActor in self?.scheduleRefresh() }
    }
    if AudioObjectAddPropertyListenerBlock(id, &address, .main, block) == noErr {
      observations.append((id, address, block))
    }
  }
  private func observeDevices() {
    removeObservers()
    for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                     kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
      observe(OrbitAudioHAL.system, AudioDevices.address(selector))
    }
    for device in outputs + inputs {
      for selector in [kAudioDevicePropertyVolumeScalar, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                       kAudioDevicePropertyMute, kAudioHardwareServiceDeviceProperty_VirtualMainBalance] {
        observe(device.id, OrbitAudioHAL.address(selector, input: device.isInput))
      }
      for address in OrbitAudioHAL.volumeAddresses(device.id, input: device.isInput) { observe(device.id, address) }
      observe(device.id, AudioDevices.address(kAudioDevicePropertyNominalSampleRate))
    }
  }
  private func scheduleRefresh() {
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.users > 0 else { return }
      let old = self.outputs.map(\.id) + self.inputs.map(\.id)
      self.reload()
      if old != self.outputs.map(\.id) + self.inputs.map(\.id) { self.observeDevices() }
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
  }
  func reload() {
    outputs = AudioDevices.devices(kAudioDevicePropertyScopeOutput).compactMap { OrbitAudioHAL.device($0, input: false) }
    inputs = AudioDevices.devices(kAudioDevicePropertyScopeInput).compactMap { OrbitAudioHAL.device($0, input: true) }
    outputID = AudioDevices.output; inputID = AudioDevices.input
    effectsID = AudioDevices.integer(OrbitAudioHAL.system, AudioDevices.address(kAudioHardwarePropertyDefaultSystemOutputDevice)) ?? 0
  }
  func select(_ id: UInt32, selector: AudioObjectPropertySelector) {
    let input = selector == kAudioHardwarePropertyDefaultInputDevice
    guard let target = (input ? inputs : outputs).first(where: { $0.id == id }),
      OrbitAudioHAL.string(id, kAudioDevicePropertyDeviceUID) == target.uid else { return }
    message = AudioDevices.set(OrbitAudioHAL.system, AudioDevices.address(selector), id) ? "" : "This device could not be selected."
    reload()
  }
  func volume(_ value: Double, device: OrbitAudioDevice) {
    guard value.isFinite, (0...1).contains(value),
      OrbitAudioHAL.string(device.id, kAudioDevicePropertyDeviceUID) == device.uid else { return }
    guard device.volume != nil else {
      message = "Volume is unavailable on this device."
      return
    }
    let addresses = OrbitAudioHAL.volumeAddresses(device.id, input: device.isInput)
    let results = addresses.map { OrbitAudioHAL.write(device.id, $0, value: Float32(value)) }
    let success = !results.isEmpty && results.allSatisfy { $0 }
    if success { update(device) { $0.volume = value } }
    message = success ? "" : "Volume is controlled by this device’s hardware."
    scheduleRefresh()
  }
  func mute(_ device: OrbitAudioDevice) {
    guard let muted = device.muted, OrbitAudioHAL.string(device.id, kAudioDevicePropertyDeviceUID) == device.uid else { return }
    let success = OrbitAudioHAL.write(device.id, OrbitAudioHAL.address(kAudioDevicePropertyMute, input: device.isInput),
      value: UInt32(muted ? 0 : 1))
    if success { update(device) { $0.muted = !muted } }
    message = success ? "" : "This device does not support mute."
    scheduleRefresh()
  }
  func balance(_ value: Double, device: OrbitAudioDevice) {
    guard value.isFinite, (0...1).contains(value),
      OrbitAudioHAL.string(device.id, kAudioDevicePropertyDeviceUID) == device.uid else { return }
    let success = OrbitAudioHAL.write(device.id, OrbitAudioHAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainBalance),
      value: Float32(value))
    if success { update(device) { $0.balance = value } }
    message = success ? "" : "Balance is unavailable on this device."
    scheduleRefresh()
  }
  private func update(_ device: OrbitAudioDevice, change: (inout OrbitAudioDevice) -> Void) {
    if device.isInput, let index = inputs.firstIndex(where: { $0.id == device.id && $0.uid == device.uid }) {
      change(&inputs[index])
    } else if !device.isInput, let index = outputs.firstIndex(where: { $0.id == device.id && $0.uid == device.uid }) {
      change(&outputs[index])
    }
  }
  func savePreset(_ name: String) {
    guard presets.count < 20 else { message = "Remove a saved setup before adding another."; return }
    let preset = OrbitAudioPreset(name: name.trimmingCharacters(in: .whitespacesAndNewlines), output: output?.uid,
      input: input?.uid, effects: effects?.uid, outputVolume: output?.volume, inputVolume: input?.volume, balance: output?.balance)
    guard preset.isValid else { return }
    presets.append(preset); savePresets()
  }
  func removePreset(_ id: UUID) { presets.removeAll { $0.id == id }; savePresets() }
  private func savePresets() {
    if let data = try? JSONEncoder().encode(presets) { preferences.set(data, forKey: "audioDevicePresets") }
  }
  /// Validate every destination before changing anything. A disconnected
  /// headset must not redirect a saved call setup to the speakers.
  func apply(_ preset: OrbitAudioPreset) {
    guard preset.isValid else { return }
    reload()
    guard preset.output == nil || outputs.contains(where: { $0.uid == preset.output }),
          preset.input == nil || inputs.contains(where: { $0.uid == preset.input }),
          preset.effects == nil || outputs.contains(where: { $0.uid == preset.effects }) else {
      message = "Connect the saved devices before applying this setup."; return
    }
    var failed = false
    for (uid, selector, devices) in [(preset.output, kAudioHardwarePropertyDefaultOutputDevice, outputs),
      (preset.input, kAudioHardwarePropertyDefaultInputDevice, inputs),
      (preset.effects, kAudioHardwarePropertyDefaultSystemOutputDevice, outputs)] {
      if let uid, let device = devices.first(where: { $0.uid == uid }) {
        if !AudioDevices.set(OrbitAudioHAL.system, AudioDevices.address(selector), device.id) { failed = true }
      }
    }
    // Do not apply levels to the old default after a refused device change.
    reload()
    if preset.output != nil && output?.uid != preset.output { failed = true }
    if preset.input != nil && input?.uid != preset.input { failed = true }
    if preset.effects != nil && effects?.uid != preset.effects { failed = true }
    if output?.uid == preset.output, let device = output {
      if let level = preset.outputVolume { volume(level, device: device); failed = failed || !message.isEmpty }
      if let position = preset.balance { balance(position, device: device); failed = failed || !message.isEmpty }
    }
    if input?.uid == preset.input, let device = input, let level = preset.inputVolume {
      volume(level, device: device); failed = failed || !message.isEmpty
    }
    message = failed ? "Some hardware settings could not be applied. Check the device controls." : "Applied “\(preset.name)”."
  }
}

struct OrbitAudioView: View {
  @ObservedObject private var audio = OrbitAudioModel.shared
  @ObservedObject private var utilities = OrbitUtilities.shared
  @State private var presetName = ""
  @State private var advanced = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Label("Audio", systemImage: "slider.vertical.3").font(.headline)
          Spacer()
          Button { advanced.toggle() } label: { Image(systemName: "slider.horizontal.3") }
            .help("Device balance and saved setups").accessibilityLabel("Audio settings")
        }
        devicePicker("Output", devices: audio.outputs, selected: audio.outputID, selector: kAudioHardwarePropertyDefaultOutputDevice)
        if let device = audio.output { level(device) }
        devicePicker("Microphone", devices: audio.inputs, selected: audio.inputID, selector: kAudioHardwarePropertyDefaultInputDevice)
        if let device = audio.input { level(device) }
        if advanced {
          devicePicker("Sound effects", devices: audio.outputs, selected: audio.effectsID, selector: kAudioHardwarePropertyDefaultSystemOutputDevice)
          if let device = audio.output {
            if let balance = device.balance {
              HStack {
                Text("L"); Slider(value: Binding(get: { audio.output?.balance ?? balance }, set: { audio.balance($0, device: device) }), in: 0...1)
                  .accessibilityLabel("Output stereo balance")
                Text("R")
                Button("Centre") { audio.balance(0.5, device: device) }
              }.font(.caption)
            }
            if let rate = device.sampleRate { Text("\(rate / 1000, specifier: "%.1f") kHz").font(.caption).foregroundStyle(secondaryInk) }
          }
          HStack {
            TextField("Save device setup as…", text: $presetName).textFieldStyle(.roundedBorder)
            Button("Save") { audio.savePreset(presetName); presetName = "" }
              .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || presetName.count > 60)
          }
          ForEach(audio.presets) { preset in
            HStack {
              Button(preset.name) { audio.apply(preset) }
              Spacer()
              Button { audio.removePreset(preset.id) } label: { Image(systemName: "trash") }
                .accessibilityLabel("Remove setup " + preset.name)
            }
          }
        }
        Divider()
        if let request = utilities.restartRequest, request.route == "audio" {
          UtilitiesRestartNotice(utilities: utilities, request: request)
        } else {
          Button { utilities.openAudio() } label: {
            Label("Open audio workspace", systemImage: "waveform").frame(maxWidth: .infinity)
          }.buttonStyle(Chip())
        }
        Text(utilities.bundle == nil ? "Per-app audio is available in the Utilities integration build." : "Control app volumes, effects, output groups and audio setups. Audio capture permission is requested there when needed.")
          .font(.caption2).foregroundStyle(secondaryInk)
        if !audio.message.isEmpty { Text(audio.message).font(.caption).foregroundStyle(peach).accessibilityAddTraits(.updatesFrequently) }
        if !utilities.error.isEmpty { Text(utilities.error).font(.caption).foregroundStyle(peach) }
      }
    }.onAppear { audio.start() }.onDisappear { audio.stop() }
      .tint(peach).font(.system(size: 12))
  }
  private func devicePicker(_ title: String, devices: [OrbitAudioDevice], selected: UInt32,
                            selector: AudioObjectPropertySelector) -> some View {
    HStack {
      Text(title).foregroundStyle(secondaryInk)
      Spacer(minLength: 6)
      Picker(title, selection: Binding(get: { selected }, set: { audio.select($0, selector: selector) })) {
        if devices.isEmpty { Text("No device").tag(UInt32(0)) }
        else if !devices.contains(where: { $0.id == selected }) { Text("Device unavailable").tag(selected) }
        ForEach(devices) { Text($0.name).tag($0.id) }
      }.labelsHidden().frame(maxWidth: 240).disabled(devices.isEmpty)
    }
  }
  private func level(_ device: OrbitAudioDevice) -> some View {
    HStack(spacing: 8) {
      if let muted = device.muted {
        Button { audio.mute(device) } label: {
          Image(systemName: device.isInput ? (muted ? "mic.slash" : "mic") : (muted ? "speaker.slash" : "speaker.wave.2"))
        }.accessibilityLabel((muted ? "Unmute " : "Mute ") + device.name)
      }
      if let volume = device.volume {
        Slider(value: Binding(get: { (device.isInput ? audio.input?.volume : audio.output?.volume) ?? volume },
          set: { audio.volume($0, device: device) }), in: 0...1)
          .accessibilityLabel(device.name + " volume")
        Text("\(Int((volume * 100).rounded()))%").monospacedDigit().frame(width: 36)
      } else {
        Text("Use this device’s volume controls").font(.caption).foregroundStyle(secondaryInk)
      }
    }
  }
}
