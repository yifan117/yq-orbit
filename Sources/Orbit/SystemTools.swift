import AudioToolbox
import CoreAudio
import IOKit.hid
import IOKit.ps
import SwiftUI

enum AudioDevices {
  static func address(
    _ key: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> AudioObjectPropertyAddress {
    .init(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }
  static let system = AudioObjectID(kAudioObjectSystemObject)
  static func integer(_ device: AudioObjectID, _ property: AudioObjectPropertyAddress) -> UInt32? {
    var p = property
    var size: UInt32 = 4
    var value: UInt32 = 0
    guard AudioObjectGetPropertyData(device, &p, 0, nil, &size, &value) == noErr else { return nil }
    return value
  }
  static func set(
    _ device: AudioObjectID, _ property: AudioObjectPropertyAddress, _ newValue: UInt32
  ) -> Bool {
    var p = property
    var value = newValue
    return AudioObjectSetPropertyData(device, &p, 0, nil, 4, &value) == noErr
  }
  static var output: UInt32 {
    integer(system, address(kAudioHardwarePropertyDefaultOutputDevice)) ?? 0
  }
  static var input: UInt32 {
    integer(system, address(kAudioHardwarePropertyDefaultInputDevice)) ?? 0
  }
  static var mute: AudioObjectPropertyAddress {
    address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput)
  }
  static func name(_ id: AudioObjectID) -> String {
    var p = address(kAudioObjectPropertyName)
    var size = UInt32(MemoryLayout<CFString>.size)
    var ref: Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(id, &p, 0, nil, &size, &ref) == noErr,
      let name = ref?.takeRetainedValue()
    else { return "Unknown device" }
    return name as String
  }
  static func devices(_ scope: AudioObjectPropertyScope) -> [UInt32] {
    var p = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &p, 0, nil, &size) == noErr, size > 0 else {
      return []
    }
    var ids = [UInt32](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(system, &p, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.filter { id in
      var query = address(kAudioDevicePropertyStreams, scope)
      var n: UInt32 = 0
      return AudioObjectGetPropertyDataSize(id, &query, 0, nil, &n) == noErr && n > 0
    }
  }
  static var level: Int? {
    let id = output
    if integer(id, address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)) == 1 {
      return 0
    }
    var p = address(
      kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    var size: UInt32 = 4
    var value: Float = 0
    guard AudioObjectGetPropertyData(id, &p, 0, nil, &size, &value) == noErr, value.isFinite else {
      return nil
    }
    return Int((max(0, min(1, value)) * 100).rounded())
  }
}

struct AudioView: View {
  @State var outputs = [UInt32]()
  @State var selected: UInt32 = 0
  @State var message = ""
  @State var inputs = [UInt32]()
  @State var muted = Set<UInt32>()
  func reload() {
    outputs = AudioDevices.devices(kAudioDevicePropertyScopeOutput)
    selected = AudioDevices.output
    inputs = AudioDevices.devices(kAudioDevicePropertyScopeInput)
    muted = Set(inputs.filter { AudioDevices.integer($0, AudioDevices.mute) == 1 })
  }
  func mute(_ devices: [UInt32], _ flag: Bool) {
    let failed = devices.filter { !AudioDevices.set($0, AudioDevices.mute, flag ? 1 : 0) }
    message =
      failed.isEmpty
      ? "" : "Mute unsupported on " + failed.map(AudioDevices.name).joined(separator: ", ")
    reload()
  }
  var body: some View {
    ScrollView {
      HStack {
        Text("Audio output").foregroundStyle(secondaryInk)
        Spacer()
        Button("Refresh") { reload() }
      }
      ForEach(outputs, id: \.self) { id in
        Button {
          message =
            AudioDevices.set(
              AudioDevices.system, AudioDevices.address(kAudioHardwarePropertyDefaultOutputDevice),
              id) ? "" : "Couldn’t switch output"
          reload()
        } label: {
          Label(
            AudioDevices.name(id), systemImage: selected == id ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(Chip(selected: selected == id))
      }
      HStack {
        Text("Microphones").foregroundStyle(secondaryInk)
        Spacer()
        Button("Mute all inputs") { mute(inputs, true) }.foregroundStyle(peach)
      }.padding(.top, 8)
      Text(message).font(.caption).foregroundStyle(peach)
      ForEach(inputs, id: \.self) { id in
        HStack {
          Text(AudioDevices.name(id))
          Spacer()
          Button(muted.contains(id) ? "Unmute" : "Mute") { mute([id], !muted.contains(id)) }
            .foregroundStyle(peach)
        }
      }
    }.onAppear { reload() }
  }
}

struct SystemSample {
  let time = ProcessInfo.processInfo.systemUptime
  var idle: UInt64 = 0, total: UInt64 = 0, memory: Double?
  var interfaces = [String: (incoming: UInt64, outgoing: UInt64)]()
  init() {
    var cpu = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / 4)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    let cpuStatus = withUnsafeMutablePointer(to: &cpu) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
      }
    }
    if cpuStatus == KERN_SUCCESS {
      let t = cpu.cpu_ticks
      idle = UInt64(t.2)
      total = UInt64(t.0) + UInt64(t.1) + idle + UInt64(t.3)
    }
    var vm = vm_statistics64()
    count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
    let vmStatus = withUnsafeMutablePointer(to: &vm) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics64(host, HOST_VM_INFO64, $0, &count)
      }
    }
    if vmStatus == KERN_SUCCESS {
      memory =
        (Double(vm.active_count) + Double(vm.wire_count) + Double(vm.compressor_page_count))
        * Double(vm_kernel_page_size) / 1_073_741_824
    }
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return }
    defer { freeifaddrs(first) }
    var cursor = first
    while let node = cursor?.pointee {
      cursor = node.ifa_next
      guard node.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
        String(cString: node.ifa_name).hasPrefix("en"),
        let stats = node.ifa_data?.assumingMemoryBound(to: if_data.self).pointee
      else { continue }
      interfaces[String(cString: node.ifa_name)] = (
        UInt64(stats.ifi_ibytes), UInt64(stats.ifi_obytes)
      )
    }
  }

  func cpu(since prior: Self?) -> Double? {
    guard let prior, prior.total > 0, total > prior.total, idle >= prior.idle,
      idle - prior.idle <= total - prior.total
    else { return nil }
    return 100 * (1 - Double(idle - prior.idle) / Double(total - prior.total))
  }

  func rates(since prior: Self?) -> (download: Int64, upload: Int64)? {
    guard let prior, !interfaces.isEmpty, interfaces.keys == prior.interfaces.keys,
      time - prior.time > 0.01
    else { return nil }
    var down: UInt64 = 0
    var up: UInt64 = 0
    for (name, bytes) in interfaces {
      // Skip a reset/wrap interval instead of reporting a false idle or traffic spike.
      guard let old = prior.interfaces[name], bytes.incoming >= old.incoming,
        bytes.outgoing >= old.outgoing
      else { return nil }
      down += bytes.incoming - old.incoming
      up += bytes.outgoing - old.outgoing
    }
    let dt = time - prior.time
    return (Int64(Double(down) / dt), Int64(Double(up) / dt))
  }
}

struct StatsView: View {
  @State var prev: SystemSample?
  @State var current: SystemSample?
  var body: some View {
    let rates = current?.rates(since: prev)
    VStack(spacing: 14) {
      row("CPU", current?.cpu(since: prev).map { String(format: "%.1f%%", $0) } ?? "—")
      row(
        "Active, wired & compressed RAM",
        current?.memory.map { String(format: "%.2f GiB", $0) } ?? "—")
      row("Download", rate(rates?.download))
      row("Upload", rate(rates?.upload))
      Text(
        prev == nil
          ? "Taking the first reading…" : "Physical network interfaces · updates once a second"
      ).font(.caption).foregroundStyle(
        secondaryInk)
    }.monospacedDigit().task {
      prev = nil
      current = SystemSample()
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { break }
        prev = current
        current = SystemSample()
      }
    }
  }
  func row(_ name: String, _ value: String) -> some View {
    HStack {
      Text(name)
      Spacer()
      Text(value).font(.headline).foregroundStyle(peach)
    }
  }
  func rate(_ bytes: Int64?) -> String {
    guard let bytes else { return "—" }
    guard bytes > 0 else { return "0 B/s" }
    return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + "/s"
  }
}

enum Batteries {
  static func read() -> [String: Int] {
    var levels = [String: Int]()
    if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    {
      for source in sources {
        guard
          let item = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
            as? [String: Any],
          let n = item["Current Capacity"] as? Int, let max = item["Max Capacity"] as? Int, max > 0
        else { continue }
        levels[
          item["Type"] as? String == "InternalBattery"
            ? "Mac" : (item["Name"] as? String ?? "Accessory")] = 100 * n / max
      }
    }
    for kind in [
      "AppleDeviceManagementHIDEventService", "AppleSmartBatteryManager", "AppleHSBluetoothDevice",
      "IOBluetoothDevice",
    ] {
      var iterator: io_iterator_t = 0
      guard
        IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kind), &iterator)
          == KERN_SUCCESS
      else { continue }
      defer { IOObjectRelease(iterator) }
      while true {
        let device = IOIteratorNext(iterator)
        if device == 0 { break }
        defer { IOObjectRelease(device) }
        func value(_ key: String) -> Any? {
          IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        }
        guard let name = (value("Product") ?? value("Name")) as? String else { continue }
        for (key, suffix) in [
          ("BatteryPercent", ""), ("BatteryPercentLeft", " L"), ("BatteryPercentRight", " R"),
          ("BatteryPercentCase", " case"),
        ] {
          if let percent = value(key) as? Int, (0...100).contains(percent) {
            levels[name + suffix] = percent
          }
        }
      }
    }
    return levels
  }
  static var drives: [URL] {
    let key = URLResourceKey.volumeIsInternalKey
    return
      (FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: [key, .volumeIsLocalKey], options: .skipHiddenVolumes) ?? [])
      .filter {
        guard let v = try? $0.resourceValues(forKeys: [key, .volumeIsLocalKey]) else {
          return false
        }
        return v.volumeIsInternal == false && v.volumeIsLocal == true
          && $0.path.hasPrefix("/Volumes/")
      }
  }
}

struct DevicesView: View {
  @State var levels = [String: Int]()
  @State var drives = [URL]()
  @State var message = ""
  var body: some View {
    ScrollView {
      HStack {
        Text("Reported batteries").foregroundStyle(secondaryInk)
        Spacer()
        Button("Manage Bluetooth…") {
          NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
        }.foregroundStyle(peach)
      }
      if levels.isEmpty { Text("No battery readings available").foregroundStyle(secondaryInk) }
      ForEach(levels.keys.sorted(), id: \.self) { name in
        HStack {
          Text(name)
          Spacer()
          if let level = levels[name] { Text("\(level)%").foregroundStyle(peach) }
        }.padding(6)
      }
      Divider()
      ForEach(drives, id: \.self) { url in
        HStack {
          Text(url.lastPathComponent)
          Spacer()
          Button("Eject") {
            do {
              try NSWorkspace.shared.unmountAndEjectDevice(at: url)
              drives = Batteries.drives
            } catch { message = error.localizedDescription }
          }.foregroundStyle(peach)
        }
      }
      Text(message)
    }.task {
      while !Task.isCancelled {
        levels = Batteries.read()
        drives = Batteries.drives
        do { try await Task.sleep(for: .seconds(10)) } catch { break }
      }
    }
  }
}
