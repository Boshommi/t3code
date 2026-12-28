import AppKit
import SwiftUI
import T3Core
import T3Net
import UniformTypeIdentifiers
import WebKit

extension ServerTabStream {
  /// A file the server's browser has downloaded.
  struct Download: Identifiable, Equatable {
    let id: String
    let name: String
    let bytes: Int?
  }
}

extension PreviewModel {
  /// A media route of the preview stream, with a ticket like the stream's own:
  /// a ticket works for bearer and DPoP sessions alike.
  private func streamURL(_ route: String, _ query: [String: String]) async throws -> URL {
    let ticket = try await connection.post("/api/auth/websocket-ticket", body: [:])["ticket"]?.string ?? ""
    var components = URLComponents(url: connection.server.httpBase, resolvingAgainstBaseURL: false)!
    components.path = "/api/preview-stream/\(route)"
    components.queryItems =
      [URLQueryItem(name: "threadId", value: threadId), URLQueryItem(name: "wsTicket", value: ticket)]
      + query.map { URLQueryItem(name: $0.key, value: $0.value) }
    return components.url!
  }

  func save(_ download: ServerTabStream.Download, tabId: String) async {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = download.name.replacingOccurrences(of: "/", with: "_")
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    do {
      let (file, response) = try await URLSession.shared.download(
        from: try await streamURL("download", ["tabId": tabId, "id": download.id]))
      defer { try? FileManager.default.removeItem(at: file) }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard status == 200 else {
        throw FileProblem(status == 404 ? "The server no longer has this download." : "The server answered \(status).")
      }
      if FileManager.default.fileExists(atPath: destination.path) {
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: file)
      } else {
        try FileManager.default.moveItem(at: file, to: destination)
      }
      artifact = destination
    } catch { self.error = FilesModel.describe(error) }
  }

  /// Answers the page's file picker; no files cancels it (`uploadPreviewStreamFiles`).
  func upload(_ files: [URL], chooser: String, tabId: String) async {
    do {
      let boundary = "t3-\(UUID().uuidString)"
      let body = try await Task.detached { try MultipartFiles.body(files, boundary: boundary) }.value
      var request = URLRequest(url: try await streamURL("upload", ["tabId": tabId, "chooser": chooser]))
      request.httpMethod = "POST"
      request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
      let (data, response) = try await URLSession.shared.upload(for: request, from: body)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200..<300).contains(status) else {
        // A cancelled picker the page already closed needs no message.
        if files.isEmpty { return }
        let text = String(decoding: data, as: UTF8.self)
        throw FileProblem(status == 409 && !text.isEmpty ? text : "The upload was refused (\(status)).")
      }
    } catch { self.error = FilesModel.describe(error) }
  }

  /// Another tab at the same page, in the same profile and browser.
  func duplicate(_ tab: JSON) async {
    let profile = tab["profileId"]?.string
    await open(
      tab["navStatus"]?["url"]?.string ?? "", profileId: profile == "default" ? nil : profile,
      runtime: tab["runtime"]?.string == "server" ? "server" : nil)
  }

  func reload(_ tab: JSON) async {
    guard let tabId = tab["tabId"]?.string else { return }
    if tab["runtime"]?.string == "server" {
      // The stream's `reload` needs control of the page; this does not.
      await call("preview.adjust", Preview.adjust(threadId: threadId, tabId: tabId, hardReload: true))
    } else {
      browser(for: tab).webView.reload()
    }
  }
}

enum MultipartFiles {
  /// The route's limits: 20 files, 100 MB in all.
  static let maxFiles = 20
  static let maxBytes = 100 * 1024 * 1024

  static func body(_ files: [URL], boundary: String) throws -> Data {
    guard files.count <= maxFiles else { throw FileProblem("Choose at most \(maxFiles) files.") }
    let size = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    guard size <= maxBytes else { throw FileProblem("The files are larger than 100 MB together.") }
    var body = Data()
    for file in files {
      // As browsers escape a name in a form header.
      let name = file.lastPathComponent.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "%0D")
        .replacingOccurrences(of: "\n", with: "%0A")
      let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
      body += Data(
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(type)\r\n\r\n".utf8)
      body += try Data(contentsOf: file)
      body += Data("\r\n".utf8)
    }
    return body + Data("--\(boundary)--\r\n".utf8)
  }
}

/// The open panel standing in for a server page's file picker.
@MainActor final class FilePicker {
  private var panel: NSOpenPanel?
  private var id: String?

  func show(_ chooser: JSON?, answer: @escaping ([URL], String) -> Void) {
    guard chooser?["id"]?.string != id else { return }
    close()
    guard let chooser, let id = chooser["id"]?.string else { return }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = chooser["multiple"]?.bool == true
    panel.message = "The page in the server’s browser asks for \(panel.allowsMultipleSelection ? "files" : "a file")."
    let types = Self.types(chooser["accept"]?.string ?? "")
    if !types.isEmpty { panel.allowedContentTypes = types }
    (self.panel, self.id) = (panel, id)
    panel.begin { [weak self] response in
      // `close` clears the id first: the page withdrew the picker, so there is nothing to answer.
      guard let self, self.id == id else { return }
      (self.panel, self.id) = (nil, nil)
      answer(response == .OK ? panel.urls : [], id)
    }
  }

  func close() {
    let open = panel
    (panel, id) = (nil, nil)
    open?.cancel(nil)
  }

  /// An `accept` attribute; one entry the system does not know allows every file.
  static func types(_ accept: String) -> [UTType] {
    let entries = accept.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let types = entries.map { entry -> UTType? in
      switch entry {
      case "image/*": .image
      case "video/*": .movie
      case "audio/*": .audio
      case "text/*": .text
      case _ where entry.hasPrefix("."): UTType(filenameExtension: String(entry.dropFirst()))
      default: UTType(mimeType: entry)
      }
    }
    return types.contains(nil) ? [] : types.compactMap { $0 }
  }
}

struct DownloadBar: View {
  let download: ServerTabStream.Download
  let save: () -> Void
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "arrow.down.circle").accessibilityHidden(true)
      Text(download.name).lineLimit(1).truncationMode(.middle)
      if let bytes = download.bytes { Text(Int64(bytes).formatted(.byteCount(style: .file))).foregroundStyle(.secondary) }
      Spacer()
      Button("Save…", action: save)
      if download.bytes != nil { Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly) }
    }
    .font(.caption).buttonStyle(.borderless).padding(8).background(.bar)
  }
}

struct PreviewTabMenu: View {
  let model: PreviewModel
  let tab: JSON

  var body: some View {
    let tabId = tab["tabId"]?.string ?? ""
    let url = tab["navStatus"]?["url"]?.string
    Button("Reload") { Task { await model.reload(tab) } }.disabled(url == nil)
    Button("Duplicate Tab") { Task { await model.duplicate(tab) } }
    if let url {
      Button("Copy Address") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
      }
    }
    Divider()
    Button("Close Tab") { Task { await model.close(tabId) } }
    Button("Close Other Tabs") {
      let others = model.tabs.compactMap { $0["tabId"]?.string }.filter { $0 != tabId }
      Task { for other in others { await model.close(other) } }
    }
    .disabled(model.tabs.count < 2)
  }
}

/// `preview.find` for a page this app hosts.
struct PageFindBar: View {
  let webView: WKWebView
  let close: () -> Void
  @State private var query = ""
  @State private var missing = false
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 6) {
      TextField("Find on page", text: $query).textFieldStyle(.roundedBorder).focused($focused).onSubmit { find() }
      if missing { Text("Not found").font(.caption).foregroundStyle(.secondary) }
      Button("Previous match", systemImage: "chevron.up") { find(backwards: true) }
      Button("Next match", systemImage: "chevron.down") { find() }
      Button("Done", action: close).keyboardShortcut(.cancelAction)
    }
    .labelStyle(.iconOnly).buttonStyle(.borderless).padding(6).background(.bar)
    .onAppear { focused = true }
    .onChange(of: query) { missing = false }
  }

  private func find(backwards: Bool = false) {
    guard !query.isEmpty else { return }
    let configuration = WKFindConfiguration()
    configuration.backwards = backwards
    configuration.wraps = true
    webView.find(query, configuration: configuration) { result in missing = !result.matchFound }
  }
}

/// Uploads and downloads of a page this app hosts.
extension LocalBrowser: WKDownloadDelegate {
  func webView(
    _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo
  ) async -> [URL]? {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    return await panel.begin() == .OK ? panel.urls : nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    action.shouldPerformDownload ? .download : .allow
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
    let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
    let attached = response.isForMainFrame && disposition.lowercased().hasPrefix("attachment")
    return attached || !response.canShowMIMEType ? .download : .allow
  }

  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    download.delegate = self
  }

  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
    download.delegate = self
  }

  /// The user picks the place, so a page cannot fill the Downloads folder by itself.
  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggestedFilename
    guard await panel.begin() == .OK, let url = panel.url else { return nil }
    // The panel already asked about replacing; WebKit refuses to write over a file.
    try? FileManager.default.removeItem(at: url)
    downloads[ObjectIdentifier(download)] = url
    return url
  }

  func downloadDidFinish(_ download: WKDownload) {
    if let url = downloads.removeValue(forKey: ObjectIdentifier(download)) { onDownload?(.success(url)) }
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    // Without a destination the user cancelled.
    if downloads.removeValue(forKey: ObjectIdentifier(download)) != nil { onDownload?(.failure(error)) }
  }
}
