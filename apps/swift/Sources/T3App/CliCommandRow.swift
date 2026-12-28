import SwiftUI
import T3Core

/// Settings → Server → "t3 command" (CliCommandSettings.tsx): links the
/// bundled CLI into a folder on PATH. Nothing is installed without a click.
struct CliCommandRow: View {
  let backend: LocalBackend
  @State private var command: CliCommand?
  @State private var state: CliCommand.State?
  @State private var error: String?
  @State private var busy = false

  var body: some View {
    SettingsRow("t3 command", description: description) {
      HStack(spacing: 8) {
        if let state, command != nil {
          if let setup = state.setup, !setup.added {
            Button("Add to PATH") { run { try $0.addToPath() } }
              .help("Adds one line to \(setup.file)")
          }
          if state.installedPath == nil {
            Button("Install") { run { try $0.install() } }
          } else {
            Button("Remove") { run { try $0.uninstall() } }
          }
        }
      }
      .controlSize(.small).disabled(busy)
    }
    .task(id: backend.phase) { await load() }
  }

  private var description: String {
    if let error { return error }
    guard let state else {
      return "Available when this app runs its bundled server."
    }
    if let other = state.shadowedBy { return "Another t3 at \(other) runs first in a new terminal." }
    guard let path = state.installedPath else { return "Run T3 Code from a terminal with “t3”." }
    if state.onPath { return "Installed at \(path)." }
    if state.setup?.added == true { return "Installed at \(path). Open a new terminal to use it." }
    return "Installed at \(path), which is not on your PATH."
  }

  private func load() async {
    let home = backend.home
    // Only the bundled server's launcher outlives a moved checkout, so only it gets a command.
    guard !home.isEmpty, let resources = Bundle.main.resourceURL?.path, backend.runtime?.entry.hasPrefix(resources) == true else {
      (command, state) = (nil, nil)
      return
    }
    // An app opened from the Finder has a bare PATH.
    let mark = "T3PATH="
    let environment = ProcessInfo.processInfo.environment
    let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? "/bin/zsh"
    // `printenv`: fish prints its PATH variable as a list.
    let output = await LocalBackend.loginShell("printf '\\n\(mark)'; printenv PATH")
    let path = output?.split(separator: "\n").last { $0.hasPrefix(mark) }.map { String($0.dropFirst(mark.count)) }
    if Task.isCancelled { return }
    let command = CliCommand(
      t3Home: home, userHome: NSHomeDirectory(), path: path ?? environment["PATH"] ?? "", shell: shell,
      configHome: environment["XDG_CONFIG_HOME"], zdotdir: environment["ZDOTDIR"])
    self.command = command
    state = command.state()
  }

  private func run(_ action: @escaping (CliCommand) throws -> CliCommand.State) {
    guard let command else { return }
    busy = true
    defer { busy = false }
    do {
      state = try action(command)
      error = nil
    } catch {
      self.error = "\(error)"
      state = command.state()
    }
  }
}
