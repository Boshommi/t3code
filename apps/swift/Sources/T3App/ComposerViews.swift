import AppKit
import SwiftUI
import T3Core
import T3Net

/// ChatComposer.tsx: the prompt over its footer in one box, with the drawers tucked behind its top edge.
struct ComposerView: View {
  let settings: ComposerSettings?
  let providers: [ProviderOption]
  let running: Bool
  /// The last run's model selection, for the pending context handoff divider.
  var handoffFrom: JSON? = nil
  var assist = ComposerAssist()
  /// Nil for a draft.
  var thread: ThreadModel? = nil
  /// Names what is typed here, so it is still there after a look at another thread.
  var draftKey: String? = nil
  /// This thread's recent prompts, newest first: the project list is fetched
  /// at most once a minute and misses what was just sent.
  var threadPrompts: [String] = []
  /// Answers false when nothing was sent; the composer then gets the prompt back.
  let onSend: (String, [ImageDraft], ThreadCommands.Delivery) async -> Bool
  /// A draft's `composer.sendBackground`: start the thread, stay on a new draft.
  var onSendBackground: ((String, [ImageDraft]) async -> Bool)? = nil
  let onStop: () -> Void
  let onModelSelection: (JSON) -> Void
  let onRuntimeMode: (String) -> Void
  let onInteractionMode: (String) -> Void
  /// Quotes and inserts meant for another thread's composer are left to it.
  var threadId: String? = nil
  /// False while the server is unreachable: typing goes on, sending waits.
  var canSubmit = true
  /// The server this thread waits for, and why.
  var offline: (label: String, detail: String)?
  /// Where the project's own default applies, the footer does not name the permissions.
  var defaultRuntimeMode: String?

  /// What the drawer over the box shows besides suggestions for a token.
  private enum Drawer { case stash, history }

  /// Outlives the view, to tell a send that came back to a composer already gone.
  @MainActor private final class Life { var mounted = true }

  @State private var life = Life()
  @State private var editor = ComposerEditorHandle()
  @State private var draft = ""
  /// The caret in UTF-16 units; -1 while text is selected.
  @State private var caret = 0
  @State private var focused = false
  @State private var images: [ImageDraft] = []
  @State private var rejected: String?
  @State private var suggestions: [ComposerSuggestion] = []
  @State private var searching = false
  @State private var selected = 0
  /// The token Escape closed the menu on.
  @State private var dismissed: String?
  @State private var drawer: Drawer?
  @State private var projectPrompts: [String] = []
  /// How far ↑ went back through the thread's prompts.
  @State private var recalled: Int?
  @State private var stash = PromptStash()
  /// What the message carries for each token in the draft: files, threads, models, quotes and saved keys.
  @State private var tokens: [String: String] = [:]
  /// Keys recognized in a paste, waiting to be secured (ComposerSecrets.swift).
  @State private var keys: [PastedKey] = []
  /// Keys the user chose to paste as they are.
  @State private var allowed: Set<String> = []
  @State private var securing = false
  @State private var addingSecret = false
  @State private var addingProvider = false
  @State private var picker: ModelPickerModel?
  @State private var permissionsOpen = false
  @State private var dropping = false
  /// The question being answered here; the prompt waits behind it.
  @State private var question: QuestionFlow?
  /// The prompt a queued message's text took the place of.
  @State private var parked: (draft: String, images: [ImageDraft], tokens: [String: String])?
  @AppStorage("followUpBehavior") private var followUp = "steer"
  @Environment(\.rpcConnection) private var connection
  @Environment(\.environmentConnected) private var connected
  @Environment(\.inSidePane) private var inSidePane

  // MARK: State

  private func isMine(_ note: Notification) -> Bool {
    guard let threadId, let target = note.userInfo?["threadId"] as? String else { return !inSidePane }
    return target == threadId
  }

  private var placeholder: String {
    if let question { return question.placeholder }
    if let approval = thread?.composer.approvals.first {
      return approval.live && approval.supportsFeedback
        ? "Send feedback to decline this request" : "Send a message to decline and redirect the agent"
    }
    return "Ask anything. @ files, $ skills, / commands"
  }

  /// composerPromptSuggestions.ts `buildPromptSuggestionCorpus`: past prompts, newest first, each once.
  private var corpus: [String] {
    var seen = Set<String>()
    return (threadPrompts + projectPrompts).filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  /// The token being typed at the caret, with its place in the draft.
  private var token: (sigil: Character, query: String, range: NSRange)? {
    guard question == nil, caret > 0, caret <= draft.utf16.count, let end = String.Index(draft.utf16.index(draft.startIndex, offsetBy: caret), within: draft)
    else { return nil }
    let head = String(draft[..<end])
    guard let found = ComposerTokens.activeToken(head) else { return nil }
    return (found.sigil, found.query, NSRange(found.range, in: head))
  }

  private var completion: String? {
    guard question == nil, focused, drawer == nil, caret == draft.utf16.count, token == nil else { return nil }
    return ComposerTokens.completion(corpus, typed: draft)
  }

  private var provider: ProviderOption? { providers.first { $0.id == settings?.instanceId } }
  private var hasText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var canSend: Bool { canSubmit && keys.isEmpty && (hasText || !images.isEmpty) }

  private var handoff: PendingHandoff? {
    settings.flatMap { PendingHandoff(from: handoffFrom, to: $0.modelSelection, providers: providers) }
  }

  private var chips: [String: ComposerChip] {
    var result: [String: ComposerChip] = [:]
    for (token, value) in tokens where draft.contains(token) {
      result[token] = ComposerChip(token: token, serialized: value, app: assist.app)
    }
    return result
  }

  // MARK: Body

  var body: some View {
    VStack(spacing: 0) {
      if let handoff { HandoffDivider(handoff: handoff, providers: providers).padding(.bottom, Zoom.px(8)) }
      ComposerDock {
        if let question { ComposerDrawer { QuestionPanel(flow: question, modifier: focused ? "⌥" : "") } }
        if let offline = offline ?? (AppModel.scriptedComposer == "offline" ? ("MacBook Pro", "The server did not answer.") : nil) {
          ComposerNotice(
            icon: .wifiOff, title: "\(offline.label) is reconnecting", detail: offline.detail.isEmpty ? nil : offline.detail,
            tint: Theme.warning
          ) { WebButton("Retry now", variant: .ghost, size: .xs) { assist.app?.retryNow() } }
        }
        if let thread { ComposerNotices(thread: thread) }
      } tab: {
        if !stash.entries.isEmpty {
          // Menus cover the tab; it keeps its room so the box stays put.
          let covered = drawer != nil || suggesting
          StashTab(count: stash.entries.count) { open(.stash) }
            .opacity(covered ? 0 : 1).allowsHitTesting(!covered).accessibilityHidden(covered)
            .preference(key: ComposerShoulderTab.self, value: true)
        }
      }
      box
        .background(alignment: .top) {
          Group {
            if drawer == .stash {
              StashDrawer(
                stash: stash, selected: $selected, restore: restoreStash,
                delete: { entry in Task { if let connection { await stash.delete(entry.id, connection: connection) } } },
                close: { drawer = nil })
            } else if suggesting {
              SuggestionDrawer(suggestions: suggestions, selected: $selected, empty: emptyText, accept: accept)
            }
          }
          .padding(.horizontal, Zoom.px(ComposerDrawer<EmptyView>.inset))
          .alignmentGuide(.top) { $0[.bottom] - Zoom.px(ComposerDrawer<EmptyView>.overlap) }
        }
        .zIndex(1)
    }
    .frame(maxWidth: Theme.chatContentMaxWidth)
    .padding(.horizontal, Zoom.px(16))
    .frame(maxWidth: .infinity)
    .shortcutAnchor("composer")
    .shortcutHandlers(handlers.merging(thread.map(QueueView.handlers) ?? [:]) { own, _ in own })
    .task(id: SuggestionKey(token: token?.query, sigil: token?.sigil, history: drawer == .history ? draft : nil)) {
      await updateSuggestions()
    }
    .onChange(of: draft) { old, new in
      catchPastedKeys(old, new)
      keepDraft()
    }
    .onChange(of: images.map(\.id)) { _, _ in keepDraft() }
    .onChange(of: keys) { _, _ in keepDraft() }
    .onChange(of: focused) { _, now in
      if inSidePane { SideComposerFocus.shared.focused = now }
      if now { Task { projectPrompts = await assist.recentPrompts() } }
    }
    // A browser panel element pick (PreviewCapture.swift), or a quote from an answer.
    .onReceive(NotificationCenter.default.publisher(for: .composerCite)) { note in
      guard isMine(note), let citation = note.userInfo?["citation"] as? AssistantCitation else { return }
      insert(chip: "“\(citation.label)”", serialized: citation.serialized)
    }
    .onReceive(NotificationCenter.default.publisher(for: .composerInsert)) { note in
      guard isMine(note) else { return }
      let text = note.userInfo?["text"] as? String ?? ""
      draft += (draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n") + text
      images += note.userInfo?["images"] as? [ImageDraft] ?? []
      editor.focus()
    }
    .onReceive(NotificationCenter.default.publisher(for: .composerInbox)) { _ in takeInbox() }
    .webDialog(isPresented: $addingSecret, width: 448) {
      AddSecretSheet(taken: secretNames) { name, value in await addSecret(name: name, value: value) }
    }
    .webDialog(isPresented: $addingProvider, width: 768) {
      if let app = assist.app { AddProviderDialog(model: app, signsIn: true) { _ in } }
    }
    .onAppear {
      life.mounted = true
      runScriptedSurface()
      restoreDraft()
      takeInbox()
    }
    .onDisappear {
      life.mounted = false
      question?.stop()
      thread?.editingQueued = nil
    }
    .onChange(of: editedMessage?.runId) { _, runId in editQueued(runId) }
    .onChange(of: thread?.pendingRequests.first { if case .input = $0.kind { true } else { false } }, initial: true) { _, request in
      guard question?.request != request else { return }
      question?.stop()
      question = thread.flatMap { thread in request.flatMap { QuestionFlow(request: $0, thread: thread) } }
      question?.listen()
      if question != nil { drawer = nil }
    }
    .task { if let connection { await stash.run(connection) } }
  }

  private var box: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        if !images.isEmpty, question == nil { ComposerAttachments(images: $images) }
        ComposerEditor(
          text: question.map { flow in Binding { flow.custom } set: { flow.custom = $0 } } ?? $draft, caret: $caret, handle: editor,
          placeholder: placeholder, completion: completion, chips: question == nil ? chips : [:],
          skills: question == nil ? Set((provider?.skills ?? []).map(\.name)) : [], editable: question?.question.allowCustomAnswer != false, focus: { focused = $0 }, key: key,
          attach: attach, dragging: { dropping = $0 })
      }
      .padding([.horizontal, .top], Zoom.px(17))
      .padding(.bottom, Zoom.px(8))
      if !keys.isEmpty, question == nil {
        PastedKeyChips(keys: $keys, taken: secretNames, busy: securing) { key in
          keys.removeAll { $0.id == key.id }
          insert(key.original)
        }
        .padding(.horizontal, Zoom.px(13)).padding(.bottom, Zoom.px(8))
      }
      if let rejected {
        Text(rejected).textStyle(.xs).foregroundStyle(Theme.destructiveForeground)
          .padding(.horizontal, Zoom.px(17)).padding(.bottom, Zoom.px(8))
      }
      footer
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      if dropping {
        rounded(Theme.Radius.xl2).fill(Theme.accent.opacity(0.45))
          .overlay { rounded(Theme.Radius.xl2).strokeBorder(Theme.primary.opacity(0.7), lineWidth: Theme.borderWidth) }
      }
    }
    .glass(.composer, radius: Theme.Radius.xl2)
    .onTapGesture { editor.focus() }
    .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
      for provider in providers {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          guard let url else { return }
          Task { @MainActor in add(url) }
        }
      }
      return true
    }
  }

  // MARK: Footer

  private var footer: some View {
    HStack(spacing: Zoom.px(8)) {
      if question == nil { attachButton }
      if question == nil, !keys.isEmpty {
        WebButton(keys.count == 1 ? "Secure key" : "Secure all (\(keys.count))", size: .xs, loading: securing) { secureKeys() }
          .disabled(securing || PastedKeyChips.duplicates(keys, taken: secretNames))
      }
      Spacer(minLength: 0)
      if let settings {
        if settings.interactionMode == "plan" {
          Button { onInteractionMode("default") } label: {
            HStack(spacing: Zoom.px(6)) {
              Icon(.listTodo, size: 16).foregroundStyle(Theme.mutedForeground)
              Text("Plan")
            }
          }
          .buttonStyle(ComposerControlStyle())
          .webTooltip("Plan mode. Click to return to normal build mode.")
        }
        if let defaultRuntimeMode, settings.runtimeMode != defaultRuntimeMode {
          RuntimeModeControl(mode: settings.runtimeMode, isOpen: $permissionsOpen, pick: onRuntimeMode)
        }
        ComposerModelTrigger(settings: settings, providers: providers, open: picker != nil) { togglePicker() }
          .equatable()
          .layoutPriority(-1)
          .background { pickerAnchor(settings) }
      }
      if let question {
        QuestionActions(flow: question, connected: connected) { micButton.disabled(!question.question.allowCustomAnswer) }
        if running { stopButton(size: 28).padding(.leading, -Zoom.px(2)) }
      } else {
        micButton
        primaryAction
      }
    }
    .frame(height: Zoom.px(question == nil ? 32 : 28))
    .padding(.top, question == nil ? 0 : Zoom.px(8))
    .padding([.horizontal, .bottom], Zoom.px(9))
  }

  private var micButton: some View {
    WebButton(icon: .mic, label: "Start voice input", variant: .ghost, size: .iconSm) { dictate() }
      .webTooltip("Start voice input", describes: false)
  }

  private func stopButton(size: CGFloat = 32) -> some View {
    Button(action: onStop) {
      RoundedRectangle(cornerRadius: Zoom.px(1.5)).frame(width: Zoom.px(8), height: Zoom.px(8))
    }
    .buttonStyle(ComposerSendStyle(stop: true, size: size))
    .webTooltip("Interrupt", shortcut: Shortcuts.shared.label("thread.stop", when: ["turnRunning"]), describes: false)
    .accessibilityLabel("Stop generation")
  }

  private var attachButton: some View {
    WebMenu(side: .top, align: .start) {
      WebMenuItem("Files…", icon: .file) { pick(folders: false) }
      WebMenuItem("Folder…", icon: .folder) { pick(folders: true) }
      if assist.app?.storesPastedKeys == true { WebMenuItem("Secret…", icon: .keyRound) { addingSecret = true } }
    } label: {
      WebButtonLabel(icon: .paperclip, variant: .ghost, size: .iconSm).offset(y: Zoom.px(1))
    }
    .buttonStyle(.web(.ghost, size: .iconSm))
    .webTooltip("Add to message", describes: false)
    .accessibilityLabel("Add to message")
  }

  @ViewBuilder private func pickerAnchor(_ settings: ComposerSettings) -> some View {
    if let picker {
      WebPopupAnchor(
        kind: .popover, placement: WebPopupPlacement(side: .top, align: .end), takesKeys: true,
        content: AnyView(
          ModelPicker(
            model: picker, runtimeMode: settings.runtimeMode, onRuntimeMode: onRuntimeMode,
            onAddProvider: assist.app?.allows("settings:write") == true ? { addingProvider = true } : nil)),
        configure: { popup in popup.onKey = { picker.key($0) } }, close: { self.picker = nil })
    }
  }

  @discardableResult private func togglePicker(effort: Bool = false, permissions: Bool = false) -> Bool {
    guard picker == nil, let settings else {
      picker = nil
      return true
    }
    let app = assist.app
    let model = ModelPickerModel(
      settings: settings, providers: providers, preferences: app?.serverSettings["providerModelPreferences"] ?? .null,
      favorites: app?.serverSettings["favorites"] ?? .null, select: onModelSelection,
      star: { row, on in
        Task { await app?.updateSettings(SettingsPatch.favorite(provider: row.provider.id, model: row.model.id, on)) }
      }, close: { picker = nil })
    if effort { model.focusEffort() }
    model.permissionsOpen = permissions
    picker = model
    return true
  }

  /// The system's dictation, into the prompt.
  private func dictate() {
    editor.focus()
    NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
  }

  /// ComposerPrimaryActions.tsx: stop while running with nothing typed, else
  /// send, queue or steer. Disabled while the environment is disconnected,
  /// so the prompt stays here until it reconnects.
  @ViewBuilder private var primaryAction: some View {
    if editedMessage != nil {
      Button { send() } label: { Icon(.check, size: 16) }
        .buttonStyle(ComposerSendStyle())
        .disabled(!hasText || !connected)
        .webTooltip("Update queued message", describes: false)
        .accessibilityLabel("Update queued message")
    } else if thread?.queue.isHeld == true, !hasText, images.isEmpty {
      Button { Task { [thread] in await thread?.resumeQueue() } } label: { Icon(.play, size: 16, filled: true) }
        .buttonStyle(ComposerSendStyle())
        .disabled(!connected)
        .webTooltip("Resume thread", describes: false)
        .accessibilityLabel("Resume thread")
    } else if running, !canSend {
      stopButton()
    } else {
      let mode = delivery(alternate: false)
      let label = !connected ? "Environment disconnected"
        : mode == .queue ? "Queue message" : mode == .steer ? "Steer message" : "Submit message"
      Button {
        // ComposerPrimaryActions.tsx: a ⌘-click does the alternate action.
        let event = NSApp.currentEvent
        send(alternate: running && event?.type == .leftMouseUp && event?.modifierFlags.contains(.command) == true)
      } label: {
        switch mode {
        case .queue: Icon(.listPlus, size: 16)
        case .steer: Icon(.cornerUpRight, size: 16)
        default: ComposerSendArrow()
        }
      }
      .buttonStyle(ComposerSendStyle())
      // Two composers can be on screen: ⌘↩ sends from the one being typed in.
      .keyboardShortcut(inSidePane == SideComposerFocus.shared.focused ? KeyboardShortcut(.return) : nil)
      .disabled(!canSend || !connected)
      .accessibilityLabel(label)
      .webTooltip(running && connected ? runningHelp(mode) : label, describes: false)
      .webContextMenu {
        WebMenuSection("While the agent works") {
          WebMenuPicker(
            selection: $followUp,
            options: [WebOption("steer", "Steer the current turn"), WebOption("queue", "Queue the message")])
        }
      }
    }
  }

  // MARK: Sending

  /// composerDispatch.ts `resolveComposerDispatchMode`: idle sends start a
  /// turn; while running the follow-up behavior applies, or its opposite.
  private func delivery(alternate: Bool) -> ThreadCommands.Delivery {
    guard running else { return .auto }
    // Stopping, compacting, or a provider that cannot steer: the message waits its turn.
    if thread?.composer.canSteer == false || thread?.freshSession == true { return .queue }
    let preferred: ThreadCommands.Delivery = followUp == "queue" ? .queue : .steer
    guard alternate else { return preferred }
    return preferred == .queue ? .steer : .queue
  }

  private func runningHelp(_ mode: ThreadCommands.Delivery) -> String {
    if thread?.composer.approvals.isEmpty == false { return "Decline the approval and send this instead" }
    if thread?.composer.canSteer == false { return "Queue message" }
    let alternate = mode == .queue ? "steer" : "queue"
    let shortcut = Shortcuts.shared.label("composer.sendAlternate", when: ["composerFocus", "turnRunning"])
    return "Click to \(mode.rawValue), ⌘-click\(shortcut.map { " or \($0)" } ?? "") to \(alternate)"
  }

  /// ChatComposer.tsx `stashCurrentPrompt`: saves and clears the typed prompt;
  /// with nothing typed it restores a lone saved prompt or opens the list.
  private func stashDraft() {
    Debug.trace("stash shortcut with \(draft.count) characters")
    guard let connection else { return }
    let (text, attached) = (draft, images)
    let prompt = serialized(text)
    guard !prompt.isEmpty || !attached.isEmpty else {
      if stash.entries.count == 1 { restoreStash(stash.entries[0]) } else { open(.stash) }
      return
    }
    Task {
      switch await stash.save(prompt, images: attached, environmentId: environmentId, connection: connection) {
      case .failure(let failure): rejected = failure.message
      case .success(let dropped):
        // What was typed or attached while saving stays.
        if draft == text { draft = "" }
        images.removeAll { image in attached.contains { $0.id == image.id } && !dropped.contains(image.id) }
        rejected = dropped.isEmpty ? nil : "Too large to save with the prompt, so still attached here."
      }
    }
  }

  private var environmentId: String { assist.app?.config["environment"]?["environmentId"]?.string ?? "" }

  private func restoreStash(_ entry: PromptStash.Entry) {
    drawer = nil
    guard let connection else { return }
    Task {
      let restored: PromptStash.Restored
      switch await stash.restore(entry.id, environmentId: environmentId, connection: connection) {
      case .failure(let failure):
        rejected = failure.message
        return
      case .success(let value): restored = value
      }
      images += restored.images
      tokens.merge(restored.tokens) { _, new in new }
      rejected = restored.missing.isEmpty ? nil : "Not saved with this prompt: \(restored.missing.joined(separator: ", "))"
      editor.focus()
      let prompt = restored.prompt
      guard !prompt.isEmpty else { return }
      let current = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      draft = current.isEmpty ? prompt : current + "\n\n" + prompt
    }
  }

  // MARK: Suggestions

  private struct SuggestionKey: Equatable {
    let token: String?
    let sigil: Character?
    let history: String?
  }

  private var suggesting: Bool {
    if drawer == .history { return true }
    guard drawer == nil, let token, "\(token.sigil)\(token.query)" != dismissed else { return false }
    // A finished command with nothing to offer is just text.
    return !suggestions.isEmpty || searching || token.sigil == "@" || token.sigil == "$" || !draft.contains(" ")
  }

  private var emptyText: String {
    if drawer == .history { return "No matching prompts." }
    switch token?.sigil {
    case "@": return searching ? "Searching workspace files..." : "No matching files or folders."
    case "$": return "No skills found. Try / to browse provider commands."
    default: return "No matching command."
    }
  }

  private func open(_ drawer: Drawer) {
    selected = 0
    self.drawer = self.drawer == drawer ? nil : drawer
    if self.drawer != nil { editor.focus() }
  }

  private func key(_ key: ComposerKey) -> Bool {
    if let question {
      if key == .submit { question.advance() }
      return key == .submit
    }
    let stashing = drawer == .stash
    if stashing || suggesting {
      let count = stashing ? stash.entries.count : suggestions.count
      switch key {
      case .down, .up:
        guard count > 0 else { return true }
        selected = (selected + (key == .down ? 1 : count - 1)) % count
        return true
      case .escape:
        if drawer != nil { drawer = nil } else { dismissed = token.map { "\($0.sigil)\($0.query)" } }
        return true
      case .submit, .tab:
        if stashing {
          guard key == .submit, stash.entries.indices.contains(selected) else { return false }
          restoreStash(stash.entries[selected])
          return true
        }
        if let suggestion = suggestions[safe: selected] {
          accept(suggestion)
          return true
        }
      }
    }
    switch key {
    case .submit:
      send()
      return true
    case .tab:
      guard let completion else { return false }
      return editor.replace(NSRange(location: draft.utf16.count, length: 0), with: completion)
    case .up: return recall(1)
    case .down: return recall(-1)
    case .escape:
      guard editedMessage != nil else { return false }
      thread?.editingQueued = nil
      return true
    }
  }

  /// composerCommandKey.ts `navigatePromptHistory`: ↑ in an empty composer brings back what was sent.
  private func recall(_ step: Int) -> Bool {
    let position = recalled.flatMap { threadPrompts[safe: $0] == draft ? $0 : nil }
    guard position != nil || draft.isEmpty else { return false }
    let lines = draft as NSString
    let onEdge = step > 0 ? !lines.substring(to: max(0, min(caret, lines.length))).contains("\n")
      : !lines.substring(from: max(0, min(caret, lines.length))).contains("\n")
    let next = (position ?? -1) + step
    guard caret >= 0, onEdge, next >= -1, next < threadPrompts.count, position != nil || step > 0 else { return false }
    recalled = next < 0 ? nil : next
    draft = next < 0 ? "" : threadPrompts[next]
    return true
  }

  private func accept(_ suggestion: ComposerSuggestion) {
    if drawer == .history {
      drawer = nil
      draft = suggestion.insert
      return
    }
    guard let token else { return }
    if let command = suggestion.command {
      editor.replace(token.range, with: "")
      runMenuCommand(command)
    } else {
      if let serialized = suggestion.serialized { tokens[suggestion.insert] = serialized }
      editor.replace(token.range, with: suggestion.serialized == nil ? suggestion.insert : suggestion.insert + " ")
    }
    suggestions = []
    selected = 0
  }

  private func updateSuggestions() async {
    selected = 0
    if drawer == .history {
      suggestions = ComposerTokens.search(corpus, query: draft, limit: 30).map {
        ComposerSuggestion(id: $0, label: $0.split(whereSeparator: \.isWhitespace).joined(separator: " "), detail: "", insert: $0)
      }
      return
    }
    guard let token else {
      (suggestions, dismissed) = ([], nil)
      return
    }
    if let dismissed, dismissed != "\(token.sigil)\(token.query)" { self.dismissed = nil }
    let query = token.query.lowercased()
    var next: [ComposerSuggestion] = []
    switch token.sigil {
    case "@":
      searching = true
      defer { if !Task.isCancelled { searching = false } }
      try? await Task.sleep(for: .milliseconds(120))
      if Task.isCancelled { return }
      let files = await assist.searchFiles(token.query).map { path in
        let (name, link) = ((path as NSString).lastPathComponent, ComposerReferences.fileLink(path))
        // Two files of one name in a message are told apart by their paths.
        let clashes = tokens["@\(name)"].map { $0 != link } ?? false
        return ComposerSuggestion(
          id: path, label: name, detail: (path as NSString).deletingLastPathComponent, insert: "@" + (clashes ? path : name),
          mark: .file(path), serialized: link)
      }
      next = (assist.app?.mentionSuggestions(token.query, threadId: thread?.threadId) ?? []) + files
    case "$":
      next = (provider?.skills ?? []).filter { query.isEmpty || $0.name.localizedStandardContains(query) }.map {
        ComposerSuggestion(id: $0.name, label: "$\($0.name)", detail: $0.detail, insert: "$\($0.name) ")
      }
    default:
      let own = commandSuggestions
      let shadowed = Set(own.map(\.id))
      next = own.filter { query.isEmpty || $0.id.hasPrefix(query) }
      next += (provider?.commands ?? []).filter { !shadowed.contains($0.name) }.filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }.map {
        ComposerSuggestion(id: $0.name, label: "/\($0.name)", detail: $0.detail, insert: "/\($0.name) ")
      }
    }
    if Task.isCancelled { return }
    suggestions = Array(next.prefix(200))
  }

  // MARK: Attachments

  private func add(_ url: URL) {
    if let image = ImageDraft(url: url) {
      images.append(image)
      rejected = nil
    } else {
      rejected = "\(url.lastPathComponent) is too large (images ≤10 MB, files ≤50 MB)"
    }
  }

  private func pick(folders: Bool) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    (panel.canChooseFiles, panel.canChooseDirectories) = (!folders, folders)
    guard panel.runModal() == .OK else { return }
    for url in panel.urls {
      if folders { insert(chip: "@\(url.lastPathComponent)", serialized: ComposerReferences.fileLink(url.path + "/")) } else { add(url) }
    }
  }

  /// Images and files on the clipboard or in a drop become attachments; text goes in as text.
  private func attach(_ board: NSPasteboard) -> Bool {
    if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    {
      urls.forEach(add)
      return true
    }
    if assist.app?.storesPastedKeys == true, let text = board.string(forType: .string),
      let found = PastedSecret.detectAll(text)
    {
      hold(found.secrets)
      if !found.rest.isEmpty { insert(found.rest, spaced: false) }
      return true
    }
    // As on the web, an image wins over the text beside it (a browser's or
    // Slack's "Copy Image" adds its URL). A document app's copy carries rich
    // text too, and its picture of the selection is not what the user meant.
    let document = board.types?.contains { $0 == .rtf || $0 == .rtfd } == true && board.string(forType: .string) != nil
    guard !document else { return false }
    let png =
      board.data(forType: .png)
      ?? [.tiff, NSPasteboard.PasteboardType("public.jpeg")].lazy.compactMap { board.data(forType: $0) }.first
      .flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    guard let png else { return false }
    images.append(ImageDraft(name: "Pasted image.png", mimeType: "image/png", data: png))
    return true
  }

  // MARK: Draft

  /// Puts text at the caret, or at the end while the prompt is not being typed in.
  private func insert(_ text: String, spaced: Bool = true) {
    if let value = PastedSecret.detect(text)?.value { allowed.insert(value) }
    let place = editor.view.map(\.selectedRange) ?? NSRange(location: draft.utf16.count, length: 0)
    let before = (draft as NSString).substring(to: min(place.location, draft.utf16.count))
    let gap = !spaced || before.isEmpty || before.last?.isWhitespace == true ? "" : " "
    if !editor.replace(place, with: gap + text) { draft += gap + text }
    editor.focus()
  }

  private func insert(chip token: String, serialized: String) {
    var name = token
    while let known = tokens[name], known != serialized { name += "′" }
    tokens[name] = serialized
    insert(name + " ")
  }

  private func keepDraft() {
    guard let draftKey, parked == nil else { return }
    ComposerDrafts.keep(
      ComposerDrafts.Draft(text: draft, images: images, tokens: tokens, keys: keys, allowed: allowed), for: draftKey)
  }

  private func restoreDraft() {
    guard let draftKey, draft.isEmpty, images.isEmpty, keys.isEmpty, let kept = ComposerDrafts.draft(for: draftKey) else { return }
    (images, tokens, keys, allowed) = (kept.images, kept.tokens, kept.keys, kept.allowed)
    draft = kept.text
  }

  private var editedMessage: QueueState.Queued? {
    thread.flatMap { thread in thread.queue.queued.first { $0.runId == thread.editingQueued } }
  }

  /// useQueuedRunEdit.ts: a queued message is edited here while the prompt waits; ending the edit brings the prompt back.
  private func editQueued(_ runId: String?) {
    if let parked { (draft, images, tokens) = parked }
    parked = nil
    guard runId != nil, let entry = editedMessage else { return }
    parked = (draft, images, tokens)
    (draft, images, drawer) = (entry.text, [], nil)
    editor.focus()
  }

  private func saveQueued(_ entry: QueueState.Queued) {
    let text = serialized(draft)
    thread?.editingQueued = nil
    guard text != entry.text else { return }
    Task { [thread] in await thread?.editQueued(entry.runId, text: text) }
  }

  private func takeInbox() {
    guard !inSidePane, let inbox = ComposerInbox.take() else { return }
    images += inbox.images
    if let text = inbox.text { draft = text }
    if let more = inbox.insertion {
      let gap = draft.isEmpty || draft.last?.isWhitespace == true ? "" : more.contains("\n") ? "\n\n" : " "
      draft += gap + more
    }
    editor.focus()
  }

  /// Clears the composer at once, and puts the prompt back if the send fails
  /// (ChatView.tsx restores the draft the same way).
  /// False when no message left, because the composer kept it or ran it itself.
  @discardableResult private func send(alternate: Bool = false) -> Bool {
    if !keys.isEmpty { rejected = "Secure the pasted key, or remove it, before sending." }
    if let editedMessage, hasText, connected {
      saveQueued(editedMessage)
      return true
    }
    guard canSend, connected, !runDraftCommand() else { return false }
    let mode = delivery(alternate: alternate)
    submit { text, attached in await onSend(text, attached, mode) }
    return true
  }

  private func submit(_ action: @escaping (String, [ImageDraft]) async -> Bool) {
    let (text, attached) = (draft, images)
    (draft, images, rejected, drawer) = ("", [], nil, nil)
    let prompt = serialized(text)
    Task { [life, stash, connection, environmentId] in
      guard !(await action(prompt, attached)) else {
        // A saved key's file belongs to the thread this went to.
        tokens = tokens.filter { !($0.key.hasPrefix("[") && text.contains($0.key)) }
        return
      }
      // The composer is gone, so the prompt goes where it can be found again.
      guard life.mounted else {
        if let connection { _ = await stash.save(prompt, images: attached, environmentId: environmentId, connection: connection) }
        return
      }
      let current = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      draft = current.isEmpty ? text : text + "\n\n" + draft
      images = attached + images
    }
  }

  private func serialized(_ text: String) -> String {
    ComposerReferences.expand(text, tokens: tokens).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: Commands

  private var hasFreshSessions: Bool {
    thread?.composer.hasMessages == true && assist.app?.capabilities["freshContext"]?.bool == true
  }

  /// composerCommandItems: the commands this client runs. A provider's own
  /// `/clear` stays where the server has no fresh sessions.
  private var commandSuggestions: [ComposerSuggestion] {
    var items = [ComposerSuggestion(id: "model", label: "/model", detail: "Switch response model for this thread", insert: "", command: "model")]
    if assist.app?.storesPastedKeys == true {
      items.append(ComposerSuggestion(id: "secret", label: "/secret", detail: "Add a key or password, kept out of chat", insert: "", command: "secret"))
    }
    if thread?.canSideChat == true {
      items.append(ComposerSuggestion(id: "side", label: "/side", detail: "Ask a side question in a new side chat", insert: "/side "))
      items.append(ComposerSuggestion(id: "btw", label: "/btw", detail: "Same as /side", insert: "/btw "))
    }
    if thread?.composer.forkRunId != nil {
      items.append(ComposerSuggestion(id: "fork", label: "/fork", detail: "Fork from the last response", insert: "", command: "fork"))
    }
    if hasFreshSessions {
      items.append(ComposerSuggestion(
        id: "clear", label: "/clear", detail: "Start a fresh session; earlier messages stay visible", insert: "", command: "clear"))
    }
    return items
  }

  private func runMenuCommand(_ command: String) {
    switch command {
    case "model": togglePicker()
    case "secret": addingSecret = true
    case "fork": Task { [thread] in await thread?.forkLastResponse() }
    case "clear": thread?.freshSession = true
    default: break
    }
  }

  /// A draft that is one of the composer's own commands. False sends it as a message.
  private func runDraftCommand() -> Bool {
    guard images.isEmpty, let command = ComposerCommand.parse(draft) else { return false }
    rejected = nil
    switch command {
    case .clear:
      guard hasFreshSessions else { return false }
      draft = ""
      thread?.freshSession = true
    case .fork:
      guard let thread else { return false }
      if thread.composer.forkRunId != nil { draft = "" }
      Task { await thread.forkLastResponse() }
    case .side(let prompt):
      guard assist.app?.capabilities["sideChats"]?.bool == true else { return false }
      guard let thread, thread.composer.hasMessages else {
        rejected = "Send a message before starting a side chat."
        return true
      }
      guard thread.canSideChat else {
        rejected =
          thread.details.isSideChat ? "Side chats cannot start side chats."
          : thread.extras.isSubagent ? "Subagent threads cannot start side chats." : "This connection cannot start side chats."
        return true
      }
      let text = draft
      draft = ""
      Task { if !(await thread.openSideChat(asking: ComposerReferences.expand(prompt, tokens: tokens))), draft.isEmpty { draft = text } }
    case .shell(let shell):
      guard thread != nil else {
        rejected = "Commands run in a thread. Send a message first, then try again."
        return true
      }
      guard assist.app?.allows("terminal:operate") != false, assist.app?.allows("orchestration:operate") != false else {
        rejected = "This connection cannot run commands on this environment."
        return true
      }
      guard shell.utf16.count <= ComposerCommand.shellMaxLength else {
        rejected = "This command is too long. Put it in a script and run that."
        return true
      }
      return false
    }
    return true
  }

  // MARK: Keys

  /// Names the draft already refers to, saved or typed.
  private var secretNames: [String] {
    PastedSecret.references(in: serialized(draft)).map(\.name)
  }

  /// Keys that reached the draft without ⌘V (the Edit menu, a drop) come out again.
  private func catchPastedKeys(_ old: String, _ new: String) {
    guard new.utf16.count - old.utf16.count >= PastedSecret.minimumInsert, assist.app?.storesPastedKeys == true else { return }
    let prefix = new.commonPrefix(with: old)
    var inserted = new.dropFirst(prefix.count)
    let tail = String(old.dropFirst(prefix.count).reversed()).commonPrefix(with: String(inserted.reversed()))
    inserted = inserted.dropLast(tail.count)
    guard let found = PastedSecret.detectAll(String(inserted)), !found.secrets.contains(where: { allowed.contains($0.value) })
    else { return }
    hold(found.secrets)
    draft = prefix + found.rest + String(tail.reversed())
  }

  private func hold(_ found: [PastedSecret.Found]) {
    for secret in found where !keys.contains(where: { $0.value == secret.value }) {
      let name = PastedSecret.uniqueName(secret.name, taken: Set(secretNames + keys.map(\.name)))
      keys.append(PastedKey(value: secret.value, name: name, original: secret.text))
    }
  }

  private func secureKeys() {
    securing = true
    Task {
      if !(await secure(keys)) { rejected = "Could not secure all keys. Try again." }
      securing = false
    }
  }

  private func secure(_ pending: [PastedKey]) async -> Bool {
    for key in pending {
      guard await addSecret(name: key.name, value: key.value) == nil else { return false }
      keys.removeAll { $0.id == key.id }
    }
    return true
  }

  /// Saves the key at once and puts its reference, shown as `[NAME]`, in the draft.
  private func addSecret(name: String, value: String) async -> String? {
    guard let app = assist.app else { return "Not connected." }
    do {
      let file = try await app.storeSecret(value, threadId: thread?.threadId ?? app.draftThreadId)
      insert(chip: "[\(name)]", serialized: PastedSecret.reference(name: name, file: file))
      return nil
    } catch {
      return "Could not save the key: \(SendFailure.describe(error))"
    }
  }

  private func runScriptedSurface() {
    switch AppModel.scriptedComposer {
    case "addSecret": addingSecret = true
    case "addProvider": addingProvider = true
    case "pasteKey": hold(PastedSecret.detectAll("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")?.secrets ?? [])
    default: break
    }
  }

  private func stepEffort(_ direction: Int) -> Bool {
    guard let selection = settings?.steppingReasoning(direction, in: providers) else { return false }
    onModelSelection(selection)
    return true
  }

  /// ChatView.tsx and composer-logic.ts commands.
  private var handlers: [String: () -> Bool] {
    [
      "composer.stash": {
        stashDraft()
        return true
      },
      "composer.searchPromptHistory": {
        open(.history)
        return true
      },
      "modelPicker.toggle": { togglePicker() },
      "composer.effort": { togglePicker(effort: true) },
      // The palette's "Add a secret to the message" and plan mode; no key is bound to them.
      "composer.addSecret": {
        guard assist.app?.storesPastedKeys == true else { return false }
        addingSecret = true
        return true
      },
      "composer.togglePlan": {
        guard let settings else { return false }
        onInteractionMode(settings.interactionMode == "plan" ? "default" : "plan")
        return true
      },
      "composer.increaseEffort": { stepEffort(1) },
      "composer.decreaseEffort": { stepEffort(-1) },
      "composer.mode": {
        guard let settings else { return false }
        if let defaultRuntimeMode, settings.runtimeMode != defaultRuntimeMode {
          permissionsOpen.toggle()
          return true
        }
        return togglePicker(permissions: true)
      },
      // The opposite of the follow-up behavior: steer when Enter queues.
      "composer.sendAlternate": {
        guard running, canSend, connected else { return false }
        send(alternate: true)
        return true
      },
      "composer.sendAndNewThread": {
        guard canSend, connected else { return false }
        if send() { Shortcuts.shared.run("chat.newLocal") }
        return true
      },
      "composer.sendAndNextThread": {
        guard thread != nil, canSend, connected else { return false }
        if send() { Shortcuts.shared.run("thread.next") }
        return true
      },
      "composer.sendBackground": {
        guard canSend, connected, let onSendBackground, !runDraftCommand() else { return false }
        submit(onSendBackground)
        return true
      },
    ]
  }
}
