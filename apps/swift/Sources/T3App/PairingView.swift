import AppKit
import SwiftUI
import T3Core

struct PairingView: View {
  let state: AppState
  var done: (() -> Void)?
  @State private var link = ""

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      if done == nil, case .failed = state.localBackend.phase {
        LocalServerSettingsView(backend: state.localBackend).padding(.bottom, 20)
      } else if done == nil, state.localBackend.phase != .off {
        LocalBackendStatus(backend: state.localBackend).padding(.bottom, 20)
      }
      Text("Connect to a T3 Code server").font(.ui(.title2).bold())
      Text("Paste a pairing link from `t3 pair` or Settings → Connections.")
        .foregroundStyle(.secondary)
      TextField("http://host:port/pair#token=…", text: $link)
        .textFieldStyle(.roundedBorder)
        .onSubmit(connect)
      HStack {
        Button("Connect", action: connect).keyboardShortcut(.defaultAction)
        if let done { Button("Cancel", action: done) }
        if state.pairing { ProgressView().controlSize(.small) }
      }
      if let message = state.pairingError {
        Text(message).foregroundStyle(.red).textSelection(.enabled)
      }
      SshConnectSection(state: state, done: done)
    }
    .padding(Zoom.px(32))
    .frame(maxWidth: Zoom.px(520))
  }

  private func connect() {
    Task {
      await state.pair(link)
      if state.pairingError == nil { done?() }
    }
  }
}
