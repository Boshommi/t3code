import CryptoKit
import SwiftUI
import T3Core
import T3Net
import WebKit

/// A thread's browser tabs. The server keeps the tab records and announces
/// every change on `subscribePreviewEvents`; `preview.list` is the baseline.
/// Tabs without `runtime: "server"` are hosted here in a WKWebView, which
/// reports its navigation back with `preview.reportStatus`. Server tabs run in
/// the environment's own browser (where agents drive them through MCP); this
/// client watches them over `/api/preview-stream/ws` and can take control.
@MainActor @Observable
final class PreviewModel {
  var tabs: [JSON] = []
  var selected: String?
  var error: String? {
    didSet { if let error, error != oldValue { WebToasts.show(.error, "Browser problem", description: error) } }
  }
  /// Bumped when another client or an agent opens a tab, to show the panel.
  var revealCount = 0
  /// A saved screenshot or recording, offered for Reveal / Copy path.
  var artifact: URL? {
    didSet {
      guard let artifact else { return }
      WebToasts.show(
        .success, "Saved \(artifact.lastPathComponent)",
        actions: [
          .init("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([artifact]) },
          .init("Copy path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(artifact.path, forType: .string)
          },
        ])
    }
  }

  @ObservationIgnored let connection: RpcConnection
  @ObservationIgnored let threadId: String
  @ObservationIgnored private var epoch: String?
  @ObservationIgnored private var revision = 0
  /// The tabs are the server's, not the empty start.
  var isListed: Bool { listed }
  private var listed = false
  /// Events that arrive before the list may be newer than it; replayed after.
  @ObservationIgnored private var early: [JSON] = []
  @ObservationIgnored private var browsers: [String: LocalBrowser] = [:]
  @ObservationIgnored private var capabilities: JSON = .null

  init(connection: RpcConnection, threadId: String, capabilities: JSON) {
    self.connection = connection
    self.threadId = threadId
    self.capabilities = capabilities
  }

  var current: JSON? { tabs.first { $0["tabId"]?.string == selected } }
  var environmentKey: String { connection.server.httpBase.absoluteString }

  func run() async {
    let events = connection.stream("subscribePreviewEvents", payload: [:])
    async let listed: Void = relist()
    async let configured: Void = loadCapabilities()
    do {
      for try await chunk in events { for event in chunk { apply(event) } }
    } catch {
      if !Task.isCancelled { self.error = "\(error)" }
    }
    _ = await (listed, configured)
  }

  private func loadCapabilities() async {
    // The environment's config usually arrived already; asking again costs a large frame per thread.
    if capabilities.isNull {
      capabilities = (try? await connection.call("server.getConfig", payload: [:]))?["environment"]?["capabilities"] ?? .null
    }
    if capabilities["serverBrowser"]?.bool == true { await BrowserProfiles.report(to: connection) }
  }

  private func relist() async {
    guard let result = try? await connection.call("preview.list", payload: Preview.list(threadId: threadId)) else { return }
    let resultEpoch = result["serverEpoch"]?.string
    let resultRevision = result["revision"]?.int ?? 0
    if listed, resultEpoch == epoch, resultRevision < revision { return }
    tabs = result["sessions"]?.array ?? []
    epoch = resultEpoch
    revision = resultRevision
    listed = true
    let pending = early
    early = []
    for event in pending where event["serverEpoch"]?.string == resultEpoch { apply(event, replay: true) }
    if current == nil { selected = tabs.last?["tabId"]?.string }
    browsers = browsers.filter { id, _ in tabs.contains { $0["tabId"]?.string == id } }
  }

  /// Mirrors the mobile client's `applyEvent` (apps/mobile/src/state/preview.ts).
  private func apply(_ event: JSON, replay: Bool = false) {
    guard event["threadId"]?.string == threadId, let tabId = event["tabId"]?.string else { return }
    guard listed else {
      early.append(event)
      return
    }
    // A restarted server resets revisions; only a fresh list is authoritative.
    if event["serverEpoch"]?.string != epoch {
      listed = false
      early = [event]
      Task { await relist() }
      return
    }
    let eventRevision = event["revision"]?.int ?? 0
    guard eventRevision > revision else { return }
    revision = eventRevision
    let index = tabs.firstIndex { $0["tabId"]?.string == tabId }
    switch event["type"]?.string {
    case "closed":
      if let index { tabs.remove(at: index) }
      browsers[tabId] = nil
      if selected == tabId { selected = tabs.last?["tabId"]?.string }
    case "failed":
      guard let index else { return }
      let status: JSON = [
        "_tag": "LoadFailed", "url": event["url"] ?? "", "title": event["title"] ?? "",
        "code": event["code"] ?? 0, "description": event["description"] ?? "",
      ]
      tabs[index] = tabs[index].setting("navStatus", status.setting("download", event["download"]))
    default:
      guard let snapshot = event["snapshot"] else { return }
      if let index { tabs[index] = snapshot } else { tabs.append(snapshot) }
      if event["type"]?.string == "opened", !replay, snapshot["reveal"]?.bool != false {
        selected = tabId
        revealCount += 1
      }
      guard let browser = browsers[tabId] else { return }
      browser.viewport = LocalBrowser.size(of: snapshot["viewport"])
      // `preview.navigate` from an agent or another client: this host loads it.
      if event["type"]?.string == "navigated", let url = snapshot["navStatus"]?["url"]?.string, !browser.isShowing(url) {
        Task { browser.load(await resolve(url)) }
      }
      if let request = event["request"] {
        if let clear = request["clear"]?.string { browser.clear(clear) }
        if request["hardReload"]?.bool == true { browser.webView.reloadFromOrigin() }
      }
    }
  }

  /// Server tabs reach the environment's own localhost, so only hosted tabs are forwarded.
  func open(_ input: String, profileId: String? = nil, runtime: String? = nil) async {
    var url = BrowserPrefs.address(input)
    if let normalized = url, runtime == nil { url = await resolve(normalized) }
    do {
      let snapshot = try await connection.call(
        "preview.open", payload: Preview.open(
          threadId: threadId, url: url, profileId: profileId, runtime: runtime, defaults: BrowserPrefs.newTab))
      selected = snapshot["tabId"]?.string
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }

  /// Closed tabs for `view.reopenClosed` (closedViewStore.ts), incognito ones excepted.
  @ObservationIgnored private var closed: [(url: String, profileId: String?, runtime: String?)] = []

  func reopenClosed() -> Bool {
    guard let tab = closed.popLast() else { return false }
    Task { await open(tab.url, profileId: tab.profileId, runtime: tab.runtime) }
    return true
  }

  func close(_ tabId: String) async {
    if let tab = tabs.first(where: { $0["tabId"]?.string == tabId }), tab["profileId"]?.string != "incognito",
      let url = tab["navStatus"]?["url"]?.string
    {
      let profileId = tab["profileId"]?.string
      closed = closed.suffix(19) + [
        (url, profileId == "default" ? nil : profileId, tab["runtime"]?.string == "server" ? "server" : nil)
      ]
    }
    browsers[tabId]?.stopRecording()
    browsers[tabId] = nil
    await call("preview.close", Preview.close(threadId: threadId, tabId: tabId))
  }

  func call(_ method: String, _ payload: JSON) async {
    do {
      _ = try await connection.call(method, payload: payload)
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }

  /// The page the tab's snapshot points at, loaded once when the tab first shows.
  func browser(for tab: JSON) -> LocalBrowser {
    let tabId = tab["tabId"]?.string ?? ""
    if let browser = browsers[tabId] { return browser }
    let profile = tab["profileId"]?.string ?? BrowserProfiles.defaultId
    let browser = LocalBrowser(dataStore: BrowserProfiles.dataStore(profile, environment: environmentKey)) {
      [weak self] status, back, forward in
      guard let self else { return }
      if case .success(let url, let title) = status, profile != "incognito" {
        PreviewHistory.of(environmentKey).visit(display(url), title: title)
      }
      let payload = Preview.reportStatus(
        threadId: self.threadId, tabId: tabId, status: status, canGoBack: back, canGoForward: forward)
      Task { _ = try? await self.connection.call("preview.reportStatus", payload: payload) }
    }
    (browser.zoom, browser.appearance) = (BrowserPrefs.zoom, BrowserPrefs.appearance)
    browser.resolve = { [weak self] url in await self?.resolve(url) ?? url }
    browser.viewport = LocalBrowser.size(of: tab["viewport"])
    browser.onDownload = { [weak self] result in
      switch result {
      case .success(let file): self?.artifact = file
      case .failure(let error): self?.error = "The download failed: \(error.localizedDescription)"
      }
    }
    if let url = tab["navStatus"]?["url"]?.string { Task { browser.load(await resolve(url)) } }
    browsers[tabId] = browser
    return browser
  }

  // MARK: Localhost forwarding

  /// A remote environment's loopback URL, rewritten to a local forward of it
  /// (`planForward`). Local environments and other URLs pass through.
  func resolve(_ url: String) async -> String {
    guard Debug.environment["T3_FORCE_PORT_FORWARD"] != nil || !Loopback.isLoopback(connection.server.httpBase.host() ?? ""),
      capabilities["loopbackTunnel"]?.bool != false, let port = Loopback.port(of: url)
    else { return url }
    let forwards = Self.forwards[environmentKey] ?? [:]
    // Already on one of this environment's local ports.
    if forwards.values.contains(where: { $0.localPort == port }) { return url }
    if let forward = forwards[port] { return Loopback.rewrite(url, localPort: forward.localPort) }
    // Concurrent resolves of one port share a start, so only one listener binds.
    let key = "\(environmentKey)|\(port)"
    let starting = Self.starting[key] ?? {
      let tunnel = tunnelURL(port: port)
      let task = Task { try await PortForwarder.start(remotePort: port, tunnelURL: tunnel) }
      Self.starting[key] = task
      return task
    }()
    do {
      let started = try await starting.value
      if Self.starting[key] == starting { Self.starting[key] = nil }
      // The first resolve to resume records it; the rest find it here.
      if let forward = Self.forwards[environmentKey]?[port] {
        if forward !== started { started.stop() }
        return Loopback.rewrite(url, localPort: forward.localPort)
      }
      Self.forwards[environmentKey, default: [:]][port] = started
      Debug.trace("forwarding \(environmentKey) localhost:\(port) on localhost:\(started.localPort)")
      return Loopback.rewrite(url, localPort: started.localPort)
    } catch {
      if Self.starting[key] == starting { Self.starting[key] = nil }
      self.error = "Could not forward localhost:\(port): \(error)"
      return url
    }
  }

  /// A forwarded URL as the environment sees it, so the address bar shows the
  /// remote's port rather than this Mac's forward of it.
  func display(_ url: String) -> String {
    guard let port = Loopback.port(of: url),
      let remote = Self.forwards[environmentKey]?.first(where: { $0.value.localPort == port })?.key
    else { return url }
    return Loopback.rewrite(url, localPort: remote)
  }

  /// Per environment, for the app's lifetime, like the desktop's forwards.
  private static var forwards: [String: [Int: PortForwarder]] = [:]
  /// In-flight `PortForwarder.start` by "<environment>|<port>".
  private static var starting: [String: Task<PortForwarder, Error>] = [:]

  private func tunnelURL(port: Int) -> @Sendable () async throws -> URL {
    let connection = connection
    let tickets = TicketCache(connection: connection)
    return {
      var components = URLComponents(url: connection.server.httpBase, resolvingAgainstBaseURL: false)!
      components.scheme = components.scheme == "https" ? "wss" : "ws"
      components.path = "/api/preview-tunnel"
      components.queryItems = [
        URLQueryItem(name: "port", value: String(port)), URLQueryItem(name: "wsTicket", value: try await tickets.ticket()),
      ]
      return components.url!
    }
  }
}

/// WebSocket tickets last five minutes; reuse one for four (portForwards.ts).
actor TicketCache {
  private let connection: RpcConnection
  private var cached: (ticket: String, at: Date)?
  init(connection: RpcConnection) { self.connection = connection }

  func ticket() async throws -> String {
    if let cached, cached.at.timeIntervalSinceNow > -240 { return cached.ticket }
    let ticket = try await connection.post("/api/auth/websocket-ticket", body: [:])["ticket"]?.string ?? ""
    cached = (ticket, Date())
    return ticket
  }
}


/// The device's browser defaults (Settings → Browser).
enum BrowserPrefs {
  static func address(_ text: String) -> String? {
    Preview.address(text, engine: ClientPrefs.string("browserSearchEngine"), custom: ClientPrefs.string("browserCustomSearchUrl"))
  }

  /// What `preview.open` is told about a tab opened here.
  static var newTab: [String: JSON] {
    var tab: [String: JSON] = [:]
    let viewport = ClientPrefs.json("browserDefaultViewport")
    if viewport["_tag"]?.string != "fill" { tab["viewport"] = viewport }
    if zoom != 1 { tab["zoomFactor"] = .number(zoom) }
    if appearance != "system" { tab["colorScheme"] = .string(appearance) }
    return tab
  }

  static var zoom: Double { ClientPrefs.number("browserDefaultZoomFactor") }
  static var appearance: String { ClientPrefs.string("browserDefaultAppearance") }

  /// Whether the link opens in this thread's browser; clicks with one of `keys` held go to the default browser.
  @MainActor static func open(_ link: String, threadId: String, keys: NSEvent.ModifierFlags = [.command, .control, .shift, .option]) -> Bool {
    guard ClientPrefs.string("browserLinkTarget") == "app", link.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil,
      NSEvent.modifierFlags.isDisjoint(with: keys)
    else { return false }
    NotificationCenter.default.post(name: .openInPreview, object: nil, userInfo: ["threadId": threadId, "url": link])
    return true
  }
}

/// The user's browser profiles for views, which update when one is added or removed.
@MainActor @Observable final class BrowserProfileStore {
  static let shared = BrowserProfileStore()
  private(set) var user = BrowserProfiles.user

  func reload() { user = BrowserProfiles.user }
}

/// Browser profiles (`browserProfiles` / `browserDefaultProfileId` client
/// settings). Each persistent profile gets its own website data store per
/// environment, like the desktop's partitions; Incognito keeps nothing on disk.
enum BrowserProfiles {
  static let builtIn: [(id: String, name: String)] = [("default", "Default"), ("incognito", "Incognito")]

  static var user: [(id: String, name: String)] {
    get {
      (UserDefaults.standard.array(forKey: "browserProfiles") as? [[String: String]] ?? []).compactMap { record in
        guard let id = record["id"], let name = record["name"] else { return nil }
        return (id, name)
      }
    }
    set { UserDefaults.standard.set(newValue.map { ["id": $0.id, "name": $0.name] }, forKey: "browserProfiles") }
  }

  static var all: [(id: String, name: String)] { builtIn + user }

  static var defaultId: String {
    get { UserDefaults.standard.string(forKey: "browserDefaultProfileId") ?? "default" }
    set { UserDefaults.standard.set(newValue, forKey: "browserDefaultProfileId") }
  }

  @MainActor static func add(name: String) -> String {
    let id = "profile-" + UUID().uuidString.prefix(8).lowercased()
    user.append((id, String(name.prefix(48))))
    BrowserProfileStore.shared.reload()
    return id
  }

  @MainActor static func rename(_ id: String, _ name: String) {
    user = user.map { $0.id == id ? (id, name) : $0 }
    BrowserProfileStore.shared.reload()
  }

  @MainActor static func remove(_ id: String) {
    user.removeAll { $0.id == id }
    BrowserProfileStore.shared.reload()
    if defaultId == id { ClientPrefs.shared.reset("browserDefaultProfileId") }
  }

  @MainActor static func clear(_ id: String, environment: String) async {
    await dataStore(id, environment: environment).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
  }

  /// `preview.reportProfiles`, so agents' `profileId` and `preview_status` know them.
  static func report(to connection: RpcConnection) async {
    _ = try? await connection.call("preview.reportProfiles", payload: Preview.reportProfiles(user, defaultProfileId: defaultId))
  }

  @MainActor private static var incognito: [String: WKWebsiteDataStore] = [:]

  @MainActor static func dataStore(_ profileId: String, environment: String) -> WKWebsiteDataStore {
    if profileId == "incognito" {
      if let store = incognito[environment] { return store }
      let store = WKWebsiteDataStore.nonPersistent()
      incognito[environment] = store
      return store
    }
    return WKWebsiteDataStore(forIdentifier: identifier(profileId, environment: environment))
  }

  /// Scope like `BrowserSession.ts`: the environment, plus the profile when not default.
  static func identifier(_ profileId: String, environment: String) -> UUID {
    let scope = profileId == "default" ? environment : "[\"\(environment)\",\"\(profileId)\"]"
    var bytes = Array(SHA256.hash(data: Data(scope.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x40
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }
}

/// A tab this client hosts. Reports status changes and every failure, like
/// the desktop's `buildReportInput`, plus late titles. Zoom and appearance stay
/// local, as on the desktop; the viewport comes from the tab's snapshot.
@MainActor @Observable
final class LocalBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
  var url = ""
  var loading = false
  var canGoBack = false
  var canGoForward = false
  var zoom: Double = 1 { didSet { webView.pageZoom = zoom } }
  var appearance = "system" {
    didSet { webView.appearance = appearance == "system" ? nil : NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua) }
  }
  /// Fixed CSS size, or nil to fill the panel.
  var viewport: CGSize?
  var picking = false
  var recording: PageRecorder?

  @ObservationIgnored let webView: WKWebView
  @ObservationIgnored var resolve: ((String) async -> String)?
  @ObservationIgnored private let report: (PreviewNavStatus, Bool, Bool) -> Void
  @ObservationIgnored private var last: PreviewNavStatus?
  @ObservationIgnored private var observations: [NSKeyValueObservation] = []
  @ObservationIgnored var onPick: ((JSON) -> Void)?
  /// A finished download's file, or why it failed.
  @ObservationIgnored var onDownload: ((Result<URL, Error>) -> Void)?
  @ObservationIgnored var downloads: [ObjectIdentifier: URL] = [:]

  init(dataStore: WKWebsiteDataStore, report: @escaping (PreviewNavStatus, Bool, Bool) -> Void) {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    webView = WKWebView(frame: .zero, configuration: configuration)
    self.report = report
    super.init()
    configuration.userContentController.add(PickHandler(browser: self), name: ElementPicker.handler)
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    webView.allowsMagnification = true
    // Client-side routing (pushState) changes the URL without a navigation,
    // and titles can land after `didFinish`.
    let settled: @Sendable () -> Void = { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.webView.isLoading, let url = self.webView.url?.absoluteString else { return }
        self.send(.success(url: url, title: self.webView.title ?? ""))
      }
    }
    observations = [webView.observe(\.url) { _, _ in settled() }, webView.observe(\.title) { _, _ in settled() }]
  }

  static func size(of viewport: JSON?) -> CGSize? {
    guard let viewport, viewport["_tag"]?.string != "fill", let width = viewport["width"]?.number,
      let height = viewport["height"]?.number
    else { return nil }
    return CGSize(width: width, height: height)
  }

  func isShowing(_ text: String) -> Bool {
    [webView.url?.absoluteString, last?.url, url].contains { $0 == text }
  }

  func load(_ text: String) {
    guard let normalized = Preview.normalize(text), let target = URL(string: normalized) else { return }
    url = normalized
    webView.load(URLRequest(url: target))
  }

  /// The address bar: forwarded first when the environment is remote.
  func navigate(_ text: String) {
    guard let normalized = BrowserPrefs.address(text) else { return }
    Task { load(await resolve?(normalized) ?? normalized) }
  }

  func clear(_ kind: String) {
    let types: Set<String> =
      kind == "cookies"
      ? [WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeIndexedDBDatabases]
      : [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
    webView.configuration.websiteDataStore.removeData(ofTypes: types, modifiedSince: .distantPast) {}
  }

  func stopRecording() {
    guard let recorder = recording else { return }
    recording = nil
    Task { _ = await recorder.stop() }
  }

  private func send(_ status: PreviewNavStatus) {
    url = status.url
    loading = webView.isLoading
    canGoBack = webView.canGoBack
    canGoForward = webView.canGoForward
    if case .failed = status {} else if status == last { return }
    last = status
    report(status, canGoBack, canGoForward)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    guard let url = webView.url?.absoluteString else { return }
    send(.loading(url: url, title: webView.title ?? ""))
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard let url = webView.url?.absoluteString else { return }
    send(.success(url: url, title: webView.title ?? ""))
    // `T3_PREVIEW_PICK=<selector>` picks that element once, for scripted checks.
    if let selector = Debug.environment["T3_PREVIEW_PICK"], !scriptedPick {
      scriptedPick = true
      picking = true
      webView.evaluateJavaScript(ElementPicker.script + ";document.querySelector(\(JSON.string(selector).serialized())).click()")
    }
  }
  @ObservationIgnored private var scriptedPick = false

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    failed(error)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    failed(error)
  }

  /// `target=_blank` links open in the same tab.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
    return nil
  }

  private func failed(_ error: Error) {
    let error = error as NSError
    // A newer navigation replaced this one.
    if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
    // WebKit's "frame load interrupted": the address became a download.
    if error.domain == "WebKitErrorDomain", error.code == 102 { return }
    let url = (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? webView.url?.absoluteString ?? url
    guard !url.isEmpty else { return }
    send(.failed(url: url, title: webView.title ?? "", code: error.code, description: PreviewUnreachable.name(error.code) ?? error.localizedDescription))
  }
}

/// Holds the browser weakly: the content controller retains its handlers.
private final class PickHandler: NSObject, WKScriptMessageHandler {
  weak var browser: LocalBrowser?
  init(browser: LocalBrowser) { self.browser = browser }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let data = try? JSONSerialization.data(withJSONObject: message.body), let value = try? JSON.parse(data) else { return }
    MainActor.assumeIsolated {
      browser?.picking = false
      if value["cancelled"]?.bool != true { browser?.onPick?(value) }
    }
  }
}

struct WebViewHost: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ view: WKWebView, context: Context) {}
}

/// One browser tab of the right panel (PreviewView.tsx).
struct PreviewPanel: View {
  let model: PreviewModel
  let tabId: String

  var body: some View {
    if let tab = model.tabs.first(where: { $0["tabId"]?.string == tabId }) {
      if tab["runtime"]?.string == "server" {
        ServerTabView(model: model, tab: tab).id(tabId)
      } else {
        LocalTabView(model: model, tab: tab, browser: model.browser(for: tab)).id(tabId)
      }
    }
  }

  static func label(_ tab: JSON) -> String {
    let title = tab["navStatus"]?["title"]?.string ?? ""
    if !title.isEmpty { return title }
    guard let url = tab["navStatus"]?["url"]?.string else { return "Browser" }
    return URL(string: url)?.host() ?? url
  }

  static func profile(_ tab: JSON) -> String {
    let id = tab["profileId"]?.string ?? "default"
    return BrowserProfiles.all.first { $0.id == id }?.name ?? id
  }

  /// The profiles' own settings, at the end of a tab's More menu.
  @WebMenuBuilder static func profileEntries(_ model: PreviewModel) -> [WebMenuEntry] {
    let store = BrowserProfileStore.shared
    WebMenuDivider()
    WebMenuSub("Default profile") {
      WebMenuPicker(
        selection: Binding(get: { BrowserProfiles.defaultId }, set: { BrowserProfiles.defaultId = $0 }),
        options: ([BrowserProfiles.builtIn[0]] + store.user).map { WebOption($0.id, $0.name) })
    }
    WebMenuItem("New profile…") { NewBrowserProfile.ask(model) }
    if !store.user.isEmpty {
      WebMenuSub("Remove profile") {
        for profile in store.user {
          WebMenuItem(profile.name) {
            Task {
              await BrowserProfiles.clear(profile.id, environment: model.environmentKey)
              BrowserProfiles.remove(profile.id)
              await BrowserProfiles.report(to: model.connection)
              _ = try? await model.connection.call("preview.clearProfile", payload: Preview.clearProfile(profile.id))
            }
          }
        }
      }
    }
  }
}

/// Asked for from a menu, which is gone by the time the dialog shows.
@MainActor @Observable final class NewBrowserProfile {
  static let shared = NewBrowserProfile()
  var model: PreviewModel?

  static func ask(_ model: PreviewModel) { shared.model = model }
}

struct NewBrowserProfileDialog: View {
  let model: PreviewModel
  let done: () -> Void
  @State private var name = ""

  var body: some View {
    WebDialog("New browser profile", panel: {
      WebInput("Name", text: $name).onSubmit(create)
    }, footer: {
      WebDialogClose()
      WebButton("Create", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
    })
  }

  private func create() {
    let name = name.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { return }
    let id = BrowserProfiles.add(name: name)
    done()
    Task {
      await BrowserProfiles.report(to: model.connection)
      await model.open("", profileId: id)
    }
  }
}

private struct LocalTabView: View {
  let model: PreviewModel
  let tab: JSON
  let browser: LocalBrowser
  @State private var finding = false
  @State private var addressFocused = false

  private var tabId: String { tab["tabId"]?.string ?? "" }
  private var status: JSON? { tab["navStatus"] }
  private var blank: Bool { browser.url.isEmpty && status?["url"]?.string == nil }
  private var viewport: JSON? { tab["viewport"] }

  var body: some View {
    VStack(spacing: 0) {
      PreviewChromeRow(
        url: model.display(browser.url), loading: browser.loading, canGoBack: browser.canGoBack, canGoForward: browser.canGoForward,
        refreshDisabled: blank, addressFocused: $addressFocused, back: { browser.webView.goBack() },
        forward: { browser.webView.goForward() }, refresh: reload, stop: { browser.webView.stopLoading() },
        submit: { browser.navigate($0) }
      ) {
        actions
      }
      if PreviewDevices.isFixed(viewport), let viewport { PreviewDeviceToolbar(viewport: viewport, change: resize) }
      page.frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) { PreviewZoomIndicator(zoom: browser.zoom) }
        .overlay(alignment: .topTrailing) { if finding { PageFindBar(webView: browser.webView) { finding = false } } }
    }
    .onAppear {
      if blank { addressFocused = true }
      browser.onPick = { [weak model, weak browser] element in
        guard let model, let browser else { return }
        Task { await ElementPicker.deliver(element, from: browser, model: model) }
      }
    }
    .shortcutHandlers(
      PreviewMoreMenu.handlers(
        zoom: browser.zoom, setZoom: { browser.zoom = $0 }, reload: reload, focusURL: { addressFocused = true }
      ).merging([
        "preview.find": {
          finding = true
          return true
        }
      ]) { $1 })
  }

  @ViewBuilder private var page: some View {
    if blank {
      PreviewStart(model: model) { browser.navigate($0) }
    } else {
      ZStack {
        if let size = browser.viewport {
          GeometryReader { space in
            let scale = min(1, space.size.width / size.width, space.size.height / size.height)
            WebViewHost(webView: browser.webView).frame(width: size.width, height: size.height).scaleEffect(scale)
              .frame(width: size.width * scale, height: size.height * scale)
              .frame(width: space.size.width, height: space.size.height, alignment: .top)
          }
          .background(Theme.muted)
        } else {
          WebViewHost(webView: browser.webView)
        }
        if status?["_tag"]?.string == "LoadFailed", !browser.loading {
          PreviewUnreachable(
            url: model.display(status?["url"]?.string ?? browser.url), code: status?["code"]?.int ?? 0,
            reason: status?["description"]?.string ?? "", reload: reload)
        }
      }
    }
  }

  @ViewBuilder private var actions: some View {
    let recording = browser.recording != nil
    WebButton(
      icon: .mousePointerClick, label: browser.picking ? "Cancel annotation" : "Annotate preview",
      variant: browser.picking ? .secondary : .ghost, size: .iconXs, action: pick)
      .disabled(blank)
      .webTooltip(browser.picking ? "Cancel annotation (Esc)" : "Pick an element for the composer", describes: false)
    Button { if recording || NSEvent.modifierFlags.contains(.shift) { record() } else { capture() } } label: {
      Icon(.camera, size: 14).foregroundStyle(recording ? Theme.destructive : Theme.foreground)
        .overlay(alignment: .topTrailing) {
          if recording { Circle().fill(Theme.destructive).frame(width: Zoom.px(6), height: Zoom.px(6)).offset(x: Zoom.px(3), y: -Zoom.px(3)) }
        }
    }
    .buttonStyle(.web(recording ? .secondary : .ghost, size: .iconXs)).disabled(blank)
    .accessibilityLabel(recording ? "Stop recording" : "Capture screenshot")
    .webTooltip(recording ? "Stop recording" : "Screenshot · Shift-click to record", describes: false)
    PreviewMoreMenu(
      enabled: !blank, zoom: browser.zoom, appearance: browser.appearance, viewport: viewport, profile: PreviewPanel.profile(tab),
      setZoom: { browser.zoom = $0 }, setAppearance: { browser.appearance = $0 }, setViewport: resize,
      hardReload: { browser.webView.reloadFromOrigin() }, clear: { browser.clear($0) }, find: { finding = true },
      manageProfiles: { PreviewPanel.profileEntries(model) })
  }

  /// A page that never loaded has nothing for WebKit to reload.
  private func reload() {
    if status?["_tag"]?.string == "LoadFailed", let url = status?["url"]?.string { browser.load(url) } else { browser.webView.reload() }
  }

  private func resize(_ viewport: JSON) {
    browser.viewport = LocalBrowser.size(of: viewport)
    Task { await model.call("preview.resize", Preview.resize(threadId: model.threadId, tabId: tabId, viewport: viewport)) }
  }

  private func pick() {
    if browser.picking {
      browser.webView.evaluateJavaScript(ElementPicker.cancelScript)
      browser.picking = false
    } else {
      browser.picking = true
      browser.webView.evaluateJavaScript(ElementPicker.script)
    }
  }

  private func capture() {
    browser.webView.takeSnapshot(with: nil) { image, _ in
      MainActor.assumeIsolated {
        guard let image, let png = image.png else { return }
        model.artifact = try? Artifacts.save(png, kind: "screenshot", ext: "png")
      }
    }
  }

  private func record() {
    if let recorder = browser.recording {
      browser.recording = nil
      Task { model.artifact = await recorder.stop() }
    } else {
      do { browser.recording = try PageRecorder(webView: browser.webView) } catch { model.error = "\(error)" }
    }
  }
}
