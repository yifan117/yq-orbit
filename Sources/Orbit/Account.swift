import Combine
import Security
import SwiftUI

struct AccountReply: Decodable {
  var email: String?
  var token: String?
  var challenge: String?
  var ok: Bool?
  var lease: SignedLease?
}

enum AccountFailure: Error {
  case status(Int)
  case invalid
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

enum AccountAPI {
  static func validSecret(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  static let transport: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForResource = 24
    return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
  }()

  static let service = URL(string: "https://account.getorbitmac.com/v1/")!
  static let product = "orbit-macos"
  static let suggestionsURL = URL(string: "https://account.getorbitmac.com/#suggestions")!
  // Keep feedback credentials separate from the customer build’s purchase gate.
  #if DEBUG || ORBIT_PRIVATE_BETA
    static let scope = product + ":suggestions"
  #else
    static let scope = product
  #endif

  static func post(_ action: String, _ data: [String: String], _ token: String?) async throws
    -> AccountReply
  {
    var request = URLRequest(url: service.appendingPathComponent(action))
    request.httpMethod = "POST"
    request.setValue(scope, forHTTPHeaderField: "X-Orbit-App")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let token {
      guard validSecret(token) else { throw AccountFailure.invalid }
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    }
    request.httpBody = try JSONEncoder().encode(data)
    let (bytes, response) = try await transport.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw AccountFailure.invalid }
    guard http.statusCode == 200 else { throw AccountFailure.status(http.statusCode) }
    guard http.url == request.url, http.mimeType == "application/json",
      http.expectedContentLength <= 4096
    else { throw AccountFailure.invalid }
    var body = Data()
    for try await byte in bytes {
      guard body.count < 4096 else { throw AccountFailure.invalid }
      body.append(byte)
    }
    return try JSONDecoder().decode(AccountReply.self, from: body)
  }
}

// Keychain can block for the entire lifetime of a system authentication prompt.
// Use a serial queue so prompts never block the notch or Swift's cooperative pool.
enum KeychainIO {
  private static let queue = DispatchQueue(label: "Orbit.session.keychain", qos: .userInitiated)

  static func perform<T: Sendable>(_ operation: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume(returning: operation()) }
    }
  }
}

private enum SessionKey {
  // Prevent a failed Keychain removal from signing the user back in.
  private static let signedOut = "orbitSessionSignedOut"
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      // Preserve the Keychain entry used by previous betas across the domain change.
      kSecAttrService as String: "com.yqsoftwaresolutions.orbit.session",
      kSecAttrAccount as String: MacLicence.current == nil ? "mac" : "licensed-mac-v1",
    ]
  }
  static func load() async -> String? {
    guard !UserDefaults.standard.bool(forKey: signedOut) else { return nil }
    return await KeychainIO.perform { readToken() }
  }
  private static func readToken() -> String? {
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }
  static func save(_ token: String?) async -> Bool {
    UserDefaults.standard.set(true, forKey: signedOut)
    return await KeychainIO.perform { writeToken(token) }
  }
  private static func writeToken(_ token: String?) -> Bool {
    guard let token else {
      return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query as CFDictionary))
    }
    var q = query
    q[kSecValueData as String] = Data(token.utf8)
    q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    var result = SecItemAdd(q as CFDictionary, nil)
    if result == errSecDuplicateItem {
      result = SecItemUpdate(
        query as CFDictionary, [kSecValueData as String: Data(token.utf8)] as CFDictionary)
    }
    if result == errSecSuccess { UserDefaults.standard.removeObject(forKey: signedOut) }
    return result == errSecSuccess
  }
}

@MainActor final class OrbitAccount: ObservableObject {
  static let shared: OrbitAccount = {
    #if DEBUG
      if CommandLine.arguments.contains("--screenshots") {
        return OrbitAccount(
          call: { _, _, _ in AccountReply(email: "alex@example.com") },
          load: { String(repeating: "a", count: 64) }, save: { _ in false })
      }
      if CommandLine.arguments.contains("--audit-ui")
        || CommandLine.arguments.contains("--smoke-test")
      {
        return OrbitAccount(
          call: { _, _, _ in throw AccountFailure.invalid },
          load: { nil }, save: { _ in false })
      }
    #endif
    return OrbitAccount()
  }()
  typealias Call = (String, [String: String], String?) async throws -> AccountReply
  private let call: Call
  private let load: @MainActor () async -> String?
  private let save: @MainActor (String?) async -> Bool
  private var token: String?
  var updateTicket: String? {
    guard member != nil, let token, let licence else { return nil }
    return licence.verify(cached, token: token, now: now())?.updateTicket
  }
  private let licence: MacLicence?
  private let now: () -> Date
  private var cached: SignedLease?
  private var refreshTask: Task<Void, Never>?
  private var nextCheck = Date.distantPast
  var macLabel: String? { licence.map { String($0.mac.prefix(8)).uppercased() } }
  @Published private(set) var offlineUntil: Date?
  private var restored = false
  private var lastCode: Date?
  @Published var email = ""
  @Published var code = ""
  @Published var draft = "" {
    didSet {
      if draft != oldValue && !busy && member != nil { notice = "" }
    }
  }
  @Published private(set) var challenge: String?
  @Published private(set) var member: String?
  @Published private(set) var busy = false
  @Published private(set) var notice = ""

  init(
    licence: MacLicence? = .current,
    now: @escaping () -> Date = Date.init,
    call: @escaping Call = AccountAPI.post,
    load: @escaping @MainActor () async -> String? = SessionKey.load,
    save: @escaping @MainActor (String?) async -> Bool = SessionKey.save
  ) {
    self.licence = licence
    self.now = now
    self.call = call
    self.load = load
    self.save = save
  }
  func reset() {
    code = ""
    challenge = nil
    notice = ""
  }
  private func clear() async {
    reset()
    draft = ""
    refreshTask?.cancel()
    refreshTask = nil
    offlineUntil = nil
    cached = nil
    token = nil
    member = nil
    email = ""
    _ = await save(nil)
  }
  func restore() async {
    guard !restored, !busy else { return }
    restored = true
    busy = true
    defer { busy = false }
    if let value = await load() {
      let restoredToken: String
      if licence != nil {
        guard let saved = try? JSONDecoder().decode(MacLicence.Saved.self, from: Data(value.utf8))
        else {
          await clear()
          return
        }
        restoredToken = saved.token
        cached = saved.lease
      } else {
        restoredToken = value
      }
      guard AccountAPI.validSecret(restoredToken) else {
        await clear()
        return
      }
      token = restoredToken
      await perform("session")
    }
  }
  func run(_ action: String) async {
    guard !busy else { return }
    busy = true
    notice = ""
    defer { busy = false }
    await perform(action)
  }
  private func request(_ action: String, _ fields: [String: String], _ token: String?) async throws
    -> AccountReply
  {
    var body = fields
    if let licence, ["session", "verify", "suggest"].contains(action) {
      guard AccountAPI.validSecret(licence.mac) else { throw AccountFailure.invalid }
      body["mac"] = licence.mac
      if action == "verify" { body["activation"] = "permanent" }
    }
    return try await call(action, body, token)
  }

  private func accept(_ reply: AccountReply, token value: String, buyer: String) async throws {
    var encoded = value
    if let licence {
      guard let lease = reply.lease,
        let claims = licence.verify(lease, token: value, now: now()), claims.email == buyer
      else { throw AccountFailure.invalid }
      let saved = MacLicence.Saved(token: value, lease: lease)
      encoded = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
      cached = lease
      offlineUntil = nil
    }
    let needsSave = licence != nil || token != value
    token = value
    if needsSave, !(await save(encoded)) {
      notice = "Keychain unavailable. Sign in again next time."
    }
    member = buyer
    if licence != nil { scheduleCheck(after: 6 * 3600) }
  }

  private func scheduleCheck(after seconds: TimeInterval) {
    nextCheck = now().addingTimeInterval(seconds)
    refreshTask?.cancel()
    refreshTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(max(1, seconds))) } catch { return }
      await self?.checkIfDue()
    }
  }

  func checkIfDue() async {
    guard licence != nil, member != nil else { return }
    // Re-arm if the wall clock moved backwards during a scheduled sleep.
    if now() < nextCheck {
      scheduleCheck(after: min(6 * 3600, nextCheck.timeIntervalSince(now())))
      return
    }
    if busy {
      scheduleCheck(after: 15)
      return
    }
    await run("session")
  }

  private func unavailable(_ message: String) async {
    guard let licence else {
      notice = message
      return
    }
    if let token, let claims = licence.verify(cached, token: token, now: now()) {
      let expiry = Date(timeIntervalSince1970: TimeInterval(claims.expires))
      offlineUntil = expiry
      member = claims.email
      scheduleCheck(after: min(3600, expiry.timeIntervalSince(now())))
    } else {
      let running = member != nil
      notice = "Connect to the internet and sign in to verify this Mac."
      if running { stopCustomerApp() }
    }
  }

  private func stopCustomerApp() {
    guard MacLicence.current != nil else { return }
    #if !DEBUG && !ORBIT_PRIVATE_BETA
      let alert = NSAlert()
      alert.messageText = "Sign in again to continue"
      alert.informativeText = notice + " Reopen Orbit to sign in."
      alert.addButton(withTitle: "Quit Orbit")
      // Access has ended. Keep the required quit decision in front of the notch.
      (NSApp.delegate as? OrbitDelegate)?.prepareForModalWindow()
      alert.window.level = .floating
      alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      NSApp.activate(ignoringOtherApps: true)
      alert.runModal()
      NSApp.terminate(nil)
    #endif
  }

  private func perform(_ action: String) async {
    if action == "logout" {
      let current = token
      await clear()
      // Local sign-out must succeed even if the network is unavailable.
      if let current {
        let response = try? await call(action, [:], current)
        if response?.ok != true {
          notice = "Signed out locally. Server sign-out couldn’t be confirmed."
        }
      }
      #if !DEBUG && !ORBIT_PRIVATE_BETA
        if MacLicence.current != nil { NSApp.terminate(nil) }
      #endif
      return
    }
    do {
      switch action {
      case "code":
        guard lastCode.map({ Date().timeIntervalSince($0) >= 60 }) ?? true else {
          notice = "Wait a minute before requesting another code."
          return
        }
        email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply = try await call(action, ["email": email], nil)
        guard let id = reply.challenge, AccountAPI.validSecret(id) else {
          throw AccountFailure.invalid
        }
        lastCode = Date()
        challenge = id
      case "verify":
        guard let challenge, code.utf8.count == 8, code.utf8.allSatisfy({ (48...57).contains($0) })
        else {
          notice = "Enter the eight digits from your email."
          return
        }
        let reply = try await request(
          action, ["email": email, "challenge": challenge, "code": code], nil)
        guard let value = reply.token, AccountAPI.validSecret(value), let buyer = reply.email,
          !buyer.isEmpty
        else { throw AccountFailure.invalid }
        reset()
        lastCode = nil
        try await accept(reply, token: value, buyer: buyer)
      case "session":
        guard let token else { return }
        let reply = try await request(action, [:], token)
        guard let buyer = reply.email, !buyer.isEmpty, member == nil || member == buyer else {
          throw AccountFailure.invalid
        }
        try await accept(reply, token: token, buyer: buyer)
      case "suggest":
        guard member != nil, token != nil,
          !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, draft.utf16.count <= 2000
        else { return }
        guard try await request(action, ["message": draft], token).ok == true else {
          throw AccountFailure.invalid
        }
        draft = ""
        notice = "Thank you. Your suggestion was sent."
      default: return
      }
    } catch AccountFailure.status(let status) {
      switch status {
      case 401 where action == "verify":
        code = ""
        notice = "Check the code or request a new one."
      case 401, 403:
        let wasSignedIn = member != nil
        await clear()
        notice =
          status == 403
          ? "No active purchase found. Check your email."
          : "Your session expired. Please sign in again."
        if wasSignedIn { stopCustomerApp() }
      case 409 where action == "verify":
        reset()
        lastCode = nil
        notice =
          "All licences are linked to other Macs. Buy a new licence for this Mac, then sign in again."
      case 429 where action == "session", 500...599 where action == "session":
        await unavailable("Orbit couldn’t confirm this request. Please try again.")
      case 400 where action != "session": notice = "Check your entry and try again."
      case 429: notice = "Please wait a minute before trying again."
      case 503 where action == "code": notice = "Sign-in is unavailable. Please try again later."
      default:
        notice = "Orbit couldn’t confirm this request. Please try again."
        if action == "session" && member != nil { stopCustomerApp() }
      }
    } catch {
      if action == "session", error is URLError {
        await unavailable("Couldn’t reach Orbit. Check your connection and try again.")
      } else {
        notice = "Couldn’t verify the request. Check your connection and try again."
        if action == "session" && member != nil { stopCustomerApp() }
      }
    }
  }
}

struct AccountView: View {
  @ObservedObject var account: OrbitAccount
  var startup = false
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let expiry = account.offlineUntil {
        Text("Offline access until " + expiry.formatted()).font(.caption).foregroundStyle(peach)
      }
      if let buyer = account.member {
        HStack {
          Image(systemName: "checkmark.seal.fill").foregroundStyle(peach)
          Text(buyer).lineLimit(1).truncationMode(.middle)
          if let mac = account.macLabel { Text(mac).font(.caption.monospaced()) }
          Spacer()
          #if DEBUG || ORBIT_PRIVATE_BETA
            Button("Sign out") { perform("logout") }.foregroundStyle(peach)
          #else
            Button("Sign out and quit") { perform("logout") }.foregroundStyle(peach)
          #endif
        }
        Text("Share your idea and email with Orbit.").font(.headline)
        TextEditor(text: $account.draft).scrollContentBackground(.hidden)
          .padding(8).background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
          .accessibilityLabel("Your suggestion")
        HStack {
          Link(
            "Track my suggestions ↗",
            destination: AccountAPI.suggestionsURL)
          Spacer()
          Text("\(account.draft.utf16.count)/2000").monospacedDigit()
        }.font(.caption).foregroundStyle(secondaryInk)
        Button("Send suggestion") { perform("suggest") }.buttonStyle(Chip(selected: true))
          .disabled(
            account.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || account.draft.utf16.count > 2000)
      } else {
        Label("Sign in to Orbit", systemImage: "person.crop.circle").font(.title2.bold())
        if startup, let mac = account.macLabel {
          Text(
            "Mac " + mac
              + " · A licence stays with this Mac permanently. Reinstalls are free. A new Mac needs a new licence."
          )
          .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if account.challenge == nil {
          Text(
            startup
              ? "Use your purchase email to verify your Orbit licence."
              : "Sign in with a free Orbit account to suggest a feature. No purchase needed."
          ).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
          TextField("Orbit account email", text: $account.email).textContentType(.emailAddress)
            .textFieldStyle(.roundedBorder).onSubmit {
              if account.email.contains("@") { perform("code") }
            }
          Button("Send sign-in code") { perform("code") }.buttonStyle(Chip(selected: true))
            .disabled(!account.email.contains("@"))
          if startup {
            HStack {
              Link("Buy a licence", destination: MacLicence.accountURL)
              Spacer()
              Link("Suggest a feature", destination: AccountAPI.suggestionsURL)
              Spacer()
              Button("Quit") { NSApp.terminate(nil) }
            }
          }
        } else {
          Text(
            startup
              ? "Enter your eight-digit Orbit code within 10 minutes. Orbit will check your licence."
              : "Enter the eight-digit code from your email within 10 minutes."
          ).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
          SecureField("8-digit code", text: $account.code).textContentType(.oneTimeCode)
            .textFieldStyle(.roundedBorder).onSubmit {
              if !startup && account.code.count == 8 { perform("verify") }
            }
          Button(startup ? "Activate on this Mac" : "Sign in") { perform("verify") }
            .buttonStyle(Chip(selected: true))
            .disabled(account.code.count != 8)
          Button("Change email or request a new code after a minute") { account.reset() }
            .foregroundStyle(secondaryInk)
        }
      }
      if account.busy {
        ProgressView().controlSize(.small)
      } else if !account.notice.isEmpty {
        Text(account.notice).font(.caption).foregroundStyle(peach).fixedSize(
          horizontal: false, vertical: true)
      }
    }.disabled(account.busy).onAppear { Task { await account.restore() } }
  }
  private func perform(_ action: String) { Task { await account.run(action) } }
}

// Do not install the notch, hotkeys or background services until Stripe confirms access.
@MainActor final class PurchaseGate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var subscription: AnyCancellable?
  private var wake: AnyCancellable?
  private var running: OrbitDelegate?
  private var window: NSWindow?
  func applicationDidFinishLaunching(_ notification: Notification) {
    let account = OrbitAccount.shared
    let gate = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 460, height: 412), styleMask: [.titled, .closable],
      backing: .buffered, defer: false)
    window = gate
    gate.delegate = self
    gate.isReleasedWhenClosed = false
    gate.title = "Orbit"
    gate.contentView = NSHostingView(
      rootView: AccountView(account: account, startup: true)
        .padding(28).frame(width: 460, height: 412).background(Color.black).foregroundStyle(.white)
        .buttonStyle(.plain).tint(peach).preferredColorScheme(.dark))
    subscription = account.$member.compactMap { $0 }.first().receive(on: RunLoop.main).sink {
      [weak self] _ in self?.unlock(notification)
    }
    wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
      .sink { _ in Task { @MainActor in await account.checkIfDue() } }
    gate.center()
    gate.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  private func unlock(_ notification: Notification) {
    guard running == nil else { return }
    window?.delegate = nil
    window?.orderOut(nil)
    window = nil
    let app = OrbitDelegate()
    running = app
    NSApp.delegate = app
    app.applicationDidFinishLaunching(notification)
    OrbitUpdates.shared.start()
  }
  func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}
