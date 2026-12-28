import SwiftUI
import T3Core
import T3Net

/// Standalone trackers of one server: which are connected, as whom, and which project reads which
/// team (apps/web/src/components/settings/IssueTrackerSettings.tsx). Git hosts' own issues need no
/// setup here; they use the source control credentials.
struct IssueTrackerSettingsSection: View {
  let model: AppModel
  @State private var list: JSON = .null
  @State private var error: String?
  @State private var busy = false
  @State private var expanded: Set<String> = []
  @State private var adding: String?

  private var accounts: [JSON] { (list["trackers"]?.array ?? []) + (list["accounts"]?.array ?? []) }
  private var bindings: [String: JSON] {
    (list["bindings"]?.object ?? [:]).merging(list["accountBindings"]?.object ?? [:]) { $1 }
  }
  private var canWrite: Bool { model.viewConnection.map { SessionScopes.shared.allows("settings:write", on: $0) } ?? false }

  var body: some View {
    if model.servesIssues {
      SettingsSection("Issue trackers") {
        if accounts.isEmpty { SettingsRow(error == nil ? "Reading trackers…" : "Trackers unavailable") }
        ForEach(accounts, id: \.accountKey) { tracker in
          let key = tracker.accountKey
          let name = tracker["displayName"]?.string ?? key
          SettingsRow(name, description: summary(tracker)) {
            Button(expanded.contains(key) ? "Hide" : tracker["connected"]?.bool == true ? "Manage…" : "Connect…") {
              expanded.formSymmetricDifference([key])
            }
            .controlSize(.small)
          }
          if expanded.contains(key) {
            details(tracker, name: name)
            if tracker["connected"]?.bool == true, tracker["accountId"]?.string == nil,
              model.capabilities["issueTrackerAccounts"]?.bool == true
            {
              if adding == key {
                IssueTrackerCredentialForm(tracker: tracker, adding: true, enabled: canWrite && !busy) { token, fields in
                  await connect(tracker, adding: true, token: token, fields: fields)
                }
              } else {
                SettingsRow("Another account", description: "Connect a second \(name) workspace or user.") {
                  Button("Add account") { adding = key }.controlSize(.small).disabled(!canWrite)
                }
              }
            }
          }
        }
      }
      .task(id: model.phase == .live) { await reload() }
      if let error { Text(error).font(Theme.Text.xs).foregroundStyle(Theme.error).textSelection(.enabled).padding(.horizontal, 16) }
    }
  }

  /// state/issueTrackers.ts `issueTrackerSummary`.
  private func summary(_ tracker: JSON) -> String {
    let credential = (tracker["credential"]?["label"]?.string ?? "credential").split(separator: " ")
      .map { $0 == $0.uppercased() ? String($0) : $0.lowercased() }.joined(separator: " ")
    guard tracker["connected"]?.bool == true else { return "Not connected. Add your \(credential) to list its issues." }
    guard let account = tracker["account"]?.string else { return tracker["detail"]?.string ?? "The saved credential was rejected." }
    let linked = bindings.values.filter { tracker.isAccount(of: $0) }.count
    guard linked > 0 else {
      let noun = "\(tracker["displayName"]?.string ?? "") \(tracker["scopeNoun"]?.string ?? "")"
      return "Connected as \(account) · no projects linked yet. Link one to a \(noun) to list its issues."
    }
    return "Connected as \(account) · \(linked) \(linked == 1 ? "project" : "projects") linked"
  }

  @ViewBuilder private func details(_ tracker: JSON, name: String) -> some View {
    IssueTrackerCredentialForm(tracker: tracker, adding: false, enabled: canWrite && !busy) { token, fields in
      await connect(tracker, adding: false, token: token, fields: fields)
    }
    if tracker["connected"]?.bool == true {
      SettingsRow("Disconnect \(name)", description: "Removes the stored credential and unlinks its projects.") {
        Button("Disconnect", role: .destructive) { Task { await connect(tracker, adding: false, token: nil, fields: [:]) } }
          .controlSize(.small).disabled(!canWrite || busy)
      }
      let scopes = tracker["scopes"]?.array ?? []
      if !scopes.isEmpty {
        let noun = tracker["scopeNoun"]?.string ?? "team"
        SettingsRow(
          "Projects",
          description:
            "Pick one or more \(name) \(noun)s for each project. Their issues list beside the repository's own, and agents file new issues in the first one unless asked for another.")
        ForEach((model.snapshot?["projects"]?.array ?? []).filter { $0["archivedAt"]?.string == nil }, id: \.id) { project in
          SettingsRow(project["title"]?.string ?? "Untitled") { bindingMenu(tracker, scopes, project.id ?? "") }
        }
      }
    }
  }

  private func bindingMenu(_ tracker: JSON, _ scopes: [JSON], _ projectId: String) -> some View {
    let binding = bindings[projectId]
    let bound = binding.map { tracker.isAccount(of: $0) ? $0.boundScopes : [] } ?? []
    let offered = scopes.compactMap { $0["key"]?.string }
    return Menu(bound.isEmpty ? "Not bound" : bound.joined(separator: ", ")) {
      ForEach(offered + bound.filter { !offered.contains($0) }, id: \.self) { key in
        let title = scopes.first { $0["key"]?.string == key }?["name"]?.string
        Toggle(title.map { $0 == key ? key : "\($0) (\(key))" } ?? key, isOn: Binding(
          get: { bound.contains(key) },
          set: { on in
            Task {
              await call("issueTrackers.bindProject", IssueTrackerPayload.bind(
                projectId: projectId, tracker: tracker["tracker"]?.string ?? "", accountId: tracker["accountId"]?.string, current: bound,
                scopes: on ? bound + [key] : bound.filter { $0 != key }))
            }
          }))
      }
    }
    .fixedSize().controlSize(.small).disabled(!canWrite || busy)
  }

  private func connect(_ tracker: JSON, adding: Bool, token: String?, fields: [String: String]) async -> Bool {
    let done = await call("issueTrackers.connect", IssueTrackerPayload.connect(
      tracker: tracker["tracker"]?.string ?? "", accountId: adding ? nil : tracker["accountId"]?.string, addAccount: adding, token: token,
      fields: fields))
    if done { self.adding = nil }
    return done
  }

  @discardableResult
  private func call(_ method: String, _ payload: JSON) async -> Bool {
    guard let connection = model.viewConnection else { return false }
    busy = true
    defer { busy = false }
    do {
      _ = try await connection.call(method, payload: payload)
    } catch {
      self.error = IssueFailure.describe(error)
      return false
    }
    await reload()
    return true
  }

  private func reload() async {
    guard let connection = model.viewConnection else { return }
    await SessionScopes.shared.load(connection)
    do {
      list = try await connection.call("issueTrackers.list", payload: [:])
      error = nil
    } catch {
      if !(error is CancellationError) { self.error = IssueFailure.describe(error) }
    }
  }
}

extension JSON {
  fileprivate var accountKey: String { "\(self["tracker"]?.string ?? "")|\(self["accountId"]?.string ?? "")" }
  fileprivate var boundScopes: [String] {
    [self["scope"]].compactMap { $0?.string } + (self["additionalScopes"]?.array ?? []).compactMap(\.string)
  }
  /// Whether a project binding reads through this account of the tracker.
  fileprivate func isAccount(of binding: JSON) -> Bool {
    binding["tracker"]?.string == self["tracker"]?.string && binding["accountId"]?.string == self["accountId"]?.string
  }
}

/// The credential stays in this view until it is sent; the server never returns it.
private struct IssueTrackerCredentialForm: View {
  let tracker: JSON
  let adding: Bool
  let enabled: Bool
  let connect: (String, [String: String]) async -> Bool
  @State private var token = ""
  @State private var fields: [String: String] = [:]

  private var wanted: [JSON] { tracker["credential"]?["fields"]?.array ?? [] }

  private func value(_ key: String) -> String { fields[key] ?? (adding ? "" : tracker["fields"]?[key]?.string ?? "") }

  var body: some View {
    let label = tracker["credential"]?["label"]?.string ?? "Credential"
    ForEach(wanted.indices, id: \.self) { index in
      let key = wanted[index]["key"]?.string ?? ""
      SettingsRow(wanted[index]["label"]?.string ?? key) {
        TextField("", text: Binding(get: { value(key) }, set: { fields[key] = $0 }), prompt: Text(wanted[index]["placeholder"]?.string ?? ""))
          .textFieldStyle(.roundedBorder).frame(width: 224)
      }
    }
    SettingsRow(label, description: "Stored on the server.") {
      if let help = tracker["credential"]?["helpUrl"]?.string.flatMap(URL.init(string:)), help.scheme == "https" {
        Link("Create one", destination: help).font(Theme.Text.xs)
      }
      SecureField("", text: $token, prompt: Text(!adding && tracker["connected"]?.bool == true ? "Replace the saved one" : label))
        .textFieldStyle(.roundedBorder).frame(width: 200)
        .onSubmit(send)
      Button(adding ? "Add" : "Save", action: send).controlSize(.small).disabled(!ready)
    }
  }

  private var ready: Bool {
    enabled && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && wanted.allSatisfy { !value($0["key"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  private func send() {
    guard ready else { return }
    let sent = token.trimmingCharacters(in: .whitespacesAndNewlines)
    let extra = Dictionary(uniqueKeysWithValues: wanted.compactMap { $0["key"]?.string }.map {
      ($0, value($0).trimmingCharacters(in: .whitespacesAndNewlines))
    })
    Task { if await connect(sent, extra) { token = "" } }
  }
}

/// The same section over the issues page, for each server that serves issues.
struct IssueTrackersSheet: View {
  let state: AppState
  let done: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          ForEach(state.environments.filter { $0.servesIssues && $0.phase == .live }, id: \.key) { environment in
            if state.environments.count > 1 { Text(state.label(environment)).font(.ui(.title3)).padding(.horizontal, 16) }
            IssueTrackerSettingsSection(model: environment)
          }
          Text("GitHub, GitLab and other git hosts use the account set up under Settings → Source Control.")
            .font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, 16)
        }
        .padding(20)
      }
      Divider()
      HStack {
        Spacer()
        Button("Done", action: done).keyboardShortcut(.cancelAction)
      }
      .padding(12)
    }
    .frame(width: Zoom.px(680), height: Zoom.px(520))
    .background(Theme.background)
  }
}
