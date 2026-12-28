import SwiftUI
import T3Core

// Ports of usagePriceForm.ts, usagePriceTable.ts and usagePriceTargets.ts.

struct UsagePriceField: Identifiable {
  let id: String
  let label: String
  let optional: Bool

  static let all = [
    UsagePriceField(id: "inputCostPerMillionTokens", label: "Input", optional: false),
    UsagePriceField(id: "outputCostPerMillionTokens", label: "Output", optional: false),
    UsagePriceField(id: "cacheReadCostPerMillionTokens", label: "Cache read", optional: true),
    UsagePriceField(id: "cacheWriteCostPerMillionTokens", label: "Cache write", optional: true),
  ]
}

struct UsagePriceDraft: Identifiable, Equatable {
  let id: String
  var model: String
  let isNew: Bool
  var values: [String: String] = [:]
  /// Edited "Map to" model. Absent keeps each environment's mapping; blank removes it.
  var alias: String?
  var removed = false

  /// A new row holding only a model ID, as Set price opens it, is not yet tied to a destination.
  var isModelOnly: Bool { isNew && (alias ?? "").trimmed.isEmpty && values.values.allSatisfy(\.trimmed.isEmpty) }
  var isEmpty: Bool { isModelOnly && model.trimmed.isEmpty }
}

@MainActor struct UsagePriceTarget: Identifiable {
  let model: AppModel
  nonisolated let id: String
  let label: String
  /// Nil when they could not be read, or the server has no mappings.
  let prices: [String: JSON]?
  let aliases: [String: JSON]?
  let unavailable: String?

  init(_ environment: UsageEnvironmentStatus) {
    let model = environment.model
    let settings = model.serverSettings
    (self.model, id, label) = (model, environment.id, environment.label)
    prices = settings.isNull ? nil : settings["usagePriceOverrides"]?.object ?? [:]
    let maps = model.config["environment"]?["capabilities"]?["usageModelAliases"]?.bool == true
    aliases = settings.isNull || !maps ? nil : settings["usageModelAliases"]?.object ?? [:]
    unavailable = !environment.connected ? "Offline" : settings.isNull ? "Prices not loaded"
      : SessionAccess.shared.allows("settings:write", on: model) ? nil : "Read-only access"
  }

  func form(_ name: String) -> [String: String]? {
    guard let price = prices?[name] else { return nil }
    return Dictionary(uniqueKeysWithValues: UsagePriceField.all.map { ($0.id, price[$0.id]?.number.map(UsagePrices.text) ?? "") })
  }
}

@MainActor enum UsagePrices {
  enum Issue: Hashable {
    case modelId, sameModel, invalid, mapped, cycle
    case required(String)
  }
  struct Cell {
    var value = ""
    let placeholder: String
  }

  nonisolated static func text(_ value: Double) -> String {
    let text = "\(value)"
    return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
  }

  /// Allow decimal and exponent edits and all deletions, also of invalid text; saving validates the result.
  nonisolated static func isEdit(_ previous: String, _ next: String) -> Bool {
    if next.wholeMatch(of: /(?i)\s*(?:\d*[.,]?\d*|(?:\d+[.,]?\d*|[.,]\d+)e[+-]?\d*)\s*/) != nil { return true }
    guard next.count < previous.count else { return false }
    let start = zip(next, previous).prefix { $0 == $1 }.count
    return next.dropFirst(start) == previous.suffix(next.count - start)
  }

  enum Rate: Equatable { case blank, invalid, value(Double) }
  nonisolated static func rate(_ text: String) -> Rate {
    let raw = text.trimmed.replacingOccurrences(of: ",", with: ".")
    if raw.isEmpty { return .blank }
    guard raw.wholeMatch(of: /(?i)(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?/) != nil, let value = Double(raw), value.isFinite,
      value != 0 || raw.lowercased().prefix(while: { $0 != "e" }).firstMatch(of: /[1-9]/) == nil
    else { return .invalid }
    return .value(value)
  }

  static func alias(_ targets: [UsagePriceTarget], _ model: String) -> Cell {
    if targets.contains(where: { $0.aliases == nil }) { return Cell(placeholder: "Unavailable") }
    let values = Set(targets.map { $0.aliases?[model]?.string ?? "" })
    return values.count > 1 ? Cell(placeholder: "Mixed") : Cell(value: values.first ?? "", placeholder: "None")
  }

  static func price(_ targets: [UsagePriceTarget], _ model: String, _ field: UsagePriceField) -> Cell {
    if targets.contains(where: { $0.prices == nil }) { return Cell(placeholder: "Unavailable") }
    let values = Set(targets.map { $0.form(model)?[field.id] })
    if values.count > 1 { return Cell(placeholder: "Mixed") }
    guard let value = values.first ?? nil else { return Cell(placeholder: "Automatic") }
    return Cell(value: value, placeholder: field.optional ? "Input rate" : "0.00")
  }

  /// What one environment has to write; `null` removes a price or mapping.
  static func changes(_ target: UsagePriceTarget, _ drafts: [UsagePriceDraft]) -> (
    prices: [String: JSON], aliases: [String: JSON], errors: [String: Issue]
  ) {
    var (prices, changed, errors): ([String: JSON], [String: JSON], [String: Issue]) = ([:], [:], [:])
    for draft in drafts where !draft.isEmpty {
      let model = draft.model.trimmed
      let current = target.aliases?[model]?.string
      let priced = target.prices?[model] != nil
      if draft.removed {
        if priced { prices[model] = .null }
        if current != nil { changed[model] = .null }
        continue
      }
      let alias = (draft.alias ?? current ?? "").trimmed
      let untouched = draft.values.values.allSatisfy(\.trimmed.isEmpty)
      if !alias.isEmpty {
        if draft.alias == nil, !untouched {
          errors[draft.id] = .mapped
        } else if model.isEmpty {
          errors[draft.id] = .modelId
        } else if alias == model {
          errors[draft.id] = .sameModel
        } else {
          if alias != current { changed[model] = .string(alias) }
          if priced { prices[model] = .null }
        }
        continue
      }
      if current != nil { changed[model] = .null }
      if current != nil || !draft.isNew, !priced, untouched { continue }
      let original = target.form(model) ?? [:]
      let form = original.merging(draft.values) { $1 }
      let rates = UsagePriceField.all.map { ($0, rate(form[$0.id] ?? "")) }
      let missing = rates.first { !$0.0.optional && $0.1 == .blank }?.0
      if model.isEmpty || missing != nil || rates.contains(where: { $0.1 == .invalid }) {
        // Text that is no number is reported even while another price is blank.
        errors[draft.id] = model.isEmpty ? .modelId : rates.contains { $0.1 == .invalid } ? .invalid : .required(missing?.id ?? "")
        continue
      }
      var price: [String: JSON] = [:]
      for case (let field, .value(let value)) in rates { price[field.id] = .number(value) }
      if UsagePriceField.all.contains(where: { (original[$0.id] ?? "") != (price[$0.id]?.number.map(text) ?? "") }) {
        prices[model] = .object(price)
      }
    }
    // The final batch, so that clearing a mapping and reversing it in one save stays valid.
    var aliases = (target.aliases ?? [:]).compactMapValues(\.string)
    for (model, alias) in changed { aliases[model] = alias.string }
    for draft in drafts where !draft.removed && errors[draft.id] == nil {
      var (model, seen) = (draft.model.trimmed, Set<String>())
      while let next = aliases[model] {
        guard seen.insert(model).inserted else {
          errors[draft.id] = .cycle
          break
        }
        model = next
      }
    }
    return (prices, changed, errors)
  }

  /// `labels` names the environments the issue is limited to; empty means every selected one.
  static func message(_ issue: Issue, _ labels: [String]) -> String {
    let target = labels.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    let place = labels.isEmpty ? "" : " on \(target)"
    return switch issue {
    case .modelId: "Enter a model ID."
    case .sameModel: "Map to a different model."
    case .invalid: "Use non-negative numbers for prices."
    case .required(let field): "\(UsagePriceField.all.first { $0.id == field }?.label ?? "") is required\(place)."
    case .cycle: "Model mappings cannot form a cycle\(place)."
    case .mapped:
      labels.count == 1
        ? "\(target) maps this model. Remove it from \"Apply to\" or clear its mapping first."
        : "\(target) map this model. Remove them from \"Apply to\" or clear their mappings first."
    }
  }

  /// Each environment validates on its own; a row gets one message that covers all of them.
  static func errors(_ targets: [UsagePriceTarget], _ drafts: [UsagePriceDraft]) -> [String: (message: String, incomplete: Bool)] {
    let checked = targets.filter { $0.unavailable == nil && $0.prices != nil }
    var found: [String: [(issue: Issue, labels: [String])]] = [:]
    for target in checked {
      for (id, issue) in changes(target, drafts).errors {
        if let index = found[id]?.firstIndex(where: { $0.issue == issue }) {
          found[id]?[index].labels.append(target.label)
        } else {
          found[id, default: []].append((issue, [target.label]))
        }
      }
    }
    return found.mapValues { issues in
      (
        issues.map { message($0.issue, $0.issue != .mapped && $0.labels.count == checked.count ? [] : $0.labels) }.joined(separator: " "),
        issues.allSatisfy { if case .required = $0.issue { true } else { false } }
      )
    }
  }
}

extension String {
  fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// "Custom model prices" (UsagePriceOverrides.tsx).
struct UsagePriceDialog: View {
  let state: AppState
  let usage: [UsageEnvironmentStatus]
  @State private var selection: Set<String>?
  @State private var drafts: [UsagePriceDraft]
  @State private var pending = false
  @State private var attempt: Attempt?
  @FocusState private var editing: String?
  @Environment(\.webDismiss) private var dismiss

  private enum Outcome: Equatable { case saving, saved, failed(String) }
  private struct Attempt {
    let drafts: [UsagePriceDraft]
    let destinations: [(id: String, label: String)]
    var results: [String: Outcome]
  }

  init(state: AppState, usage: [UsageEnvironmentStatus], selection: Set<String>?, model: String?) {
    (self.state, self.usage) = (state, usage)
    _selection = State(initialValue: selection)
    let targets = usage.map(UsagePriceTarget.init).filter { selection?.contains($0.id) ?? true }
    let needsRow = model.map { !Self.hasRow(targets, $0) } ?? false
    _drafts = State(initialValue: needsRow ? [UsagePriceDraft(id: "new:initial", model: model ?? "", isNew: true)] : [])
  }

  private static func hasRow(_ targets: [UsagePriceTarget], _ model: String) -> Bool {
    targets.contains { $0.prices?[model] != nil || $0.aliases?[model] != nil }
  }

  var body: some View {
    let targets = usage.map(UsagePriceTarget.init)
    let selected = targets.filter { selection?.contains($0.id) ?? true }
    let staged = drafts.filter { !$0.isEmpty }
    let saved = Array(Set(selected.flatMap { Array(($0.prices ?? [:]).keys) + Array(($0.aliases ?? [:]).keys) })).sorted()
    let errors = errors(selected, staged, saved)
    let failed = attempt?.destinations.filter { if case .failed = attempt?.results[$0.id] { true } else { false } } ?? []
    let destination = selected.count == 1 ? selected[0].label : "\(selected.count) environments"
    WebDialog(
      "Custom model prices", description: "Prices and mappings apply to all past and future usage on the environments you select.",
      footerStyle: .bare
    ) {
      HStack(spacing: Zoom.px(8)) {
        Text("Apply to").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        environmentMenu(targets, selected, title: selection == nil ? "All environments" : destination)
          .disabled(pending || staged.contains { !$0.isModelOnly })
        Spacer(minLength: 0)
        Text("USD / million tokens").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      if selected.isEmpty {
        Text(targets.isEmpty ? "Connect an environment to set model prices." : "Select an environment to see and change its model prices.")
          .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      } else {
        table(selected, rows: rows(saved), errors: errors, locked: pending || !failed.isEmpty)
        Text(
          "Blank cache rates use the input price. Enter 0 for free tokens. A mapped model’s usage counts as the model it maps to."
            + (selected.count > 1 ? " Mixed cells keep each environment’s rate until you edit them." : ""))
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      if let attempt {
        VStack(spacing: Zoom.px(4)) {
          ForEach(attempt.destinations, id: \.id) { destination in
            HStack(spacing: Zoom.px(12)) {
              Text(destination.label).lineLimit(1).foregroundStyle(Theme.mutedForeground)
              Spacer(minLength: 0)
              switch attempt.results[destination.id] {
              case .failed(let error): Text("Not saved · \(error)").foregroundStyle(Theme.destructive)
              case .saved: Text("Saved").foregroundStyle(Theme.mutedForeground)
              default: Text("Saving…").foregroundStyle(Theme.mutedForeground)
              }
            }
          }
        }
        .textStyle(.xs)
      }
    } footer: {
      Text(staged.isEmpty ? "" : "Changes apply to \(destination)").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      Spacer(minLength: 0)
      if !staged.isEmpty {
        WebButton(failed.isEmpty ? "Discard changes" : "Discard pending changes", variant: .ghost) { (drafts, attempt) = ([], nil) }
          .disabled(pending)
      }
      WebButton(pending ? "Saving…" : failed.isEmpty ? "Save changes" : "Retry failed saves") {
        Task { await save(failed.isEmpty ? selected : targets.filter { target in failed.contains { $0.id == target.id } }, staged, retry: !failed.isEmpty) }
      }
      .disabled(pending || (failed.isEmpty && (staged.isEmpty || !errors.isEmpty || selected.isEmpty)))
    }
  }

  private func rows(_ saved: [String]) -> [UsagePriceDraft] {
    let added = drafts.filter(\.isNew)
    return saved.filter { model in attempt == nil || !added.contains { $0.model.trimmed == model } }.map { model in
      drafts.first { $0.id == "model:\(model)" } ?? UsagePriceDraft(id: "model:\(model)", model: model, isNew: false)
    } + added
  }

  /// New rows block Save too; one with only a model shows nothing until a price or mapping is typed.
  private func errors(_ selected: [UsagePriceTarget], _ staged: [UsagePriceDraft], _ saved: [String]) -> [String: (message: String, incomplete: Bool)] {
    var errors = UsagePrices.errors(selected, staged)
    for draft in staged where draft.isNew {
      let model = draft.model.trimmed
      if model.isEmpty {
        errors[draft.id] = ("Enter a model ID.", false)
      } else if attempt == nil, saved.contains(model) || drafts.contains(where: { $0.id != draft.id && $0.model.trimmed == model }) {
        errors[draft.id] = ("This model already has a row. Edit its prices there.", false)
      } else if draft.isModelOnly, let error = errors[draft.id] {
        errors[draft.id] = ("", error.incomplete)
      }
    }
    return errors
  }

  private func environmentMenu(_ targets: [UsagePriceTarget], _ selected: [UsagePriceTarget], title: String) -> some View {
    WebMenu(align: .start) {
      WebMenuToggle("All environments", isOn: Binding { selection == nil } set: { select($0 ? nil : [], targets) })
      WebMenuDivider()
      for target in targets {
        let on = selected.contains { $0.id == target.id }
        [WebMenuEntry(
          title: target.label, detail: target.unavailable, mark: .check(on), staysOpen: true,
          action: {
            var next = Set(selected.map(\.id))
            if on { next.remove(target.id) } else { next.insert(target.id) }
            select(next.count == targets.count ? nil : next, targets)
          }, smallDetail: true)]
      }
    } label: {
      WebButtonLabel(title: title, trailingIcon: .chevronDown, variant: .outline, size: .sm)
    }
    .accessibilityLabel("Apply to \(title)")
  }

  private func select(_ ids: Set<String>?, _ targets: [UsagePriceTarget]) {
    let next = targets.filter { ids?.contains($0.id) ?? true }
    selection = ids
    drafts.removeAll { $0.isModelOnly && Self.hasRow(next, $0.model.trimmed) }
    attempt = nil
  }

  // MARK: Table

  private func table(
    _ selected: [UsagePriceTarget], rows: [UsagePriceDraft], errors: [String: (message: String, incomplete: Bool)], locked: Bool
  ) -> some View {
    UsagePriceColumns { widths in
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          ForEach(Array((["Model ID", "Map to"] + UsagePriceField.all.map(\.label)).enumerated()), id: \.offset) { index, label in
            Text(label).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).padding(.horizontal, Zoom.px(8))
              .frame(width: widths[index], alignment: .leading)
          }
          WebButton(icon: .plus, label: "Add model price", size: .iconXs) {
            let id = "new:\(UUID())"
            update(UsagePriceDraft(id: id, model: "", isNew: true))
            Task { editing = id }
          }
          .disabled(locked).frame(width: widths[6])
        }
        .frame(height: Zoom.px(40))
        .divider(.bottom)
        if rows.isEmpty {
          Text(
            selected.contains { $0.prices == nil }
              ? "Some environment prices are unavailable." : "No custom prices or mappings. Add a row to set one.")
            .textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.vertical, Zoom.px(32)).frame(maxWidth: .infinity)
        }
        ForEach(rows) { row in
          self.row(row, selected, widths, error: errors[row.id], locked: locked)
            .divider(.bottom, row.id == rows.last?.id ? .clear : Theme.border)
        }
      }
    }
    .padding(Theme.borderWidth)
    .outline(Theme.border, radius: Theme.Radius.lg)
    .accessibilityElement(children: .contain).accessibilityLabel("Custom model prices")
  }

  private func row(
    _ row: UsagePriceDraft, _ selected: [UsagePriceTarget], _ widths: [CGFloat], error: (message: String, incomplete: Bool)?, locked: Bool
  ) -> some View {
    let mapped = UsagePrices.alias(selected, row.model)
    let alias = (row.alias ?? mapped.value).trimmed
    // A missing price waits until focus leaves the row, so going from Input to Output is not flagged.
    let message = error.flatMap { $0.message.isEmpty || ($0.incomplete && editing == row.id) ? nil : $0.message }
    let muted = { (text: String) in Text(text).textStyle(.sm).foregroundStyle(Theme.mutedForeground) }
    let cell = { (index: Int, count: Int, content: AnyView) in
      content.padding(Zoom.px(8)).frame(width: widths[index..<(index + count)].reduce(0, +), alignment: .leading)
    }
    return HStack(spacing: 0) {
      cell(0, 1, AnyView(VStack(alignment: .leading, spacing: Zoom.px(4)) {
        if row.isNew {
          WebInput(
            "Model ID", text: Binding { row.model } set: { var next = row; next.model = $0; update(next) }, size: .compact, invalid: message != nil
          )
          .focused($editing, equals: row.id).disabled(locked).accessibilityLabel("New model ID")
        } else {
          Text(row.model).textStyle(.sm).strikethrough(row.removed)
            .foregroundStyle(row.removed ? Theme.mutedForeground : Theme.foreground)
        }
        if let message { Text(message).textStyle(.xs).foregroundStyle(Theme.destructive) }
      }))
      if row.removed {
        cell(1, 5, AnyView(muted("Automatic pricing after saving")))
      } else {
        cell(1, 1, AnyView(
          WebInput(
            row.isNew ? "Optional" : mapped.placeholder,
            text: Binding { row.alias ?? mapped.value } set: { editAlias(row, mapped, $0) }, size: .compact
          )
          .focused($editing, equals: row.id).disabled(locked)
          .accessibilityLabel("Map \(row.model.isEmpty ? "new model" : row.model) to model")))
        if !alias.isEmpty {
          cell(2, 4, AnyView(muted("Counted as \(alias)")))
        } else {
          ForEach(Array(UsagePriceField.all.enumerated()), id: \.element.id) { index, field in
            let price = UsagePrices.price(selected, row.model, field)
            let value = row.values[field.id] ?? (row.isNew ? "" : price.value)
            cell(index + 2, 1, AnyView(
              WebInput(
                row.isNew ? field.optional ? "Input rate" : "0.00" : price.placeholder,
                text: Binding { value } set: { if UsagePrices.isEdit(value, $0) { edit(row, field, price, $0) } }, size: .compact, mono: true
              )
              .focused($editing, equals: row.id).disabled(locked)
              .accessibilityLabel("\(field.label) price for \(row.model.isEmpty ? "new model" : row.model)")))
          }
        }
      }
      WebButton(
        icon: row.isNew ? .x : .rotateCcw,
        label: row.removed ? "Undo reset for \(row.model)" : row.isNew ? "Remove new model" : "Reset price for \(row.model) to automatic",
        size: .iconXs
      ) {
        if row.isNew {
          drafts.removeAll { $0.id == row.id }
        } else {
          var next = row
          next.removed.toggle()
          if next.removed { update(next) } else { updateOrDrop(next) }
        }
      }
      .webTooltip(row.removed ? "Undo reset" : row.isNew ? "Remove row" : "Reset to automatic", describes: false)
      .disabled(locked).frame(width: widths[6])
    }
    .textStyle(.sm)
  }

  // MARK: Edits

  private func update(_ draft: UsagePriceDraft) {
    if let index = drafts.firstIndex(where: { $0.id == draft.id }) { drafts[index] = draft } else { drafts.append(draft) }
    attempt = nil
  }

  private func updateOrDrop(_ draft: UsagePriceDraft) {
    if !draft.isNew, draft.values.isEmpty, draft.alias == nil { drafts.removeAll { $0.id == draft.id } } else { update(draft) }
  }

  private func matchesSaved(_ row: UsagePriceDraft, _ cell: UsagePrices.Cell, _ value: String) -> Bool {
    !row.isNew && cell.placeholder != "Mixed" && cell.placeholder != "Unavailable" && value == cell.value
  }

  private func edit(_ row: UsagePriceDraft, _ field: UsagePriceField, _ cell: UsagePrices.Cell, _ value: String) {
    // A text field writes its text back when it gains focus.
    if value == row.values[field.id] ?? (row.isNew ? "" : cell.value) { return }
    var next = row
    next.values[field.id] = matchesSaved(row, cell, value) ? nil : value
    updateOrDrop(next)
  }

  private func editAlias(_ row: UsagePriceDraft, _ cell: UsagePrices.Cell, _ value: String) {
    if value == row.alias ?? cell.value { return }
    var next = row
    if matchesSaved(row, cell, value) {
      next.alias = nil
      // A restored mapping hides the price inputs, so their typed values go too.
      if !value.isEmpty { next.values = [:] }
    } else {
      next.alias = value
    }
    updateOrDrop(next)
  }

  private func save(_ targets: [UsagePriceTarget], _ staged: [UsagePriceDraft], retry: Bool) async {
    let edits = retry ? attempt?.drafts ?? staged : staged
    guard !pending, !targets.isEmpty, !edits.isEmpty else { return }
    pending = true
    let previous = retry ? attempt : nil
    attempt = Attempt(
      drafts: edits, destinations: previous?.destinations ?? targets.map { ($0.id, $0.label) },
      results: (previous?.results ?? [:]).merging(targets.map { ($0.id, .saving) }) { $1 })
    var failed = false
    let writes = targets.map { target in
      Task {
        let error = await write(target, edits)
        attempt?.results[target.id] = error.map(Outcome.failed) ?? .saved
        return error == nil
      }
    }
    for write in writes where await !write.value { failed = true }
    pending = false
    if !failed { drafts = [] }
  }

  /// What went wrong, or nil.
  private func write(_ target: UsagePriceTarget, _ edits: [UsagePriceDraft]) async -> String? {
    if let unavailable = target.unavailable { return unavailable }
    let changes = UsagePrices.changes(target, edits)
    if let issue = changes.errors.first?.value { return UsagePrices.message(issue, [target.label]) }
    if !changes.aliases.isEmpty, target.aliases == nil { return "Update server to map models" }
    var patch: [String: JSON] = [:]
    if !changes.prices.isEmpty { patch["usagePriceOverrides"] = .object(changes.prices) }
    if !changes.aliases.isEmpty { patch["usageModelAliases"] = .object(changes.aliases) }
    if patch.isEmpty { return nil }
    return await target.model.updateSettings(SettingsPatch.set(patch)) ? nil : "Could not save. Try again."
  }
}

/// The table's column widths: 22 %, 18 %, four equal ones and 40, at least 720 together.
private struct UsagePriceColumns<Content: View>: View {
  @ViewBuilder let content: ([CGFloat]) -> Content
  @State private var width: CGFloat = 0

  var body: some View {
    let total = max(width, Zoom.px(720))
    let last = Zoom.px(40)
    ScrollView(.horizontal) {
      content([total * 0.22, total * 0.18] + Array(repeating: (total * 0.6 - last) / 4, count: 4) + [last])
    }
    .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .frame(maxWidth: .infinity)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }
}
