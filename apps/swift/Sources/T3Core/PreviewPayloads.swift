import Foundation

/// Preview (browser panel) RPC inputs (packages/contracts/src/preview.ts).
/// `t3-parity preview-payloads` prints one of each so
/// `harness/check-commands.ts` can decode them.
public enum PreviewNavStatus: Equatable, Sendable {
  case loading(url: String, title: String)
  case success(url: String, title: String)
  case failed(url: String, title: String, code: Int, description: String)

  var json: JSON {
    switch self {
    case .loading(let url, let title): ["_tag": "Loading", "url": .string(Preview.clip(url, 2048)), "title": .string(Preview.clip(title, 512))]
    case .success(let url, let title): ["_tag": "Success", "url": .string(Preview.clip(url, 2048)), "title": .string(Preview.clip(title, 512))]
    case .failed(let url, let title, let code, let description):
      [
        "_tag": "LoadFailed", "url": .string(Preview.clip(url, 2048)), "title": .string(Preview.clip(title, 512)),
        "code": .number(Double(code)), "description": .string(description),
      ]
    }
  }

  public var url: String {
    switch self {
    case .loading(let url, _), .success(let url, _), .failed(let url, _, _, _): url
    }
  }
}

public enum Preview {
  static func clip(_ text: String, _ limit: Int) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.count <= limit ? trimmed : String(trimmed.prefix(limit))
  }

  /// Address bar input → URL, like the agent tools: loopback hosts use http,
  /// other schemeless hosts https.
  public static func normalize(_ input: String) -> String? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if text.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil { return text }
    let host = text.split(separator: "/").first.map(String.init)?.split(separator: ":").first.map(String.init) ?? ""
    let loopback = host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "0.0.0.0" || text.hasPrefix("[::1]")
    return (loopback ? "http://" : "https://") + text
  }

  private static let searchTemplates = [
    "duckduckgo": "https://duckduckgo.com/?q=%s", "google": "https://www.google.com/search?q=%s",
    "bing": "https://www.bing.com/search?q=%s", "brave": "https://search.brave.com/search?q=%s",
    "kagi": "https://kagi.com/search?q=%s", "ecosia": "https://www.ecosia.org/search?q=%s",
  ]

  /// `isValidSearchUrlTemplate`: an http(s) URL with `%s` after its host.
  public static func isSearchTemplate(_ template: String) -> Bool {
    guard template.contains("%s") else { return false }
    let parts = ["a", "b"].map { URLComponents(string: template.replacingOccurrences(of: "%s", with: $0)) }
    guard let first = parts[0], let second = parts[1], ["http", "https"].contains(first.scheme?.lowercased()), first.host?.isEmpty == false
    else { return false }
    return first.host == second.host && first.user == second.user && first.password == second.password && first.port == second.port
  }

  /// `resolveAddressBarInput`: an address, or a search for text that is none.
  public static func address(_ input: String, engine: String, custom: String) -> String? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let isMatch = { (text: String, pattern: String) in text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    if text.isEmpty || isMatch(text, #"^([a-z][a-z\d+.-]*://|https?:/)"#) { return normalize(text) }
    let localhost = #"([a-z\d]([a-z\d-]*[a-z\d])?\.)*localhost\.?"#
    let host = #"(\#(localhost)|\d{1,3}(\.\d{1,3}){3}|\[[\da-f:.]+\])"#
    let isAddress =
      if isMatch(text, #"\s"#) {
        isMatch(text, #"^(\#(localhost)|\#(host):\d+)[/?#]"#)
      } else if isMatch(text, #"^[a-z][a-z\d+.-]*:"#), !isMatch(text, #"^[^/?#:@]+:\d+([/?#]|$)"#) {
        false
      } else if isMatch(text, #"^[^\s@:/?#\\]+@([^\s@:/?#\\.]+\.)+\p{L}[^\s@:/?#\\.]*\.?$"#), !isMatch(text, "localhost\\.?$") {
        false
      } else {
        isMatch(text, #"^(//)?([^/?#@]*@)?([^/?#]*:\d+|\#(host)|[^./?#]+(\.[^./?#]+)+\.?)([/?#]|$)"#)
      }
    if isAddress { return normalize(text.hasPrefix("//") ? String(text.dropFirst(2)) : text) }
    let template = searchTemplates[engine] ?? (isSearchTemplate(custom) ? custom : searchTemplates["duckduckgo"]!)
    var allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..."\u{7F}"))
    allowed.insert(charactersIn: "-_.!~*'()")
    return template.replacingOccurrences(of: "%s", with: text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text)
  }

  /// `preview.open`. Without `runtime` this client hosts the tab (the desktop
  /// runtime); `"server"` runs it in the environment's browser.
  public static func open(
    threadId: String, url: String?, profileId: String? = nil, runtime: String? = nil, defaults: [String: JSON] = [:]
  ) -> JSON {
    var input = defaults
    input["threadId"] = .string(threadId)
    if let url, !url.isEmpty { input["url"] = .string(clip(url, 2048)) }
    if let profileId { input["profileId"] = .string(profileId) }
    if let runtime { input["runtime"] = .string(runtime) }
    return .object(input)
  }

  /// The preview stream's answer to a page dialog, naming the one the person saw.
  public static func dialogAnswer(_ dialog: JSON, accept: Bool, promptText: String, username: String, password: String) -> JSON {
    var answer: [String: JSON] = ["type": "dialog", "accept": .bool(accept)]
    if let id = dialog["dialogId"]?.string { answer["dialogId"] = .string(id) }
    if let id = dialog["authChallengeId"]?.string { answer["authChallengeId"] = .string(id) }
    guard accept else { return .object(answer) }
    if dialog["type"]?.string == "prompt" { answer["promptText"] = .string(promptText) }
    if dialog["authChallengeId"]?.string != nil {
      answer["username"] = .string(username)
      answer["password"] = .string(password)
    }
    return .object(answer)
  }

  /// `PREVIEW_ZOOM_LEVELS`.
  public static let zoomLevels: [Double] = [
    0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5,
  ]

  /// `PREVIEW_VIEWPORT_PRESETS` (packages/shared/src/previewViewport.ts), in Chrome DevTools order.
  public static let viewportPresets: [(id: String, label: String, width: Int, height: Int)] = [
    ("iphone-se", "iPhone SE", 375, 667), ("iphone-xr", "iPhone XR", 414, 896),
    ("iphone-12-pro", "iPhone 12 Pro", 390, 844), ("iphone-14-pro-max", "iPhone 14 Pro Max", 430, 932),
    ("pixel-7", "Pixel 7", 412, 915), ("samsung-galaxy-s8-plus", "Samsung Galaxy S8+", 360, 740),
    ("samsung-galaxy-s20-ultra", "Samsung Galaxy S20 Ultra", 412, 915), ("ipad-mini", "iPad Mini", 768, 1024),
    ("ipad-air", "iPad Air", 820, 1180), ("ipad-pro", "iPad Pro", 1024, 1366),
    ("surface-pro-7", "Surface Pro 7", 912, 1368), ("surface-duo", "Surface Duo", 540, 720),
    ("galaxy-z-fold-5", "Galaxy Z Fold 5", 344, 882), ("asus-zenbook-fold", "Asus Zenbook Fold", 853, 1280),
    ("samsung-galaxy-a51-71", "Samsung Galaxy A51/71", 412, 914), ("nest-hub", "Nest Hub", 1024, 600),
    ("nest-hub-max", "Nest Hub Max", 1280, 800),
  ]

  /// A `PreviewViewportSetting`: nil fills the panel.
  public static func viewport(presetId: String?, width: Int = 0, height: Int = 0) -> JSON {
    guard let presetId else { return ["_tag": "fill"] }
    return ["_tag": "preset", "presetId": .string(presetId), "width": .number(Double(width)), "height": .number(Double(height))]
  }

  public static func resize(threadId: String, tabId: String, viewport: JSON) -> JSON {
    ["threadId": .string(threadId), "tabId": .string(tabId), "viewport": viewport]
  }

  /// `preview.adjust`: `colorScheme` system / light / dark, a zoom ladder step,
  /// a hard reload, or clearing `cookies` / `cache`.
  public static func adjust(
    threadId: String, tabId: String, colorScheme: String? = nil, zoomFactor: Double? = nil,
    hardReload: Bool = false, clear: String? = nil
  ) -> JSON {
    var input: [String: JSON] = ["threadId": .string(threadId), "tabId": .string(tabId)]
    if let colorScheme { input["colorScheme"] = .string(colorScheme) }
    if let zoomFactor { input["zoomFactor"] = .number(zoomFactor) }
    if hardReload { input["hardReload"] = true }
    if let clear { input["clear"] = .string(clear) }
    return .object(input)
  }

  /// `preview.reportProfiles`: the user's own profiles (built-ins are implied).
  public static func reportProfiles(_ profiles: [(id: String, name: String)], defaultProfileId: String) -> JSON {
    [
      "profiles": .array(profiles.prefix(24).map { ["id": .string($0.id), "name": .string(clip($0.name, 48)), "kind": "persistent"] }),
      "defaultProfileId": .string(defaultProfileId),
    ]
  }

  public static func clearProfile(_ profileId: String) -> JSON { ["profileId": .string(profileId)] }

  public static func close(threadId: String, tabId: String) -> JSON {
    ["threadId": .string(threadId), "tabId": .string(tabId)]
  }

  public static func list(threadId: String) -> JSON { ["threadId": .string(threadId)] }

  public static func reportStatus(
    threadId: String, tabId: String, status: PreviewNavStatus, canGoBack: Bool, canGoForward: Bool
  ) -> JSON {
    [
      "threadId": .string(threadId), "tabId": .string(tabId), "navStatus": status.json,
      "canGoBack": .bool(canGoBack), "canGoForward": .bool(canGoForward),
    ]
  }

  public static let catalog: [(method: String, payload: JSON)] = [
    ("preview.open", open(threadId: "thread-1", url: "http://localhost:5173")),
    ("preview.open", open(threadId: "thread-1", url: nil)),
    ("preview.open", open(threadId: "thread-1", url: nil, profileId: "incognito")),
    ("preview.resize", resize(threadId: "thread-1", tabId: "tab-1", viewport: viewport(presetId: nil))),
    ("preview.resize", resize(threadId: "thread-1", tabId: "tab-1", viewport: viewport(presetId: "iphone-se", width: 375, height: 667))),
    ("preview.adjust", adjust(threadId: "thread-1", tabId: "tab-1", colorScheme: "dark", zoomFactor: 1.25)),
    ("preview.adjust", adjust(threadId: "thread-1", tabId: "tab-1", hardReload: true, clear: "cookies")),
    ("preview.reportProfiles", reportProfiles([("work", "Work")], defaultProfileId: "default")),
    ("preview.clearProfile", clearProfile("work")),
    ("preview.close", close(threadId: "thread-1", tabId: "tab-1")),
    ("preview.list", list(threadId: "thread-1")),
    ("preview.reportStatus", reportStatus(
      threadId: "thread-1", tabId: "tab-1", status: .loading(url: "http://localhost:5173/", title: ""),
      canGoBack: false, canGoForward: false)),
    ("preview.reportStatus", reportStatus(
      threadId: "thread-1", tabId: "tab-1", status: .success(url: "http://localhost:5173/a", title: String(repeating: "t", count: 600)),
      canGoBack: true, canGoForward: false)),
    ("preview.reportStatus", reportStatus(
      threadId: "thread-1", tabId: "tab-1",
      status: .failed(url: "http://localhost:1/", title: "", code: -1004, description: "Could not connect to the server."),
      canGoBack: false, canGoForward: true)),
  ]
}
