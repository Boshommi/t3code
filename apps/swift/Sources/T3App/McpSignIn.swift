import AppKit
import SwiftUI
import T3Core
import T3Net

/// An MCP server an agent's session could not use without a sign-in (`system_notice` `mcpSignIn`).
struct McpSignInTarget: Identifiable, Equatable {
  let threadId: String
  let providerThreadId: String?
  let server: String
  /// The agent stopped to ask for it.
  let requested: Bool
  var id: String { "\(threadId):\(server)" }

  init?(_ item: JSON, threadId: String) {
    guard let server = item["mcpSignIn"]?["server"]?.string else { return nil }
    self.server = server
    self.threadId = item["threadId"]?.string ?? threadId
    providerThreadId = item["providerThreadId"]?.string
    requested = item["mcpSignIn"]?["requested"]?.bool == true
  }
}

/// McpSignInAction.tsx: the notice with "Sign in", "Turn off" and "Don't ask again".
struct McpSignInRow: View {
  let line: TranscriptLine
  let target: McpSignInTarget
  let settings: JSON
  let signedIn: Bool
  let signIn: () -> Void
  @Environment(\.rpcConnection) private var connection
  @State private var turnedOff = false
  @State private var dismissed = false
  @State private var error: String?

  private func listed(_ key: String) -> [String] { settings[key]?.array?.compactMap(\.string) ?? [] }

  var body: some View {
    let done = signedIn
    let off = turnedOff || listed("disabledAgentMcpServers").contains(target.server)
    let quiet = dismissed || listed("dismissedMcpSignIns").contains(target.server)
    let allowed = target.providerThreadId != nil && SessionScopes.shared.allows("orchestration:operate", on: connection)
    let mayChange = SessionScopes.shared.allows("settings:write", on: connection)
    if target.requested, !done, !off {
      RequestCardSurface(icon: "person.badge.key", title: "Sign in to \(target.server)", tint: Theme.info) {
        Text("The agent needs this sign-in to use the server. You'll finish it in your browser.")
          .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
        if allowed { Button("Sign in", action: signIn).buttonStyle(.borderedProminent) }
      }
    } else {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        Image(systemName: done ? "checkmark.circle" : line.icon).accessibilityHidden(true)
        Text(done ? "Signed in to \(target.server)" : line.text).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        if off {
          Text("Turned off")
        } else if !done, !quiet {
          Group {
            if allowed { Button("Sign in", action: signIn) }
            if mayChange {
              Button("Turn off") { patch("disabledAgentMcpServers") { turnedOff = true } }
                .help("Stop starting \(target.server) with agents")
              Button("Don't ask again") { patch("dismissedMcpSignIns") { dismissed = true } }
                .help("Don't ask to sign in to \(target.server) again")
            }
          }
          .buttonStyle(.link).fixedSize()
        }
        if let error { Text(error).foregroundStyle(Theme.error) }
        Spacer(minLength: 0)
      }
      .font(.scaled(13))
      .foregroundStyle(done || quiet || off || line.tone == .quiet ? Theme.mutedForeground : Theme.warning)
    }
  }

  private func patch(_ key: String, done: @escaping () -> Void) {
    guard let connection else { return }
    Task {
      do {
        // The list is replaced whole, so it starts from the server's, not from a stale copy.
        let current = try await connection.call("server.getSettings", payload: .object([:]))
        let names = current[key]?.array?.compactMap(\.string) ?? []
        if !names.contains(target.server) {
          _ = try await connection.call(
            "server.updateSettings", payload: SettingsPatch.set(key, .array((names + [target.server]).map(JSON.string))))
        }
        done()
      } catch {
        self.error = "Could not change the setting."
      }
    }
  }
}

/// McpSignInDialog.tsx. The provider's page redirects to a local address on the agent's
/// machine, which this browser may not reach, so the reader can paste that address instead.
struct AgentSignInSheet: View {
  let target: McpSignInTarget
  let connection: RpcConnection
  /// `true` once the server is signed in.
  let close: (Bool) -> Void
  @State private var page: URL?
  @State private var callback = ""
  @State private var busy = true
  @State private var error: String?
  @State private var attempt = 0

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text("Sign in to \(target.server)").font(.ui(.headline))
      if let page {
        Text("Approve access in your browser. It then opens a page that may not load: copy that page's address and paste it here.")
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Open sign-in page") { NSWorkspace.shared.open(page) }
          Button("Copy link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(page.absoluteString, forType: .string)
          }
        }
        TextField("Address of the page your browser opened", text: $callback).textFieldStyle(.roundedBorder).onSubmit(finish)
      }
      if let error { Text(error).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        if error != nil, page == nil { Button("Try again") { attempt += 1 } }
        Button("Cancel", role: .cancel) { close(false) }.keyboardShortcut(.cancelAction)
        if page != nil {
          Button("Finish sign-in", action: finish).keyboardShortcut(.defaultAction)
            .disabled(busy || callback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
    .font(Theme.Text.sm)
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(460))
    .task(id: attempt) { await start() }
  }

  private func start() async {
    guard let provider = target.providerThreadId else { return close(false) }
    (busy, error) = (true, nil)
    defer { busy = false }
    do {
      let result = try await connection.call(
        "provider.mcpSignIn.start",
        payload: TimelinePayload.mcpSignIn(threadId: target.threadId, providerThreadId: provider, server: target.server))
      // No page means the server was signed in meanwhile.
      guard let address = result["authorizationUrl"]?.string else { return close(true) }
      guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
        error = "The server returned a sign-in address this app cannot open."
        return
      }
      page = url
      NSWorkspace.shared.open(url)
    } catch {
      self.error = SendFailure.describe(error)
    }
  }

  private func finish() {
    guard let provider = target.providerThreadId, !busy, !callback.isEmpty else { return }
    (busy, error) = (true, nil)
    Task {
      do {
        _ = try await connection.call(
          "provider.mcpSignIn.complete",
          payload: TimelinePayload.mcpSignIn(
            threadId: target.threadId, providerThreadId: provider, server: target.server, callbackUrl: callback))
        close(true)
      } catch {
        self.error = SendFailure.describe(error)
      }
      busy = false
    }
  }
}
