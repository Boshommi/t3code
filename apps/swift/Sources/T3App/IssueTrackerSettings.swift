import SwiftUI
import T3Core

/// The standalone issue trackers of one environment (IssueTrackerSettings.tsx): each connects with a credential, and
/// its projects read the tracker's teams. Git hosts' own issues use the source control sign-in.
struct IssueTrackerSettingsSection: View {
  let model: AppModel
  @State private var list: JSON = .null
  @State private var failure: String?

  var body: some View {
    let trackers = list["trackers"]?.array ?? []
    let added = list["accounts"]?.array ?? []
    if model.servesIssues, list.isNull || !trackers.isEmpty {
      SettingsSection("Issue trackers") {
        if list.isNull, let failure {
          SettingsRow("Could not load issue trackers", description: failure) {
            WebButton("Retry", variant: .outline, size: .xs) { Task { await reload() } }
          }
        } else if list.isNull {
          VStack(alignment: .leading, spacing: Zoom.px(12)) {
            WebSkeleton().frame(width: Zoom.px(160), height: Zoom.px(16))
            WebSkeleton().frame(height: Zoom.px(32))
          }
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
        }
        ForEach(trackers, id: \.accountKey) { tracker in
          let others = added.filter { $0["tracker"] == tracker["tracker"] }
          // Another account is added from the first one's row, which stays while any is connected.
          let more = model.capabilities["issueTrackerAccounts"]?.bool == true && (tracker["connected"]?.bool == true || !others.isEmpty)
          ForEach([tracker] + others, id: \.accountKey) { account in
            IssueTrackerRow(
              model: model, tracker: account,
              bindings: (list["bindings"]?.object ?? [:]).merging(list["accountBindings"]?.object ?? [:]) { $1 },
              canAdd: more && account["accountId"]?.string == nil, reload: reload)
          }
        }
      }
      .settingsTarget("Issue trackers")
      .task(id: "\(model.key) \(model.phase == .live)") { await reload() }
    }
  }

  private func reload() async {
    guard model.phase == .live else { return }
    do {
      list = try await model.setupCall("issueTrackers.list", [:])
      failure = nil
    } catch {
      if !(error is CancellationError) { failure = IssueFailure.describe(error) }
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

private struct IssueTrackerRow: View {
  let model: AppModel
  let tracker: JSON
  let bindings: [String: JSON]
  let canAdd: Bool
  let reload: () async -> Void
  @State private var expanded = false
  @State private var hovering = false
  @State private var busy = false
  /// Which form failed, so the new account's error is not shown under the saved one too.
  @State private var failure: (adding: Bool, text: String)?
  @State private var fields: [String: String]
  @State private var adding = false
  @State private var newFields: [String: String] = [:]

  init(model: AppModel, tracker: JSON, bindings: [String: JSON], canAdd: Bool, reload: @escaping () async -> Void) {
    (self.model, self.tracker, self.bindings, self.canAdd, self.reload) = (model, tracker, bindings, canAdd, reload)
    _fields = State(initialValue: (tracker["fields"]?.object ?? [:]).compactMapValues(\.string))
  }

  private var name: String { tracker["displayName"]?.string ?? tracker["tracker"]?.string ?? "" }
  private var noun: String { tracker["scopeNoun"]?.string ?? "team" }
  private var connected: Bool { tracker["connected"]?.bool == true }
  private var account: String? { tracker["account"]?.string }
  private var credential: String { tracker["credential"]?["label"]?.string ?? "Credential" }
  private var wanted: [JSON] { tracker["credential"]?["fields"]?.array ?? [] }

  var body: some View {
    let usable = connected && account != nil
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          HStack(spacing: Zoom.px(8)) {
            SettingsStatusMark(tone: usable ? Theme.success : Theme.mutedForeground.opacity(0.35)) {
              switch tracker["tracker"]?.string {
              case "linear": BrandIcon(.linear, size: 18)
              case "jira": BrandIcon(.jira, size: 18)
              default: EmptyView()
              }
            }
            Text(name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
            if let workspace = tracker["workspace"]?.string {
              Text(workspace).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            }
            if connected, account == nil { WebBadge("Credential rejected", variant: .destructive, size: .sm) }
          }
          Text(summary).textStyle(.xs.leading(times: 1.5)).foregroundStyle(Theme.mutedForeground.opacity(0.8))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        SettingsDisclosureButton(label: "Toggle \(name) details", expanded: $expanded)
      }
      .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
      if expanded {
        VStack(alignment: .leading, spacing: 0) { details(usable) }
          .padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(16))
          .disabled(busy || !SessionAccess.shared.allows("settings:write", on: model))
      }
    }
    .background(Theme.muted.opacity(hovering ? 0.2 : 0))
    .onHover { hovering = $0 }
    .onAppear { if Debug.environment["T3_SETTINGS_EXPAND"] == tracker["tracker"]?.string { expanded = true } }
  }

  /// state/issueTrackers.ts `issueTrackerSummary`.
  private var summary: String {
    let label = credential.split(separator: " ").map { $0 == $0.uppercased() ? String($0) : $0.lowercased() }.joined(separator: " ")
    guard connected else { return "Not connected. Add your \(label) to list its issues." }
    guard let account else { return tracker["detail"]?.string ?? "The saved credential was rejected." }
    let linked = bindings.values.filter { tracker.isAccount(of: $0) }.count
    return linked == 0
      ? "Connected as \(account) · no projects linked yet. Link one to a \(name) \(noun) to list its issues."
      : "Connected as \(account) · \(linked) \(linked == 1 ? "project" : "projects") linked"
  }

  @ViewBuilder private func details(_ usable: Bool) -> some View {
    fieldRows($fields)
    SettingsRow(credential) {
      VStack(alignment: .leading, spacing: 0) {
        if let help = tracker["credential"]?["helpUrl"]?.string, help.hasPrefix("https://") {
          Text("Stored on the server.").link("Create one", help)
        } else {
          Text("Stored on the server.")
        }
        problem(adding: false)
      }
    } control: {
      HStack(spacing: Zoom.px(8)) {
        CredentialInput(label: credential, configured: connected) { await connect($0, fields, adding: false) }
        if connected {
          SettingsIconButton(icon: .x, label: "Disconnect \(name)", destructive: true) { Task { await connect(nil, [:], adding: false) } }
        }
      }
      .frame(width: Zoom.px(224))
    }
    if usable { projects }
    if canAdd {
      if adding {
        fieldRows($newFields)
        SettingsRow(credential) {
          VStack(alignment: .leading, spacing: 0) {
            Text("For the new \(name) account.")
            problem(adding: true)
          }
        } control: {
          CredentialInput(label: credential, configured: false) { token in
            guard await connect(token, newFields, adding: true) else { return false }
            (adding, newFields) = (false, [:])
            return true
          }
          .frame(width: Zoom.px(224))
        }
      } else {
        SettingsRow("Another account", description: "Connect a second \(name) workspace or user.") {
          WebButton("Add account", icon: .plus, variant: .outline, size: .xs) { adding = true }
        }
      }
    }
  }

  @ViewBuilder private func problem(adding: Bool) -> some View {
    if let failure, failure.adding == adding { Text(failure.text).foregroundStyle(Theme.destructive) }
  }

  /// What a tracker needs beside its secret, such as a Jira site and email.
  private func fieldRows(_ values: Binding<[String: String]>) -> some View {
    ForEach(wanted, id: \.fieldKey) { field in
      SettingsRow(field["label"]?.string ?? field.fieldKey) {
        WebInput(
          field["placeholder"]?.string ?? "",
          text: Binding(get: { values.wrappedValue[field.fieldKey] ?? "" }, set: { values.wrappedValue[field.fieldKey] = $0 }), size: .sm
        )
        .frame(width: Zoom.px(224)).accessibilityLabel(field["label"]?.string ?? field.fieldKey)
      }
    }
  }

  /// One picker for each project: which of the tracker's teams it reads, if any.
  @ViewBuilder private var projects: some View {
    let scopes = tracker["scopes"]?.array ?? []
    let projects = (model.snapshot?["projects"]?.array ?? []).filter { $0["archivedAt"]?.string == nil && !model.isScratch($0) }
    if !projects.isEmpty, !scopes.isEmpty || bindings.values.contains(where: tracker.isAccount) {
      SettingsRow(
        "Projects",
        description:
          "Pick one or more \(name) \(noun)s for each project. Their issues list beside the repository's own, and agents file new issues in the first one unless asked for another."
      )
      ForEach(projects, id: \.id) { project in
        let title = project["title"]?.string ?? "Untitled"
        SettingsRow(title) { bindingMenu(scopes, project.id ?? "", title) }
      }
    }
  }

  private func bindingMenu(_ scopes: [JSON], _ projectId: String, _ title: String) -> some View {
    // A project bound to another tracker or account keeps that binding; this picker shows it unbound.
    let bound = bindings[projectId].map { tracker.isAccount(of: $0) ? $0.boundScopes : [] } ?? []
    let names = Dictionary(scopes.compactMap { scope in scope["key"]?.string.map { ($0, scope["name"]?.string ?? $0) } }) { first, _ in first }
    let keys = scopes.compactMap { $0["key"]?.string }
    let full = bound.count > IssueTrackerPayload.maxAdditionalScopes
    return WebMenu {
      for key in keys + bound.filter({ names[$0] == nil }) {
        WebMenuToggle(
          "\(names[key] ?? key) (\(key))",
          isOn: Binding(
            get: { bound.contains(key) },
            set: { on in Task { await bind(projectId, bound, on ? bound + [key] : bound.filter { $0 != key }) } }),
          disabled: full && !bound.contains(key))
      }
    } label: {
      Text(bound.isEmpty ? "Not bound" : bound.map { names[$0] ?? $0 }.joined(separator: ", ")).lineLimit(1)
    }
    .buttonStyle(WebSelectTriggerStyle(size: .sm, fill: true, minWidth: 0))
    .frame(width: Zoom.px(224))
    .accessibilityLabel("\(name) \(noun) for \(title)")
  }

  private func bind(_ projectId: String, _ current: [String], _ scopes: [String]) async {
    guard !busy else { return }
    busy = true
    let done = await model.settingsCall(
      "issueTrackers.bindProject",
      IssueTrackerPayload.bind(
        projectId: projectId, tracker: tracker["tracker"]?.string ?? "", accountId: tracker["accountId"]?.string, current: current, scopes: scopes),
      failure: "Could not bind project to \(name)", fallback: "The request failed.")
    if done != nil { await reload() }
    busy = false
  }

  /// `token` nil disconnects the account.
  @discardableResult private func connect(_ token: String?, _ values: [String: String], adding: Bool) async -> Bool {
    let values = values.mapValues(SettingsPatch.trimmed)
    if token != nil, let missing = wanted.first(where: { (values[$0.fieldKey] ?? "").isEmpty }) {
      failure = (adding, "Enter the \((missing["label"]?.string ?? missing.fieldKey).lowercased()) first.")
      return false
    }
    (busy, failure) = (true, nil)
    defer { busy = false }
    do {
      _ = try await model.setupCall(
        "issueTrackers.connect",
        IssueTrackerPayload.connect(
          tracker: tracker["tracker"]?.string ?? "", accountId: adding ? nil : tracker["accountId"]?.string, addAccount: adding, token: token,
          fields: token == nil ? [:] : values.filter { key, _ in wanted.contains { $0.fieldKey == key } }))
    } catch {
      failure = (adding, IssueFailure.describe(error))
      return false
    }
    await reload()
    return true
  }
}

extension JSON { fileprivate var fieldKey: String { self["key"]?.string ?? "" } }

/// `SecretInput`: sent on Return or when the field is left, and never shown again.
private struct CredentialInput: View {
  let label: String
  let configured: Bool
  let commit: (String) async -> Bool
  @State private var text = ""
  @State private var sending = false
  @FocusState private var focused: Bool

  var body: some View {
    WebInput(configured ? "Saved, type to replace" : "Not set", text: $text, size: .sm, secure: true)
      .focused($focused).accessibilityLabel(label)
      .onSubmit(send)
      .onChange(of: focused) { if !focused { send() } }
  }

  private func send() {
    let token = SettingsPatch.trimmed(text)
    guard !token.isEmpty, !sending else { return }
    sending = true
    Task {
      if await commit(token) { text = "" }
      sending = false
    }
  }
}
