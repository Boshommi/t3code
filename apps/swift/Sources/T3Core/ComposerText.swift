import Foundation

/// Drafts the composer runs itself (composerTrigger.ts `isClearComposerCommand`,
/// `isForkComposerCommand`, `parseSideChatCommand`, `parseShellCommand`).
public enum ComposerCommand: Equatable, Sendable {
  case clear
  case fork
  case side(prompt: String)
  case shell(String)

  /// contracts `THREAD_SHELL_COMMAND_MAX_CHARS`.
  public static let shellMaxLength = 8192

  public static func parse(_ text: String) -> ComposerCommand? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    switch trimmed.lowercased() {
    case "/clear": return .clear
    case "/fork": return .fork
    default: break
    }
    if let match = trimmed.wholeMatch(of: #/(?i)\/(?:side|btw(?:[^\S\n]+\/btw)*)(?=\s|\z)[^\S\n]*([\s\S]*)/#) {
      return .side(prompt: match.output.1.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    if let match = trimmed.wholeMatch(of: #/!(?!\d)([\s\S]*\S)/#) {
      let command = match.output.1.trimmingCharacters(in: .whitespacesAndNewlines)
      return command.isEmpty ? nil : .shell(command)
    }
    return nil
  }
}

/// The links a message carries for picked files, threads and models
/// (composerTrigger.ts, composerContextReferences.ts, composerModelMentions.ts).
public enum ComposerReferences {
  static let contextPrefix = "t3-context://v1/"
  static let labelLimit = 200

  // encodeURI's unreserved set, less the marks `encodeMarkdownLinkDestination` escapes too.
  private static let linkCharacters = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789;,/:@=+$-_.!~*'")

  /// `serializeComposerFileLink`: `[basename](encoded path)`.
  public static func fileLink(_ path: String) -> String {
    let separator = path.lastIndex { $0 == "/" || $0 == "\\" }
    var label = ""
    for character in separator.map({ path[path.index(after: $0)...] }) ?? path[...] {
      switch character {
      case "[": label += "&#91;"
      case "]": label += "&#93;"
      case "\\", "*", "_", "~", "&", "`", "<": label += "\\\(character)"
      default: label.append(character)
      }
    }
    let destination = path.addingPercentEncoding(withAllowedCharacters: linkCharacters) ?? path
    return "[\(label)](\(needsDotSlash(path) ? "./" : "")\(destination))"
  }

  private static let extensionless: Set<String> = [
    "Makefile", "makefile", "GNUmakefile", "Dockerfile", "Containerfile", "Justfile", "justfile", "Rakefile",
    "Gemfile", "Procfile", "Brewfile", "Caddyfile", "Vagrantfile", "Jenkinsfile", "Podfile", "Fastfile", "Appfile",
    "Pipfile", "Tiltfile", "Earthfile", "Snakefile", "Dangerfile", "Guardfile", "Capfile", "Cartfile", "Berksfile",
    "BUILD", "WORKSPACE", "LICENSE", "LICENCE", "COPYING", "NOTICE", "AUTHORS", "CONTRIBUTORS", "CHANGELOG",
    "README", "CODEOWNERS",
  ]

  /// `needsDotSlashPrefix`: a relative path the link parser would not read as a file.
  private static func needsDotSlash(_ path: String) -> Bool {
    if path.isEmpty || matches(path, #"^(?:[a-zA-Z]:[\\/]|[\\/])"#) { return false }
    if matches(path, #"^[a-zA-Z][a-zA-Z\d+.-]*:"#) { return true }
    // An elided segment, and a `:12` that would read as a line.
    if matches(path, #"(?:^|[\\/])(?:\.{3,}|…)(?:[\\/]|$)"#) { return true }
    if matches(path, #"^(~/|\.{1,2}/)"#) || extensionless.contains(path) { return false }
    if matches(path, #"^\.[\p{L}\p{N}][\p{L}\p{M}\p{N}_-]*$"#) { return false }
    let matcher = #"(?:\[[\p{L}\p{M}\p{N}._-]+=[\p{L}\p{N}_]+\]|(?<!\$)\{-?\$[\p{L}\p{M}\p{N}_]*\})"#
    let atom = #"(?:[\p{L}\p{M}\p{N}._$+@()\[\]&',!#%?-]|"# + matcher + ")+"
    let name = "\(atom)(?: +\(atom))*"
    let position = #"(?::\d+(?::\d+|-\d+)?)?"#
    if matches(path, "^(?:\(name)/)+(?:\(name)\(position))?$") { return false }
    let word = #"(?:[\p{L}\p{M}\p{N}._$+()\[\]&',!#%?-]|"# + matcher + ")+"
    return !matches(path, "^\(word)(?: +\(word))*" + #"\.[\p{L}\p{M}\p{N}_-]+"# + position + "$")
  }

  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
  }

  /// `formatComposerModelMention`.
  public static func model(instanceId: String, model: String) -> String { "model:\(instanceId)/\(model)" }

  /// `toKindScopedComposerContextId`.
  public static func contextId(kind: String, producerId: String) -> String {
    let id = "\(kind)_\(producerId)"
    if matches(id, "^[a-zA-Z0-9_-]{1,128}$") { return id }
    let slug = id.replacingOccurrences(of: "[^a-zA-Z0-9_-]+", with: "-", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(48)
    return "\(slug.isEmpty ? "ctx" : String(slug))-\(fnv1a64(id))"
  }

  private static func fnv1a64(_ value: String) -> String {
    var (forward, reverse): (UInt32, UInt32) = (0x811c_9dc5, 0x9dc5_811c)
    let units = Array(value.utf16)
    for index in units.indices {
      forward = (forward ^ UInt32(units[index])) &* 0x0100_0193
      reverse = (reverse ^ UInt32(units[units.count - 1 - index])) &* 0x0100_0193
    }
    let hex = { (value: UInt32) in String(repeating: "0", count: 8 - String(value, radix: 16).count) + String(value, radix: 16) }
    return hex(forward) + hex(reverse)
  }

  /// `sanitizeComposerContextLabel`.
  public static func label(_ text: String, kind: String) -> String {
    let normalized = text.replacingOccurrences(of: #"[\[\]\\\r\n]"#, with: " ", options: .regularExpression)
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    var label = normalized
    if normalized.utf16.count > labelLimit {
      label = ""
      var units = 0
      for character in normalized {
        units += character.utf16.count
        if units > labelLimit { break }
        label.append(character)
      }
      label = label.trimmingCharacters(in: .whitespaces)
    }
    return label.isEmpty ? kind : label
  }

  /// `threadContextRecord`, and the link that names it in the text.
  public static func thread(environmentId: String, threadId: String, title: String) -> (link: String, record: JSON) {
    let label = label(title, kind: "thread")
    let id = contextId(kind: "thread", producerId: threadId)
    return (
      "[\(label)](\(contextPrefix)thread/\(id))",
      [
        "version": 1, "kind": "thread", "contextId": .string(id), "label": .string(label),
        "environmentId": .string(environmentId), "threadId": .string(threadId), "title": .string(label),
      ]
    )
  }

  /// `reviewCommentContextRecord`, and the link that names it in the text.
  public static func reviewComment(
    id: String, label: String, sectionId: String, sectionTitle: String, path: String, line: Int, range: String, text: String
  ) -> (link: String, record: JSON) {
    let contextId = contextId(kind: "review-comment", producerId: id)
    return (
      "[\(label)](\(contextPrefix)review-comment/\(contextId))",
      [
        "version": 1, "kind": "review-comment", "contextId": .string(contextId), "label": .string(label),
        "sectionId": .string(sectionId), "sectionTitle": .string(sectionTitle), "filePath": .string(path),
        "startIndex": .number(Double(line)), "endIndex": .number(Double(line)), "rangeLabel": .string(range),
        "text": .string(text), "diff": "",
      ]
    )
  }

  /// Context ids `text` links to, once each in order.
  public static func contextIds(in text: String) -> [String] {
    guard text.contains(contextPrefix) else { return [] }
    var seen = Set<String>()
    return text.matches(of: #/\]\(t3-context:\/\/v1\/[a-z][a-z0-9-]*\/([A-Za-z0-9_-]{1,128})\)/#)
      .map { String($0.output.1) }.filter { seen.insert($0).inserted }
  }

  /// `text` as prose: context and file links read as their labels.
  public static func plain(_ text: String) -> String {
    guard text.contains("](") else { return text }
    return text.replacing(#/!?\[([^\[\]\n]{0,512})\]\([^()\s]{1,4096}\)/#) { match in
      String(match.output.1).replacingOccurrences(of: "&#91;", with: "[").replacingOccurrences(of: "&#93;", with: "]")
        .replacing(#/\\([\\*_~&`<])/#) { String($0.output.1) }
    }
  }

  /// Where each picked `token` stands on its own, longest first so "@Fix login" never eats "@Fix login page".
  public static func occurrences(of tokens: some Collection<String>, in text: String) -> [(range: Range<String.Index>, token: String)] {
    let present = tokens.filter { !$0.isEmpty && text.contains($0) }.sorted { ($0.count, $0) > ($1.count, $1) }
    guard !present.isEmpty else { return [] }
    var result: [(range: Range<String.Index>, token: String)] = []
    var index = text.startIndex
    var previous: Character?
    while index < text.endIndex {
      let rest = text[index...]
      if previous.map({ $0.isWhitespace || "([{\"'".contains($0) }) ?? true,
        let token = present.first(where: { token in
          guard rest.hasPrefix(token) else { return false }
          let after = rest.dropFirst(token.count)
          guard let next = after.first else { return true }
          // Punctuation ends a mention only when nothing follows it: "@a.ts" is not "@a" and ".ts".
          return next.isWhitespace || ")]}\"'".contains(next)
            || (",.;:!?".contains(next) && after.dropFirst().first.map(\.isWhitespace) ?? true)
        })
      {
        let end = text.index(index, offsetBy: token.count)
        result.append((index..<end, token))
        previous = token.last
        index = end
      } else {
        previous = text[index]
        index = text.index(after: index)
      }
    }
    return result
  }

  /// Replaces each picked token with what the message sends for it.
  public static func expand(_ text: String, tokens: [String: String]) -> String {
    var result = ""
    var index = text.startIndex
    for (range, token) in occurrences(of: tokens.keys, in: text) {
      result += text[index..<range.lowerBound] + tokens[token]!
      index = range.upperBound
    }
    return result + text[index...]
  }
}

/// `modelShortName`: the name without its vendor and, where something still
/// names the model, without its family.
public enum ModelNames {
  private static let families = ["Claude ", "GPT-", "GPT ", "Gemini ", "Muse ", "Grok "]
  private static let native: [String: [String]] = [
    "codex": ["GPT-", "GPT "], "claudeAgent": ["Claude "], "antigravity": ["Gemini "], "cursor": ["Grok "],
    "muse": ["Muse "],
  ]
  private static let variants: Set<String> = [
    "pro", "flash", "mini", "max", "lite", "nano", "ultra", "plus", "fast", "turbo", "preview", "latest", "thinking",
    "reasoning", "build", "code", "image", "vision", "audio", "live", "custom", "tools", "exp", "experimental", "chat",
    "tts", "stt", "non", "transcribe",
  ]

  public static func short(_ name: String, driver: String) -> String {
    let unprefixed = name.replacing(#/^[A-Z][A-Za-z0-9_.&\- ]{0,24}: (?=\S)/#, with: "")
    return withoutFamily(unprefixed, native[driver] ?? []) ?? (namesModel(unprefixed) ? unprefixed : name)
  }

  private static func withoutFamily(_ name: String, _ native: [String]) -> String? {
    guard let prefix = families.first(where: name.hasPrefix) else { return nil }
    let rest = name.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    guard native.contains(prefix) ? !nonVersionWords(rest).isEmpty : namesModel(rest) else { return nil }
    return rest.contains(where: \.isWhitespace) ? rest : rest.replacingOccurrences(of: "-", with: " ")
  }

  private static func nonVersionWords(_ text: String) -> [String] {
    text.replacing(#/\(.*?\)/#, with: " ").split { $0.isWhitespace || $0 == "-" }.map(String.init)
      .filter { $0.wholeMatch(of: #/(?i)v?\d+(?:\.\d+)*[a-z]?/#) == nil }
  }

  private static func namesModel(_ text: String) -> Bool {
    nonVersionWords(text).contains { !variants.contains($0.lowercased()) }
  }
}
