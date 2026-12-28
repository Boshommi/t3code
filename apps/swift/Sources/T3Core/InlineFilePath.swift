import Foundation

/// packages/shared/src/markdownLinks.ts: which inline code and links read as files, and what their chips say.
public enum InlineFilePath {
  /// `INLINE_CODE_FILE_LINK_REGEX`, whose source also compiles as ICU.
  private static let pattern = try! NSRegularExpression(
    pattern: #"^(?!\S*:\/\/|\$[A-Z_][A-Z0-9_]*[\\/])(?:(?:\.{1,2}[\\/]|~(?:\/|\\(?!\$\d))|\/(?:Users|home|tmp|var|etc|opt|mnt|Volumes|private|root|usr|bin|sbin|lib|lib64|srv|dev|proc|sys|run|boot|media|workspace|workspaces)\/|[A-Za-z]:[\\/])[^\s`#?*]+(?:#[Ll]\d+(?:[Cc]\d+)?(?:-[Ll]?\d+(?:[Cc]\d+)?)?)?|(?!\S*\d\.\d[^.\\/]*$)(?:(?:(?:[\p{L}\p{M}\p{N}._$+@()\[\]-]|(?:\[[\p{L}\p{M}\p{N}._-]+=[\p{L}\p{N}_]+\]|(?<!\$)\{-?\$[\p{L}\p{M}\p{N}_]*\}))+[\\/])+(?:(?:[\p{L}\p{M}\p{N}._$+@()\[\]-]|(?:\[[\p{L}\p{M}\p{N}._-]+=[\p{L}\p{N}_]+\]|(?<!\$)\{-?\$[\p{L}\p{M}\p{N}_]*\}))+\.[A-Za-z0-9_-]+|\.[\p{L}\p{N}][\p{L}\p{M}\p{N}_-]*|Makefile|makefile|GNUmakefile|Dockerfile|Containerfile|Justfile|justfile|Rakefile|Gemfile|Procfile|Brewfile|Caddyfile|Vagrantfile|Jenkinsfile|Podfile|Fastfile|Appfile|Pipfile|Tiltfile|Earthfile|Snakefile|Dangerfile|Guardfile|Capfile|Cartfile|Berksfile|BUILD|WORKSPACE|LICENSE|LICENCE|COPYING|NOTICE|AUTHORS|CONTRIBUTORS|CHANGELOG|README|CODEOWNERS)(?::\d+(?::\d+|-\d+)?|#[Ll]\d+(?:[Cc]\d+)?(?:-[Ll]?\d+(?:[Cc]\d+)?)?)?|(?!\d+(?:\.\d+)+[:#]|[^.\s:#][^\s:#]*\.(?:[cC][oO][mM]|[nN][eE][tT]|[oO][rR][gG]|[iI][oO]|[dD][eE][vV]|[aA][pP][pP]|[aA][iI]|[cC][oO]|[eE][dD][uU]|[gG][oO][vV]|[mM][iI][lL]|[iI][nN][fF][oO]|[bB][iI][zZ]|[xX][yY][zZ]|[mM][eE]|[tT][vV]|[gG][gG]|[cC][hH][aA][tT]|[cC][lL][oO][uU][dD]|[sS][iI][tT][eE]|[oO][nN][lL][iI][nN][eE]|[tT][eE][cC][hH]|[sS][tT][oO][rR][eE]|[lL][iI][nN][kK])[:#])(?:(?:[\p{L}\p{M}\p{N}._$+()\[\]-]|(?:\[[\p{L}\p{M}\p{N}._-]+=[\p{L}\p{N}_]+\]|(?<!\$)\{-?\$[\p{L}\p{M}\p{N}_]*\}))+\.[A-Za-z0-9_-]+|\.[\p{L}\p{N}][\p{L}\p{M}\p{N}_-]*|Makefile|makefile|GNUmakefile|Dockerfile|Containerfile|Justfile|justfile|Rakefile|Gemfile|Procfile|Brewfile|Caddyfile|Vagrantfile|Jenkinsfile|Podfile|Fastfile|Appfile|Pipfile|Tiltfile|Earthfile|Snakefile|Dangerfile|Guardfile|Capfile|Cartfile|Berksfile|BUILD|WORKSPACE|LICENSE|LICENCE|COPYING|NOTICE|AUTHORS|CONTRIBUTORS|CHANGELOG|README|CODEOWNERS)(?::\d+(?::\d+|-\d+)?|#[Ll]\d+(?:[Cc]\d+)?(?:-[Ll]?\d+(?:[Cc]\d+)?)?)))$"#)

  /// Whether a code span names a file, as in `src/app.ts:12`.
  public static func matches(_ code: String) -> Bool {
    guard code.utf8.count < 1_000, code.contains(where: { $0 == "/" || $0 == "\\" || $0 == ":" || $0 == "#" }) else { return false }
    return pattern.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
  }

  /// `isMarkdownFileLinkLabel`: the label is the file's own name or path, not words about it.
  public static func names(_ label: String, _ link: ChatFileLink) -> Bool {
    var path = label.trimmingCharacters(in: .whitespacesAndNewlines).replacing("\\", with: "/")
    if let position = path.firstMatch(of: /(?::\d+(?::\d+|-\d+)?|#L\d+(?:C\d+)?(?:-L?\d+(?:C\d+)?)?)$/) {
      path = String(path[..<position.range.lowerBound])
    }
    if path.hasPrefix("./") { path.removeFirst(2) }
    while path.hasSuffix("/") { path.removeLast() }
    return path.isEmpty || link.path == path || link.path.hasSuffix("/" + path)
  }

  /// A chip's label: the file's name and, after a dot, its lines.
  public static func label(_ reference: String) -> String {
    var path = reference.removingPercentEncoding ?? reference
    var position = ""
    if let match = path.firstMatch(of: /(?::(\d+)(?::(\d+)|-(\d+))?|#L(\d+)(?:C(\d+))?(?:-L?(\d+)(?:C\d+)?)?)$/) {
      let line = match.output.1 ?? match.output.4
      let (column, end) = (match.output.2 ?? match.output.5, match.output.3 ?? match.output.6)
      position = " · L\(line ?? "")" + (end.map { "–\($0)" } ?? column.map { ":C\($0)" } ?? "")
      path = String(path[..<match.range.lowerBound])
    }
    let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    return name + position
  }
}
