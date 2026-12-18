import Foundation

// One bounded, cancellable stdio channel per account check. Protocol
// messages may contain private account data and must never be logged.
final class UsagePipe {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private var buffer = Data()

  func start(_ executable: URL, arguments: [String],
             environment: [String: String] = ProcessInfo.processInfo.environment) throws {
    process.executableURL = executable
    process.currentDirectoryURL = URL(fileURLWithPath: "/")
    process.arguments = arguments
    // npm installations can require Node even when Orbit starts from Finder.
    var environment = environment
    environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
    process.environment = environment
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
  }

  func close() {
    try? input.fileHandleForWriting.close()
    try? output.fileHandleForReading.close()
    if process.isRunning { process.terminate() }
  }

  func write(_ message: [String: Any]) throws {
    try Task.checkCancellation()
    var data = try JSONSerialization.data(withJSONObject: message)
    data.append(10)
    try input.fileHandleForWriting.write(contentsOf: data)
  }

  func receive(until deadline: DispatchTime, match: (Data) -> Bool) throws -> Data {
    var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    var bytes = [UInt8](repeating: 0, count: 16_384)
    while DispatchTime.now() < deadline {
      try Task.checkCancellation()
      if let newline = buffer.firstIndex(of: 10) {
        let line = Data(buffer[..<newline])
        buffer.removeSubrange(...newline)
        if match(line) { return line }
        continue
      }
      guard buffer.count < 2_000_000 else { throw CodexIssue.failed }
      let ready = poll(&descriptor, 1, 200)
      if ready == 0 || (ready == -1 && errno == EINTR) { continue }
      guard ready > 0 else { throw CodexIssue.failed }
      let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
      guard count > 0 else { throw CodexIssue.failed }
      buffer.append(contentsOf: bytes.prefix(count))
    }
    throw CodexIssue.timeout
  }
}
