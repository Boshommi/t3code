import SwiftUI
import T3Core

/// Settings → Browser (`BrowserSettingsPanel`).
struct BrowserSettingsView: View {
  let scope: SettingsScope

  var body: some View {
    let prefs = ClientPrefs.shared
    SettingsSection("Agent access") {
      SettingsToggleRow(
        "Agent browser access",
        description: scope.project == nil
          ? "Allow agents to use the shared browser. Projects can override it."
          : "Allow agents in this project to use the shared browser. Applies when the agent session next starts.",
        setting: "enableAgentBrowserAccess")
    }
    SettingsSection("Browsing") {
      BrowserProfilesRow(models: scope.models)
      ClientChoiceRow(
        title: "Open links in",
        description:
          "Where links in the chat and terminal open. Hold ⌘ or Ctrl while clicking a link to open it in your default browser either way.",
        key: "browserLinkTarget", options: [WebOption("system", "Your default browser"), WebOption("app", "T3 Code")], width: 170)
      ClientChoiceRow(
        title: "Search engine", description: "What the address bar searches when you type something that isn't a URL.",
        key: "browserSearchEngine",
        options: [
          WebOption("duckduckgo", "DuckDuckGo"), WebOption("google", "Google"), WebOption("bing", "Bing"),
          WebOption("brave", "Brave Search"), WebOption("kagi", "Kagi"), WebOption("ecosia", "Ecosia"), WebOption("custom", "Custom"),
        ])
      if prefs["browserSearchEngine"].string == "custom" {
        let template = prefs["browserCustomSearchUrl"].string ?? ""
        SettingsRow("Custom search URL", description: "Use %s where the search terms go.") {
          if !Preview.isSearchTemplate(template) {
            Text("Enter an http or https URL containing %s. Searches use DuckDuckGo until then.")
          }
        } control: {
          WebDraftInput("https://example.com/search?q=%s", value: template, size: .sm) {
            prefs["browserCustomSearchUrl"] = .string($0.trimmingCharacters(in: .whitespacesAndNewlines))
          }
          .frame(width: Zoom.px(288))
        }
      }
      SettingsAdvanced("Default browser viewport", "Default browser zoom", "Default browser appearance") {
        BrowserViewportRow()
        SettingsRow(
          "Default browser zoom", description: "Page zoom applied to new browser tabs.",
          reset: prefs.isDefault("browserDefaultZoomFactor") ? nil : { prefs.reset("browserDefaultZoomFactor") }
        ) {
          SettingsSelect(
            "Default browser zoom",
            selection: Binding(
              get: { prefs["browserDefaultZoomFactor"].number ?? 1 }, set: { prefs["browserDefaultZoomFactor"] = .number($0) }),
            options: Preview.zoomLevels.map { WebOption($0, "\(Int(($0 * 100).rounded()))%") })
        }
        ClientChoiceRow(
          title: "Default browser appearance",
          description: "The color scheme pages are told to prefer. System follows your OS setting.", key: "browserDefaultAppearance",
          options: [WebOption("system", "System"), WebOption("light", "Light"), WebOption("dark", "Dark")])
      }
    }
    SettingsSection("Recordings") {
      SettingsRow(
        "Browser recording frame rate", description: "Maximum recording rate. 30 fps saves CPU and storage; 60 fps is smoother.",
        reset: prefs.isDefault("browserRecordingFrameRate") ? nil : { prefs.reset("browserRecordingFrameRate") }
      ) {
        SettingsSelect(
          "Browser recording frame rate",
          selection: Binding(
            get: { prefs["browserRecordingFrameRate"].number ?? 30 }, set: { prefs["browserRecordingFrameRate"] = .number($0) }),
          options: [WebOption(30, "30 fps"), WebOption(60, "60 fps")])
      }
    }
  }
}

private struct BrowserProfilesRow: View {
  let models: [AppModel]
  @State private var removing: BrowserProfile?
  @State private var clearing: BrowserProfile?
  @State private var working = false

  private struct BrowserProfile: Equatable {
    let id: String
    let name: String
  }

  private static let limit = 24

  var body: some View {
    let prefs = ClientPrefs.shared
    let full = BrowserProfileStore.shared.user.count >= Self.limit
    let profiles = (BrowserProfiles.builtIn + BrowserProfileStore.shared.user).filter { $0.id != "incognito" }
    let chosen = prefs["browserDefaultProfileId"].string ?? "default"
    let standard = profiles.contains { $0.id == chosen } ? chosen : "default"
    SettingsRow("Browser profiles", description: "Profiles separate cookies and logins. Incognito data is cleared when the app closes.") {
      WebMenu(align: .end) {
        WebMenuItem("Blank profile", disabled: full) { add(profiles.map(\.name)) }
        if full { WebMenuItem("You’ve reached the profile limit", disabled: true) {} }
      } label: {
        Icon(.plus, size: 16)
        Text("Add profile")
      }
      .buttonStyle(.web(.outline, size: .sm))
    }
    .below(
      VStack(spacing: 0) {
        ForEach(profiles, id: \.id) { profile in
          if profile.id != profiles.first?.id { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
          row(BrowserProfile(id: profile.id, name: profile.name), isDefault: profile.id == standard)
        }
      }
      .padding(Theme.borderWidth).outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
      .padding(.vertical, Zoom.px(8))
    )
    .webAlert(
      "Remove “\(removing?.name ?? "")”?", isPresented: $removing.present(),
      message: "Its cookies and logins are deleted. Desktop tabs already open in this profile stay open until you close them; server browser tabs close now."
    ) {
      WebButton(working ? "Removing…" : "Remove profile", variant: .destructive) {
        guard let profile = removing else { return }
        working = true
        Task {
          await clear(profile)
          BrowserProfiles.remove(profile.id)
          await report()
          (working, removing) = (false, nil)
        }
      }
      .webDisabled(working)
    }
    .webAlert(
      "Clear “\(clearing?.name ?? "")”’s cookies and cache?", isPresented: $clearing.present(),
      message: "You are signed out of its sites. Server browser tabs open in this profile close now."
    ) {
      WebButton("Clear data", variant: .destructive) {
        guard let profile = clearing else { return }
        clearing = nil
        Task {
          let cleared = await clear(profile)
          WebToasts.show(cleared ? .success : .error, cleared ? "Cleared \(profile.name)’s cookies and cache" : "Could not clear \(profile.name)’s data")
        }
      }
    }
  }

  private func row(_ profile: BrowserProfile, isDefault: Bool) -> some View {
    let builtIn = BrowserProfiles.builtIn.contains { $0.id == profile.id }
    return HStack(spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(8)) {
        if builtIn {
          Text(profile.name).textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
        } else {
          WebDraftInput(value: profile.name, size: .sm) { rename(profile, $0) }.frame(maxWidth: Zoom.px(224))
            .accessibilityLabel("Profile name")
        }
        if isDefault { WebBadge("Default") }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebMenu(align: .end) {
        WebMenuItem("Set as default", disabled: isDefault) {
          ClientPrefs.shared["browserDefaultProfileId"] = .string(profile.id)
          Task { await report() }
        }
        WebMenuItem("Clear cookies and cache", disabled: models.isEmpty) { clearing = profile }
        if !builtIn { WebMenuItem("Remove profile and data", role: .destructive, disabled: models.isEmpty) { removing = profile } }
        if models.isEmpty {
          WebMenuDivider()
          WebMenuItem("Connect to an environment to clear profile data", disabled: true) {}
        }
      } label: {
        Icon(Lucide("ellipsis-vertical"), size: 14)
      }
      .buttonStyle(.web(.ghostMuted, size: .iconXs)).accessibilityLabel("Actions for \(profile.name)")
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
  }

  private func add(_ names: [String]) {
    let taken = Set(names + ["Incognito"])
    var name = "New profile"
    var index = 2
    while taken.contains(name) { (name, index) = ("New profile \(index)", index + 1) }
    _ = BrowserProfiles.add(name: name)
    Task { await report() }
  }

  private func rename(_ profile: BrowserProfile, _ text: String) {
    let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
    guard !name.isEmpty, name != profile.name else { return }
    BrowserProfiles.rename(profile.id, name)
    Task { await report() }
  }

  /// This Mac's cookies for each environment, and those of the environments' own browsers.
  @discardableResult private func clear(_ profile: BrowserProfile) async -> Bool {
    var cleared = true
    for model in models {
      guard let connection = model.connection else { continue }
      await BrowserProfiles.clear(profile.id, environment: connection.server.httpBase.absoluteString)
      guard model.capabilities["serverBrowser"]?.bool == true else { continue }
      do { _ = try await connection.call("preview.clearProfile", payload: Preview.clearProfile(profile.id)) } catch { cleared = false }
    }
    return cleared
  }

  private func report() async {
    for model in models where model.capabilities["serverBrowser"]?.bool == true {
      if let connection = model.connection { await BrowserProfiles.report(to: connection) }
    }
  }
}

private struct BrowserViewportRow: View {
  private static let key = "browserDefaultViewport"

  var body: some View {
    let prefs = ClientPrefs.shared
    let viewport = prefs[Self.key]
    let sized = viewport["_tag"]?.string != "fill"
    let (width, height) = (sized ? viewport["width"]?.int ?? 1280 : 1280, sized ? viewport["height"]?.int ?? 800 : 800)
    let presets = Preview.viewportPresets
    let chosen = !sized ? "fill" : presets.first { $0.id == viewport["presetId"]?.string }?.id ?? "responsive"
    SettingsRow(
      "Default browser viewport",
      description: "Tab size for you and agents. Fill fits the panel; other sizes show the device toolbar.",
      reset: prefs.isDefault(Self.key) ? nil : { prefs.reset(Self.key) }
    ) {
      WebMenu(placement: WebPopupPlacement(align: .end), options: WebMenuOptions(minWidth: 0, matchesAnchor: true), content: {
        let pick = { @MainActor @Sendable (id: String) in
          let preset = presets.first { $0.id == id }
          prefs[Self.key] =
            id == "responsive" ? Self.freeform(width, height)
            : Preview.viewport(presetId: preset?.id, width: preset?.width ?? 0, height: preset?.height ?? 0)
        }
        let selection = Binding(get: { chosen }, set: pick)
        return WebMenuPicker(selection: selection, options: [WebOption("fill", "Fill panel"), WebOption("responsive", "Responsive")]).entries
          + [WebMenuEntry(kind: .label, title: "Standard")]
          + WebMenuPicker(
            selection: selection, options: presets.map { WebOption($0.id, $0.label, detail: "\($0.width) × \($0.height)") }
          ).entries
      }) {
        Text(chosen == "fill" ? "Fill panel" : presets.first { $0.id == chosen }?.label ?? "Responsive")
      }
      .buttonStyle(.webSelect(size: .sm, fill: true)).frame(width: Zoom.px(176))
      .accessibilityLabel("Default browser viewport")
      if sized {
        HStack(spacing: Zoom.px(4)) {
          dimension("Width", width) { ($0, height) }
          Text("×").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          dimension("Height", height) { (width, $0) }
          WebButton(
            icon: Lucide("rotate-ccw-square"), label: height >= width ? "Rotate to landscape" : "Rotate to portrait",
            variant: .ghostMuted, size: .iconSm
          ) {
            prefs[Self.key] = viewport.setting("width", .number(Double(height))).setting("height", .number(Double(width)))
          }
          .webTooltip("Rotate", describes: false)
        }
      }
    }
  }

  private static func freeform(_ width: Int, _ height: Int) -> JSON {
    ["_tag": "freeform", "width": .number(Double(width)), "height": .number(Double(height))]
  }

  private func dimension(_ label: String, _ value: Int, _ size: @escaping (Int) -> (Int, Int)) -> some View {
    WebDraftInput(value: String(value), size: .sm) { text in
      guard let number = Int(text), (240...3840).contains(number), number != value else { return }
      let next = size(number)
      if next.0 * next.1 <= 3840 * 2160 { ClientPrefs.shared[Self.key] = Self.freeform(next.0, next.1) }
    }
    .multilineTextAlignment(.center).frame(width: Zoom.px(80)).accessibilityLabel(label)
  }
}
