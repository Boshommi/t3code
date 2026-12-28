import AppKit
import CryptoKit
import Darwin
import Foundation
import T3Core
import T3Net
import os

/// Starts and supervises this Mac's own T3 server, as the desktop app does
/// (`apps/desktop/src/backend`): `node bin.mjs --bootstrap-fd 3` with the
/// desktop bootstrap envelope on fd 3, a restart with backoff when it exits,
/// and a stop when the app quits. The server also exits by itself within 2 s
/// when its parent dies (`apps/server/src/launcherWatch.ts`), so a crashed app
/// does not leave it running.
@MainActor @Observable
final class LocalBackend {
  enum Phase: Equatable {
    case off
    case starting
    case ready
    case failed(String)
  }

  /// UserDefaults keys for Settings → Server → Local server.
  enum Key {
    static let enabled = "localServer.enabled"
    static let home = "localServer.home"
    static let node = "localServer.nodePath"
    static let entry = "localServer.entryPath"
  }

  private(set) var phase: Phase = .off
  private(set) var home = ""
  private(set) var port = 0
  private(set) var pid: pid_t?
  /// Set while the starting server upgrades its database, which can take minutes.
  private(set) var upgrade: DatabaseUpgrade?
  /// The Node.js and server entry of the last launch, for the `t3` launcher.
  private(set) var runtime: (node: String, entry: String)?

  var server: ServerAddress? {
    port == 0 ? nil : ServerAddress(httpBase: URL(string: "http://127.0.0.1:\(port)")!)
  }
  /// The desktop app's primary log path, so existing habits and scripts still find it.
  var logPath: String { (home as NSString).appendingPathComponent("userdata/logs/server-child.log") }

  typealias Exposure = (host: String, tailscale: Bool, tailscalePort: Int)
  /// How the last launch let others reach the server.
  private(set) var exposure: Exposure = ("127.0.0.1", false, 443)

  /// Runs on every readiness with a fresh bootstrap credential for `server`.
  @ObservationIgnored var onReady: ((ServerAddress, String) -> Void)?
  /// The bearer `AppState` holds for this server, and the T3 home it was issued by.
  @ObservationIgnored var session: (bearer: String, home: String)?

  /// The server derives each 12-hour bootstrap token from this secret
  /// (`packages/shared/src/desktopBootstrapToken.ts`), so a token minted long
  /// after launch, for example after sleep, is still accepted.
  @ObservationIgnored private let secret = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }
    .joined()
  /// Fresh per launch; see `provesReadiness`.
  @ObservationIgnored private var readinessSecret = ""
  @ObservationIgnored private var exitSource: DispatchSourceProcess?
  @ObservationIgnored private var restartAttempt = 0
  @ObservationIgnored private var restartTask: Task<Void, Never>?
  @ObservationIgnored private var stopping = false
  @ObservationIgnored private var startAfterStop = false
  @ObservationIgnored private var generation = 0
  /// Where this launch's output starts in the log.
  @ObservationIgnored private var logStart: UInt64 = 0
  /// A failure this app decided on, which outranks the exit it caused.
  @ObservationIgnored private var verdict: String?

  /// How long a start may take, not counting a database upgrade (`DEFAULT_BACKEND_READINESS_TIMEOUT`).
  private static let readinessTimeout: Duration = .seconds(180)

  init() {
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.stopForQuit() } }
  }

  static var enabled: Bool {
    if let value = Debug.environment["T3_LOCAL_SERVER"] { return value != "0" }
    return UserDefaults.standard.object(forKey: Key.enabled) as? Bool ?? true
  }

  /// `T3CODE_HOME`, then the setting, then `~/.t3`: the desktop app's order.
  static func resolveHome() -> String {
    let configured = [Debug.environment["T3CODE_HOME"], UserDefaults.standard.string(forKey: Key.home)]
      .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    return ((configured ?? "~/.t3") as NSString).expandingTildeInPath
  }

  func start() {
    restartTask?.cancel()
    guard Self.enabled else {
      phase = .off
      return
    }
    stopping = false
    restartAttempt = 0
    home = Self.resolveHome()
    launch()
  }

  func stop() {
    stopping = true
    restartTask?.cancel()
    guard let child = pid else {
      phase = .off
      return
    }
    terminate(child)
  }

  /// Applies changed settings: stops the running server, then starts again.
  func restart() {
    guard pid != nil else { return start() }
    startAfterStop = true
    stop()
  }

  private func launch() {
    generation += 1
    let generation = generation
    phase = .starting
    upgrade = nil
    verdict = nil
    Task {
      do {
        let (node, entry) = try await Self.resolveRuntime()
        runtime = (node, entry)
        guard generation == self.generation, !stopping else { return }
        if port == 0 { port = try Self.choosePort() }
        // A server from a just-quit app holds the port and the T3 home for up
        // to its 5 s shutdown grace; probing now would reach it, not ours.
        for _ in 0..<60 where !Self.canListen(port, host: "127.0.0.1") {
          try await Task.sleep(for: .milliseconds(100))
        }
        guard generation == self.generation, !stopping else { return }
        let child = try spawn(node: node, entry: entry)
        await waitForReady(child)
      } catch {
        phase = .failed("\(error)")
      }
    }
  }

  // MARK: - Process

  private func spawn(node: String, entry: String) throws -> pid_t {
    let manager = FileManager.default
    try manager.createDirectory(
      atPath: (logPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    if let size = (try? manager.attributesOfItem(atPath: logPath))?[.size] as? Int, size > 10_000_000 {
      try? manager.removeItem(atPath: logPath + ".1")
      try? manager.moveItem(atPath: logPath, toPath: logPath + ".1")
    }
    let log = open(logPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
    guard log >= 0 else { throw LocalBackendError("Cannot write the server log at \(logPath).") }
    defer { close(log) }

    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { throw LocalBackendError("Cannot create the bootstrap pipe.") }
    defer { close(ends[0]) }
    exposure = readExposure()
    // PATH stays unprepared here, so the envelope omits `shellEnvironmentPrepared`
    // and the server reads it from the login shell.
    let readiness = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    readinessSecret = readiness
    var bootstrap: [String: Any] = [
      "mode": "desktop",
      "noBrowser": true,
      "port": port,
      "t3Home": home,
      "host": exposure.host,
      "desktopBootstrapToken": credential(),
      "desktopBootstrapSecret": secret,
      "desktopReadinessSecret": readiness,
      "tailscaleServeEnabled": exposure.tailscale,
      "tailscaleServePort": exposure.tailscalePort,
    ]
    let monitor = Bundle.main.resourceURL?.appendingPathComponent("server/t3-resource-monitor").path
    if let monitor, manager.isExecutableFile(atPath: monitor) { bootstrap["resourceMonitorPath"] = monitor }
    // Written up front: the line fits the pipe buffer, and EOF follows it.
    var line = try JSONSerialization.data(withJSONObject: bootstrap)
    line.append(0x0A)
    _ = line.withUnsafeBytes { write(ends[1], $0.baseAddress, $0.count) }
    close(ends[1])

    var environment = ProcessInfo.processInfo.environment
    // The server prefers these over the envelope (apps/server/src/cli/config.ts).
    for name in Self.overridingEnvironment { environment[name] = nil }
    if let shim = installCliShim(node: node, entry: entry) { environment["T3CODE_CLI_PATH"] = shim }
    environment["T3CODE_DESKTOP_HOST_SCOPE"] = hostScope()

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, log, 1)
    posix_spawn_file_actions_adddup2(&actions, log, 2)
    posix_spawn_file_actions_adddup2(&actions, ends[0], 3)
    posix_spawn_file_actions_addchdir_np(&actions, NSHomeDirectory())
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Only fds 0–3 reach the server, and it starts with default signal handling.
    var signals = sigset_t()
    sigfillset(&signals)
    posix_spawnattr_setsigdefault(&attributes, &signals)
    sigemptyset(&signals)
    posix_spawnattr_setsigmask(&attributes, &signals)
    posix_spawnattr_setflags(
      &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

    let arguments = [node, entry, "--bootstrap-fd", "3"]
    let environmentLines = environment.map { "\($0.key)=\($0.value)" }
    var argv = arguments.map { strdup($0) } + [nil]
    var envp = environmentLines.map { strdup($0) } + [nil]
    defer { (argv + envp).forEach { free($0) } }
    logStart = (try? manager.attributesOfItem(atPath: logPath))?[.size] as? UInt64 ?? 0
    appendLog("=== starting \(arguments.joined(separator: " ")) on \(exposure.host):\(port), home \(home) ===")
    var child: pid_t = 0
    let result = posix_spawn(&child, node, &actions, &attributes, &argv, &envp)
    guard result == 0 else {
      throw LocalBackendError("Cannot start \(node): \(String(cString: strerror(result))).")
    }
    pid = child
    let source = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reap(child) } }
    source.resume()
    exitSource = source
    reap(child)  // In case it exited before the source was watching.
    return child
  }

  private func reap(_ child: pid_t) {
    var status: Int32 = 0
    guard pid == child, waitpid(child, &status, WNOHANG) == child else { return }
    exitSource?.cancel()
    exitSource = nil
    pid = nil
    let signal = status & 0x7f
    let code = signal == 0 ? (status >> 8) & 0xff : nil
    let reason = code.map { "exited with code \($0)" } ?? "was killed by signal \(signal)"
    appendLog("=== server \(reason) ===")
    if stopping {
      phase = .off
      if startAfterStop {
        startAfterStop = false
        start()
      }
      return
    }
    upgrade = nil
    if let verdict {
      phase = .failed(verdict)
      return
    }
    // SERVER_EXIT_CODE_INCOMPATIBLE_DATABASE: the same build cannot do better next time.
    if code == 76 {
      phase = .failed(
        "This version of T3 Code does not support the database’s migration history. Use the build that last wrote to the database or install a compatible update.")
      return
    }
    // SERVER_EXIT_CODE_STATE_DIR_OWNED: another server holds this T3 home. It
    // may be one still shutting down, so retry a few times before giving up.
    if code == 78, restartAttempt >= 6 {
      phase = .failed(
        "Another T3 Code server is using \(home). Quit it (for example the T3 Code desktop app), or choose another T3 home in Settings → Server.")
      return
    }
    let delay = min(10, 0.5 * pow(2, Double(restartAttempt)))
    restartAttempt += 1
    // SERVER_EXIT_CODE_MANAGED_POLICY: said at once; the policy may change, so it keeps trying.
    let problem =
      code == 77 ? "Your organization’s managed policy stopped T3 Code from starting." : "The local server \(reason)."
    // One crash explains itself on the retry; a run of them needs its output.
    let output = restartAttempt >= 3 && code != 78 ? Self.lastLines(outputTail()) : ""
    phase = .failed(
      "\(problem) Restarting in \(delay.formatted()) s. Log: \(logPath)" + (output.isEmpty ? "" : "\n\n\(output)"))
    restartTask = Task {
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, !stopping else { return }
      launch()
    }
  }

  private func waitForReady(_ child: pid_t) async {
    guard let server else { return }
    var request = URLRequest(url: server.httpBase.appendingPathComponent(".well-known/t3/environment"))
    request.timeoutInterval = 1
    let clock = ContinuousClock()
    var deadline = clock.now + Self.readinessTimeout
    var attempt = 0
    while pid == child, !stopping {
      if let (_, response) = try? await Self.probeSession.data(for: request),
        (response as? HTTPURLResponse)?.statusCode == 200, await provesReadiness(server)
      {
        guard pid == child else { return }
        restartAttempt = 0
        upgrade = nil
        phase = .ready
        onReady?(server, credential())
        return
      }
      attempt += 1
      if attempt.isMultiple(of: 5) {
        let next = DatabaseUpgrade(output: outputTail(), previous: upgrade)
        if next != upgrade { upgrade = next }
        // An upgrade takes as long as the database is large.
        if next != nil { deadline = clock.now + Self.readinessTimeout }
      }
      if clock.now > deadline {
        let output = Self.lastLines(outputTail())
        verdict =
          "The local server did not start within 3 minutes. Restart it in Settings → Server. Log: \(logPath)"
          + (output.isEmpty ? "" : "\n\n\(output)")
        terminate(child)
        return
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  /// Another server on this port answers with a different proof. Servers from
  /// before the proof have no such route, so only a wrong proof fails.
  private func provesReadiness(_ server: ServerAddress) async -> Bool {
    let challenge = UUID().uuidString
    var components = URLComponents(
      url: server.httpBase.appendingPathComponent(".well-known/t3/desktop-readiness"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "challenge", value: challenge)]
    var request = URLRequest(url: components.url!)
    request.timeoutInterval = 2
    guard let (data, response) = try? await Self.probeSession.data(for: request) else { return false }
    let proof = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard (response as? HTTPURLResponse)?.statusCode == 200, proof.wholeMatch(of: #/[0-9a-f]{64}/#) != nil else { return true }
    return proof == Self.hmac("t3-desktop-readiness:\(challenge)", secret: readinessSecret)
  }

  private func terminate(_ child: pid_t) {
    kill(child, SIGTERM)
    Task {
      try? await Task.sleep(for: .seconds(5))
      if self.pid == child { kill(child, SIGKILL) }
    }
  }

  /// The end of what this launch has written, like the desktop's output tail.
  private func outputTail() -> String {
    guard let handle = FileHandle(forReadingAtPath: logPath) else { return "" }
    defer { try? handle.close() }
    let end = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: max(min(logStart, end), end > 4_000 ? end - 4_000 : 0))
    return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
  }

  private static func lastLines(_ output: String) -> String {
    output.replacing(#/\u{1b}\[[0-9;]*m/#, with: "").split(separator: "\n").filter { !$0.contains("=== ") }.suffix(8)
      .joined(separator: "\n")
  }

  /// At quit the server gets the desktop app's 5 s grace before SIGKILL; a
  /// killed server leaves its agents running.
  private func stopForQuit() {
    stopping = true
    restartTask?.cancel()
    guard let child = pid else { return }
    kill(child, SIGTERM)
    var status: Int32 = 0
    for _ in 0..<50 {
      if waitpid(child, &status, WNOHANG) == child { return }
      usleep(100_000)
    }
    kill(child, SIGKILL)
    waitpid(child, &status, 0)
  }

  private func appendLog(_ line: String) {
    guard let handle = FileHandle(forWritingAtPath: logPath) else { return }
    handle.seekToEndOfFile()
    handle.write(Data("\(Date().ISO8601Format()) \(line)\n".utf8))
    try? handle.close()
  }

  // MARK: - Configuration

  private static let probeSession = URLSession(configuration: .ephemeral)

  /// Names the server reads ahead of the bootstrap envelope, or that belong
  /// to whatever launched this app rather than to this server.
  private static let overridingEnvironment = [
    "T3CODE_HOME", "T3CODE_PORT", "T3CODE_MODE", "T3CODE_NO_BROWSER", "T3CODE_HOST", "T3CODE_DESKTOP_WS_URL",
    "T3CODE_DESKTOP_LAN_ACCESS", "T3CODE_DESKTOP_LAN_HOST", "T3CODE_DESKTOP_HTTPS_ENDPOINTS",
    "T3CODE_DESKTOP_HOST_SCOPE", "T3CODE_DESKTOP_SHELL_DISCOVERY_PENDING", "T3CODE_TAILSCALE_SERVE", "T3CODE_TAILSCALE_SERVE_PORT", "T3CODE_BOOTSTRAP_FD", "T3CODE_CLI_PATH",
    "ELECTRON_RUN_AS_NODE",
  ]

  private func credential() -> String {
    let window = Int64(Date().timeIntervalSince1970 * 1000) / 43_200_000
    return Self.hmac("t3-desktop-bootstrap:\(window)", secret: secret)
  }

  private static func hmac(_ message: String, secret: String) -> String {
    HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(secret.utf8)))
      .map { String(format: "%02x", $0) }.joined()
  }

  /// Names this Mac in usage records, shared with the desktop app (`DesktopBackendConfiguration.ts`).
  private func hostScope() -> String? {
    let path = (home as NSString).appendingPathComponent("userdata/desktop-host-scope")
    let saved = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let saved, saved.wholeMatch(of: #/[0-9a-f]{32}/#) != nil { return saved }
    let scope = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    return (try? scope.write(toFile: path, atomically: true, encoding: .utf8)) == nil ? nil : scope
  }

  /// Network access and Tailscale Serve, as the desktop app saved them for this T3 home.
  private var desktopSettings: URL { URL(fileURLWithPath: (home as NSString).appendingPathComponent("userdata/desktop-settings.json")) }

  /// Saves how others reach the server, keeping the file's other settings, and restarts it.
  func apply(_ change: [String: Any], failure: String) {
    do {
      let settings: [String: Any]
      if FileManager.default.fileExists(atPath: desktopSettings.path) {
        guard let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: desktopSettings)) as? [String: Any] else {
          throw LocalBackendError("Cannot read \(desktopSettings.path).")
        }
        settings = saved
      } else {
        settings = [:]
      }
      let next = settings.merging(change) { $1 }
      try JSONSerialization.data(withJSONObject: next, options: [.prettyPrinted, .sortedKeys]).write(to: desktopSettings, options: .atomic)
      restart()
    } catch {
      WebToasts.show(.error, failure, description: "\(error)")
    }
  }

  private func readExposure() -> Exposure {
    let settings = (try? Data(contentsOf: desktopSettings))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    let network = settings["serverExposureMode"] as? String == "network-accessible"
    return (
      network ? "0.0.0.0" : "127.0.0.1", settings["tailscaleServeEnabled"] as? Bool ?? false,
      settings["tailscaleServePort"] as? Int ?? 443
    )
  }

  /// `T3CODE_PORT`, else the first port from 3773 free on every host the
  /// desktop app checks.
  private static func choosePort() throws -> Int {
    if let port = Int(Debug.environment["T3CODE_PORT"] ?? "") { return port }
    for port in 3773...65_535 where ["127.0.0.1", "0.0.0.0", "::"].allSatisfy({ canListen(port, host: $0) }) {
      return port
    }
    throw LocalBackendError("No free port for the local server.")
  }

  private static func canListen(_ port: Int, host: String) -> Bool {
    let ipv6 = host.contains(":")
    let fd = socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    if ipv6 {
      var address = sockaddr_in6()
      address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      address.sin6_family = sa_family_t(AF_INET6)
      address.sin6_port = in_port_t(UInt16(port).bigEndian)
      address.sin6_addr = in6addr_any
      return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0 }
      }
    }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port).bigEndian)
    address.sin_addr.s_addr = inet_addr(host)
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
    }
  }

  /// The bundled runtime (`scripts/bundle.sh`) unless an env var or setting names another.
  nonisolated static func resolveRuntime() async throws -> (node: String, entry: String) {
    let defaults = UserDefaults.standard
    func configured(_ variable: String, _ key: String) -> String? {
      [ProcessInfo.processInfo.environment[variable], defaults.string(forKey: key)]
        .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        .map { ($0 as NSString).expandingTildeInPath }
    }
    let bundled = Bundle.main.resourceURL?.appendingPathComponent("server").path ?? ""
    let manager = FileManager.default
    guard
      let entry = configured("T3CODE_SERVER_ENTRY", Key.entry)
        ?? [bundled + "/dist/bin.mjs"].first(where: manager.fileExists(atPath:))
    else {
      throw LocalBackendError(
        "This build has no bundled server. Set the server entry (apps/server/dist/bin.mjs) in Settings → Server.")
    }
    var node =
      configured("T3CODE_NODE", Key.node)
      ?? [bundled + "/node"].first(where: manager.isExecutableFile(atPath:))
    if node == nil { node = await loginShellNode() }
    guard let node, manager.isExecutableFile(atPath: node) else {
      throw LocalBackendError("Node.js was not found. Install it, or set its path in Settings → Server.")
    }
    return (node, entry)
  }

  /// A Finder-launched app has a bare PATH, so ask the login shell. Asking
  /// Node for its own path skips version-manager shims that would sit between
  /// this app and the server.
  private nonisolated static func loginShellNode() async -> String? {
    await loginShell("node -p process.execPath")?.split(separator: "\n").last { $0.hasPrefix("/") }.map(String.init)
  }

  /// What the user's login shell prints for `command`.
  nonisolated static func loginShell(_ command: String) async -> String? {
    let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? "/bin/zsh"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: shell)
    process.arguments = ["-ilc", command]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    let data: Data? = await withCheckedContinuation { done in
      // Drains as the shell writes, so a chatty profile cannot fill the pipe; EOF means it exited.
      let collected = OSAllocatedUnfairLock(initialState: Data())
      output.fileHandleForReading.readabilityHandler = { handle in
        let chunk = handle.availableData
        guard chunk.isEmpty else { return collected.withLock { $0.append(chunk) } }
        handle.readabilityHandler = nil
        done.resume(returning: collected.withLock { $0 })
      }
      do {
        try process.run()
      } catch {
        output.fileHandleForReading.readabilityHandler = nil
        return done.resume(returning: nil)
      }
      let child = process.processIdentifier
      DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { kill(child, SIGKILL) } }
    }
    return data.map { String(decoding: $0, as: UTF8.self) }
  }

  /// `<home>/bin/t3`, the command the server shows for its CLI. Same file and
  /// marker as the desktop app's (`DesktopCliShim.ts`), so whichever app ran
  /// last owns it; a `t3` neither app wrote is left alone.
  private func installCliShim(node: String, entry: String) -> String? {
    guard let resources = Bundle.main.resourceURL?.path, entry.hasPrefix(resources) else { return nil }
    let command = CliCommand(t3Home: home, userHome: NSHomeDirectory(), path: "", shell: "")
    return command.writeLauncher(node: node, entry: entry) ? command.launcher : nil
  }
}

struct LocalBackendError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

extension AppState {
  /// Connects to the local server whenever it becomes ready. A restart of the
  /// same T3 home keeps the session; a new home gets a fresh environment.
  func startLocalBackend() {
    localBackend.onReady = { [weak self] server, credential in
      Task { await self?.attachLocal(server: server, credential: credential) }
    }
    localBackend.start()
  }

  private func attachLocal(server: ServerAddress, credential: String) async {
    let key = server.httpBase.absoluteString
    let home = localBackend.home
    if let model = environment(key), let session = localBackend.session, session.home == home {
      model.disconnect()
      model.connect(server: server, bearer: session.bearer)
      if let id = model.selectedThreadId { model.open(threadId: id) }
      return
    }
    do {
      let bearer = try await Auth.exchange(server: server, credential: credential)
      localBackend.session = (bearer, home)
      if let existing = environment(key) { remove(existing, forget: false) }
      add(AppModel(server: server, bearer: bearer))
      if current?.selectedThreadId == nil { selectedKey = key }
    } catch {
      Debug.trace("local server sign-in failed: \(error)")
      localBackend.signInFailed("\(error)")
    }
  }
}

extension LocalBackend {
  func signInFailed(_ message: String) { phase = .failed("Could not sign in to the local server: \(message)") }
}
