import AppKit
import SwiftUI

/// The server this app starts, where the app shows it without the settings dialog.
struct LocalServerSettingsView: View {
  let backend: LocalBackend

  var body: some View {
    SettingsSection("Local server") { LocalServerRows(backend: backend) }
  }
}

/// What this app's server runs and where it keeps its data. The web has no such settings.
struct LocalServerRows: View {
  let backend: LocalBackend
  @AppStorage(LocalBackend.Key.enabled) private var enabled = true
  @AppStorage(LocalBackend.Key.home) private var home = ""
  @AppStorage(LocalBackend.Key.node) private var node = ""
  @AppStorage(LocalBackend.Key.entry) private var entry = ""

  var body: some View {
    SettingsRow("Status") {
      LocalBackendStatus(backend: backend)
    } control: {
      WebButton("Restart", variant: .outline, size: .sm) { backend.restart() }.disabled(!enabled)
    }
    SettingsRow("T3 home", description: "Where the server keeps its data. T3CODE_HOME overrides it. Applies on restart.") {
      SettingsTextField(value: home, placeholder: "~/.t3", mono: true) { home = $0 }
    }
    SettingsRow("Node.js", description: "Applies on restart.") {
      SettingsTextField(value: node, placeholder: "Bundled", mono: true) { node = $0 }
    }
    SettingsRow("Server entry", description: "A server's dist/bin.mjs. Applies on restart.") {
      SettingsTextField(value: entry, placeholder: "Bundled", mono: true) { entry = $0 }
    }
    SettingsRow("Log", description: backend.logPath) {
      WebButton("Show in Finder", variant: .outline, size: .sm) {
        NSWorkspace.shared.selectFile(backend.logPath, inFileViewerRootedAtPath: "")
      }
    }
  }
}

private struct LocalBackendStatus: View {
  let backend: LocalBackend

  var body: some View {
    switch backend.phase {
    case .off: Text("Off")
    case .starting: Text(backend.upgrade?.label ?? "Starting the local server…")
    case .ready:
      Text("Running on port \(String(backend.port))\(backend.pid.map { ", pid \($0)" } ?? "") · \(backend.home)")
        .foregroundStyle(Theme.success).textSelection(.enabled)
    case .failed(let message): Text(message).foregroundStyle(Theme.destructive).textSelection(.enabled)
    }
  }
}
