import Foundation

/// packages/client-runtime/src/work-log/presentation.ts and entryIcon.ts: how an agent's steps read,
/// alone and folded together.
public struct WorkEntry: Equatable, Sendable {
  public enum Action: Sendable {
    case read, edit, command, threadCreate, browser, device, webSearch, fileSearch, codeSearch, other, update, reasoning
  }
  public enum Status: Sendable { case running, completed, failed, stopped, declined }

  public let action: Action
  public let status: Status
  /// The Lucide name of its icon.
  public let icon: String
  public let label: String
  /// Paths as the provider gave them.
  public let files: [String]
  let type: String
  let nonExecuted: Bool

  /// `cwd` shortens paths to the folder's name.
  public init(_ item: JSON, cwd: String?) {
    type = item["type"]?.string ?? ""
    nonExecuted = !(item["toolNonExecutionKind"] ?? .null).isNull
    let status = Self.status(item)
    self.status = status
    let input = item["input"] ?? .null
    let tool = (item["toolName"]?.string ?? "").lowercased().replacing(/[^a-z0-9]/, with: "")
    let title = item["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let short = { (path: String) in Self.relative(path, cwd: cwd) }
    switch type {
    case "command_execution":
      (action, icon, files) = (.command, "terminal", [])
      let command = Self.unwrapped(item["input"]?.string ?? "")
      let description = item["description"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !description.isEmpty {
        label = (Self.prefix(status) ?? (status == .failed ? "Failed" : nil)).map { "\($0) · \(description)" } ?? description
      } else if !command.isEmpty {
        label = command
      } else if title.isEmpty || ["Ran command", "Run command", "Command"].contains(title) {
        label = Self.genericCommand(status)
      } else {
        label = title
      }
    case "file_change":
      (action, icon) = (.edit, "square-pen")
      let changes = item["changes"]?.array ?? []
      files = changes.isEmpty ? [item["fileName"]?.string].compactMap { $0 } : changes.compactMap { $0["path"]?.string }
      guard let first = files.first else {
        label = "Changed files"
        return
      }
      let path = short(first)
      let operation = Self.operation(item)
      if files.count > 1 {
        label = "\(path) +\(files.count - 1) more"
      } else if operation == "create" || operation == "edit" {
        let create = operation == "create"
        label =
          switch status {
          case .declined, .stopped: "\(Self.prefix(status)!) · \(path)"
          case .failed: "Failed to \(create ? "create" : "edit") \(path)"
          case .running: "\(create ? "Creating" : "Editing") \(path)"
          case .completed: "\(create ? "Created" : "Edited") \(path)"
          }
      } else {
        label = path
      }
    case "file_search":
      let pattern = item["pattern"]?.string ?? ""
      (action, icon, files) = (title.hasPrefix("Searched files") ? .fileSearch : .codeSearch, "search", [])
      label = !title.isEmpty ? title : pattern.isEmpty ? "Searched files" : "Searched \(pattern)"
    case "web_search":
      let local = title.firstMatch(of: /\bgrep\b/.ignoresCase()) != nil
      (action, icon, files) = (local ? .codeSearch : .webSearch, local ? "search" : "globe", [])
      let patterns = (item["patterns"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty }
      label = patterns.first.map { "Searched \($0)" } ?? (title.isEmpty ? "Web search" : title)
    case "dynamic_tool":
      let known = Self.dynamicTitle(item, tool: tool, title: title)
      switch tool {
      case "find", "grep", "glob", "rg", "ls":
        (action, icon, files) = (.codeSearch, "search", [])
        label = Self.searchLabel(input) ?? (title.isEmpty ? "Searched files" : title)
      case "terminal", "bash", "shell":
        (action, icon, files) = (.command, "terminal", [])
        label = input["command"]?.string.map(Self.unwrapped) ?? (title.isEmpty ? Self.genericCommand(status) : title)
      case "read", "readfile":
        (action, icon) = (.read, "eye")
        files = Self.paths(input)
        let more = files.count > 1 ? " +\(files.count - 1) more" : ""
        label = files.first.map { "Read \(short($0))\(more)" } ?? "Read file"
      default:
        files = []
        let name = item["toolName"]?.string ?? ""
        action = name.contains("preview_") ? .browser : name.contains("device_") ? .device : .other
        icon = action == .browser ? "app-window" : action == .device ? "smartphone" : ["js", "cuarepljs", "noderepljs"].contains(tool) ? "code-xml" : "wrench"
        let words = title.isEmpty ? Self.words(name) : title
        label = known ?? (words.isEmpty ? "Tool" : words.prefix(1).uppercased() + words.dropFirst())
      }
    case "reasoning":
      (action, icon, files) = (.reasoning, "brain", [])
      let text = (item["text"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      label = text.isEmpty ? "Thought" : text.replacing(/\s+/, with: " ")
    case "todo_list":
      (action, icon, files) = (.update, "list-todo", [])
      let steps = item["steps"]?.array ?? []
      label = "Tasks \(steps.count { $0["status"]?.string == "completed" })/\(steps.count)"
    case "thread_created":
      (action, icon, files) = (.threadCreate, "message-circle", [])
      label = item["title"]?.string ?? "Created thread"
    case "approval_request":
      (action, icon, files) = (.update, "message-circle", [])
      label = status == .completed ? "Approved" : status == .running ? "Approval requested" : "Declined"
    case "user_input_request":
      (action, icon, files) = (.update, "message-circle", [])
      label = (item["questionAnswer"] ?? .null).isNull ? (title.isEmpty ? "Input requested" : title) : "Answered questions"
    case "subagent":
      (action, icon, files) = (.other, "bot", [])
      label = title.isEmpty ? item["prompt"]?.string ?? "Subagent" : title
    default:
      (action, icon, files) = (.update, "zap", [])
      label = title.isEmpty ? Self.words(type) : title
    }
  }

  public var failed: Bool { status == .failed }

  /// What may share a row with its neighbors. The rest stands alone: requests, errors, notices, tasks.
  public static func groups(_ item: JSON) -> Bool {
    switch item["type"]?.string {
    case "command_execution", "file_change", "file_search", "web_search", "reasoning": true
    // An agent's published page is a card of its own.
    case "dynamic_tool": true
    case "approval_request": item["status"]?.string != "pending" && item["status"]?.string != "waiting"
    default: false
    }
  }

  static func status(_ item: JSON) -> Status {
    switch item["status"]?.string {
    case "pending", "running", "waiting", "preparing", "starting": .running
    case "failed": .failed
    case "cancelled", "interrupted":
      item["type"]?.string == "approval_request" || item["toolNonExecutionKind"]?.string == "declined" ? .declined : .stopped
    default: (item["exitCode"]?.number ?? 0) != 0 ? .failed : .completed
    }
  }

  private static func prefix(_ status: Status) -> String? {
    switch status {
    case .declined: "Declined"
    case .stopped: "Stopped"
    case .running: "Running"
    case .completed, .failed: nil
    }
  }

  private static func genericCommand(_ status: Status) -> String {
    switch status {
    case .running: "Running command"
    case .failed: "Failed command"
    case .declined: "Declined command"
    case .stopped: "Stopped command"
    case .completed: "Ran command"
    }
  }

  /// `fileChangeOperation`.
  static func operation(_ item: JSON) -> String? {
    guard let changes = item["changes"]?.array, !changes.isEmpty else { return item["operation"]?.string }
    guard changes.count == 1 else { return nil }
    switch changes[0]["operation"]?.string {
    case "add", "added", "create": return "create"
    case "modify", "modified", "update", "edit":
      let old = changes[0]["oldPath"]?.string
      return old != nil && old != changes[0]["path"]?.string ? "move" : "edit"
    case "delete", "deleted": return "delete"
    case "move": return "move"
    default: return nil
    }
  }

  private static func dynamicTitle(_ item: JSON, tool: String, title: String) -> String? {
    if item["toolName"]?.string == "Skill", let skill = item["input"]?["skill"]?.string { return "Skill: \(skill)" }
    guard ["js", "cua_repl.js", "node_repl.js"].contains(item["toolName"]?.string ?? "") else { return nil }
    if let given = item["input"]?["title"]?.string, !given.isEmpty { return given }
    return title.isEmpty || title.lowercased() == "js" ? "Run JavaScript" : title
  }

  /// `formatSearchToolLabel`.
  static func searchLabel(_ input: JSON) -> String? {
    let first = { (keys: [String]) in
      keys.lazy.compactMap { input[$0]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
    let query = first(["pattern", "query", "searchTerm", "regex", "grep", "needle"])
    let glob = first(["glob", "globPattern", "glob_pattern", "include", "filePattern", "file_pattern"])
    let target = first(["path", "target_directory", "targetDirectory", "directory", "cwd", "root"])
    if let query { return (target ?? glob).map { "Searched \(query) in \($0)" } ?? "Searched \(query)" }
    if let glob { return target.map { "Searched files \(glob) in \($0)" } ?? "Searched files \(glob)" }
    return target.map { "Searched in \($0)" }
  }

  private static func paths(_ input: JSON) -> [String] {
    var seen: [String] = []
    for key in ["path", "file_path", "filePath", "relativePath", "filename", "fileName", "newPath", "oldPath"] {
      if let path = input[key]?.string, !path.isEmpty, !seen.contains(path) { seen.append(path) }
    }
    for path in (input["paths"]?.array ?? input["files"]?.array ?? []).compactMap({ $0.string ?? $0["path"]?.string }) where !seen.contains(path) {
      seen.append(path)
    }
    return seen
  }

  /// `mcp__github__create_issue` as "Create issue".
  private static func words(_ name: String) -> String {
    let last = name.components(separatedBy: "__").last ?? name
    let words = last.replacing(/[_-]+/, with: " ").trimmingCharacters(in: .whitespaces)
    return words.prefix(1).uppercased() + words.dropFirst()
  }

  /// `formatWorkspaceRelativePath`: the workspace's own name, then the path in it.
  public static func relative(_ path: String, cwd: String?) -> String {
    guard var root = cwd, !root.isEmpty else { return path }
    while root.hasSuffix("/") { root.removeLast() }
    let name = root.split(separator: "/").last.map(String.init) ?? ""
    if path == root { return name }
    if path.hasPrefix(root + "/") { return name + path.dropFirst(root.count) }
    if path.hasPrefix("/") || path.hasPrefix("~") { return path }
    let relative = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
    return relative.hasPrefix(name + "/") ? relative : "\(name)/\(relative)"
  }

  /// `commandDisplayText`: the script inside `bash -lc '…'`, when that is the whole command.
  public static func unwrapped(_ command: String) -> String {
    let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let match = command.wholeMatch(of: /(?:\S*\/)?(?:ba|z|da|fi|k)?sh\s+-(?:[a-z]*c)\s+(?:'((?:[^']|'\\'')*)'|"((?:[^"\\]|\\.)*)")/.dotMatchesNewlines())
    else { return visible(command) }
    if let single = match.output.1 { return visible(String(single).replacing("'\\''", with: "'")) }
    return visible(String(match.output.2 ?? "").replacing(/\\(["\\$`])/) { String($0.output.1) })
  }

  private static func visible(_ text: String) -> String {
    guard text.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" && $0 != "\t" && $0 != "\r" || $0.value == 127 }) else { return text }
    var result = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      let hidden = scalar.value < 32 && scalar != "\n" && scalar != "\t" && scalar != "\r"
      result.append(scalar.value == 127 ? "␡" : hidden ? UnicodeScalar(0x2400 + scalar.value)! : scalar)
    }
    return String(result)
  }

  // MARK: Groups

  /// `summarizeToolGroup`: the two clauses that say most, in the order they happened.
  public static func summary(_ entries: [WorkEntry]) -> String {
    let tools = entries.filter { $0.action != .reasoning }
    if tools.isEmpty { return entries.count == 1 ? "Thought" : "Thought (×\(entries.count))" }
    let steps = steps(tools)
    var order: [Action] = []
    var groups: [Action: [WorkEntry]] = [:]
    for entry in steps {
      if groups[entry.action] == nil { order.append(entry.action) }
      groups[entry.action, default: []].append(entry)
    }
    let priority = { (action: Action) in
      switch action {
      case .command, .edit, .threadCreate: 0
      case .other, .update: 2
      default: 1
      }
    }
    let chosen = order.enumerated().sorted { (priority($0.element), $0.offset) < (priority($1.element), $1.offset) }
      .prefix(2).sorted { $0.offset < $1.offset }.map(\.element)
    var clauses = chosen.map { clause($0, groups[$0]!) }
    let rest = steps.count - chosen.reduce(0) { $0 + groups[$1]!.count }
    if rest > 0 { clauses.append("Performed \(rest) other action\(rest == 1 ? "" : "s")") }
    let sentence = clauses.enumerated().map { $0 == 0 ? $1 : $1.prefix(1).lowercased() + $1.dropFirst() }
    guard sentence.count > 2 else { return sentence.joined(separator: " and ") }
    return sentence.dropLast().joined(separator: ", ") + ", and " + sentence.last!
  }

  /// Approvals and notices report on other steps.
  private static func steps(_ entries: [WorkEntry]) -> [WorkEntry] {
    let steps = entries.filter { $0.type != "approval_request" && $0.type != "notification" }
    return steps.isEmpty ? entries : steps
  }

  private static func clause(_ action: Action, _ entries: [WorkEntry]) -> String {
    let count = { (entries: [WorkEntry]) in
      action == .edit || action == .read
        ? Set(entries.flatMap(\.files)).count + entries.count { $0.files.isEmpty } : entries.count
    }
    var counted = entries
    if action == .edit || action == .command {
      // A command that exits with an error still ran.
      counted = entries.filter { !($0.status == .declined || $0.status == .failed && (action == .edit || $0.nonExecuted)) }
      if counted.isEmpty {
        let tried = count(entries)
        return action == .edit
          ? "Tried to change \(tried) file\(tried == 1 ? "" : "s")" : "Tried to run \(tried) command\(tried == 1 ? "" : "s")"
      }
    }
    if action == .browser || action == .device, !entries.contains(where: { $0.status == .completed }) {
      return "Tried to use \(action == .browser ? "browser" : "device controls") \(entries.count) time\(entries.count == 1 ? "" : "s")"
    }
    let number = count(counted)
    let s = number == 1 ? "" : "s"
    return switch action {
    case .read: "Read \(number) file\(s)"
    case .edit: "Changed \(number) file\(s)"
    case .command: "Ran \(number) command\(s)"
    case .threadCreate: "Created \(number) thread\(s)"
    case .browser: "Used browser \(number) time\(s)"
    case .device: "Used device controls \(number) time\(s)"
    case .webSearch: "Searched the web \(number) time\(s)"
    case .fileSearch: "Searched files"
    case .codeSearch: "Searched code \(number) time\(s)"
    case .other: "Used \(number) tool\(s)"
    case .update, .reasoning: "Received \(number) update\(s)"
    }
  }

  /// `toolGroupSummaryIconName`.
  public static func summaryIcon(_ entries: [WorkEntry]) -> String {
    let tools = entries.filter { $0.action != .reasoning }
    if tools.isEmpty { return "brain" }
    let steps = steps(tools)
    let actions = Set(steps.map(\.action))
    guard actions.count == 1, let action = actions.first, let first = steps.first else { return "hammer" }
    if action == .update { return "hammer" }
    if action == .other { return steps.allSatisfy { $0.type == "dynamic_tool" } ? "hammer" : "wrench" }
    return first.icon
  }

  /// `latestRunningWork`: a read or search beside another running tool only waits for it.
  public static func latestRunning(_ entries: [WorkEntry]) -> Int? {
    var latest: Int?
    for (index, entry) in entries.enumerated().reversed() where entry.status == .running && entry.action != .reasoning {
      let lookup = [.read, .fileSearch, .codeSearch].contains(entry.action)
      if latest == nil {
        if !lookup { return index }
        latest = index
      } else if !lookup, entry.action != .update {
        return index
      }
    }
    return latest
  }

  /// A live row: what the running step is doing.
  public var liveLabel: String {
    guard action == .command, type == "command_execution", !label.hasPrefix("Running") else { return label }
    let words = label.split(whereSeparator: \.isWhitespace).drop { $0.contains("=") }
    guard let program = words.first?.split(separator: "/").last, program.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else {
      return "Running command"
    }
    return "Running \(program)"
  }
}
