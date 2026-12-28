import SwiftUI
import T3Core
import WebKit

/// The row over a page: navigation, the address, and what can be done with it (PreviewChromeRow.tsx).
struct PreviewChromeRow<Actions: View>: View {
  let url: String
  let loading: Bool
  let canGoBack: Bool
  let canGoForward: Bool
  /// Nothing to reload yet, or this window may not steer the page.
  var refreshDisabled = false
  var addressDisabled = false
  @Binding var addressFocused: Bool
  let back: () -> Void
  let forward: () -> Void
  let refresh: () -> Void
  let stop: () -> Void
  let submit: (String) -> Void
  @ViewBuilder let actions: Actions
  @State private var draft = ""
  @State private var hovering = false
  @FocusState private var focused: Bool

  var body: some View {
    PanelSubheader {
      HStack(spacing: Zoom.px(2)) {
        button(.arrowLeft, "Back", disabled: !canGoBack, back)
        button(.arrowRight, "Forward", disabled: !canGoForward, forward)
        Button(action: loading ? stop : refresh) { WebRefreshIcon(refreshing: loading, size: 14) }
          .buttonStyle(.web(.ghost, size: .iconXs)).disabled(refreshDisabled)
          .accessibilityLabel(loading ? "Stop" : "Refresh").webTooltip(loading ? "Stop" : "Refresh", describes: false)
      }
      WebInput("Search or enter URL", text: focused ? $draft : .constant(url), size: .sm, variant: .ghost)
        .focused($focused)
        .disabled(addressDisabled)
        .onSubmit {
          let next = draft.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !next.isEmpty else { return }
          submit(next)
          focused = false
        }
        .onKeyPress(.escape) {
          focused = false
          return .handled
        }
        .overlay(alignment: .trailing) {
          if hovering, !focused, let page = URL(string: url), page.scheme?.hasPrefix("http") == true {
            button(.externalLink, "Open in system browser") { NSWorkspace.shared.open(page) }.padding(.trailing, Zoom.px(2))
          }
        }
        .onHover { hovering = $0 }
        .accessibilityLabel("Search or enter URL")
      actions
    }
    .overlay(alignment: .bottom) { PreviewLoadingBar(loading: loading) }
    .onChange(of: focused) { _, now in
      if now {
        draft = url
        // The field editor exists only after focus lands.
        DispatchQueue.main.async { NSApp.keyWindow?.firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil) }
      }
      if addressFocused != now { addressFocused = now }
    }
    .onChange(of: addressFocused, initial: true) { _, wanted in if wanted != focused { focused = wanted } }
  }

  private func button(_ icon: Lucide, _ label: String, disabled: Bool = false, _ run: @escaping () -> Void) -> some View {
    WebButton(icon: icon, label: label, size: .iconXs, action: run).disabled(disabled).webTooltip(label, describes: false)
  }
}

/// `preview-loading-progress`: creeps toward the end while a page loads, then fills and fades.
private struct PreviewLoadingBar: View {
  let loading: Bool
  @State private var progress: CGFloat = 0
  @State private var shown = false

  var body: some View {
    Rectangle().fill(Theme.primary)
      .frame(height: Zoom.px(2)).scaleEffect(x: progress, anchor: .leading)
      .opacity(shown ? 1 : 0)
      .allowsHitTesting(false).accessibilityHidden(true)
      .onChange(of: loading, initial: true) { _, loading in
        if loading {
          progress = 0
          shown = true
          withAnimation(.easeOut(duration: 8)) { progress = 0.9 }
        } else if shown {
          withAnimation(.easeOut(duration: 0.2)) { progress = 1 }
          withAnimation(.easeOut(duration: 0.3).delay(0.2)) { shown = false }
        }
      }
  }
}

/// PreviewMoreMenu.tsx, for both kinds of tab.
struct PreviewMoreMenu: View {
  var enabled = true
  let zoom: Double
  let appearance: String
  let viewport: JSON?
  let profile: String
  let setZoom: (Double) -> Void
  let setAppearance: (String) -> Void
  let setViewport: (JSON) -> Void
  let hardReload: () -> Void
  let clear: (String) -> Void
  var find: (() -> Void)?
  let manageProfiles: @MainActor () -> [WebMenuEntry]

  private var devices: Bool { PreviewDevices.isFixed(viewport) }

  var body: some View {
    WebMenu(placement: WebPopupPlacement(align: .end, offset: 6), options: WebMenuOptions()) {
      entries
    } label: {
      WebButtonLabel(icon: .moreVertical, variant: .ghost, size: .iconXs)
    }
    .buttonStyle(.web(.ghost, size: .iconXs))
    .accessibilityLabel("Preview menu")
    .webTooltip("More", describes: false)
  }

  @WebMenuBuilder private var entries: [WebMenuEntry] {
    if let find { WebMenuItem("Find on page", shortcut: Shortcuts.shared.label("preview.find"), disabled: !enabled) { find() } }
    WebMenuItem("Hard reload", disabled: !enabled) { hardReload() }
    WebMenuItem(devices ? "Hide device toolbar" : "Show device toolbar", disabled: !enabled) {
      setViewport(devices ? PreviewDevices.fill : PreviewDevices.freeform(width: 1280, height: 800))
    }
    WebMenuSub("Appearance", disabled: !enabled) {
      WebMenuPicker(
        selection: Binding(get: { appearance }, set: setAppearance),
        options: [WebOption("system", "System"), WebOption("light", "Light"), WebOption("dark", "Dark")])
    }
    WebMenuDivider()
    WebMenuCustom { PreviewZoomRow(zoom: zoom, enabled: enabled, setZoom: setZoom) }
    WebMenuDivider()
    WebMenuSection("Profile: \(profile)") {
      WebMenuItem("Clear cookies") { clear("cookies") }
      WebMenuItem("Clear cache") { clear("cache") }
    }
    manageProfiles()
  }

  static func zoom(_ zoom: Double, step direction: Int) -> Double {
    let index = Preview.zoomLevels.firstIndex { $0 >= zoom - 0.001 } ?? 7
    return Preview.zoomLevels[max(0, min(Preview.zoomLevels.count - 1, index + direction))]
  }

  /// `preview.*` commands while the page has focus (`when: previewFocus`).
  static func handlers(zoom: Double, setZoom: @escaping (Double) -> Void, reload: @escaping () -> Void, focusURL: @escaping () -> Void)
    -> [String: () -> Bool]
  {
    func run(_ action: @escaping () -> Void) -> () -> Bool {
      {
        action()
        return true
      }
    }
    return [
      "preview.refresh": run(reload),
      "preview.focusUrl": run(focusURL),
      "preview.zoomIn": run { setZoom(Self.zoom(zoom, step: 1)) },
      "preview.zoomOut": run { setZoom(Self.zoom(zoom, step: -1)) },
      "preview.resetZoom": run { setZoom(1) },
    ]
  }
}

private struct PreviewZoomRow: View {
  @State var zoom: Double
  let enabled: Bool
  let setZoom: (Double) -> Void

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Text("Zoom").textStyle(.sm).foregroundStyle(Theme.foreground)
      Spacer(minLength: Zoom.px(12))
      WebButton(icon: .minus, label: "Zoom out", variant: .outline, size: .iconXs) { set(PreviewMoreMenu.zoom(zoom, step: -1)) }
      Text("\(Int((zoom * 100).rounded()))%").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
        .frame(minWidth: Zoom.px(48))
      WebButton(icon: .plus, label: "Zoom in", variant: .outline, size: .iconXs) { set(PreviewMoreMenu.zoom(zoom, step: 1)) }
      WebButton(icon: .rotateCcw, label: "Reset zoom", size: .iconXs) { set(1) }
    }
    .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
    .disabled(!enabled)
  }

  private func set(_ value: Double) {
    zoom = value
    setZoom(value)
  }
}

/// `PreviewViewportSetting`: a page fills the panel, or has a device's fixed size.
@MainActor enum PreviewDevices {
  static let fill: JSON = ["_tag": "fill"]
  static let sizes = 100...3840

  static func isFixed(_ viewport: JSON?) -> Bool { LocalBrowser.size(of: viewport) != nil }

  static func freeform(width: Int, height: Int) -> JSON {
    ["_tag": "freeform", "width": .number(Double(width)), "height": .number(Double(height))]
  }
}

/// BrowserDeviceToolbar.tsx.
struct PreviewDeviceToolbar: View {
  let viewport: JSON
  let change: (JSON) -> Void
  @State private var width = ""
  @State private var height = ""
  /// Width over height, while it is locked.
  @State private var ratio: Double?

  private var size: (width: Int, height: Int) { (viewport["width"]?.int ?? 0, viewport["height"]?.int ?? 0) }
  private var preset: String { viewport["_tag"]?.string == "preset" ? viewport["presetId"]?.string ?? "" : "" }

  var body: some View {
    HStack(spacing: Zoom.px(2)) {
      WebMenu(align: .start) {
        WebMenuItem("Responsive") { change(PreviewDevices.freeform(width: size.width, height: size.height)) }
        WebMenuSection("Standard") {
          for option in Preview.viewportPresets {
            WebMenuItem(option.label, detail: "\(option.width) × \(option.height)") {
              if ratio != nil { ratio = Double(option.width) / Double(option.height) }
              change(Preview.viewport(presetId: option.id, width: option.width, height: option.height))
            }
          }
        }
      } label: {
        Text(Preview.viewportPresets.first { $0.id == preset }?.label ?? "Responsive")
      }
      .buttonStyle(WebSelectTriggerStyle(size: .xs, variant: .ghost, fill: true))
      .frame(width: Zoom.px(144))
      .accessibilityLabel("Browser device preset")
      dimension("Viewport width", $width)
      Text("×").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      dimension("Viewport height", $height)
      let lock = ratio == nil ? "Lock aspect ratio" : "Unlock aspect ratio"
      WebButton(icon: ratio == nil ? .unlink2 : .link2, label: lock, variant: ratio == nil ? .ghost : .secondary, size: .iconXs) {
        ratio = ratio == nil ? Double(size.width) / Double(max(size.height, 1)) : nil
      }
      .webTooltip(lock, describes: false)
      WebButton(icon: .rotateCw, label: "Rotate viewport", size: .iconXs) {
        ratio = ratio.map { 1 / $0 }
        change(viewport.setting("width", viewport["height"]).setting("height", viewport["width"]))
      }
      Spacer(minLength: 0)
      WebButton(icon: .x, label: "Close device toolbar", size: .iconXs) { change(PreviewDevices.fill) }
    }
    .padding(.horizontal, Zoom.px(6))
    .frame(height: Zoom.px(38) - Theme.borderWidth).padding(.bottom, Theme.borderWidth)
    .background(Theme.background).divider(.bottom, Theme.border.opacity(0.7))
    .onChange(of: viewport, initial: true) { (width, height) = (String(size.width), String(size.height)) }
    .accessibilityElement(children: .contain).accessibilityLabel("Browser device toolbar")
  }

  private func dimension(_ label: String, _ value: Binding<String>) -> some View {
    WebInput("", text: value, size: .compact, mono: true, invalid: !(Int(value.wrappedValue).map(PreviewDevices.sizes.contains) ?? false))
      .frame(width: Zoom.px(56))
      .onSubmit { apply(byWidth: label.hasSuffix("width")) }
      .accessibilityLabel(label)
  }

  private func apply(byWidth: Bool) {
    guard var wide = Int(width), var tall = Int(height) else { return }
    if let ratio {
      if byWidth { tall = Int((Double(wide) / ratio).rounded()) } else { wide = Int((Double(tall) * ratio).rounded()) }
    }
    guard PreviewDevices.sizes.contains(wide), PreviewDevices.sizes.contains(tall), (wide, tall) != size else {
      (width, height) = (String(size.width), String(size.height))
      return
    }
    change(PreviewDevices.freeform(width: wide, height: tall))
  }
}

/// ZoomIndicator.tsx: the new zoom for a moment after it changes.
struct PreviewZoomIndicator: View {
  let zoom: Double
  @State private var shown = false

  var body: some View {
    Text("\(Int((zoom * 100).rounded()))%").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
      .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(4))
      .box(Theme.popover.opacity(0.95), border: Theme.border.opacity(0.7), radius: Zoom.px(12), shadow: .md.opacity(0.1))
      .opacity(shown ? 1 : 0).offset(y: shown ? 0 : -Zoom.px(4))
      .padding(Zoom.px(12))
      .allowsHitTesting(false).accessibilityHidden(true)
      .onChange(of: zoom) { withAnimation(.easeOut(duration: 0.2)) { shown = true } }
      .task(id: zoom) {
        guard shown || zoom != 1 else { return }
        try? await Task.sleep(for: .seconds(1.5))
        if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { shown = false } }
      }
  }
}

/// Pages this thread's environment was sent to, newest first (browserHistoryStore.ts).
@MainActor @Observable final class PreviewHistory {
  struct Entry: Codable, Identifiable, Equatable {
    var url: String
    var title: String
    var at: Date
    var id: String { url }
  }

  private(set) var entries: [Entry]
  @ObservationIgnored private let key: String
  private static var stores: [String: PreviewHistory] = [:]

  static func of(_ environment: String) -> PreviewHistory {
    if let store = stores[environment] { return store }
    let store = PreviewHistory(environment)
    stores[environment] = store
    return store
  }

  private init(_ environment: String) {
    key = "previewHistory|" + environment
    entries = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
  }

  func visit(_ url: String, title: String) {
    guard URL(string: url)?.scheme?.hasPrefix("http") == true else { return }
    if let first = entries.first, first.url == url, first.title == title { return }
    entries.removeAll { $0.url == url }
    entries.insert(Entry(url: url, title: title, at: Date()), at: 0)
    entries = Array(entries.prefix(10))
    save()
  }

  func remove(_ url: String) {
    entries.removeAll { $0.url == url }
    save()
  }

  private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: key) }
}

/// A new tab: pages seen before and the servers running now (PreviewEmptyState.tsx).
struct PreviewStart: View {
  let model: PreviewModel
  let open: (String) -> Void
  @State private var servers: [JSON] = []

  private var history: PreviewHistory { .of(model.environmentKey) }

  var body: some View {
    let recents = history.entries.prefix(8)
    Group {
      if recents.isEmpty, servers.isEmpty {
        WebEmpty(
          "No preview yet", icon: .globe,
          description: "Type a URL above, or run a dev script. Local servers this thread starts will show up here automatically.")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        WebScrollArea {
          VStack(spacing: Zoom.px(24)) {
            if !recents.isEmpty {
              section(.history, "Recently used") {
                ForEach(Array(recents.enumerated()), id: \.element.id) { index, entry in
                  PreviewStartRow(
                    title: entry.title.isEmpty ? address(entry.url) : entry.title,
                    detail: (entry.title.isEmpty ? "" : address(entry.url) + " · ") + ago(entry.at),
                    divided: index > 0, remove: { history.remove(entry.url) }) { open(entry.url) }
                }
              }
            }
            if !servers.isEmpty {
              section(.radioTower, "Local servers") {
                ForEach(Array(servers.enumerated()), id: \.offset) { index, server in
                  let (host, port) = (server["host"]?.string ?? "localhost", server["port"]?.int ?? 0)
                  PreviewStartRow(
                    title: server["processName"]?.string ?? "Listening", detail: "\(host):\(port)", divided: index > 0
                  ) { open(server["url"]?.string ?? "http://\(host):\(port)") }
                }
              }
              Text("Select a live local server to open it in this browser tab.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Zoom.px(4)).padding(.top, -Zoom.px(12))
            }
          }
          .frame(maxWidth: Zoom.px(576)).frame(maxWidth: .infinity)
          .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(32))
        }
      }
    }
    .task {
      do {
        for try await lists in model.connection.stream("subscribeDiscoveredLocalServers", payload: [:]) {
          if let list = lists.last?["servers"]?.array, list != servers { servers = list }
        }
      } catch {}
    }
  }

  private func section(_ icon: Lucide, _ title: String, @ViewBuilder rows: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(8)) {
        Icon(icon, size: 16)
        Text(title).textStyle(.sm, .medium)
      }
      .foregroundStyle(Theme.mutedForeground)
      VStack(spacing: 0) { rows() }
        .padding(Theme.borderWidth)
        .background(Theme.background, in: rounded(Theme.Radius.xl)).clipShape(rounded(Theme.Radius.xl))
        .overlay { rounded(Theme.Radius.xl).strokeBorder(Theme.border.opacity(0.7), lineWidth: Theme.borderWidth) }
    }
  }

  private func ago(_ date: Date) -> String {
    PaletteSearch.relativeTime(date.timeIntervalSince1970 * 1000, now: Date()) ?? ""
  }

  private func address(_ text: String) -> String {
    guard let url = URLComponents(string: text) else { return text }
    return (url.host ?? "") + (url.port.map { ":\($0)" } ?? "") + (url.path == "/" ? "" : url.path) + (url.query.map { "?" + $0 } ?? "")
      + (url.fragment.map { "#" + $0 } ?? "")
  }
}

private struct PreviewStartRow: View {
  let title: String
  let detail: String
  let divided: Bool
  var remove: (() -> Void)?
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: open) {
      HStack(spacing: Zoom.px(12)) {
        BrowserMockup()
        VStack(alignment: .leading, spacing: 0) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
          Text(detail).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.leading, Zoom.px(12)).padding(.trailing, Zoom.px(remove == nil ? 12 : 40)).padding(.vertical, Zoom.px(12))
      .background(hovering ? Theme.accent.opacity(0.4) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .overlay(alignment: .trailing) {
      if hovering, let remove {
        WebButton(icon: .x, label: "Remove \(title) from history", size: .iconXs, action: remove).padding(.trailing, Zoom.px(12))
      }
    }
    .overlay(alignment: .top) { if divided { Rectangle().fill(Theme.border.opacity(0.6)).frame(height: Theme.borderWidth) } }
    .onHover { hovering = $0 }
  }
}

/// BrowserMockup.tsx: stands in for a page's icon.
private struct BrowserMockup: View {
  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      HStack(spacing: Zoom.px(2)) {
        ForEach([Theme.destructive, Theme.warning, Theme.success], id: \.self) { color in
          Circle().fill(color.opacity(0.8)).frame(width: Zoom.px(3), height: Zoom.px(3))
        }
      }
      Capsule().fill(Theme.mutedForeground.opacity(0.3)).frame(height: Zoom.px(2)).padding(.top, Zoom.px(1))
      Capsule().fill(Theme.mutedForeground.opacity(0.2)).frame(width: Zoom.px(11), height: Zoom.px(2))
      Spacer(minLength: 0)
    }
    .padding(Zoom.px(5)).frame(width: Zoom.px(28), height: Zoom.px(28))
    .box(Theme.card, border: Theme.border.opacity(0.6), radius: Theme.Radius.sm, shadow: .xs.opacity(0.05))
    .accessibilityHidden(true)
  }
}

/// PreviewUnreachable.tsx: a page that did not load, and `ServerTabFileNotShown` for one that was a download.
struct PreviewUnreachable: View {
  let url: String
  let code: Int
  let reason: String
  var fileName: String?
  let reload: () -> Void
  var save: (() -> Void)?
  @State private var details = false

  static let messages = [
    "ERR_NAME_NOT_RESOLVED": "DNS address could not be found", "ERR_NAME_RESOLUTION_FAILED": "DNS address could not be found",
    "ERR_CONNECTION_REFUSED": "Connection refused", "ERR_SOCKS_CONNECTION_FAILED": "Could not reach this port on the environment",
    "ERR_CONNECTION_RESET": "Connection was reset", "ERR_CONNECTION_CLOSED": "Connection was closed",
    "ERR_CONNECTION_TIMED_OUT": "Connection timed out", "ERR_INTERNET_DISCONNECTED": "No internet connection",
    "ERR_TIMED_OUT": "Connection timed out", "ERR_CERT_AUTHORITY_INVALID": "Certificate authority is not trusted",
    "ERR_CERT_COMMON_NAME_INVALID": "Certificate hostname mismatch",
    "ERR_CERT_DATE_INVALID": "Certificate is expired or not yet valid", "ERR_TOO_MANY_REDIRECTS": "Too many redirects",
  ]

  /// WebKit's errors under Chromium's names, which every client can word.
  static func name(_ code: Int) -> String? {
    switch code {
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: "ERR_NAME_NOT_RESOLVED"
    case NSURLErrorCannotConnectToHost: "ERR_CONNECTION_REFUSED"
    case NSURLErrorNetworkConnectionLost: "ERR_CONNECTION_CLOSED"
    case NSURLErrorTimedOut: "ERR_CONNECTION_TIMED_OUT"
    case NSURLErrorNotConnectedToInternet: "ERR_INTERNET_DISCONNECTED"
    case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot: "ERR_CERT_AUTHORITY_INVALID"
    case NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid: "ERR_CERT_DATE_INVALID"
    case NSURLErrorHTTPTooManyRedirects: "ERR_TOO_MANY_REDIRECTS"
    default: nil
    }
  }

  private var host: String {
    guard let parts = URLComponents(string: url), let host = parts.host else { return url }
    return host + (parts.port.map { ":\($0)" } ?? "")
  }

  var body: some View {
    GeometryReader { space in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ErrorPage().stroke(Theme.mutedForeground.opacity(0.7), style: StrokeStyle(lineWidth: Zoom.px(1.9)))
            .frame(width: Zoom.px(48), height: Zoom.px(48)).padding(.bottom, Zoom.px(24)).accessibilityHidden(true)
          Text(fileName == nil ? "This site can’t be reached" : "This file can’t be shown here")
            .textStyle(TextStyle(size: 24, lineHeight: 30), .semibold).foregroundStyle(Theme.foreground)
            .padding(.bottom, Zoom.px(12)).accessibilityAddTraits(.isHeader)
          sentence.textStyle(.sm.leading(times: TextStyle.relaxed)).foregroundStyle(Theme.mutedForeground)
          if details { advice }
          if fileName == nil {
            Text((reason.isEmpty ? "ERR_\(code == 0 ? "FAILED" : String(abs(code)))" : reason).uppercased())
              .textStyle(.xs).tracking(Zoom.px(0.3)).foregroundStyle(Theme.mutedForeground.opacity(0.7)).padding(.top, Zoom.px(32))
          }
          Spacer(minLength: Zoom.px(32))
          HStack(spacing: Zoom.px(8)) {
            if fileName == nil {
              WebButton(details ? "Hide details" : "Details", variant: .outline, size: .sm) { details.toggle() }
            }
            Spacer(minLength: 0)
            if fileName != nil {
              WebButton("Open in browser", variant: .outline, size: .sm) { URL(string: url).map { _ = NSWorkspace.shared.open($0) } }
              if let save { WebButton("Download", size: .sm, action: save) }
            } else {
              WebButton("Reload", size: .sm, action: reload)
            }
          }
        }
        .padding(.horizontal, Zoom.px(32)).padding(.vertical, Zoom.px(64))
        .frame(maxWidth: Zoom.px(576), minHeight: space.size.height).frame(maxWidth: .infinity)
      }
    }
    .background(Theme.background)
  }

  private var sentence: Text {
    if let fileName {
      return Text("\(Text(fileName).fontWeight(.semibold).foregroundStyle(Theme.foreground)) from \(host) was downloaded instead.")
    }
    let friendly = Self.messages[reason] ?? (reason.isEmpty ? "Network error" : reason)
    return Text("\(Text(host).fontWeight(.semibold).foregroundStyle(Theme.foreground)): \(friendly).")
  }

  private var advice: some View {
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      Text("Try:").textStyle(.sm, .medium).foregroundStyle(Theme.foreground).padding(.bottom, Zoom.px(4))
      ForEach(
        ["Checking your connection", "Confirming the dev server is running", "Checking the proxy and the firewall"], id: \.self
      ) { line in
        HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
          Text("•").frame(width: Zoom.px(12), alignment: .trailing)
          Text(line)
        }
        .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      }
    }
    .padding(Zoom.px(16)).frame(maxWidth: .infinity, alignment: .leading)
    .box(Theme.muted.opacity(0.4), border: Theme.border, radius: Theme.Radius.lg)
    .padding(.top, Zoom.px(24))
  }

  /// The page crossed out, drawn in a 64-unit square.
  private struct ErrorPage: Shape {
    func path(in rect: CGRect) -> Path {
      let scale = rect.width / 64
      return Path { path in
        path.addRect(CGRect(x: 16, y: 12, width: 32, height: 40))
        for (from, to) in [((22, 22), (42, 22)), ((22, 30), (36, 30)), ((22, 38), (40, 38)), ((52, 8), (12, 56))] {
          path.move(to: CGPoint(x: from.0, y: from.1))
          path.addLine(to: CGPoint(x: to.0, y: to.1))
        }
      }.applying(CGAffineTransform(scaleX: scale, y: scale))
    }
  }
}

/// `preview.find` for a page this app hosts (FindBar.tsx).
struct PageFindBar: View {
  let webView: WKWebView
  let close: () -> Void
  @State private var query = ""
  @State private var found: Bool?
  @FocusState private var focused: Bool

  var body: some View {
    WebInput("Find in page", text: $query, size: .lg) {
      HStack(spacing: 0) {
        Text(query.isEmpty || found != false ? "" : "0/0").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.destructive)
          .frame(minWidth: Zoom.px(40))
        WebButton(icon: .chevronUp, label: "Previous match", size: .iconXs) { find(backwards: true) }.disabled(found != true)
        WebButton(icon: .chevronDown, label: "Next match", size: .iconXs) { find() }.disabled(found != true)
        WebButton(icon: .x, label: "Close find", size: .iconXs, action: close).keyboardShortcut(.cancelAction)
      }
    }
    .focused($focused)
    .onSubmit { find(backwards: NSEvent.modifierFlags.contains(.shift)) }
    .background(Theme.popover, in: rounded(Theme.Radius.lg))
    .boxShadow(.lg.opacity(0.05), radius: Theme.Radius.lg)
    .frame(maxWidth: Zoom.px(352)).padding(Zoom.px(12))
    .accessibilityElement(children: .contain).accessibilityLabel("Find in page")
    .onAppear { focused = true }
    .onChange(of: query) {
      found = nil
      find()
    }
  }

  private func find(backwards: Bool = false) {
    guard !query.isEmpty else { return }
    let configuration = WKFindConfiguration()
    configuration.backwards = backwards
    configuration.wraps = true
    webView.find(query, configuration: configuration) { result in found = result.matchFound }
  }
}
