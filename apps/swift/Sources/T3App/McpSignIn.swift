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

  @State private var copied = false

  var body: some View {
    WebDialog(
      "Sign in to \(target.server)",
      description: "Approve access in your browser. It then opens a page that may not load: copy that page's address and paste it here.",
      footerStyle: .bare
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        if let page {
          HStack(spacing: Zoom.px(8)) {
            WebButton("Open sign-in page", icon: .externalLink, variant: .outline, size: .sm) { NSWorkspace.shared.open(page) }
            WebButton("Copy link", icon: copied ? .check : .copy, variant: .ghost, size: .sm) {
              Pasteboard.copy(page.absoluteString)
              copied = true
            }
          }
          VStack(alignment: .leading, spacing: Zoom.px(6)) {
            Text("Address of the page your browser opened").textStyle(.sm)
            WebInput(text: $callback).onSubmit(finish).disabled(busy)
          }
        } else if busy {
          Text("Starting the sign-in…").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
        }
        if let error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructiveForeground) }
      }
    } footer: {
      WebDialogClose()
      if error != nil, page == nil {
        WebButton("Try again") { attempt += 1 }
      } else {
        WebDialogAction("Finish sign-in", loading: page != nil && busy, action: finish)
          .disabled(page == nil || busy || callback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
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
