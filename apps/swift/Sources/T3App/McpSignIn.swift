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
    if target.requested, !done, !off, allowed {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        HStack(spacing: Zoom.px(12)) {
          Icon(.globe, size: 20).foregroundStyle(Theme.mutedForeground)
            .frame(width: Zoom.px(36), height: Zoom.px(36))
            .box(Theme.background, border: Theme.border.opacity(0.6), radius: Theme.Radius.lg)
          Text("Sign in to \(target.server)").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          Spacer(minLength: 0)
          WebButton("Sign in", size: .xs, action: signIn)
        }
        Text("The agent needs this sign-in to use the server. You'll finish it in your browser.")
          .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      }
      .padding(Zoom.px(17))
      .box(Theme.card, border: Theme.border.opacity(0.6), radius: Theme.Radius.xl)
    } else {
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        Icon(target.requested ? .globe : line.icon, size: target.requested ? 16 : 14)
          .foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(16), height: Zoom.px(20)).accessibilityHidden(true)
        Text(!target.requested ? line.text : done ? "Signed in to \(target.server)" : "\(target.server) needs a sign-in in T3 Code")
          .textStyle(.sm)
        if done, target.requested {
          Icon(.check, size: 14).foregroundStyle(Theme.successForeground).frame(height: Zoom.px(20))
        } else if done {
          Text("Signed in").textStyle(.sm).foregroundStyle(Theme.successForeground).fixedSize()
        } else if off {
          Text("Turned off").textStyle(.sm).fixedSize()
        } else {
          Group {
            if allowed { Button("Sign in", action: signIn).accessibilityLabel("Sign in to \(target.server)") }
            // A dotted name is a provider's connector, which agents can't be kept from loading here.
            if mayChange, !target.server.contains(".") {
              Button("Turn off") { patch("disabledAgentMcpServers") { turnedOff = true } }
                .accessibilityLabel("Turn off \(target.server) for agents in T3 Code")
            } else if mayChange, !quiet {
              Button("Don't ask again") { patch("dismissedMcpSignIns") { dismissed = true } }
                .accessibilityLabel("Don't ask to sign in to \(target.server) again")
            }
          }
          .buttonStyle(.webInline()).textStyle(.sm).fixedSize()
        }
        if let error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructive) }
        Spacer(minLength: 0)
      }
      .foregroundStyle(Theme.mutedForeground)
      .padding(.vertical, Zoom.px(2))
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

/// Who signs in to an MCP server, and how: an agent for its thread, or T3 Code for every agent.
struct McpSignInFlow: Identifiable {
  let server: String
  /// The page to approve on; nil when it is signed in already.
  let start: @MainActor () async throws -> String?
  let complete: @MainActor (String) async throws -> Void
  /// Once the server is signed in.
  var done: @MainActor () -> Void = {}
  var id: String { server }

  static func thread(_ connection: RpcConnection?, threadId: String, providerThreadId: String, server: String, done: @escaping @MainActor () -> Void = {}) -> Self {
    let call = { @Sendable (method: String, callback: String?) async throws -> JSON in
      guard let connection else { throw RpcError.closed("Not connected") }
      return try await connection.call(
        method, payload: TimelinePayload.mcpSignIn(threadId: threadId, providerThreadId: providerThreadId, server: server, callbackUrl: callback))
    }
    return Self(
      server: server, start: { try await call("provider.mcpSignIn.start", nil)["authorizationUrl"]?.string },
      complete: { _ = try await call("provider.mcpSignIn.complete", $0) }, done: done)
  }

  @MainActor static func gateway(_ model: AppModel, server: String, projectId: String?, done: @escaping @MainActor () -> Void) -> Self {
    Self(
      server: server,
      start: { try await model.setupCall("mcpGateway.signIn.start", McpGatewayPayload.server(server, projectId: projectId))["authorizationUrl"]?.string },
      complete: { _ = try await model.setupCall("mcpGateway.signIn.complete", McpGatewayPayload.complete(server, projectId: projectId, callbackUrl: $0)) },
      done: done)
  }
}

/// McpSignInDialog.tsx. The provider's page redirects to a local address on the agent's machine, which this browser may
/// not reach, so the reader can paste that address instead.
struct McpSignInDialog: View {
  let flow: McpSignInFlow
  @Environment(\.webDismiss) private var dismiss
  @State private var page: URL?
  @State private var callback = ""
  @State private var busy = true
  @State private var error: String?
  @State private var attempt = 0
  private var address: String { callback.trimmingCharacters(in: .whitespacesAndNewlines) }

  @State private var copied = false

  var body: some View {
    WebDialog(
      "Sign in to \(flow.server)",
      description: "Approve access in your browser. It then opens a page that may not load: copy that page's address and paste it here.",
      footerStyle: .bare
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        if let page {
          VStack(alignment: .leading, spacing: Zoom.px(16)) {
            HStack(spacing: Zoom.px(8)) {
              WebButton("Open sign-in page", icon: .externalLink, variant: .outline, size: .sm) { openExternal(page.absoluteString) }
              WebButton("Copy link", icon: copied ? .check : .copy, variant: .ghost, size: .sm) {
                copyToPasteboard(page.absoluteString)
                copied = true
              }
            }
            WebFormField(title: "Address of the page your browser opened") {
              WebInput("", text: $callback).disabled(busy).onSubmit(finish).accessibilityLabel("Address of the page your browser opened")
            }
          }
        } else if busy {
          Text("Starting the sign-in…").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
        }
        if let error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructive).fixedSize(horizontal: false, vertical: true) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } footer: {
      WebDialogClose("Cancel")
      if page == nil, error != nil {
        WebDialogAction("Try again") { attempt += 1 }
      } else {
        WebDialogAction("Finish sign-in", action: finish).disabled(page == nil || busy || address.isEmpty)
      }
    }
    .task(id: attempt) { await start() }
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(2))
      copied = false
    }
  }

  private func start() async {
    (busy, error) = (true, nil)
    do {
      let found = try await flow.start()
      guard !Task.isCancelled else { return }
      busy = false
      // No page means the server was signed in meanwhile.
      guard let found else { return signedIn() }
      guard let url = URL(string: found), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
        error = "The server returned a sign-in address this app cannot open."
        return
      }
      page = url
    } catch {
      guard !Task.isCancelled else { return }
      (busy, self.error) = (false, setupErrorMessage(error, fallback: "Try again."))
    }
  }

  private func finish() {
    guard page != nil, !busy, !address.isEmpty else { return }
    (busy, error) = (true, nil)
    Task {
      do {
        try await flow.complete(address)
        signedIn()
      } catch {
        self.error = setupErrorMessage(error, fallback: "Try again.")
      }
      busy = false
    }
  }

  private func signedIn() {
    dismiss()
    flow.done()
    WebToasts.show(.success, "Signed in to \(flow.server)")
  }
}
