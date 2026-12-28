import Foundation

/// packages/client-runtime/src/state/pendingUserInput.ts: which answer a
/// question's draft sends. `harness/check-timeline.ts` compares both.
public struct UserInputQuestion: Equatable, Identifiable, Sendable {
  public struct Option: Equatable, Identifiable, Sendable {
    public let label: String
    /// Absent on questions answered by label.
    public let wireValue: String?
    public let description: String
    public let preview: String
    public var value: String { wireValue ?? label }
    public var id: String { value }
  }

  public struct Draft: Equatable, Sendable {
    public var selected: [String]
    /// Nil until the reader types; `initialAnswer` questions tell that from an emptied field.
    public var custom: String?

    public init(selected: [String] = [], custom: String? = nil) {
      self.selected = selected
      self.custom = custom
    }
  }

  public let id: String
  public let header: String
  public let question: String
  public let options: [Option]
  public let multiSelect: Bool
  public let allowCustomAnswer: Bool
  public let minSelections: Int?
  public let initialAnswer: String?
  /// Nil when the provider did not say.
  public let required: Bool?

  public init?(_ json: JSON) {
    guard let id = json.id else { return nil }
    self.id = id
    header = json["header"]?.string ?? ""
    question = json["question"]?.string ?? ""
    options = (json["options"]?.array ?? []).compactMap { option in
      guard let label = option["label"]?.string else { return nil }
      return Option(label: label, wireValue: option["value"]?.string, description: option["description"]?.string ?? "",
        preview: option["preview"]?.string ?? "")
    }
    multiSelect = json["multiSelect"]?.bool ?? false
    allowCustomAnswer = json["allowCustomAnswer"]?.bool ?? true
    minSelections = json["minSelections"]?.int
    initialAnswer = json["initialAnswer"]?.string
    required = json["required"]?.bool
  }

  private var selectionsRequired: Bool { multiSelect && required == true && minSelections != nil }

  private func resolved(_ value: String) -> String? {
    if options.contains(where: { $0.wireValue == value }) { return value }
    let label = Self.trim(value)
    return !label.isEmpty && options.contains { $0.wireValue == nil && Self.trim($0.label) == label } ? label : nil
  }

  private func selections(_ draft: Draft?) -> [String] {
    var seen = Set<String>()
    return (draft?.selected ?? []).compactMap(resolved).filter { seen.insert($0).inserted }
  }

  private static func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// `resolvePendingUserInputAnswer`: nil while the question is unanswered.
  public func answer(_ draft: Draft?) -> JSON? {
    var custom: String?
    if allowCustomAnswer {
      custom = initialAnswer != nil ? draft?.custom : draft?.custom.map(Self.trim).flatMap { $0.isEmpty ? nil : $0 }
    }
    if let custom, !custom.isEmpty, !selectionsRequired { return .string(custom) }
    if required == false, options.isEmpty { return "" }
    let selected = selections(draft)
    if multiSelect {
      if selected.isEmpty {
        if selectionsRequired { return nil }
        return custom.map(JSON.string) ?? (required == true ? nil : .array([]))
      }
      return selected.count >= (minSelections ?? 1) ? .array(selected.map(JSON.string)) : nil
    }
    return selected.first.map(JSON.string) ?? custom.map(JSON.string)
  }

  /// `isPendingUserInputOptionSelected`.
  public func isSelected(_ value: String, in draft: Draft?) -> Bool {
    if allowCustomAnswer, let custom = draft?.custom, !Self.trim(custom).isEmpty { return false }
    return resolved(value).map(selections(draft).contains) ?? false
  }

  /// `togglePendingUserInputOptionSelection`.
  public func toggling(_ value: String, in draft: Draft?) -> Draft {
    guard let value = resolved(value) else { return draft ?? Draft() }
    guard multiSelect else { return Draft(selected: [value], custom: "") }
    var selected = selections(draft)
    if let index = selected.firstIndex(of: value) { selected.remove(at: index) } else { selected.append(value) }
    return Draft(selected: selected, custom: "")
  }

  /// `setPendingUserInputCustomAnswer`.
  public func typing(_ text: String, in draft: Draft?) -> Draft {
    guard allowCustomAnswer else { return draft ?? Draft() }
    return Draft(selected: initialAnswer != nil || !Self.trim(text).isEmpty ? [] : selections(draft), custom: text)
  }

  /// `buildPendingUserInputAnswers`: nil while a question still needs an answer.
  public static func answers(_ questions: [UserInputQuestion], _ drafts: [String: Draft]) -> [String: JSON]? {
    var result: [String: JSON] = [:]
    for question in questions {
      if let answer = question.answer(drafts[question.id]) {
        result[question.id] = answer
      } else if question.required != false {
        return nil
      }
    }
    return result
  }
}
