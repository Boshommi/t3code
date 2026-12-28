import Foundation

/// The `t3` command: a launcher in the T3 home and a link to it in a folder on
/// PATH (apps/desktop/src/app/DesktopCliShim.ts, DesktopCliCommand.ts). Shared
/// with the desktop app, so both use one marker, and neither touches a file
/// without it. The home folder, PATH and shell are inputs, so tests can point
/// it at a temporary folder.
public struct CliCommand: Sendable {
  public static let marker = "Written by T3 Code: runs the desktop app's bundled t3 CLI."
  /// The launcher is a few KB; never read a large binary another `t3` is.
  static let sizeLimit = 16_384

  public let t3Home: String
  public let userHome: String
  public let path: String
  public let shell: String
  public let configHome: String?
  public let zdotdir: String?
  /// Folders outside the user's home that older desktop builds linked into.
  /// Links there are updated and removed, never made.
  let legacyFolders: [String]

  public init(
    t3Home: String, userHome: String, path: String, shell: String, configHome: String? = nil, zdotdir: String? = nil,
    legacyFolders: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]
  ) {
    self.t3Home = t3Home
    self.userHome = userHome
    self.path = path
    self.shell = shell
    self.configHome = configHome
    self.zdotdir = zdotdir
    self.legacyFolders = legacyFolders
  }

  public struct Problem: Error, CustomStringConvertible {
    public let description: String
  }

  public struct State: Equatable, Sendable {
    public var installedPath: String?
    public var onPath = false
    /// Another `t3` a new terminal finds first.
    public var shadowedBy: String?
    /// The startup file that could put the folder on PATH, and whether it already does.
    public var setup: Setup?
  }

  public struct Setup: Equatable, Sendable {
    public let file: String
    public let line: String
    public var added = false
  }

  public var launcher: String { t3Home + "/bin/t3" }
  private var manager: FileManager { .default }
  private var candidates: [String] { [userHome + "/.local/bin", userHome + "/bin"] }
  private var pathEntries: [String] {
    path.split(separator: ":").map { entry in
      entry.count > 1 && entry.hasSuffix("/") ? String(entry.dropLast()) : String(entry)
    }
  }

  // MARK: Launcher

  /// Writes the launcher unless something without the marker is there. True when it is ours and current.
  @discardableResult public func writeLauncher(node: String, entry: String) -> Bool {
    func word(_ value: String) -> String { "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'" }
    let content = """
      #!/bin/sh
      # \(Self.marker)
      export T3CODE_CLI_PATH=\(word(launcher))
      home=\(word(t3Home))
      export T3CODE_HOME="${T3CODE_HOME:-$home}"
      app=\(word(node))
      if [ ! -x "$app" ]; then
        echo "T3 Code has moved or been removed. Open the app once to update this command." >&2
        exit 127
      fi
      exec "$app" \(word(entry)) "$@"

      """
    // A link here is not ours, dangling or not: writing would replace or follow it.
    if (try? manager.destinationOfSymbolicLink(atPath: launcher)) != nil { return false }
    if manager.fileExists(atPath: launcher) {
      guard let existing = markedContent(launcher) else { return false }
      if existing == content, manager.isExecutableFile(atPath: launcher) { return true }
    }
    do {
      try manager.createDirectory(atPath: t3Home + "/bin", withIntermediateDirectories: true)
      let staging = "\(launcher).\(UInt32.random(in: 0...0xffffff)).tmp"
      defer { try? manager.removeItem(atPath: staging) }
      try content.write(toFile: staging, atomically: false, encoding: .utf8)
      try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging)
      return rename(staging, launcher) == 0
    } catch {
      return false
    }
  }

  /// The contents of a small regular file (through links) that holds the marker.
  private func markedContent(_ file: String) -> String? {
    var info = stat()
    guard stat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= Self.sizeLimit,
      let content = try? String(contentsOfFile: file, encoding: .utf8), content.contains(Self.marker)
    else { return nil }
    return content
  }

  // MARK: Links

  private func isOurLink(_ link: String) -> Bool {
    (try? manager.destinationOfSymbolicLink(atPath: link)) != nil && markedContent(link) != nil
  }

  /// A link to this home's launcher; another home's link is marked too.
  private func leadsHere(_ link: String) -> Bool { (try? manager.destinationOfSymbolicLink(atPath: link)) == launcher }

  private func runsOurLauncher(_ candidate: String) -> Bool {
    func resolved(_ file: String) -> String? {
      guard let real = realpath(file, nil) else { return nil }
      defer { free(real) }
      return String(cString: real)
    }
    guard let mine = resolved(launcher), resolved(candidate) == mine else { return false }
    return markedContent(candidate) != nil
  }

  private var firstOnPath: String? {
    pathEntries.lazy.map { $0 + "/t3" }.first { file in
      var info = stat()
      return stat(file, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(file, X_OK) == 0
    }
  }

  private var foreignFirstOnPath: String? { firstOnPath.flatMap { runsOurLauncher($0) ? nil : $0 } }

  private var installedAt: String? { (candidates + legacyFolders).map { $0 + "/t3" }.first(where: isOurLink) }

  private static func folder(_ file: String) -> String { (file as NSString).deletingLastPathComponent }

  // MARK: PATH

  /// `pathSetup` (packages/shared/src/shell.ts) for macOS: zsh and fish only,
  /// since macOS bash reads just the first of three startup files.
  private func setup(for link: String) -> Setup? {
    let folder = Self.folder(link)
    guard folder.hasPrefix("/") else { return nil }
    let underHome = folder.hasPrefix(userHome + "/")
    let rest = underHome ? String(folder.dropFirst(userHome.count)) : folder
    func safe(_ value: String) -> Bool { value.wholeMatch(of: #/[A-Za-z0-9_.\/-]+/#) != nil }
    guard safe(rest) else { return nil }
    let directory = underHome ? "$HOME" + rest : rest
    /// A set folder the shell reads from replaces the default; an unsafe one means no setup.
    func readFrom(_ value: String?, _ fallback: String) -> String? {
      guard let value, !value.isEmpty else { return fallback }
      return value.hasPrefix("/") && safe(value) ? value : nil
    }
    switch (shell as NSString).lastPathComponent {
    case "fish":
      return readFrom(configHome, "~/.config").map {
        Setup(file: $0 + "/fish/config.fish", line: "fish_add_path --append --path \(directory)")
      }
    case "zsh": return readFrom(zdotdir, "~").map { Setup(file: $0 + "/.zshrc", line: "export PATH=\"$PATH:\(directory)\"") }
    default: return nil
    }
  }

  private func absolute(_ setup: Setup) -> String {
    setup.file.hasPrefix("~/") ? userHome + setup.file.dropFirst() : setup.file
  }

  private func hasLine(_ setup: Setup) -> Bool {
    (try? String(contentsOfFile: absolute(setup), encoding: .utf8))?
      .split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == setup.line } == true
  }

  // MARK: Operations

  public func state() -> State {
    let found = installedAt
    var state = State()
    // Our link into another T3 home is not this app's command; Install updates it in place.
    state.installedPath = found.flatMap { leadsHere($0) ? $0 : nil }
    state.shadowedBy = foreignFirstOnPath.flatMap { $0 == found ? nil : $0 }
    state.onPath = firstOnPath.map(runsOurLauncher) ?? false
    if !state.onPath, state.shadowedBy == nil, let installed = state.installedPath,
      !pathEntries.contains(Self.folder(installed)), var setup = setup(for: installed)
    {
      setup.added = hasLine(setup)
      state.setup = setup
    }
    return state
  }

  public func install() throws -> State {
    guard markedContent(launcher) != nil else { throw Problem(description: "Could not set up the t3 launcher at \(launcher).") }
    let replaced = installedAt
    if let replaced, leadsHere(replaced) { return state() }
    if let other = foreignFirstOnPath, other != replaced {
      throw Problem(
        description: "Another t3 at \(other) runs first in a new terminal. Remove it, or run the launcher directly at \(launcher).")
    }
    let onPath = pathEntries
    var folders = replaced.map { [Self.folder($0)] } ?? []
    for folder in candidates.filter(onPath.contains) + candidates.filter({ !onPath.contains($0) }) where !folders.contains(folder) {
      folders.append(folder)
    }
    for folder in folders {
      let link = folder + "/t3"
      if manager.fileExists(atPath: folder) {
        guard access(folder, W_OK) == 0 else { continue }
      } else {
        guard (try? manager.createDirectory(atPath: folder, withIntermediateDirectories: true)) != nil else { continue }
      }
      // Our own link is swapped in place; `symlink` fails on anything else, which stays.
      if link == replaced {
        let staging = "\(link).\(UInt32.random(in: 0...0xffffff)).tmp"
        guard symlink(launcher, staging) == 0 else { continue }
        guard rename(staging, link) == 0 else {
          unlink(staging)
          continue
        }
      } else {
        guard symlink(launcher, link) == 0 else { continue }
        // The old link goes only once a new one exists elsewhere.
        if let replaced { unlink(replaced) }
      }
      return state()
    }
    throw Problem(
      description:
        "Another t3 command is already in ~/.local/bin and ~/bin, or neither is writable. Run the launcher directly at \(launcher).")
  }

  public func uninstall() throws -> State {
    // Keeps the desktop app's first launch from bringing back what the user removed.
    let stateFolder = t3Home + "/userdata"
    if manager.fileExists(atPath: stateFolder) {
      try? Data().write(to: URL(fileURLWithPath: stateFolder + "/cli-command-first-launch"))
    }
    for link in (candidates + legacyFolders).map({ $0 + "/t3" }) where isOurLink(link) {
      guard unlink(link) == 0 else { throw Problem(description: "Could not remove \(link).") }
    }
    return state()
  }

  /// Appends the PATH line to the shell's startup file, once.
  public func addToPath() throws -> State {
    guard let installed = installedAt, leadsHere(installed) else { throw Problem(description: "Install the t3 command first.") }
    guard let setup = setup(for: installed) else { throw Problem(description: "T3 Code cannot add t3 to this shell's PATH.") }
    if let other = foreignFirstOnPath {
      throw Problem(description: "Another t3 at \(other) runs first; T3 Code leaves it in place.")
    }
    if !pathEntries.contains(Self.folder(installed)), !hasLine(setup) {
      let file = absolute(setup)
      do {
        try manager.createDirectory(atPath: Self.folder(file), withIntermediateDirectories: true)
        // Append only: the file is the user's.
        let descriptor = open(file, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw Problem(description: "") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data("\n# Added by T3 Code\n\(setup.line)\n".utf8))
      } catch {
        throw Problem(description: "Could not add t3 to \(setup.file).")
      }
    }
    return state()
  }
}

/// What the server's log says about a pending database upgrade
/// (packages/shared/src/databaseMigrationLog.ts).
public struct DatabaseUpgrade: Equatable, Sendable {
  public var current: Int?
  public var total: Int?
  public var long = false

  private static let started = "Running database migrations"
  private static let progress = "Upgrading database"
  private static let finished = "Migrations ran successfully"

  /// Nil when no upgrade is running at the end of `output`.
  public init?(output: String, previous: DatabaseUpgrade? = nil) {
    func last(_ text: String) -> String.Index? { output.range(of: text, options: .backwards)?.lowerBound }
    let (start, step, end) = (last(Self.started), last(Self.progress), last(Self.finished))
    guard let latest = [start, step].compactMap({ $0 }).max() else {
      guard end == nil, let previous else { return nil }
      self = previous
      return
    }
    if let end, end > latest { return nil }
    guard let step, start.map({ step > $0 }) ?? true else { return }
    let line = output[step...].prefix { $0 != "\n" }
    if let match = line.prefixMatch(of: #/Upgrading database \((\d+) of (\d+)(, long step)?\)/#) {
      (current, total, long) = (Int(match.1), Int(match.2), match.3 != nil)
    } else if let match = line.firstMatch(of: #/(?:progress=|"progress"\s*:\s*)"(\d+) of (\d+)"/#) {
      (current, total) = (Int(match.1), Int(match.2))
    } else if let previous {
      self = previous
    }
  }

  public var label: String {
    guard let current, let total else { return "Upgrading the database…" }
    return "Upgrading the database (\(current) of \(total))…" + (long ? " This step can take a few minutes." : "")
  }
}
