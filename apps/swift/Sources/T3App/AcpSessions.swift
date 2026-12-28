import SwiftUI
import T3Core

/// An ACP agent's own sessions, which can be imported as threads, and the model providers it can be pointed at
/// (AcpSessionManagementSection.tsx).
struct AcpSessionsSection: View {
  let model: AppModel
  let instanceId: String
  let provider: JSON
  let readOnly: Bool
  @State private var pickedProject = ""
  @State private var sessions: [JSON] = []
  @State private var cursor: String?
  @State private var providers: [JSON] = []
  @State private var drafts: [String: Draft] = [:]
  /// Names the call under way: "sessions", "providers", "logout", or an action and the id it is for.
  @State private var busy: String?

  struct Draft { var apiType = "", baseUrl = "", headers = "" }

  private var projects: [JSON] { model.projectList }
  private var projectId: String? { projects.contains { $0["id"]?.string == pickedProject } ? pickedProject : projects.first?["id"]?.string }
  private var canList: Bool { provider["nativeSessions"]?["canList"]?.bool == true }
  private var canLogOut: Bool { provider["auth"]?["canLogout"]?.bool == true && provider["setup"]?["canAuthenticate"]?.bool != true }
  private var canConfigure: Bool { provider["configurableProviders"]?.bool == true }
  private var canImport: Bool { ["canLoad", "canResume"].contains { provider["nativeSessions"]?[$0]?.bool == true } }
  private var canDelete: Bool { provider["nativeSessions"]?["canDelete"]?.bool == true }
  private var canRead: Bool { SessionAccess.shared.allows("orchestration:read", on: model) }
  private var canOperate: Bool { SessionAccess.shared.allows("orchestration:operate", on: model) }

  var body: some View {
    if canList || canLogOut || canConfigure {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: 0) {
          SettingsRow("Native sessions", description: "Resume agent-owned conversations as T3 threads.", status: {
            if canList, projects.isEmpty { Text("Add a project before importing sessions.") }
          }) {
            if canLogOut { WebButton(busy == "logout" ? "Logging out" : "Log out", variant: .outline, size: .sm) { logOut() }.disabled(readOnly || busy != nil) }
            if canList, !projects.isEmpty {
              projectSelect("Project for ACP sessions", size: .sm).frame(width: Zoom.px(160))
              WebButton(busy == "sessions" ? "Loading" : sessions.isEmpty ? "List sessions" : "Refresh", variant: .outline, size: .sm) { load() }
                .disabled(!canRead || busy != nil)
            }
          }
          if !sessions.isEmpty || cursor != nil { sessionList }
        }
        if canConfigure { providerList }
      }
      .onChange(of: projectId) { (sessions, cursor, providers, drafts) = ([], nil, [], [:]) }
    }
  }

  private func projectSelect(_ label: String, size: WebSelectSize) -> some View {
    WebSelect(
      label, selection: Binding(get: { projectId ?? "" }, set: { pickedProject = $0 }),
      options: projects.map { WebOption($0["id"]?.string ?? "", $0["title"]?.string ?? "") }, size: size, fill: true
    )
    .disabled(!canRead || busy != nil)
  }

  private var sessionList: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      if !sessions.isEmpty {
        lines(sessions, id: "sessionId") { session in
          let id = session["sessionId"]?.string ?? ""
          let imported = session["importedThreadId"]?.string != nil
          let finished = imported && session["nativeHistoryPending"]?.bool != true
          HStack(spacing: Zoom.px(12)) {
            VStack(alignment: .leading, spacing: 0) {
              Text(session["title"]?.string ?? id).textStyle(.xs).foregroundStyle(Theme.foreground).lineLimit(1)
              Text(id).textStyle(.xs3, mono: true).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Zoom.px(4)) {
              WebButton(finished ? "Imported" : busy == "import \(id)" ? "Importing" : "Import", variant: .ghostMuted, size: .xs) { importSession(session) }
                .disabled(!canOperate || !canImport || finished || busy != nil)
              if canDelete {
                WebButton(busy == "delete \(id)" ? "Deleting" : "Delete", variant: .ghostMuted, size: .xs) { delete(session) }
                  .disabled(!canOperate || imported || busy != nil)
              }
            }
          }
          .padding(.vertical, Zoom.px(8))
        }
      }
      if let cursor {
        WebButton(busy == "sessions" ? "Loading" : "Load more", variant: .ghostMuted, size: .xs) { load(cursor) }.disabled(!canRead || busy != nil)
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(12))
  }

  private var providerList: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(8)) {
        VStack(alignment: .leading, spacing: 0) {
          Text("Agent providers").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
          Text("Configure non-secret routing. Headers are write-only.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
        Spacer(minLength: 0)
        WebButton(busy == "providers" ? "Loading" : providers.isEmpty ? "List providers" : "Refresh", variant: .outline, size: .xs) {
          Task { await loadProviders() }
        }
        .disabled(!canRead || busy != nil || projectId == nil)
      }
      if !canList, projects.count > 1 { projectSelect("Project for ACP providers", size: .xs).frame(width: Zoom.px(192)) }
      if !providers.isEmpty { lines(providers, id: "providerId", row: providerRow) }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
    .overlay(alignment: .top) { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
  }

  private func providerRow(_ provider: JSON) -> some View {
    let id = provider["providerId"]?.string ?? ""
    let draft = Binding(get: { drafts[id] ?? Draft() }, set: { drafts[id] = $0 })
    let configured = provider["current"]?.object != nil
    let required = provider["required"]?.bool == true
    let locked = readOnly || busy != nil
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(8)) {
        VStack(alignment: .leading, spacing: 0) {
          Text(id).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          Text((configured ? "Configured" : "Disabled") + (required ? " · Required" : "")).textStyle(.xs3).foregroundStyle(Theme.mutedForeground)
        }
        Spacer(minLength: 0)
        HStack(spacing: Zoom.px(4)) {
          WebButton(busy == "save \(id)" ? "Saving" : "Save", variant: .outline, size: .xs) { save(id, draft.wrappedValue) }
            .disabled(locked || draft.wrappedValue.apiType.isEmpty || draft.wrappedValue.baseUrl.isEmpty)
          if !required, configured { WebButton("Disable", variant: .ghostMuted, size: .xs) { disable(id) }.disabled(locked) }
        }
      }
      HStack(spacing: Zoom.px(8)) {
        WebSelect(
          "\(id) protocol", selection: draft.apiType, options: (provider["supported"]?.array ?? []).compactMap(\.string).map { WebOption($0, $0) },
          size: .sm, fill: true
        )
        .frame(width: Zoom.px(144))
        WebInput("https://api.example.com", text: draft.baseUrl, size: .sm).accessibilityLabel("\(id) base URL")
      }
      WebInput("Write-only headers JSON, e.g. {\"Authorization\":\"Bearer …\"}", text: draft.headers, size: .sm, secure: true)
        .accessibilityLabel("\(id) write-only headers JSON")
    }
    .disabled(locked)
    .padding(.vertical, Zoom.px(12))
  }

  /// Rows between hairlines, with one above and below.
  private func lines(_ items: [JSON], id: String, @ViewBuilder row: @escaping (JSON) -> some View) -> some View {
    VStack(spacing: 0) {
      Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
      ForEach(items, id: \.[id]?.string) { item in
        row(item)
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
      }
    }
  }

  // MARK: Calls

  private func call(_ name: String, _ method: String, _ fields: [String: JSON] = [:], failure: String) async -> JSON? {
    guard busy == nil else { return nil }
    busy = name
    defer { busy = nil }
    var input = fields
    input["instanceId"] = .string(instanceId)
    let asked = projectId
    if name != "logout" { input["projectId"] = asked.map(JSON.string) }
    let result = await model.settingsCall(method, .object(input), failure: failure, fallback: "The agent did not answer.")
    // An answer for a project no longer picked says nothing about this one.
    return asked == projectId ? result : nil
  }

  private func load(_ next: String? = nil) {
    Task {
      let fields: [String: JSON] = next.map { ["cursor": .string($0)] } ?? [:]
      guard let result = await call("sessions", "server.listAcpRegistrySessions", fields, failure: "Could not list ACP sessions") else { return }
      let page = result["sessions"]?.array ?? []
      sessions = next == nil ? page : sessions + page.filter { new in !sessions.contains { $0["sessionId"] == new["sessionId"] } }
      cursor = result["longNextCursor"]?.string ?? result["nextCursor"]?.string
    }
  }

  private func importSession(_ session: JSON) {
    let id = session["sessionId"]?.string ?? ""
    var fields: [String: JSON] = ["sessionId": .string(id)]
    for key in ["title", "updatedAt"] {
      if let text = session[key]?.string.map(SettingsPatch.trimmed), !text.isEmpty { fields[key] = .string(text) }
    }
    Task {
      guard let result = await call("import \(id)", "server.importAcpRegistrySession", fields, failure: "Could not import ACP session") else { return }
      sessions = sessions.map { $0["sessionId"] == session["sessionId"] ? $0.setting("importedThreadId", result["threadId"]).setting("nativeHistoryPending", nil) : $0 }
      WebToasts.show(.success, result["imported"]?.bool == true ? "ACP session imported" : "ACP session already imported")
    }
  }

  private func delete(_ session: JSON) {
    let id = session["sessionId"]?.string ?? ""
    Task {
      guard await WebConfirm.ask("Permanently delete native ACP session \"\(session["title"]?.string ?? id)\"?", variant: .destructive, confirm: "Delete"),
        await call("delete \(id)", "server.deleteAcpRegistrySession", ["sessionId": .string(id)], failure: "Could not delete ACP session") != nil
      else { return }
      sessions.removeAll { $0["sessionId"]?.string == id }
    }
  }

  private func logOut() {
    Task {
      if await call("logout", "server.logoutAcpRegistry", failure: "Could not log out of ACP agent") != nil { (sessions, cursor) = ([], nil) }
    }
  }

  /// `reset` takes the saved values of that provider; the others keep what was typed.
  private func loadProviders(reset: String? = nil) async {
    guard let result = await call("providers", "server.listAcpRegistryProviders", failure: "Could not list ACP providers") else { return }
    providers = result["providers"]?.array ?? []
    drafts = Dictionary(providers.map { provider in
      let id = provider["providerId"]?.string ?? ""
      let saved = Draft(
        apiType: provider["current"]?["apiType"]?.string ?? provider["supported"]?.array?.first?.string ?? "",
        baseUrl: provider["current"]?["baseUrl"]?.string ?? "")
      return (id, reset != nil && reset != id ? drafts[id] ?? saved : saved)
    }, uniquingKeysWith: { a, _ in a })
  }

  private func save(_ id: String, _ draft: Draft) {
    var fields: [String: JSON] = ["providerId": .string(id), "apiType": .string(draft.apiType), "baseUrl": .string(draft.baseUrl)]
    if !SettingsPatch.trimmed(draft.headers).isEmpty {
      guard let headers = try? JSON.parse(Data(draft.headers.utf8)) else {
        WebToasts.show(.error, "Invalid provider headers", description: "Headers must be valid JSON.")
        return
      }
      guard let values = headers.object, values.values.allSatisfy({ $0.string != nil }) else {
        WebToasts.show(.error, "Invalid provider headers", description: "Headers must be a JSON object with string values.")
        return
      }
      fields["headers"] = headers
    }
    Task {
      if await call("save \(id)", "server.setAcpRegistryProvider", fields, failure: "Could not configure ACP provider") != nil { await loadProviders(reset: id) }
    }
  }

  private func disable(_ id: String) {
    Task {
      guard await WebConfirm.ask("Disable ACP provider \"\(id)\"?", variant: .destructive, confirm: "Disable"),
        await call("save \(id)", "server.disableAcpRegistryProvider", ["providerId": .string(id)], failure: "Could not disable ACP provider") != nil
      else { return }
      await loadProviders(reset: id)
    }
  }
}
