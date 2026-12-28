import SwiftUI
import T3Core
import T3Net

/// A server-hosted tab over `/api/preview-stream/ws`
/// (packages/client-runtime/src/preview/serverBrowserStream.ts): JPEG frames
/// with one `ack` each, control negotiated in-band, input in page CSS px.
/// Attaching with operate access takes control when nobody holds the tab.
@MainActor @Observable
final class ServerTabStream {
  var frame: CGImage?
  var status: String? = "Connecting…"
  /// `agent`, `you`, `another-viewer` or `unclaimed`.
  var controller: String?
  var canOperate = false
  /// The page's CSS viewport, the coordinate space for input.
  var page: CGSize?
  var dialog: JSON?
  var popup: String?
  /// The page's open file picker, a pressed `<select>`, and finished downloads.
  var chooser: JSON?
  var selectMenu: JSON?
  var downloads: [Download] = []

  /// Why the server has no browser to show, sent just before it closes the socket.
  @ObservationIgnored private var unavailable: String?
  @ObservationIgnored private var socket: URLSessionWebSocketTask?

  var controlling: Bool { controller == "you" }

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
          URLQueryItem(name: "wsTicket", value: ticket),
        ]
        let socket = URLSession.shared.webSocketTask(with: components.url!)
        socket.maximumMessageSize = 32 * 1024 * 1024
        socket.resume()
        self.socket = socket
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
              // An empty message times the link: it wants an ack and paints nothing.
              if !data.isEmpty {
                if let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                {
                  frame = image
                }
                status = nil
              }
              try await socket.send(.string(#"{"type":"ack"}"#))
            case .string(let text):
              if let value = try? JSON.parse(text) { handle(value) }
            @unknown default: break
            }
          }
        } onCancel: {
          socket.cancel(with: .goingAway, reason: nil)
        }
      } catch {
        socket = nil
        controller = nil
        // The server offers a picker still open again, under a new id.
        chooser = nil
        selectMenu = nil
        if Task.isCancelled { return }
        if closeCode == 4404 {
          status = "This tab closed."
          return
        }
        status = closeCode == 4500 ? unavailable ?? "The server's browser is not available." : closeCode == 4503 ? "The server's browser needs host setup (`npx t3 browser setup`)." : "Reconnecting…"
        try? await Task.sleep(for: .milliseconds(min(500 << min(failures, 5), 10_000)))
        failures += 1
      }
    }
  }

  private func handle(_ value: JSON) {
    switch value["type"]?.string {
    case "control":
      controller = value["controller"]?.string
      canOperate = value["canOperate"]?.bool == true
      dialog = value["dialog"].flatMap { $0.isNull ? nil : $0 }
    case "viewport":
      if let width = value["width"]?.number, let height = value["height"]?.number { page = CGSize(width: width, height: height) }
    case "clipboard":
      if let text = value["clipboard"]?.string ?? value["text"]?.string {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
      }
    case "unavailable": unavailable = value["message"]?.string
    case "fileChooser": chooser = value
    case "fileChooserClosed": if chooser?["id"] == value["id"] { chooser = nil }
    case "selectMenu": selectMenu = value
    case "selectMenuClosed": if selectMenu?["id"] == value["id"] { selectMenu = nil }
    case "download":
      if let id = value["id"]?.string, let name = value["fileName"]?.string {
        downloads.append(Download(id: id, name: name, bytes: value["sizeBytes"]?.int))
      }
    case "popup": popup = value["tabId"]?.string
    default: break
    }
  }

  /// Everything but taking control and answering dialogs needs control.
  func send(_ input: JSON) {
    let type = input["type"]?.string
    guard controlling || type == "takeControl" || type == "dialog", let socket else { return }
    socket.send(.string(input.serialized())) { _ in }
  }
}

struct ServerTabView: View {
  let model: PreviewModel
  let tab: JSON
  @State private var stream = ServerTabStream()
  @State private var promptText = ""
  @State private var username = ""
  @State private var password = ""
  @State private var picker = FilePicker()
  @State private var addressFocused = false

  private var tabId: String { tab["tabId"]?.string ?? "" }
  private var status: JSON? { tab["navStatus"] }
  private var url: String { status?["url"]?.string ?? "" }
  private var zoom: Double { tab["zoomFactor"]?.number ?? 1 }

  var body: some View {
    VStack(spacing: 0) {
      PreviewChromeRow(
        url: url, loading: status?["_tag"]?.string == "Loading", canGoBack: stream.controlling && tab["canGoBack"]?.bool == true,
        canGoForward: stream.controlling && tab["canGoForward"]?.bool == true, refreshDisabled: url.isEmpty || !stream.controlling,
        addressDisabled: !stream.controlling, addressFocused: $addressFocused, back: { stream.send(["type": "history", "delta": -1]) },
        forward: { stream.send(["type": "history", "delta": 1]) }, refresh: { stream.send(["type": "reload"]) }, stop: {},
        submit: navigate
      ) {
        PreviewMoreMenu(
          enabled: !url.isEmpty, zoom: zoom, appearance: tab["colorScheme"]?.string ?? "system", viewport: tab["viewport"],
          profile: PreviewPanel.profile(tab), setZoom: setZoom,
          setAppearance: { scheme in adjust(Preview.adjust(threadId: model.threadId, tabId: tabId, colorScheme: scheme)) },
          setViewport: resize, hardReload: { adjust(Preview.adjust(threadId: model.threadId, tabId: tabId, hardReload: true)) },
          clear: { kind in adjust(Preview.adjust(threadId: model.threadId, tabId: tabId, clear: kind)) },
          manageProfiles: { PreviewPanel.profileEntries(model) })
      }
      if PreviewDevices.isFixed(tab["viewport"]), let viewport = tab["viewport"] { PreviewDeviceToolbar(viewport: viewport, change: resize) }
      controlBar
      if let dialog = stream.dialog { dialogBar(dialog) }
      ForEach(stream.downloads) { download in
        DownloadBar(download: download) { save(download) } dismiss: { stream.downloads.removeAll { $0.id == download.id } }
      }
      ZStack {
        Theme.background
        StreamCanvas(stream: stream)
        if let status = stream.status { Text(status).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }
        overlay
      }
      .overlay(alignment: .topTrailing) { PreviewZoomIndicator(zoom: zoom) }
    }
    .onChange(of: stream.popup) { _, popup in if let popup { model.selected = popup } }
    .onChange(of: stream.chooser) { _, chooser in
      picker.show(chooser) { files, id in
        let tab = tabId
        Task { await model.upload(files, chooser: id, tabId: tab) }
      }
    }
    .onDisappear { picker.close() }
    .task { await stream.run(connection: model.connection, threadId: model.threadId, tabId: tabId) }
    .shortcutHandlers(
      PreviewMoreMenu.handlers(
        zoom: zoom, setZoom: setZoom, reload: { stream.send(["type": "reload"]) }, focusURL: { addressFocused = true }))
  }

  /// A page address that turned out to be a download has no page to show.
  @ViewBuilder private var overlay: some View {
    if url.isEmpty {
      PreviewStart(model: model) { navigate($0) }.background(Theme.background)
    } else if status?["_tag"]?.string == "LoadFailed" {
      let download = status?["download"]
      PreviewUnreachable(
        url: url, code: status?["code"]?.int ?? 0, reason: status?["description"]?.string ?? "",
        fileName: download?["id"]?.string == nil ? nil : download?["fileName"]?.string ?? "download",
        reload: { adjust(Preview.adjust(threadId: model.threadId, tabId: tabId, hardReload: true)) },
        save: { if let id = download?["id"]?.string { save(.init(id: id, name: download?["fileName"]?.string ?? "download", bytes: nil)) } })
    }
  }

  private var controlBar: some View {
    let label: String =
      switch stream.controller {
      case nil: "Connecting..."
      case _ where !stream.canOperate: "Read-only"
      case "you": "You have control"
      case "agent": "Agent has control"
      case "another-viewer": "Another viewer has control"
      default: "Watching"
      }
    return HStack(spacing: Zoom.px(8)) {
      Text(label).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      Spacer(minLength: 0)
      if stream.controller != nil, stream.canOperate {
        WebButton(stream.controlling ? "Release control" : "Take control", variant: .outline, size: .xs) {
          stream.send(["type": .string(stream.controlling ? "releaseControl" : "takeControl")])
        }
        .disabled(stream.controller == "another-viewer")
      }
    }
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4)).padding(.bottom, Theme.borderWidth).divider(.bottom)
  }

  private func dialogBar(_ dialog: JSON) -> some View {
    HStack(spacing: Zoom.px(8)) {
      Text(dialog["message"]?.string ?? "").textStyle(.xs).foregroundStyle(Theme.foreground).lineLimit(3)
      if dialog["type"]?.string == "prompt" { WebInput(dialog["defaultValue"]?.string ?? "", text: $promptText, size: .sm) }
      if dialog["authChallengeId"] != nil {
        WebInput("Username", text: $username, size: .sm)
        WebInput("Password", text: $password, size: .sm, secure: true)
      }
      Spacer(minLength: 0)
      if dialog["type"]?.string != "alert" {
        WebButton("Cancel", variant: .outline, size: .xs) { answer(dialog, accept: false) }
      }
      WebButton("OK", size: .xs) { answer(dialog, accept: true) }
    }
    .padding(Zoom.px(8)).divider(.bottom)
  }

  private func answer(_ dialog: JSON, accept: Bool) {
    stream.send(
      Preview.dialogAnswer(dialog, accept: accept, promptText: promptText, username: username, password: password))
    (promptText, username, password) = ("", "", "")
  }

  private func navigate(_ text: String) {
    if let url = BrowserPrefs.address(text) { stream.send(["type": "navigate", "url": .string(url)]) }
  }

  private func save(_ download: ServerTabStream.Download) {
    let id = tabId
    Task { await model.save(download, tabId: id) }
  }

  private func setZoom(_ zoom: Double) { adjust(Preview.adjust(threadId: model.threadId, tabId: tabId, zoomFactor: zoom)) }

  private func resize(_ viewport: JSON) {
    Task { await model.call("preview.resize", Preview.resize(threadId: model.threadId, tabId: tabId, viewport: viewport)) }
  }

  private func adjust(_ payload: JSON) {
    Task { await model.call("preview.adjust", payload) }
  }
}

/// Draws the frames and turns pointer, wheel and key events into stream input
/// while this client holds control (ServerBrowserSurface.tsx).
private struct StreamCanvas: NSViewRepresentable {
  let stream: ServerTabStream

  func makeNSView(context: Context) -> CanvasView {
    let view = CanvasView()
    view.stream = stream
    return view
  }

  func updateNSView(_ view: CanvasView, context: Context) {
    view.layer?.contents = stream.frame
    view.page = stream.page
    view.controlling = stream.controlling
    view.show(stream.selectMenu)
  }

  final class CanvasView: NSView {
    weak var stream: ServerTabStream?
    var page: CGSize?
    var controlling = false {
      didSet {
        guard controlling != oldValue else { return }
        if controlling { sendResize() }
        window?.invalidateCursorRects(for: self)
      }
    }
    private var clicks = (count: 0, at: Date.distantPast, button: "")
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.contentsGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError() }

    private var offered: (id: String, menu: NSMenu)?

    /// The page's `<select>`, which the server cannot draw, as a native menu over it.
    func show(_ offer: JSON?) {
      let id = offer?["id"]?.string
      guard id != offered?.id else { return }
      offered?.menu.cancelTracking()
      offered = nil
      guard let offer, let id, let page, page.width > 0, page.height > 0 else { return }
      let list = NSMenu()
      list.autoenablesItems = false
      for (index, option) in (offer["options"]?.array ?? []).enumerated() {
        let item = NSMenuItem(title: option["label"]?.string ?? "", action: #selector(choose), keyEquivalent: "")
        item.target = self
        item.tag = index
        item.isEnabled = option["disabled"]?.bool != true
        item.state = index == offer["selectedIndex"]?.int ? .on : .off
        list.addItem(item)
      }
      offered = (id, list)
      let scale = min(bounds.width / page.width, bounds.height / page.height)
      let point = NSPoint(
        x: (bounds.width - page.width * scale) / 2 + (offer["x"]?.number ?? 0) * scale,
        y: (bounds.height - page.height * scale) / 2 + ((offer["y"]?.number ?? 0) + (offer["height"]?.number ?? 0)) * scale)
      // Menu tracking runs its own event loop, so it starts after this view update.
      DispatchQueue.main.async { [weak self] in
        guard let self, offered?.id == id else { return }
        list.popUp(positioning: nil, at: point, in: self)
      }
    }

    @objc private func choose(_ item: NSMenuItem) {
      guard let offered else { return }
      send(["type": "selectMenu", "id": .string(offered.id), "index": .number(Double(item.tag))])
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { controlling }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func setFrameSize(_ size: NSSize) {
      super.setFrameSize(size)
      if controlling { sendResize() }
    }

    /// Fill mode follows the panel; fixed viewports ignore it on the server.
    private func sendResize() {
      guard bounds.width >= 100, bounds.height >= 100 else { return }
      send([
        "type": "resize", "width": .number(min(3840, bounds.width.rounded())), "height": .number(min(2160, bounds.height.rounded())),
      ])
    }

    private func send(_ input: JSON) {
      MainActor.assumeIsolated { stream?.send(input) }
    }

    /// View point → page CSS px through the aspect-fit frame.
    private func pagePoint(_ event: NSEvent) -> (Double, Double)? {
      guard let page, page.width > 0, page.height > 0 else { return nil }
      let point = convert(event.locationInWindow, from: nil)
      let scale = min(bounds.width / page.width, bounds.height / page.height)
      let origin = CGPoint(x: (bounds.width - page.width * scale) / 2, y: (bounds.height - page.height * scale) / 2)
      let x = (point.x - origin.x) / scale
      let y = (point.y - origin.y) / scale
      guard x >= 0, y >= 0, x <= page.width, y <= page.height else { return nil }
      return (Double(x), Double(y))
    }

    /// `previewStreamModifiers`: Alt 1, Ctrl 2, Meta 4, Shift 8.
    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> Double {
      var bits = 0
      if flags.contains(.option) { bits |= 1 }
      if flags.contains(.control) { bits |= 2 }
      if flags.contains(.command) { bits |= 4 }
      if flags.contains(.shift) { bits |= 8 }
      return Double(bits)
    }

    private func mouse(_ action: String, _ event: NSEvent, button: String, buttons: Int) {
      guard controlling, let (x, y) = pagePoint(event) else { return }
      var count = 1
      if action == "down" {
        let now = Date()
        count = clicks.button == button && now.timeIntervalSince(clicks.at) < 0.5 ? clicks.count + 1 : 1
        clicks = (count, now, button)
      } else if action == "up" {
        count = clicks.count
      }
      send([
        "type": "mouse", "action": .string(action), "x": .number(x), "y": .number(y), "button": .string(button),
        "buttons": .number(Double(buttons)), "clickCount": .number(Double(action == "move" ? 0 : count)),
        "modifiers": .number(Self.modifiers(event.modifierFlags)),
      ])
    }

    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      mouse("down", event, button: "left", buttons: 1)
    }
    override func mouseUp(with event: NSEvent) { mouse("up", event, button: "left", buttons: 0) }
    override func mouseDragged(with event: NSEvent) { mouse("move", event, button: "none", buttons: 1) }
    override func mouseMoved(with event: NSEvent) { mouse("move", event, button: "none", buttons: 0) }
    override func rightMouseDown(with event: NSEvent) { mouse("down", event, button: "right", buttons: 2) }
    override func rightMouseUp(with event: NSEvent) { mouse("up", event, button: "right", buttons: 0) }
    override func otherMouseDown(with event: NSEvent) { mouse("down", event, button: "middle", buttons: 4) }
    override func otherMouseUp(with event: NSEvent) { mouse("up", event, button: "middle", buttons: 0) }

    override func scrollWheel(with event: NSEvent) {
      guard controlling, let (x, y) = pagePoint(event) else { return }
      // Trackpads report points; wheels report lines of about 40 px.
      let unit = event.hasPreciseScrollingDeltas ? 1.0 : 40.0
      send([
        "type": "wheel", "x": .number(x), "y": .number(y), "deltaX": .number(-event.scrollingDeltaX * unit),
        "deltaY": .number(-event.scrollingDeltaY * unit), "modifiers": .number(Self.modifiers(event.modifierFlags)),
      ])
    }

    override func keyDown(with event: NSEvent) { key("down", event) }
    override func keyUp(with event: NSEvent) { key("up", event) }

    /// ⌘V pastes as text; other ⌘ shortcuts the page understands go to it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard controlling, window?.firstResponder === self, event.modifierFlags.contains(.command) else {
        return super.performKeyEquivalent(with: event)
      }
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "v":
        if let text = NSPasteboard.general.string(forType: .string) { send(["type": "text", "text": .string(String(text.prefix(10_000)))]) }
        return true
      case "c", "x", "a", "z":
        key("down", event)
        key("up", event)
        return true
      default:
        return super.performKeyEquivalent(with: event)
      }
    }

    private func key(_ action: String, _ event: NSEvent) {
      guard controlling else { return }
      let (key, code, keyCode) = Self.domKey(event)
      var input: [String: JSON] = [
        "type": "key", "action": .string(action), "key": .string(key), "code": .string(code),
        "modifiers": .number(Self.modifiers(event.modifierFlags)),
      ]
      if let keyCode { input["keyCode"] = .number(Double(keyCode)) }
      let printable = key.count == 1 && event.modifierFlags.intersection([.command, .control]).isEmpty
      if action == "down", printable { input["text"] = .string(key) }
      send(.object(input))
    }

    /// NSEvent → DOM `key`, `code` and Windows virtual key code.
    static func domKey(_ event: NSEvent) -> (String, String, Int?) {
      let special: [UInt16: (String, String, Int)] = [
        36: ("Enter", "Enter", 13), 76: ("Enter", "NumpadEnter", 13), 51: ("Backspace", "Backspace", 8),
        117: ("Delete", "Delete", 46), 48: ("Tab", "Tab", 9), 53: ("Escape", "Escape", 27), 49: (" ", "Space", 32),
        123: ("ArrowLeft", "ArrowLeft", 37), 124: ("ArrowRight", "ArrowRight", 39), 125: ("ArrowDown", "ArrowDown", 40),
        126: ("ArrowUp", "ArrowUp", 38), 115: ("Home", "Home", 36), 119: ("End", "End", 35), 116: ("PageUp", "PageUp", 33),
        121: ("PageDown", "PageDown", 34),
      ]
      if let known = special[event.keyCode] { return known }
      let key = event.characters ?? ""
      let base = (event.charactersIgnoringModifiers ?? "").uppercased()
      guard let scalar = base.unicodeScalars.first, base.count == 1 else { return (key, "", nil) }
      if CharacterSet.uppercaseLetters.contains(scalar) { return (key, "Key\(base)", Int(scalar.value)) }
      if CharacterSet.decimalDigits.contains(scalar) { return (key, "Digit\(base)", Int(scalar.value)) }
      return (key, "", nil)
    }
  }
}
