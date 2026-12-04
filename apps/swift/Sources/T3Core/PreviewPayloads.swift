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

  /// `preview.open`. No `runtime`: this client hosts the tab (the desktop runtime).
  public static func open(threadId: String, url: String?) -> JSON {
    var input: [String: JSON] = ["threadId": .string(threadId)]
    if let url, !url.isEmpty { input["url"] = .string(clip(url, 2048)) }
    return .object(input)
  }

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
