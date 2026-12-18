import Darwin
import Foundation

/// Serialise competing starts of the customer app, including during a Sparkle relaunch.
/// Keep the file in place. The kernel releases the lock when the last descriptor closes.
final class LaunchLock {
  private let descriptor: Int32

  init?(file: URL) {
    let fd = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
    if fd >= 0, flock(fd, LOCK_EX | LOCK_NB) != 0 {
      let busy = errno == EWOULDBLOCK
      close(fd)
      if busy { return nil }
      descriptor = -1
    } else {
      descriptor = fd
    }
    // A filesystem error shouldn't prevent the user opening Orbit.
  }

  deinit {
    if descriptor >= 0 { close(descriptor) }
  }
}
