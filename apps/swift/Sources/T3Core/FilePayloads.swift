import CryptoKit
import Foundation

/// Files panel, viewer and terminal RPC inputs (packages/contracts/src/project.ts,
/// assets.ts, terminal.ts). `t3-parity provider-payloads` prints one of each, so
/// `harness/check-commands.ts` decodes them with each RPC's schema.
public enum FilePayloads {
  /// `projects.listEntries`: one folder's children; `""` is the root.
  public static func list(cwd: String, directory: String) -> JSON {
    ["cwd": .string(cwd), "directoryPath": .string(directory)]
  }

  public static func search(cwd: String, query: String, limit: Int = 200) -> JSON {
    [
      "cwd": .string(cwd), "query": .string(clip(query.trimmingCharacters(in: .whitespacesAndNewlines), 256)),
      "limit": .number(Double(limit)),
      "kind": "file",
    ]
  }

  /// `projects.searchEntries` for files a project icon can be made of.
  public static func searchImages(cwd: String, query: String) -> JSON {
    var fields = search(cwd: cwd, query: query).object ?? [:]
    fields["imageOnly"] = true
    return .object(fields)
  }

  /// The query keeps its whitespace, which is significant in contents.
  public static func searchContents(
    cwd: String, query: String, caseSensitive: Bool, wholeWord: Bool, regex: Bool, limit: Int = 500
  ) -> JSON {
    [
      "cwd": .string(cwd), "query": .string(clip(query, 256)), "limit": .number(Double(limit)),
      "caseSensitive": .bool(caseSensitive), "wholeWord": .bool(wholeWord), "useRegex": .bool(regex),
    ]
  }

  /// At most 1 MB of text comes back, with `truncated` set for a longer file.
  public static func read(cwd: String, path: String) -> JSON { ["cwd": .string(cwd), "relativePath": .string(path)] }

  /// `replacing` names the text this write may replace (`fileContentRevision`); without it any text goes.
  public static func write(cwd: String, path: String, contents: String, replacing: String? = nil) -> JSON {
    var input: [String: JSON] = ["cwd": .string(cwd), "relativePath": .string(path), "contents": .string(contents)]
    if let replacing { input["ifRevisions"] = [.string(revision(replacing))] }
    return .object(input)
  }

  static func revision(_ contents: String) -> String {
    let hash = SHA256.hash(data: Data(contents.utf8)).map { String(format: "%02x", $0) }.joined()
    return "\(contents.utf16.count):\(hash)"
  }

  /// A URL for any host file's bytes (useFileUrl.ts).
  public static func bytesURL(cwd: String, path: String) -> JSON {
    ["resource": ["_tag": "draft-workspace-file", "cwd": .string(cwd), "path": .string(path), "disposition": "attachment"]]
  }

  /// A URL that serves the file with its own media type, for the browser panel.
  public static func inlineURL(cwd: String, path: String) -> JSON {
    ["resource": ["_tag": "draft-workspace-file", "cwd": .string(cwd), "path": .string(path)]]
  }

  public static func attachmentURL(id: String, name: String, mimeType: String) -> JSON {
    ["resource": ["_tag": "attachment", "attachmentId": .string(id), "fileName": .string(name), "mimeType": .string(mimeType)]]
  }

  public static func openInEditor(path: String, editor: String, reveal: Bool = false) -> JSON {
    var input: [String: JSON] = ["cwd": .string(path), "editor": .string(editor)]
    if reveal { input["reveal"] = true }
    return .object(input)
  }

  static func clip(_ text: String, _ limit: Int) -> String {
    guard text.utf16.count > limit else { return text }
    var kept = ""
    var length = 0
    for character in text {
      length += character.utf16.count
      if length > limit { break }
      kept.append(character)
    }
    return kept
  }

  public static let catalog: [(method: String, payload: JSON)] = [
    ("projects.listEntries", list(cwd: "/repo", directory: "")),
    ("projects.listEntries", list(cwd: "/repo", directory: "src/a b")),
    ("projects.searchEntries", searchImages(cwd: "/repo", query: "icon")),
    ("projects.searchEntries", search(cwd: "/repo", query: " app.ts ")),
    ("projects.searchContents", searchContents(cwd: "/repo", query: " x", caseSensitive: true, wholeWord: false, regex: true)),
    ("projects.searchContents", searchContents(cwd: "/repo", query: String(repeating: "é👍", count: 300), caseSensitive: false, wholeWord: true, regex: false)),
    ("projects.readFile", read(cwd: "/repo", path: "src/a.ts")),
    ("projects.writeFile", write(cwd: "/repo", path: "src/a.ts", contents: "")),
    ("projects.writeFile", write(cwd: "/repo", path: "src/a.ts", contents: "b\n", replacing: "a\n")),
    ("assets.createUrl", bytesURL(cwd: "/repo", path: "/repo/src/a.ts")),
    ("assets.createUrl", inlineURL(cwd: "/repo", path: "/repo/index.html")),
    ("assets.createUrl", attachmentURL(id: "attachment-1", name: "report.pdf", mimeType: "application/pdf")),
    ("shell.openInEditor", openInEditor(path: "/repo/src/a.ts:12", editor: "vscode")),
    ("shell.openInEditor", openInEditor(path: "/repo/src/a.ts", editor: "file-manager", reveal: true)),
  ] + TerminalPayloads.catalog
}

/// `terminal.*` inputs.
public enum TerminalPayloads {
  /// `TERMINAL_WRITE_MAX_LENGTH`, in UTF-16 code units.
  public static let writeLimit = 65_536

  public static func session(threadId: String, terminalId: String) -> [String: JSON] {
    ["threadId": .string(threadId), "terminalId": .string(terminalId)]
  }

  /// `resume` only reattaches: the server answers `closed` for a terminal closed
  /// earlier instead of launching it again, so a new pane must not set it.
  public static func attach(
    threadId: String, terminalId: String, cwd: String, worktreePath: String?, cols: Int, rows: Int, resume: Bool,
    shell: String = ""
  ) -> JSON {
    var input = resize(threadId: threadId, terminalId: terminalId, cols: cols, rows: rows).object ?? [:]
    input["cwd"] = .string(cwd)
    input["worktreePath"] = worktreePath.map(JSON.string) ?? .null
    input["restartIfNotRunning"] = true
    input["resume"] = .bool(resume)
    // Read only when a shell starts; the server falls back to its default for one it lacks.
    if !shell.isEmpty { input["env"] = ["T3CODE_TERMINAL_SHELL": .string(shell)] }
    return .object(input)
  }

  public static func resize(threadId: String, terminalId: String, cols: Int, rows: Int) -> JSON {
    var input = session(threadId: threadId, terminalId: terminalId)
    input["cols"] = .number(Double(min(max(cols, 1), 1000)))
    input["rows"] = .number(Double(min(max(rows, 1), 500)))
    return .object(input)
  }

  /// `terminal.write` calls for `data`: one for a keystroke, framed chunks for a
  /// paste past the write limit (terminalInputWriter.ts). `reply` marks the
  /// emulator's own answers to queries, of which the server keeps one viewer's.
  public static func writes(threadId: String, terminalId: String, data: String, reply: Bool = false) -> [JSON] {
    let chunks = chunk(data)
    let bracketed = data.hasPrefix("\u{1b}[200~") && data.hasSuffix("\u{1b}[201~")
    return chunks.enumerated().map { index, chunk in
      var input = session(threadId: threadId, terminalId: terminalId)
      input["data"] = .string(chunk)
      if reply { input["reply"] = true }
      if chunks.count > 1 {
        let phase = index == 0 ? "start" : index == chunks.count - 1 ? "end" : "continue"
        input[bracketed ? "bracketedPaste" : "plainWrite"] = .string(phase)
      }
      return .object(input)
    }
  }

  /// `chunkTerminalWrite`: never between a surrogate pair.
  public static func chunk(_ data: String) -> [String] {
    let units = Array(data.utf16)
    guard units.count > writeLimit else { return units.isEmpty ? [] : [data] }
    var chunks: [String] = []
    var start = 0
    while start < units.count {
      var end = min(start + writeLimit, units.count)
      if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
      chunks.append(String(decoding: units[start..<end], as: UTF16.self))
      start = end
    }
    return chunks
  }

  public static func close(threadId: String, terminalId: String) -> JSON {
    var input = session(threadId: threadId, terminalId: terminalId)
    input["deleteHistory"] = true
    return .object(input)
  }

  static let catalog: [(method: String, payload: JSON)] = [
    ("terminal.attach", attach(threadId: "thread-1", terminalId: "term-1", cwd: "/repo", worktreePath: nil, cols: 120, rows: 32, resume: false)),
    ("terminal.attach", attach(threadId: "thread-1", terminalId: "term-1", cwd: "/repo", worktreePath: "/wt", cols: 5000, rows: 0, resume: true, shell: "/bin/bash")),
    ("terminal.resize", resize(threadId: "thread-1", terminalId: "term-1", cols: 80, rows: 24)),
    ("terminal.clear", .object(session(threadId: "thread-1", terminalId: "term-1"))),
    ("terminal.close", close(threadId: "thread-1", terminalId: "term-1")),
  ]
    + (writes(threadId: "thread-1", terminalId: "term-1", data: "ls\r") + writes(threadId: "thread-1", terminalId: "term-1", data: "\u{1b}[0n", reply: true)
      + writes(threadId: "thread-1", terminalId: "term-1", data: String(repeating: "a👍", count: 50_000))
      + writes(threadId: "thread-1", terminalId: "term-1", data: "\u{1b}[200~" + String(repeating: "x", count: 70_000) + "\u{1b}[201~"))
      .map { ("terminal.write", $0) }
}
