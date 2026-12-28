import Foundation

/// An `approval_request` turn item as the reader decides on it.
public struct ApprovalRequest: Equatable, Sendable {
  public struct Option: Equatable, Identifiable, Sendable {
    public let decision: String
    public let label: String
    public var warning: String?
    /// Saved for the whole project, so it needs the settings scope.
    public var project = false
    public var id: String { "\(decision):\(label)" }
    public var declines: Bool { decision == "decline" || decision == "cancel" }
  }

  public struct PushHooks: Equatable, Sendable {
    public let branch: String
    public let files: [String]
    /// The hooks Git's configuration defines.
    public let commands: [Hook]

    public struct Hook: Equatable, Sendable {
      public let name: String
      public let command: String
    }
  }

  public let kind: String
  public let prompt: String
  public let reason: String?
  public let appName: String?
  /// `ask_rule` or `provider_check`: why full access still asked.
  public let fullAccessOverride: String?
  public let pushHooks: PushHooks?
  public let options: [Option]

  public init(_ item: JSON) {
    kind = item["requestKind"]?.string ?? "permission"
    prompt = item["prompt"]?.string ?? item["title"]?.string ?? ""
    reason = item["reason"]?.string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    appName = item["appName"]?.string
    fullAccessOverride = item["fullAccessOverride"]?.string
    pushHooks = item["pushHooks"].flatMap { hooks in
      guard hooks.object != nil else { return nil }
      return PushHooks(
        branch: hooks["branch"]?.string ?? "", files: hooks["files"]?.array?.compactMap(\.string) ?? [],
        commands: hooks["commands"]?.array?.map { .init(name: $0["name"]?.string ?? "", command: $0["command"]?.string ?? "") } ?? [])
    }
    let offered = (item["options"]?.array ?? []).compactMap { option -> Option? in
      guard let decision = option["decision"]?.string else { return nil }
      let project = option["scope"]?.string == "project"
      return Option(
        decision: decision, label: project ? "Always allow in this project" : option["label"]?.string ?? decision,
        warning: option["warning"]?.string, project: project)
    }
    options = offered.isEmpty ? Self.defaults : offered
  }

  public static let defaults = [
    Option(decision: "cancel", label: "Cancel"), Option(decision: "decline", label: "Decline"),
    Option(decision: "acceptForSession", label: "Always allow this session"), Option(decision: "accept", label: "Approve"),
  ]

  public var title: String {
    if pushHooks != nil { return "Push hooks approval" }
    return switch kind {
    case "command": "Command approval"
    case "file-change": "File change approval"
    case "file-read": "File read approval"
    case "mcp-elicitation": "App access approval"
    default: "App permission approval"
    }
  }

  public var overrideExplanation: String? {
    switch fullAccessOverride {
    case nil: nil
    case "ask_rule":
      "Full access skips approvals, but an ask rule in the agent's own settings matches this action, so it still asks. Remove or narrow that rule to stop these prompts."
    default:
      "Full access skips approvals, but the agent still stops for a few safety checks of its own that no setting can skip, such as a delete whose path it can't verify. T3 Code can't turn these off, so check the request and approve it if it's what you expect."
    }
  }
}

/// threadRequests.ts `approvalTextParts`: approval text with every character a
/// screen would not draw replaced by its name, so nothing in a command hides.
public enum ApprovalText {
  public struct Part: Equatable, Sendable {
    public var text: String
    public var named = false
  }

  /// UTF-16 units shown at most, and how many of them are the end of a cut text.
  static let limit = 20_000
  static let tailLimit = 4_000

  public static func parts(_ text: String) -> (head: [Part], hidden: Int, tail: [Part]) {
    let units = text.utf16
    guard units.count > limit else { return (scan(text), 0, []) }
    // Scalar boundaries, so a cut never falls inside a code point.
    let head = String(String.UnicodeScalarView(prefix(text.unicodeScalars, units: limit - tailLimit)))
    let tail = String(String.UnicodeScalarView(prefix(text.unicodeScalars.reversed(), units: tailLimit).reversed()))
    return (scan(head), units.count - head.utf16.count - tail.utf16.count, scan(tail))
  }

  private static func prefix(_ scalars: some Sequence<Unicode.Scalar>, units: Int) -> [Unicode.Scalar] {
    var used = 0
    return Array(scalars.prefix { scalar in
      used += scalar.value > 0xFFFF ? 2 : 1
      return used <= units
    })
  }

  static func scan(_ text: String) -> [Part] {
    let scalars = Array(text.unicodeScalars)
    var parts: [Part] = []
    var plain = String.UnicodeScalarView()
    for (index, scalar) in scalars.enumerated() {
      guard isUndrawn(scalar), !isInsideEmoji(scalars, index) else {
        plain.append(scalar)
        continue
      }
      if !plain.isEmpty { parts.append(Part(text: String(plain))) }
      plain = String.UnicodeScalarView()
      if parts.last?.named == true {
        parts[parts.count - 1].text += name(scalar)
      } else {
        parts.append(Part(text: name(scalar), named: true))
      }
    }
    if !plain.isEmpty { parts.append(Part(text: String(plain))) }
    return parts
  }

  private static func isUndrawn(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x09, 0x0A: return false
    case 0x20..<0x7F: return false
    case 0..<0x20, 0x7F...0x9F: return true
    default:
      switch scalar.properties.generalCategory {
      case .lineSeparator, .paragraphSeparator, .format: return true
      default: return scalar.properties.isDefaultIgnorableCodePoint
      }
    }
  }

  private static func name(_ scalar: Unicode.Scalar) -> String {
    switch scalar {
    case "\r": "\\r"
    case "\u{08}": "\\b"
    case "\u{1B}": "\\e"
    default: "U+" + String(format: "%04X", scalar.value)
    }
  }

  private static func isSkinTone(_ scalar: Unicode.Scalar) -> Bool { (0x1F3FB...0x1F3FF).contains(scalar.value) }

  private static func isPicture(_ scalar: Unicode.Scalar?) -> Bool {
    guard let scalar, scalar.value > 0x7F, !isSkinTone(scalar), scalar.properties.isEmoji else { return false }
    // Regional indicators are emoji but not pictographs.
    return !(0x1F1E6...0x1F1FF).contains(scalar.value)
  }

  /// A joiner between two emoji, or a presentation selector after one or in a keycap.
  private static func isInsideEmoji(_ scalars: [Unicode.Scalar], _ index: Int) -> Bool {
    let value = scalars[index].value
    guard value == 0x200D || value == 0xFE0F || value == 0xFE0E else { return false }
    let before = index > 0 ? scalars[index - 1] : nil
    let after = index + 1 < scalars.count ? scalars[index + 1] : nil
    if value != 0x200D {
      let keycap = value == 0xFE0F && after?.value == 0x20E3
        && before.map { ("0"..."9").contains($0) || $0 == "#" || $0 == "*" } == true
      return isPicture(before) || keycap
    }
    guard isPicture(after) else { return false }
    if isPicture(before) { return true }
    guard index > 1, let before else { return false }
    let base = scalars[index - 2]
    return before.value == 0xFE0F ? isPicture(base) : isSkinTone(before) && base.properties.isEmojiModifierBase
  }
}
