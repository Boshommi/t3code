import AppKit
import SwiftUI
import T3Core

/// "More agents" of the Add provider dialog (AcpRegistrySearchStep.tsx): `server.searchAcpRegistry` as the query
/// settles, then `server.prepareAcpRegistryAgent` for the chosen agent.
struct AcpRegistrySearch: View {
  let model: AppModel
  @Binding var preparing: String?
  let onPrepared: (JSON) -> Void
  let onManual: () -> Void
  /// Starts from DeepSeek Harness's command when true.
  let onLocal: (Bool) -> Void
  @State private var query = ""
  @State private var submitted = ""
  @State private var results: [JSON]?
  @State private var loading = false
  @State private var error: String?
  @State private var attempt = 0
  @State private var prepareError: (id: String, message: String)?

  /// `ACP_REGISTRY_MAX_AGENTS`: an empty query lists the whole registry.
  private static let maxAgents = 512
  /// Agents with a provider of their own.
  private static let firstClass = Set(ProviderDefinition.all.flatMap(\.registryAgentIds))

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text("More agents").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
          Text("Agents from the ACP Registry, an open list of coding agents.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        WebMenu(align: .end) {
          WebMenuItem("Run a local command") { onLocal(false) }
          WebMenuItem("DeepSeek Harness") { onLocal(true) }
          WebMenuItem("Enter a registry ID") { onManual() }
        } label: {
          WebButtonLabel(title: "Set up manually", trailingIcon: .chevronDown, variant: .outline, size: .sm)
        }
        .buttonStyle(.web(.outline, size: .sm))
        .disabled(preparing != nil)
      }
      WebInput("Search agents…", text: $query, size: .sm, icon: .search)
        .onSubmit { submitted = SettingsPatch.trimmed(query) }
        .accessibilityLabel("Search ACP Registry")
        .disabled(preparing != nil)
      if let error {
        WebCallout(nil, description: error, variant: .error) {
          WebButton("Try again", variant: .outline, size: .xs) { attempt += 1 }.disabled(loading)
        }
      }
      if loading, results == nil {
        HStack(spacing: Zoom.px(8)) {
          WebSpinner(size: 14)
          Text("Loading agents…").textStyle(.sm)
        }
        .foregroundStyle(Theme.mutedForeground).frame(maxWidth: .infinity, minHeight: Zoom.px(112))
      }
      if let results { list(results.filter { !Self.firstClass.contains($0["id"]?.string ?? "") }) }
    }
    .task(id: query) {
      if query.isEmpty { return submitted = "" }
      prepareError = nil
      if (try? await Task.sleep(for: .milliseconds(300))) != nil { submitted = SettingsPatch.trimmed(query) }
    }
    .task(id: "\(attempt) \(submitted)") { await search(submitted) }
  }

  @ViewBuilder private func list(_ agents: [JSON]) -> some View {
    if agents.isEmpty {
      VStack(spacing: Zoom.px(4)) {
        Text("No compatible agents found").textStyle(.sm, .medium)
        Text("Try a broader search.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, minHeight: Zoom.px(112))
      .overlay { rounded(Theme.Radius.xl2).strokeBorder(Theme.border, style: StrokeStyle(lineWidth: Theme.borderWidth, dash: [Zoom.px(3)])) }
    } else {
      let instances = (model.serverSettings["providerInstances"]?.object ?? [:]).values
      let added = Set(instances.filter { $0["driver"]?.string == "acpRegistry" && $0["config"]?["source"]?.string != "local" }
        .compactMap { $0["config"]?["agentId"]?.string })
      // Lazy, so only rows scrolled into view load their icons.
      LazyVStack(spacing: 0) {
        ForEach(agents, id: \.id) { agent in row(agent, added: added.contains(agent["id"]?.string ?? "")) }
      }
    }
  }

  private func row(_ agent: JSON, added: Bool) -> some View {
    let id = agent["id"]?.string ?? ""
    let name = agent["name"]?.string ?? id
    let isPreparing = preparing == id
    let about = [agent["website"]?.string, agent["repository"]?.string].lazy.compactMap { $0 }.first { !$0.isEmpty }
    return VStack(alignment: .leading, spacing: Zoom.px(4)) {
      HStack(spacing: Zoom.px(12)) {
        AcpAgentIcon(url: Self.officialIconURL(agent["icon"]?.string)).frame(width: Zoom.px(24), height: Zoom.px(24))
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text(name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          if let description = agent["description"]?.string, !description.isEmpty {
            Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: Zoom.px(6)) {
          if let about {
            WebButton(icon: .externalLink, label: "About \(name)", variant: .ghostMuted, size: .iconSm) { openExternal(about) }
              .webTooltip("About \(name)", describes: false)
          }
          if added {
            Text("Added").textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(8))
          } else {
            WebButton(
              isPreparing ? (agent["distribution"]?.string == "binary" ? "Downloading…" : "Preparing…") : "Choose", variant: .outline, size: .sm,
              loading: isPreparing
            ) { Task { await prepare(agent) } }
            .disabled(preparing != nil || !SessionAccess.shared.allows("providers:manage", on: model))
            .accessibilityLabel("Choose \(name)")
          }
        }
      }
      if let prepareError, prepareError.id == id { FieldProblem(prepareError.message).padding(.leading, Zoom.px(36)) }
    }
    .padding(.vertical, Zoom.px(10))
  }

  private func search(_ text: String) async {
    loading = true
    error = nil
    do {
      let result = try await model.setupCall("server.searchAcpRegistry", ProviderSetupPayload.searchAcpRegistry(text, maxAgents: Self.maxAgents))
      if !Task.isCancelled { results = result["agents"]?.array ?? [] }
    } catch {
      if !Task.isCancelled { self.error = setupErrorMessage(error, fallback: "Could not search the ACP Registry.") }
    }
    if !Task.isCancelled { loading = false }
  }

  private func prepare(_ agent: JSON) async {
    guard let id = agent["id"]?.string, preparing == nil else { return }
    prepareError = nil
    preparing = id
    defer { preparing = nil }
    do {
      let prepared = try await model.setupCall("server.prepareAcpRegistryAgent", ProviderSetupPayload.prepareAcpRegistryAgent(id))
      onPrepared(agent.setting("id", prepared["agentId"]).setting("version", prepared["version"]).setting("distribution", prepared["distribution"]))
    } catch {
      prepareError = (id, setupErrorMessage(error, fallback: "The agent could not be downloaded. Try again."))
    }
  }

  /// `resolveOfficialAcpRegistryIconUrl`: only the official CDN over HTTPS.
  nonisolated static func officialIconURL(_ icon: String?) -> URL? {
    guard let icon, let url = URL(string: icon), url.scheme == "https", url.host == "cdn.agentclientprotocol.com",
      url.port == nil, url.user == nil, url.password == nil
    else { return nil }
    return url
  }
}

/// A registry agent's icon, or the generic mark while it loads or if it fails.
/// Registry icons are SVG, which `AsyncImage` does not decode but `NSImage` does.
struct AcpAgentIcon: View {
  let url: URL?
  @State private var image: NSImage?

  @MainActor private static let cache = NSCache<NSURL, NSImage>()

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
      } else {
        Icon(.bot, size: 16)
      }
    }
    .foregroundStyle(Theme.mutedForeground)
    .task(id: url) {
      guard let url else { return }
      if let cached = Self.cache.object(forKey: url as NSURL) {
        image = cached
        return
      }
      // AcpRegistryIcon.tsx: images only, at most 512 KB.
      guard let (data, response) = try? await URLSession.shared.data(from: url),
        (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType?.hasPrefix("image/") == true,
        data.count <= 512 * 1024, let loaded = NSImage(data: data)
      else { return }
      Self.cache.setObject(loaded, forKey: url as NSURL)
      image = loaded
    }
  }
}
