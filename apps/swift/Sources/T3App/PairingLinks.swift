import SwiftUI
import T3Core

/// A pairing link to share or revoke (`PairingLinkListRow` in its dialog).
struct PairingLinkDialog: View {
  let state: AppState
  let access: AccessModel
  let row: AccessRow
  @State private var sharing = false
  @State private var picked: String?
  @State private var copied: String?
  @State private var revoking = false

  var body: some View {
    if let place = row.places.first, let link = row.link {
      WebDialog("Pairing link", description: place.environment.label) {
        SettingsCard { content(place, link) }
      }
      .onAppear {
        sharing = access.newestLink == link.id
        access.opened(link.id)
      }
    }
  }

  private func content(_ place: AccessPlace, _ link: AccessLink) -> some View {
    let code = access.credentials[link.id]
    let options = code.map { shares(place, $0) } ?? []
    let option = options.first { $0.id == picked } ?? options.first
    return VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(16)) {
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          HStack(spacing: Zoom.px(6)) {
            Circle().fill(Theme.warning).frame(width: Zoom.px(8), height: Zoom.px(8))
              .webTooltip("Link created at \(accessDate(link.createdAt))")
            Text(link.label ?? "Pairing link").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          }
          .frame(minHeight: Zoom.px(20))
          HStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1)) { context in Text(AccessClients.expiresIn(link.expires, now: context.date)) }
              .webTooltip(accessDate(link.expiresAt))
            Text(" · ")
            AccessScopeSummary(scopes: link.scopes)
          }
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          if place.isUnanswered {
            Text("It may have been used already. This connection can't tell.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          if code == nil {
            hint("Create a new link to share from this client.")
          } else if options.isEmpty {
            hint("Copy the token and pair from another client using this backend's reachable host.")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Zoom.px(8)) {
          if let code {
            if options.isEmpty {
              copyButton(code, "Copy code", variant: .outline)
            } else {
              WebButton("Share", icon: Lucide("qr-code"), variant: .outline, size: .xs) { sharing.toggle() }
                .accessibilityValue(sharing ? "Expanded" : "Collapsed")
            }
          }
          WebButton(revoking ? "Revoking…" : "Revoke", variant: .destructiveOutline, size: .xs) { revoke(place, link) }
            .disabled(revoking || !place.environment.canWrite)
        }
      }
      if sharing, let code, let option {
        SettingsHairline()
        share(options, option, code)
      }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
  }

  private func hint(_ text: String) -> some View {
    Text(text).textStyle(.xs2).foregroundStyle(Theme.mutedForeground.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
  }

  private func shares(_ place: AccessPlace, _ code: String) -> [PairingShare] {
    guard let model = state.environment(place.environment.id) else { return [] }
    let tunnel = access.tunnelActive(model) ? access.connect[model.key]?["endpoint"]?["httpBaseUrl"]?.string.flatMap { URL(string: $0)?.host() } : nil
    return PairingShare.options(
      base: model.server.httpBase, viaConnect: model.lease != nil, direct: model.config["directEndpoints"], tunnelHostname: tunnel, credential: code)
  }

  private func share(_ options: [PairingShare], _ option: PairingShare, _ code: String) -> some View {
    HStack(alignment: .top, spacing: Zoom.px(16)) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        if options.count > 1 {
          VStack(alignment: .leading, spacing: Zoom.px(6)) {
            hint("Reach this machine via")
            ForEach(options) { ShareOptionRow(option: $0, selected: $0.id == option.id) { picked = $0 } }
          }
        }
        HStack(spacing: Zoom.px(8)) {
          Text(option.url).textStyle(.xs2, mono: true).foregroundStyle(Theme.mutedForeground).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).webTooltip(option.url, describes: false)
          copyButton(option.url, "Copy link", variant: .ghost)
        }
        .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(6))
        .background(Theme.muted.opacity(0.3), in: rounded(Theme.Radius.lg))
        .overlay(rounded(Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.6), lineWidth: Theme.borderWidth))
        copyButton(code, "Copy code only", variant: .ghost)
      }
      if let code = QRCode.image(option.url) {
        Image(nsImage: code).interpolation(.none).resizable().frame(width: Zoom.px(168), height: Zoom.px(168))
          .padding(Zoom.px(12)).background(.white, in: rounded(Theme.Radius.xl))
          .accessibilityLabel("Pairing link. Scan to open on another device")
      }
    }
  }

  private func copyButton(_ value: String, _ title: String, variant: WebButtonVariant) -> some View {
    WebButton(copied == value ? "Copied" : title, icon: copied == value ? .check : nil, variant: variant, size: .xs) {
      copyToPasteboard(value)
      copied = value
      Task {
        try? await Task.sleep(for: .seconds(2))
        if copied == value { copied = nil }
      }
    }
  }

  private func revoke(_ place: AccessPlace, _ link: AccessLink) {
    guard let model = state.environment(place.environment.id) else { return }
    revoking = true
    Task {
      await model.accessPost(
        "/api/auth/pairing-links/revoke", ["id": .string(link.id)], failure: "Could not revoke pairing link",
        fallback: "Failed to revoke pairing link.")
      revoking = false
    }
  }
}

private struct ShareOptionRow: View {
  let option: PairingShare
  let selected: Bool
  let pick: (String) -> Void
  @State private var hovering = false

  var body: some View {
    Button { pick(option.id) } label: {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        Text(option.label).textStyle(.xs, .medium).foregroundStyle(selected ? Theme.foreground : Theme.mutedForeground)
        Text(option.detail).textStyle(.xs2).foregroundStyle(Theme.mutedForeground.opacity(0.7)).lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(6))
      .background(Theme.muted.opacity(selected ? 0.3 : hovering ? 0.2 : 0), in: rounded(Theme.Radius.lg))
      .overlay(rounded(Theme.Radius.lg).strokeBorder(selected ? Theme.foreground.opacity(0.6) : Theme.border.opacity(0.5), lineWidth: Theme.borderWidth))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare).webPointer().onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Label and permissions for a new one-time link (`CreatePairingLink`).
struct CreatePairingLinkDialog: View {
  let model: AppModel
  /// The `AuthPairingCredentialResult`.
  let done: (JSON) -> Void
  @State private var label = ""
  @State private var scopes = PairingScopes.standard
  @State private var creating = false

  /// A link never grants more than this session holds.
  private var options: [PairingScopes.Option] {
    PairingScopes.options.filter {
      $0.id == "relay:configure" ? SessionAccess.shared.holds($0.id, on: model) : SessionAccess.shared.allows($0.id, on: model)
    }
  }

  var body: some View {
    let options = options
    let picked = scopes.intersection(options.map(\.id))
    WebDialog(
      "Create pairing link",
      description: "Generate a one-time link that another device can use to pair with this backend as an authorized client.", footerStyle: .bare
    ) {
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        Text("Client label (optional)").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
        WebInput("e.g. Living room iPad", text: $label).webAutoFocus().accessibilityLabel("Client label (optional)")
      }
      .disabled(creating)
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        HStack(spacing: Zoom.px(12)) {
          VStack(alignment: .leading, spacing: 0) {
            Text("Permissions").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
            Text("Limit what the paired client can do.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          Spacer(minLength: 0)
          HStack(spacing: Zoom.px(4)) {
            WebButton("Read only", variant: .outline, size: .xs) { scopes = PairingScopes.readOnly }
            WebButton("Standard", variant: .outline, size: .xs) { scopes = PairingScopes.standard }
          }
          .disabled(creating)
        }
        VStack(spacing: 0) {
          ForEach(options) { option in
            if option.id != options.first?.id { WebSeparator(color: Theme.border.opacity(0.6)) }
            ScopeRow(option: option, on: picked.contains(option.id)) { scopes = PairingScopes.toggled(scopes, option.id, $0) }
          }
        }
        .disabled(creating)
        .background(Theme.muted.opacity(0.25), in: rounded(Theme.Radius.lg))
        .overlay(rounded(Theme.Radius.lg).strokeBorder(Theme.input, lineWidth: Theme.borderWidth))
        if picked.isEmpty {
          FieldProblem("Select at least one permission.")
        } else if picked.contains("access:write") {
          Text(PairingScopes.options.first { $0.id == "access:write" }?.warning ?? "").textStyle(.xs).foregroundStyle(Theme.warningForeground)
        }
      }
    } footer: {
      WebDialogClose().disabled(creating)
      WebDialogAction(creating ? "Creating…" : "Create link") { create(picked) }.disabled(creating || picked.isEmpty)
    }
  }

  private func create(_ picked: Set<String>) {
    creating = true
    Task {
      let result = await model.accessPost(
        "/api/auth/pairing-token", AccessPayload.pairing(label: label, scopes: picked), failure: "Could not create pairing URL",
        fallback: "Failed to create pairing URL.")
      creating = false
      if let result { done(result) }
    }
  }
}

private struct ScopeRow: View {
  let option: PairingScopes.Option
  let on: Bool
  let set: (Bool) -> Void
  @State private var hovering = false

  var body: some View {
    HStack(alignment: .top, spacing: Zoom.px(12)) {
      WebCheckbox(isOn: Binding(get: { on }, set: set)).accessibilityLabel(option.title).padding(.top, Zoom.px(2))
      VStack(alignment: .leading, spacing: 0) {
        Text(option.title).textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
        Text(option.detail).textStyle(.xs.leading(16.5)).foregroundStyle(Theme.mutedForeground)
        // Managing access is warned about once, under the list.
        if on, option.id != "access:write", let warning = option.warning {
          Text(warning).textStyle(.xs).foregroundStyle(Theme.warningForeground)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(10))
    .background(hovering ? Theme.muted.opacity(0.4) : .clear)
    .contentShape(Rectangle())
    .onTapGesture { set(!on) }
    .onHover { hovering = $0 }
  }
}
