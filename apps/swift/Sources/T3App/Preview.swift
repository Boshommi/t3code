import SwiftUI
import T3Core
import T3Net
import WebKit

/// A thread's browser tabs. The server keeps the tab records and announces
/// every change on `subscribePreviewEvents`; `preview.list` is the baseline.
/// Tabs without `runtime: "server"` are hosted here in a WKWebView, which
/// reports its navigation back with `preview.reportStatus`. Server tabs run in
/// the environment's own browser (where agents drive them through MCP) and
/// are watched read-only over `/api/preview-stream/ws`.
@MainActor @Observable
final class PreviewModel {
  var tabs: [JSON] = []
  var selected: String?
  var error: String?
  /// Bumped when another client or an agent opens a tab, to show the panel.
  var revealCount = 0

  @ObservationIgnored let connection: RpcConnection
  @ObservationIgnored let threadId: String
  @ObservationIgnored private var epoch: String?
  @ObservationIgnored private var revision = 0
  @ObservationIgnored private var listed = false
  /// Events that arrive before the list may be newer than it; replayed after.
  @ObservationIgnored private var early: [JSON] = []
  @ObservationIgnored private var browsers: [String: LocalBrowser] = [:]

  init(connection: RpcConnection, threadId: String) {
    self.connection = connection
    self.threadId = threadId
  }

  var current: JSON? { tabs.first { $0["tabId"]?.string == selected } }

  func run() async {
    let events = connection.stream("subscribePreviewEvents", payload: [:])
    Task { await relist() }
    do {
      for try await chunk in events { for event in chunk { apply(event) } }
    } catch {
      if !Task.isCancelled { self.error = "\(error)" }
    }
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
      tabs[index] = tabs[index].setting("navStatus", [
        "_tag": "LoadFailed", "url": event["url"] ?? "", "title": event["title"] ?? "",
        "code": event["code"] ?? 0, "description": event["description"] ?? "",
      ])
    default:
      guard let snapshot = event["snapshot"] else { return }
      if let index { tabs[index] = snapshot } else { tabs.append(snapshot) }
      if event["type"]?.string == "opened", !replay, snapshot["reveal"]?.bool != false {
        selected = tabId
        revealCount += 1
      }
      if event["request"]?["hardReload"]?.bool == true { browsers[tabId]?.webView.reloadFromOrigin() }
    }
  }

  func open(_ input: String) async {
    let url = Preview.normalize(input)
    do {
      let snapshot = try await connection.call("preview.open", payload: Preview.open(threadId: threadId, url: url))
      selected = snapshot["tabId"]?.string
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }

  func close(_ tabId: String) async {
    browsers[tabId] = nil
    do {
      _ = try await connection.call("preview.close", payload: Preview.close(threadId: threadId, tabId: tabId))
    } catch {
      self.error = "\(error)"
    }
  }

  /// The page the tab's snapshot points at, loaded once when the tab first shows.
  func browser(for tab: JSON) -> LocalBrowser {
    let tabId = tab["tabId"]?.string ?? ""
    if let browser = browsers[tabId] { return browser }
    let browser = LocalBrowser(url: tab["navStatus"]?["url"]?.string) { [weak self] status, back, forward in
      guard let self else { return }
      let payload = Preview.reportStatus(
        threadId: self.threadId, tabId: tabId, status: status, canGoBack: back, canGoForward: forward)
      Task { _ = try? await self.connection.call("preview.reportStatus", payload: payload) }
    }
    browsers[tabId] = browser
    return browser
  }
}

/// A tab this client hosts. Reports status changes and every failure, like
/// the desktop's `buildReportInput`, plus late titles.
@MainActor @Observable
final class LocalBrowser: NSObject, WKNavigationDelegate {
  var url = ""
  var loading = false
  var canGoBack = false
  var canGoForward = false

  @ObservationIgnored let webView = WKWebView()
  @ObservationIgnored private let report: (PreviewNavStatus, Bool, Bool) -> Void
  @ObservationIgnored private var last: PreviewNavStatus?
  @ObservationIgnored private var observations: [NSKeyValueObservation] = []

  init(url: String?, report: @escaping (PreviewNavStatus, Bool, Bool) -> Void) {
    self.report = report
    super.init()
    webView.navigationDelegate = self
    webView.allowsBackForwardNavigationGestures = true
    // Client-side routing (pushState) changes the URL without a navigation,
    // and titles can land after `didFinish`.
    let settled: @Sendable () -> Void = { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.webView.isLoading, let url = self.webView.url?.absoluteString else { return }
        self.send(.success(url: url, title: self.webView.title ?? ""))
      }
    }
    observations = [webView.observe(\.url) { _, _ in settled() }, webView.observe(\.title) { _, _ in settled() }]
    if let url { load(url) }
  }

  func load(_ text: String) {
    guard let normalized = Preview.normalize(text), let target = URL(string: normalized) else { return }
    url = normalized
    webView.load(URLRequest(url: target))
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
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    failed(error)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    failed(error)
  }

  private func failed(_ error: Error) {
    let error = error as NSError
    // A newer navigation replaced this one.
    if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
    let url = (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? webView.url?.absoluteString ?? url
    guard !url.isEmpty else { return }
    send(.failed(url: url, title: webView.title ?? "", code: error.code, description: error.localizedDescription))
  }
}

struct WebViewHost: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ view: WKWebView, context: Context) {}
}

/// Read-only viewer of a server tab: JPEG frames, one `ack` per frame
/// (packages/client-runtime/src/preview/serverBrowserStream.ts).
@MainActor @Observable
final class ServerTabStream {
  var frame: NSImage?
  var status: String? = "Connecting…"
  var controller: String?

  func run(connection: RpcConnection, threadId: String, tabId: String) async {
    var failures = 0
    while !Task.isCancelled {
      var closeCode = 0
      do {
        // URLSession's upgrade can't be retried with a fresh DPoP proof, so use a ticket like the web.
        let ticket = try await connection.post("/api/auth/websocket-ticket", body: [:])["ticket"]?.string ?? ""
        var components = URLComponents(url: connection.server.httpBase, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path = "/api/preview-stream/ws"
        components.queryItems = [
          URLQueryItem(name: "threadId", value: threadId), URLQueryItem(name: "tabId", value: tabId),
          URLQueryItem(name: "maxWidth", value: "2560"), URLQueryItem(name: "maxHeight", value: "1600"),
          URLQueryItem(name: "interactive", value: "false"), URLQueryItem(name: "wsTicket", value: ticket),
        ]
        let socket = URLSession.shared.webSocketTask(with: components.url!)
        socket.maximumMessageSize = 32 * 1024 * 1024
        socket.resume()
        try await withTaskCancellationHandler {
          while true {
            let message: URLSessionWebSocketTask.Message
            do { message = try await socket.receive() } catch {
              closeCode = socket.closeCode.rawValue
              throw error
            }
            switch message {
            case .data(let data):
              failures = 0
              frame = NSImage(data: data)
              status = nil
              try await socket.send(.string(#"{"type":"ack"}"#))
            case .string(let text):
              let value = try? JSON.parse(text)
              if value?["type"]?.string == "control" { controller = value?["controller"]?.string }
            @unknown default: break
            }
          }
        } onCancel: {
          socket.cancel(with: .goingAway, reason: nil)
        }
      } catch {
        if Task.isCancelled { return }
        if closeCode == 4404 {
          status = "This tab closed."
          return
        }
        status = closeCode == 4503 ? "The server's browser needs host setup (`npx t3 browser setup`)." : "Reconnecting…"
        try? await Task.sleep(for: .milliseconds(min(500 << min(failures, 5), 10_000)))
        failures += 1
      }
    }
  }
}

struct PreviewPanel: View {
  let model: PreviewModel
  @State private var address = ""

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 2) {
            ForEach(model.tabs.compactMap { $0["tabId"]?.string }, id: \.self) { tabId in
              let tab = model.tabs.first { $0["tabId"]?.string == tabId } ?? [:]
              HStack(spacing: 4) {
                if tab["runtime"]?.string == "server" { Image(systemName: "server.rack").font(.caption2) }
                Text(Self.label(tab)).lineLimit(1).frame(maxWidth: 140)
                Button { Task { await model.close(tabId) } } label: { Image(systemName: "xmark").font(.caption2) }
                  .help("Close tab")
              }
              .font(.caption)
              .padding(.horizontal, 8).padding(.vertical, 4)
              .background(tabId == model.selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 5))
              .contentShape(.rect)
              .onTapGesture { model.selected = tabId }
            }
          }
        }
        Button { Task { await model.open("") } } label: { Image(systemName: "plus") }.help("New tab")
      }
      .buttonStyle(.borderless)
      .padding(.horizontal, 8).padding(.vertical, 4)
      Divider()
      if let tab = model.current {
        if tab["runtime"]?.string == "server" {
          ServerTabView(model: model, tab: tab).id(tab["tabId"]?.string)
        } else {
          LocalTabView(browser: model.browser(for: tab)).id(tab["tabId"]?.string)
        }
      } else {
        HStack {
          TextField("Open a URL, e.g. localhost:5173", text: $address)
            .textFieldStyle(.roundedBorder)
            .onSubmit { Task { await model.open(address) } }
        }
        .padding(8)
        ContentUnavailableView(
          "No browser tabs", systemImage: "globe",
          description: Text("Open a page here, or ask the agent to open one."))
      }
      if let error = model.error {
        Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).padding(8)
      }
    }
  }

  static func label(_ tab: JSON) -> String {
    let title = tab["navStatus"]?["title"]?.string ?? ""
    if !title.isEmpty { return title }
    guard let url = tab["navStatus"]?["url"]?.string else { return "New tab" }
    return URL(string: url)?.host() ?? url
  }
}

private struct LocalTabView: View {
  let browser: LocalBrowser
  @State private var address = ""

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!browser.canGoBack)
        Button { browser.webView.goForward() } label: { Image(systemName: "chevron.right") }.disabled(!browser.canGoForward)
        Button { if browser.loading { browser.webView.stopLoading() } else { browser.webView.reload() } } label: {
          Image(systemName: browser.loading ? "xmark" : "arrow.clockwise")
        }
        TextField("URL", text: $address)
          .textFieldStyle(.roundedBorder)
          .onSubmit { browser.load(address) }
      }
      .buttonStyle(.borderless)
      .padding(6)
      WebViewHost(webView: browser.webView)
    }
    .onAppear { address = browser.url }
    .onChange(of: browser.url) { address = browser.url }
  }
}

private struct ServerTabView: View {
  let model: PreviewModel
  let tab: JSON
  @State private var stream = ServerTabStream()

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "server.rack").foregroundStyle(.secondary)
        Text(tab["navStatus"]?["url"]?.string ?? "").lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        Spacer()
        Text(stream.controller == "agent" ? "Agent has control · view only" : "Server browser · view only")
          .foregroundStyle(.secondary)
      }
      .font(.caption)
      .padding(6)
      ZStack {
        Color(nsColor: .windowBackgroundColor)
        if let frame = stream.frame {
          Image(nsImage: frame).resizable().interpolation(.high).scaledToFit().frame(minWidth: 0, maxWidth: .infinity)
        }
        if let status = stream.status {
          Text(status).font(.caption).foregroundStyle(.secondary).padding(6).background(.bar, in: .rect(cornerRadius: 6))
        }
      }
    }
    .task { await stream.run(connection: model.connection, threadId: model.threadId, tabId: tab["tabId"]?.string ?? "") }
  }
}

/// Hosts a thread's browser panel beside the chat and keeps its tab
/// subscription alive while the thread is open, so agent-opened tabs show it.
struct PreviewHost: ViewModifier {
  let threadId: String
  @Binding var shown: Bool
  @Environment(\.rpcConnection) private var connection
  @State private var model: PreviewModel?
  @State private var anchor = WindowAnchor()

  func body(content: Content) -> some View {
    // Not `.inspector`: even hidden, it widens the window's minimum and clips the sidebar.
    // A fixed width: the page frames' and tab strip's ideal widths would otherwise push the chat and sidebar out of the window.
    HStack(spacing: 0) {
      content.background(anchor)
      if shown {
        Divider()
        Group {
          if let model { PreviewPanel(model: model) } else { Text("Not connected").foregroundStyle(.secondary) }
        }
        .frame(width: 360)
        .clipped()
      }
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      guard let connection else { return }
      let model = PreviewModel(connection: connection, threadId: threadId)
      self.model = model
      await model.run()
    }
    .onChange(of: model?.revealCount) { _, count in
      if (count ?? 0) > 0 { shown = true }
    }
    // The chat keeps its minimum width, so a narrow window grows to fit the panel instead of clipping the sidebar.
    .onChange(of: shown) { _, shown in
      guard shown, let window = anchor.window, let screen = window.screen?.visibleFrame, window.frame.width < 1260
      else { return }
      var frame = window.frame
      frame.size.width = min(1260, screen.width)
      frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
      window.setFrame(frame, display: true)
    }
  }
}

/// Finds the hosting window; the panel can open while the app is in the background, with no key window.
struct WindowAnchor: NSViewRepresentable {
  final class Box { weak var view: NSView? }
  let box = Box()
  var window: NSWindow? { box.view?.window }
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    box.view = view
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {}
}
