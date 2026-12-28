import SwiftUI
import T3Core

/// What a linked machine's agents may do there (`accessConfig`).
private let linkAccess =
  [RuntimeMode(id: "read-only", label: "Read only", icon: .eye, detail: "Read projects and threads. Cannot start, message or change anything.")]
  + RuntimeMode.all

/// LinkedEnvironmentsSettings.tsx: machines the agents of one environment can work on.
struct LinkedEnvironmentsSection: View {
  let state: AppState
  let model: AppModel
  let label: String?
  let first: Bool
  @State private var links: [JSON]?
  @State private var linking = false
  @State private var busy: String?
  @State private var error: String?

  private var canLink: Bool { SessionAccess.shared.allows("access:write", on: model) }

  var body: some View {
    SettingsSection(["Linked environments", label].compactMap { $0 }.joined(separator: " · ")) {
      if canLink { WebButton("Link", icon: .plus, size: .xs) { linking = true } }
    } content: {
      if let error {
        SettingsRow("Could not load linked environments", description: error)
      } else if let links {
        if links.isEmpty {
          SettingsRow(
            "No linked environments",
            description: "Link another machine running T3 Code, such as a VPS, so agents here can launch and drive threads there.")
        }
        ForEach(links, id: \.linkedId) { row($0) }
      } else {
        SettingsRow("Loading linked environments…")
      }
    }
    .settingsTarget("Linked environments")
    .task { await load() }
    // Listing probes every linked machine, so it runs when the window comes back rather than on a timer.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await load() } }
    .onAppear { if first, Debug.settingsSheet("link-environment") { linking = true } }
    .webDialog(isPresented: $linking, width: 448) {
      LinkEnvironmentDialog(state: state, model: model, linked: Set((links ?? []).map(\.linkedId))) { Task { await load() } }
    }
  }

  private func row(_ link: JSON) -> some View {
    let health = PeerLinkHealth(link, nowMs: Date().timeIntervalSince1970 * 1000)
    let color: Color = switch health {
    case .reachable(nil): Theme.success
    case .reachable: Theme.warning
    case .expired, .failing: Theme.destructive
    case .unreachable: Theme.mutedForeground.opacity(0.3)
    }
    let access = link["access"]?.string ?? ""
    return HStack(spacing: Zoom.px(16)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        HStack(spacing: Zoom.px(6)) {
          Circle().fill(color).frame(width: Zoom.px(8), height: Zoom.px(8)).webTooltip(health.text)
          Text(link["label"]?.string ?? "").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        }
        .frame(minHeight: Zoom.px(20))
        Text("\(linkAccess.first { $0.id == access }?.label ?? access) · \(health.text)").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          .fixedSize(horizontal: false, vertical: true)
        Text((link["urls"]?.array ?? []).compactMap(\.string).joined(separator: ", ")).textStyle(.xs)
          .foregroundStyle(Theme.mutedForeground.opacity(0.8)).lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if canLink {
        let forgetting = busy == link.linkedId
        WebButton(forgetting ? "Forgetting…" : "Forget", variant: .destructiveOutline, size: .xs) { Task { await forget(link) } }.disabled(forgetting)
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  private func load() async {
    do {
      links = try await model.setupCall("peerLinks.list", [:])["links"]?.array ?? []
      error = nil
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "The environment request failed.") }
    }
  }

  private func forget(_ link: JSON) async {
    let name = link["label"]?.string ?? ""
    let sure = await WebConfirm.ask(
      "Forget \(name)? Agents here stop working there, and their session on \(name) ends too if it answers.", variant: .destructive)
    guard sure else { return }
    busy = link.linkedId
    let result = await model.settingsCall(
      "peerLinks.unlink", AccessPayload.unlink(link.linkedId), failure: "Could not forget the link", fallback: "The environment request failed.")
    if let result, result["removed"]?.bool == true, result["endedThere"]?.bool != true {
      WebToasts.show(
        .warning, "\(name) did not answer", description: "Revoke \"T3 Code · …\" in \(name)'s Sharing & access to end the session there too.")
    }
    await load()
    busy = nil
  }
}

extension JSON {
  fileprivate var linkedId: String { self["environmentId"]?.string ?? "" }
}

/// `LinkEnvironmentDialog`: a machine this app is connected to, whose code it asks for itself, or an address with a code.
private struct LinkEnvironmentDialog: View {
  let state: AppState
  let model: AppModel
  let linked: Set<String>
  let done: () -> Void
  /// Empty is another address; nil until the user picks.
  @State private var choice: String?
  @State private var address = ""
  /// Kept with the target it was typed for, so it never goes to another machine.
  @State private var pasted = (key: "", code: "")
  @State private var access = "approval-required"
  @State private var both = false
  @State private var linking = false
  /// Machines that would not give this app a code.
  @State private var refused: Set<String> = []
  @Environment(\.webDismiss) private var dismiss

  private func id(_ environment: AppModel) -> String { environment.config["environment"]?["environmentId"]?.string ?? "" }

  private var machines: [AppModel] { state.environments.filter { $0 !== model && !id($0).isEmpty } }

  /// The linking server calls the address itself, so a loopback one only works between servers on this Mac.
  private func reaches(_ target: AppModel, from source: AppModel) -> Bool {
    !PairingShare.isLoopback(target.server.httpBase.host() ?? "") || target.serverIsLocal && source.serverIsLocal
  }

  private func mints(_ machine: AppModel) -> Bool {
    machine.phase == .live && machine.capabilities["peerLinkPairingCodes"]?.bool == true && !refused.contains(machine.key)
      && SessionAccess.shared.holds("access:write", on: machine)
  }

  /// `useLinkBackOffers`: why the other machine cannot link back, or nil when it can.
  private func backBlock(_ machine: AppModel) -> String? {
    let (target, source) = (state.label(machine), state.label(model))
    if machine.capabilities["peerLinks"]?.bool != true { return "\(target) cannot link back: Linked environments is off there." }
    if !SessionAccess.shared.holds("access:write", on: machine) { return "\(target) cannot link back: your session there cannot create links." }
    if !mints(model) { return "\(target) cannot link back: your session on \(source) cannot create pairing codes." }
    return reaches(model, from: machine) ? nil : "\(target) cannot link back: this app has no address for \(source) it can reach."
  }

  var body: some View {
    let machines = machines
    let selected = choice ?? (machines.isEmpty ? "" : nil)
    let machine = selected.flatMap { key in machines.first { $0.key == key } }
    let needsAddress = selected != nil && machine.map { !reaches($0, from: model) } ?? true
    let mint = machine.map(mints) ?? false
    let key = "\(selected ?? "")\n\(needsAddress ? SettingsPatch.trimmed(address) : "")"
    let code = pasted.key == key ? pasted.code : ""
    let ready = selected != nil && (!needsAddress || !SettingsPatch.trimmed(address).isEmpty) && (mint || !SettingsPatch.trimmed(code).isEmpty)
    let source = state.label(model)
    WebDialog(
      "Link \(source) to \(machine.map(state.label) ?? "another machine")",
      description:
        "Agents here can then launch, message and wait on threads there. It appears under Clients in that environment's Sharing & access, where it can be revoked.",
      footerStyle: .bare
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        if !machines.isEmpty {
          field("Machine") {
            WebSelect(
              "Machine", selection: Binding(get: { selected ?? Self.none }, set: { (choice, both) = ($0, false) }),
              options: machines.map { machine in
                WebOption(machine.key, state.label(machine), icon: .server, detail: linked.contains(id(machine)) ? "Linked" : nil)
              } + [WebOption("", "Another address…")], placeholder: "Choose a machine", fill: true)
          }
        }
        if let machine, linked.contains(id(machine)) { note("Already linked. Linking again renews it with the access you pick.") }
        if needsAddress {
          field("Address") {
            WebInput("https://box.example.ts.net", text: $address).accessibilityLabel("Address")
            if let machine {
              note("This app has no address for \(state.label(machine)) that another machine can reach. Enter its https or Tailscale address.")
            }
          }
          if !SettingsPatch.trimmed(address).isEmpty {
            WebCallout(
              "Check this address",
              description:
                "This app cannot confirm it is one of your machines. The pairing code you paste is sent there.\n\(destination(address))",
              variant: .warning)
          }
        }
        if selected != nil, !mint {
          field("Pairing code") {
            WebInput(
              machine == nil ? "From Sharing & access there, or t3 pair" : "Paste the code",
              text: Binding(get: { code }, set: { pasted = (key, $0) })
            )
            .accessibilityLabel("Pairing code")
            if let machine {
              let name = state.label(machine)
              if SessionAccess.shared.granted(on: machine)?.contains("access:write") == false {
                note("Your session on \(name) cannot create pairing codes.")
              }
              note("Create a link on \(name): Settings → Sharing & access → Clients → Create link, then paste its code here.")
            }
          }
        }
        field("What agents here may do there") {
          WebSelect(
            "What agents here may do there", selection: $access,
            options: linkAccess.map { WebOption($0.id, $0.label, icon: $0.icon, description: $0.detail) }, fill: true)
          note(
            "\(linkAccess.first { $0.id == access }?.detail ?? "") An agent never gets more access there than its own mode here. Below full access, it can change only threads this link started, not that machine's own threads, projects or settings."
          )
        }
        if let machine {
          if let block = backBlock(machine) { note(block) } else { backOffer(state.label(machine), source) }
        }
      }
      .disabled(linking)
    } footer: {
      WebDialogClose().disabled(linking)
      WebDialogAction(linking ? "Linking…" : "Link") { link(machine, needsAddress ? SettingsPatch.trimmed(address) : nil, mint ? nil : code) }
        .disabled(linking || !ready)
    }
    .task { for machine in machines + [model] { await SessionAccess.shared.load(machine) } }
  }

  private static let none = "none"

  private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      Text(title).textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
      content()
    }
  }

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
  }

  private func backOffer(_ target: String, _ source: String) -> some View {
    HStack(alignment: .top, spacing: Zoom.px(10)) {
      WebCheckbox(isOn: $both).padding(.top, Zoom.px(2)).accessibilityLabel("Also link \(target) back to \(source)")
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text("Also link \(target) back to \(source)").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        note("Agents on \(target) can then work on \(source) too.")
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { if !linking { both.toggle() } }
  }

  /// `linkDestination`: where a typed address leads.
  private func destination(_ address: String) -> String {
    let typed = SettingsPatch.trimmed(address)
    return URL(string: typed.contains("://") ? typed : "https://\(typed)")?.host() ?? typed
  }

  private func code(from machine: AppModel) async throws -> String {
    guard let connection = machine.viewConnection else { throw CancellationError() }
    let minted = try await connection.post("/api/auth/pairing-token", body: AccessPayload.linkPairing(access: access))
    return minted["credential"]?.string ?? ""
  }

  private func link(_ machine: AppModel?, _ typed: String?, _ code: String?) {
    linking = true
    Task {
      defer { linking = false }
      let pairing: String
      if let code { pairing = SettingsPatch.trimmed(code) } else {
        guard let machine else { return }
        do { pairing = try await self.code(from: machine) } catch {
          refused.insert(machine.key)
          WebToasts.show(.error, "Could not link the environment", description: setupErrorMessage(error, fallback: "The environment request failed."))
          return
        }
      }
      // A typed address names no machine: only this app's own address does.
      let expected = typed == nil ? machine.map { (id($0), state.label($0)) } : nil
      let result = await model.settingsCall(
        "peerLinks.link",
        AccessPayload.link(urls: [typed ?? machine?.server.httpBase.absoluteString ?? ""], code: pairing, access: access, expected: expected),
        failure: "Could not link the environment", fallback: "The environment request failed.")
      guard let result else { return }
      let (source, target) = (state.label(model), result["label"]?.string ?? "")
      var back = false
      // A typed address can answer as another machine: the picked one links back only if it did.
      if both, let machine, result.linkedId == id(machine) {
        do {
          _ = try await machine.setupCall(
            "peerLinks.link",
            AccessPayload.link(
              urls: [model.server.httpBase.absoluteString], code: try await self.code(from: model), access: access, expected: (id(model), source)))
          back = true
        } catch {
          WebToasts.show(
            .error, "Could not link \(target) back to \(source)", description: setupErrorMessage(error, fallback: "The environment request failed."))
        }
      }
      WebToasts.show(.success, back ? "Linked \(source) and \(target) both ways" : "Linked \(target)")
      done()
      dismiss()
    }
  }
}
