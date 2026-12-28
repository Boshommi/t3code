import Foundation

/// secretRequest.ts: API keys recognized in a paste, so they can be saved
/// outside the chat instead of landing in the draft.
public enum PastedSecret {
  public struct Found: Equatable, Sendable {
    /// The key alone, without a `NAME=` the paste carried.
    public let value: String
    /// The paste's own name, or one guessed from the key's shape.
    public let name: String
    /// The whole pasted line.
    public let text: String
  }

  private enum Body { case alnum, letters, unchecked }

  private struct Shape: @unchecked Sendable {
    let name: String
    let regex: NSRegularExpression
    let body: Body

    init(_ name: String, _ pattern: String, _ body: Body = .alnum) {
      self.name = name
      regex = try! NSRegularExpression(pattern: "\\A(?:\(pattern))\\z")
      self.body = body
    }
  }

  private static let openAI = "(?:[A-Za-z0-9_-]{74}|[A-Za-z0-9_-]{58})"
  private static let shapes = [
    Shape("OPENROUTER_API_KEY", "(sk-or-v1-)[0-9a-f]{64}", .unchecked),
    Shape("ANTHROPIC_API_KEY", "(sk-ant-(?:api03|admin01)-)([A-Za-z0-9_-]{93})AA"),
    Shape("CLAUDE_CODE_OAUTH_TOKEN", "(sk-ant-oat01-)[A-Za-z0-9_-]{80,120}"),
    Shape("OPENAI_API_KEY", "(sk-(?:proj|svcacct|admin)-)\(openAI)T3BlbkFJ\(openAI)"),
    Shape("OPENAI_API_KEY", "(sk-)[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}"),
    Shape("GITHUB_TOKEN", "(gh[pousr]_)[A-Za-z0-9]{36}"),
    Shape("GITHUB_TOKEN", "(github_pat_)[A-Za-z0-9]{22}_[A-Za-z0-9]{59}"),
    Shape("GOOGLE_API_KEY", "(AIza)[0-9A-Za-z_-]{35}"),
    Shape("GROQ_API_KEY", "(gsk_)[A-Za-z0-9]{52}"),
    Shape("XAI_API_KEY", "(xai-)[A-Za-z0-9]{80}"),
    Shape("HF_TOKEN", "(hf_)[A-Za-z]{34}", .letters),
    Shape("PERPLEXITY_API_KEY", "(pplx-)[A-Za-z0-9]{48}"),
    Shape("REPLICATE_API_TOKEN", "(r8_)[A-Za-z0-9]{37}"),
    Shape("STRIPE_SECRET_KEY", "((?:sk|rk)_(?:live|test)_)[A-Za-z0-9]{24,247}"),
    Shape("NPM_TOKEN", "(npm_)[A-Za-z0-9]{36}"),
    Shape("LINEAR_API_KEY", "(lin_api_)[A-Za-z0-9]{40}"),
    Shape("SENDGRID_API_KEY", "(SG\\.)[A-Za-z0-9_-]{22}\\.[A-Za-z0-9_-]{43}"),
    Shape("SLACK_TOKEN", "(xox[bp]-)[0-9]{6,}-[0-9]{6,}(?:-[0-9]{6,})?-[A-Za-z0-9]{24,64}", .unchecked),
  ]

  /// Variables with these prefixes ship to the browser, so they hold no secret.
  private static let publicPrefixes = [
    "NEXT_PUBLIC_", "NUXT_PUBLIC_", "EXPO_PUBLIC_", "PUBLIC_", "VITE_", "REACT_APP_", "VUE_APP_", "GATSBY_", "STORYBOOK_",
  ]

  private static let assignment = try! NSRegularExpression(
    pattern: #"\A(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]{0,63})[ \t]*=[ \t]*(["']?)([^\s"'#]+)\2(?:[ \t]*#.*)?\z"#)

  /// The shortest recognized key is longer than this, so typing never pays for detection.
  public static let minimumInsert = 20

  private static func groups(_ regex: NSRegularExpression, _ text: String) -> [String?]? {
    guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
  }

  /// Random bodies have a lowercase letter and two capitals in a row (and a
  /// digit, when the alphabet has digits); names and slugs almost never do.
  private static func looksRandom(_ body: String, _ alphabet: Body) -> Bool {
    body.contains(#/[a-z]/#) && body.contains(#/[A-Z]{2}/#) && (alphabet == .letters || body.contains(#/[0-9]/#))
  }

  private static func keyName(_ value: String) -> String? {
    for shape in shapes {
      guard let groups = groups(shape.regex, value) else { continue }
      let body = groups.count > 2 ? groups[2] ?? "" : String(value.dropFirst(groups[1]?.count ?? 0))
      return shape.body == .unchecked || looksRandom(body, shape.body) ? shape.name : nil
    }
    return nil
  }

  /// `detectPastedSecret`: the key when the whole line is one, optionally as `NAME=value`.
  public static func detect(_ text: String) -> Found? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf16.count <= 512 else { return nil }
    let assigned = groups(assignment, trimmed)
    if let name = assigned?[1]?.uppercased(), publicPrefixes.contains(where: name.hasPrefix) { return nil }
    let value = assigned?[3] ?? trimmed
    guard let name = keyName(value) else { return nil }
    return Found(value: value, name: assigned?[1] ?? name, text: text)
  }

  /// `detectPastedSecrets`: every line that is a key, and the rest of the paste.
  public static func detectAll(_ text: String) -> (secrets: [Found], rest: String)? {
    guard text.utf16.count >= minimumInsert else { return nil }
    var secrets: [Found] = []
    var rest = ""
    for match in text.matches(of: #/([^\r\n]*)(\r\n|\r|\n|\z)/#) {
      if let secret = detect(String(match.output.1)) { secrets.append(secret) } else { rest += match.output.0 }
    }
    guard !secrets.isEmpty else { return nil }
    return (secrets, rest.allSatisfy(\.isWhitespace) ? "" : rest)
  }

  public enum NameProblem: Equatable, Sendable { case invalid, taken }

  /// `pastedSecretNameProblem`: it must work as an env var and not itself look like a key.
  public static func problem(name: String, taken: [String]) -> NameProblem? {
    if name.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]{0,63}/#) == nil || detect(name) != nil { return .invalid }
    return taken.contains(name) ? .taken : nil
  }

  /// `uniquePastedSecretName`.
  public static func uniqueName(_ name: String, taken: Set<String>) -> String {
    var candidate = name
    var index = 2
    while taken.contains(candidate) {
      candidate = "\(name.prefix(64 - "_\(index)".count))_\(index)"
      index += 1
    }
    return candidate
  }

  /// `pastedSecretReference`: what the message carries in place of the key.
  public static func reference(name: String, file: String) -> String {
    "\(name) (saved in `\(file)`; read it inside commands and never print it)"
  }

  /// `pastedSecretReferenceFiles`.
  public static func references(in text: String) -> [(name: String, text: String)] {
    guard text.contains("never print it)") else { return [] }
    return text.matches(
      of: #/\b([A-Za-z_][A-Za-z0-9_]{0,63}) \(saved in `[^`\r\n]+[\\\/]secrets[\\\/]files[\\\/][0-9a-f]{32}`; read it inside commands and never print it\)/#
    ).map { (String($0.output.1), String($0.output.0)) }
  }
}
