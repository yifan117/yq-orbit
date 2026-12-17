import Foundation

/// Track directory changes off the UI thread. Only new, unsettled files need a retry.
struct FolderChanges {
  var known: Set<URL>?
  private(set) var waiting = [URL: Int]()
  let screenshots: Bool

  mutating func accept(_ urls: [URL]) {
    let next = Set(urls.filter(Notice.finished))
    defer { known = next }
    guard let known else { return }
    waiting = waiting.filter { next.contains($0.key) }
    for url in next.subtracting(known) {
      if screenshots {
        let name = url.lastPathComponent.lowercased()
        guard name.hasPrefix("screenshot") || name.hasPrefix("screen shot") else { continue }
      }
      waiting[url] = -1
    }
  }

  mutating func settled(at now: Date, metadata: (URL) -> (Int, Date)?) -> [URL] {
    var result = [URL]()
    for (file, last) in waiting {
      guard let (size, modified) = metadata(file) else {
        waiting[file] = nil
        continue
      }
      if last == size && now.timeIntervalSince(modified) >= 3 {
        waiting[file] = nil
        result.append(file)
      } else {
        waiting[file] = size
      }
    }
    return result.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }
}

final class FolderMonitor: @unchecked Sendable {
  // All mutable state is confined to this serial queue.
  private let queue = DispatchQueue(label: "Orbit.FolderMonitor", qos: .utility)
  private let root: URL
  private var changes: FolderChanges
  private var source: DispatchSourceFileSystemObject?
  private var rescan: DispatchWorkItem?
  private var retry: DispatchWorkItem?
  private let deliver: @MainActor (FolderMonitor, [URL]) -> Void
  init(root: URL, screenshots: Bool, deliver: @escaping @MainActor (FolderMonitor, [URL]) -> Void) {
    self.root = root
    changes = FolderChanges(screenshots: screenshots)
    self.deliver = deliver
  }

  func start() {
    queue.async { [weak self] in
      guard let self, self.source == nil else { return }
      let fd = open(self.root.path, O_EVTONLY | O_CLOEXEC)
      guard fd >= 0 else {
        self.publish([])
        return
      }
      let watcher = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: self.queue)
      watcher.setCancelHandler { close(fd) }
      watcher.setEventHandler { [weak self] in
        guard let self, let events = self.source?.data else { return }
        guard events.intersection([.delete, .rename, .revoke]).isEmpty else {
          self.invalidate()
          self.publish([])
          return
        }
        // Coalesce bursts but never postpone the scan indefinitely.
        guard self.rescan == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        self.rescan = work
        self.queue.asyncAfter(deadline: .now() + 0.25, execute: work)
      }
      self.source = watcher
      watcher.resume()
      self.scan()
    }
  }
  func stop() { queue.async { self.invalidate() } }
  private func invalidate() {
    rescan?.cancel()
    retry?.cancel()
    source?.cancel()
    source = nil
  }
  private func scan() {
    rescan = nil
    guard source != nil else { return }
    guard
      let entries = try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [], options: .skipsHiddenFiles)
    else {
      invalidate()
      publish([])
      return
    }
    changes.accept(entries)
    check()
  }
  private func check() {
    guard source != nil else { return }
    let files = changes.settled(at: Date()) { file in
      var url = file
      url.removeAllCachedResourceValues()
      guard
        let info = try? url.resourceValues(forKeys: [
          .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
        ]),
        info.isRegularFile == true, let bytes = info.fileSize,
        let date = info.contentModificationDate
      else { return nil }
      return (bytes, date)
    }
    if !files.isEmpty { publish(files) }
    guard !changes.waiting.isEmpty, retry == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      self?.retry = nil
      self?.check()
    }
    retry = work
    queue.asyncAfter(deadline: .now() + 2, execute: work)
  }
  private func publish(_ files: [URL]) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.deliver(self, files)
    }
  }
}
