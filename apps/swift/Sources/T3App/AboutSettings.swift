import AppKit
import SwiftUI
import T3Core

/// Settings → About (`AboutSettingsPanel`).
struct AboutSettingsView: View {
  let state: AppState

  private static let stores = [
    ("iPhone and iPad", "App Store", "https://apps.apple.com/us/app/t3-code-remote-claude-more/id6787819824"),
    ("Android", "Google Play", "https://play.google.com/store/apps/details?id=com.t3tools.t3code"),
  ]

  var body: some View {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    SettingsSection("App") {
      SettingsRow("Version", description: "Current version of the application.")
        .titleAccessory(
          Button { copyToPasteboard(version) } label: { Text(version).textStyle(.xs2, .medium, mono: true).foregroundStyle(Theme.mutedForeground) }
            .buttonStyle(.webBare).webTooltip("Copy version", describes: false).accessibilityLabel("Copy version \(version)"))
      CliCommandRow(backend: state.localBackend)
      SettingsRow("Mobile app", description: "Connect to your server from your phone or tablet.") {
        ForEach(Self.stores, id: \.0) { StoreButton(platform: $0.0, store: $0.1, url: $0.2) }
      }
    }
    SettingsSection("Legal") {
      SettingsRow(
        "Privacy policy",
        description: "How we handle your data, including the pseudonymous product usage data T3 Code collects."
      ) {
        WebButton("View policy", variant: .outline, size: .sm) { open("https://t3.codes/privacy-policy") }
      }
      SettingsRow("Open source licenses", description: "Notices for dependencies, assets, and optional tools used by T3 Code.") {
        WebButton("View licenses", variant: .outline, size: .sm) { SettingsModel.shared.open(.licenses) }
      }
    }
  }
}

@MainActor private func open(_ url: String) { URL(string: url).map { _ = NSWorkspace.shared.open($0) } }

/// A store's page as a QR code for the phone's camera.
private struct StoreButton: View {
  let platform: String
  let store: String
  let url: String
  @State private var shown = false

  var body: some View {
    Button { shown = true } label: {
      HStack(spacing: Zoom.px(6)) {
        BrandIcon(platform == "Android" ? .android : .apple).foregroundStyle(Theme.mutedForeground)
        Text(platform)
      }
    }
    .buttonStyle(.web(.outline, size: .sm))
      .webPopover(isPresented: $shown, align: .end, width: 256) {
        VStack(spacing: Zoom.px(12)) {
          VStack(spacing: Zoom.px(4)) {
            Text(store).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
            Text("Scan with your phone camera.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          if let code = QRCode.image(url) {
            Image(nsImage: code).interpolation(.none).resizable().frame(width: Zoom.px(160), height: Zoom.px(160))
              .padding(Zoom.px(12)).background(.white, in: rounded(Theme.Radius.lg)).accessibilityLabel("QR code for \(store)")
          }
          WebButton("Open \(store)", icon: .externalLink, variant: .outline, size: .sm, fill: true) { open(url) }
        }
        .frame(maxWidth: .infinity)
      }
  }
}

// MARK: - Licenses (OpenSourceLicenses.tsx)

struct LicensesView: View {
  struct Notice: Identifiable, Decodable, Sendable {
    let name: String
    let version: String?
    let license: String
    let bundles: [String]
    let kind: String
    let noticeText: String
    let sourceUrl: String?
    var id: String { "\(kind)\n\(name)\n\(version ?? "")" }

    private static let labels = [
      "android": "Android", "assets": "Assets", "desktop": "Desktop", "device-tools": "Device tools", "ios": "iOS", "mobile": "Mobile",
      "server": "Server", "web": "Web",
    ]
    var bundleNames: String { bundles.map { Self.labels[$0] ?? $0 }.joined(separator: ", ") }
    var searchText: String { "\(name) \(version ?? "") \(license) \(bundles.joined(separator: " ")) \(bundleNames)" }
  }

  private struct Manifest: Decodable { let entries: [Notice] }

  /// The server that ships the notices.
  let server: URL
  @State private var notices: [Notice] = []
  @State private var failure: String?
  @State private var attempt = 0
  @State private var query = ""
  @State private var searching = false
  @State private var open: Set<String> = []
  @FocusState private var focused: Bool

  var body: some View {
    let terms = query.split(whereSeparator: \.isWhitespace)
    let shown = terms.isEmpty ? notices : notices.filter { notice in terms.allSatisfy { notice.searchText.localizedStandardContains($0) } }
    SettingsSection("Third-party notices") {
      if !notices.isEmpty {
        Text(shown.count == notices.count ? "\(notices.count) notices" : "\(shown.count) of \(notices.count)")
          .textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
        if searching {
          WebInput("Search licenses", text: $query, size: .sm, icon: .search) {
            WebButton(icon: .x, label: "Close license search", variant: .ghostMuted, size: .iconXs) { (searching, query) = (false, "") }
          }
          .focused($focused).frame(width: Zoom.px(208)).onAppear { focused = true }
        } else {
          WebButton(icon: .search, label: "Search licenses", variant: .ghostMuted, size: .iconXs) { searching = true }
            .webTooltip("Search licenses", describes: false)
        }
      }
    } content: {
      if let failure {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          VStack(alignment: .leading, spacing: Zoom.px(4)) {
            Text("Open-source notices are unavailable").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
            Text(failure).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          }
          WebButton("Try again", variant: .outline, size: .sm) { attempt += 1 }
        }
        .padding(Zoom.px(16))
      } else if notices.isEmpty {
        note("Loading open-source notices…")
      } else if shown.isEmpty {
        note("No licenses match that search.")
      } else {
        LazyVStack(spacing: 0) {
          ForEach(shown) { notice in
            if notice.id != shown.first?.id { SettingsHairline() }
            LicenseRow(notice: notice, open: open.contains(notice.id)) {
              if open.remove(notice.id) == nil { open.insert(notice.id) }
            }
          }
        }
      }
    }
    .task(id: attempt) { await load() }
  }

  private func note(_ text: String) -> some View {
    Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(16))
  }

  private func load() async {
    failure = nil
    do {
      let (data, response) = try await URLSession.shared.data(for: URLRequest(url: server.appending(path: "third-party-licenses.json"), timeoutInterval: 30))
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard 200..<300 ~= status else { return failure = "The license manifest request failed with status \(status)." }
      notices = try await Task.detached { try JSONDecoder().decode(Manifest.self, from: data).entries }.value
    } catch is CancellationError {
    } catch let error as URLError {
      failure = error.code == .timedOut ? "The license manifest took too long to load." : error.localizedDescription
    } catch {
      failure = "The license manifest could not load."
    }
  }
}

private struct LicenseRow: View {
  let notice: LicensesView.Notice
  let open: Bool
  let toggle: () -> Void
  @State private var hovering = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 0) {
        Button(action: toggle) {
          HStack(spacing: Zoom.px(10)) {
            Icon(.chevronRight, size: 14).rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.mutedForeground)
            HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
              Text(notice.name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
              if let version = notice.version { Text(version).textStyle(.xs, mono: true).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Text("\(notice.license) · \(notice.bundleNames)").textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
          }
          .padding(.horizontal, Zoom.px(16)).frame(minHeight: Zoom.px(36)).contentShape(Rectangle())
        }
        .buttonStyle(.webBare).accessibilityValue(open ? "Expanded" : "Collapsed")
        if let source = notice.sourceUrl.flatMap(URL.init(string:)) {
          WebButton(icon: .externalLink, label: "Project source", variant: .ghostMuted, size: .iconXs, iconSize: 12) { NSWorkspace.shared.open(source) }
            .webTooltip("Project source", describes: false).padding(.trailing, Zoom.px(12))
        }
      }
      .background(hovering ? Theme.muted.opacity(0.35) : .clear).onHover { hovering = $0 }
      if open {
        Text(notice.noticeText).textStyle(.xs.leading(20), mono: true).foregroundStyle(Theme.foreground.opacity(0.8)).textSelection(.enabled)
          .frame(maxWidth: Zoom.px(560), alignment: .leading)
          .padding(.horizontal, Zoom.px(40)).padding(.top, Zoom.px(4)).padding(.bottom, Zoom.px(16))
      }
    }
  }
}
