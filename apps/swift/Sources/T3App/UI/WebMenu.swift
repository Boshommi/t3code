import AppKit
import SwiftUI

// MARK: - Content

/// One row of a menu. Build them with `WebMenuItem`, `WebMenuDivider`, `WebMenuSection`, `WebMenuToggle`,
/// `WebMenuPicker`, `WebMenuSub` and `WebMenuCustom`.
struct WebMenuEntry {
  enum Kind { case item, divider, label, custom }
  enum Mark: Equatable { case none, check(Bool), trailingCheck(Bool), toggle(Bool), selected(Bool) }

  var kind = Kind.item
  var title = ""
  var icon: Lucide?
  var iconColor: Color?
  /// Replaces the icon: a provider's logo, an avatar, a colored dot.
  var image: AnyView?
  var shortcut: String?
  var detail: String?
  var description: String?
  /// A faint word at the row's end, as branch pickers have.
  var badge: String?
  var destructive = false
  var disabled = false
  var mark = Mark.none
  /// Leaves the menu open, as toggles do.
  var staysOpen = false
  var action: @MainActor () -> Void = {}
  var submenu: (@MainActor () -> [WebMenuEntry])?
  var submenuSearch: (@MainActor () -> WebMenuSearch)?
  /// A small check at the end of the chosen row.
  var showsCheck = false
  /// Muted text right after the title.
  var suffix = ""
  /// The detail in `text-xs`, cut at 128 px.
  var smallDetail = false
  var detailColor: Color?
  var custom: AnyView?
  /// At the row's end, as the shortcuts of a command.
  var trailing: AnyView?
  /// The title's own font at a size, as the font picker shows.
  var titleFont: ((CGFloat) -> Font)?

  fileprivate var selectable: Bool { kind == .item && !disabled }
}

@MainActor protocol WebMenuContent {
  var entries: [WebMenuEntry] { get }
}

@resultBuilder @MainActor enum WebMenuBuilder {
  static func buildExpression(_ content: some WebMenuContent) -> [WebMenuEntry] { content.entries }
  static func buildExpression(_ entries: [WebMenuEntry]) -> [WebMenuEntry] { entries }
  static func buildBlock(_ parts: [WebMenuEntry]...) -> [WebMenuEntry] { parts.flatMap { $0 } }
  static func buildOptional(_ part: [WebMenuEntry]?) -> [WebMenuEntry] { part ?? [] }
  static func buildEither(first: [WebMenuEntry]) -> [WebMenuEntry] { first }
  static func buildEither(second: [WebMenuEntry]) -> [WebMenuEntry] { second }
  static func buildArray(_ parts: [[WebMenuEntry]]) -> [WebMenuEntry] { parts.flatMap { $0 } }
  static func buildLimitedAvailability(_ part: [WebMenuEntry]) -> [WebMenuEntry] { part }
}

/// `MenuItem`, with `MenuShortcut` and `MenuItemDetail`.
struct WebMenuItem: WebMenuContent {
  private var entry: WebMenuEntry

  init(
    _ title: String, icon: Lucide? = nil, iconColor: Color? = nil, shortcut: String? = nil, detail: String? = nil,
    description: String? = nil, badge: String? = nil, role: ButtonRole? = nil, selected: Bool = false, disabled: Bool = false,
    staysOpen: Bool = false, action: @escaping @MainActor () -> Void
  ) {
    entry = WebMenuEntry(
      title: title, icon: icon, iconColor: iconColor, shortcut: shortcut, detail: detail, description: description,
      badge: badge, destructive: role == .destructive, disabled: disabled, mark: selected ? .selected(true) : .none,
      staysOpen: staysOpen, action: action)
  }

  /// Puts any small view in the icon's place.
  func image(@ViewBuilder _ image: () -> some View) -> WebMenuItem {
    var item = self
    item.entry.image = AnyView(image())
    return item
  }

  var entries: [WebMenuEntry] { [entry] }
}

/// `MenuSeparator`. One that would come first, last or twice in a row is left out.
struct WebMenuDivider: WebMenuContent {
  var entries: [WebMenuEntry] { [WebMenuEntry(kind: .divider)] }
}

/// `MenuGroupLabel`.
struct WebMenuLabel: WebMenuContent {
  let title: String

  init(_ title: String) { self.title = title }

  var entries: [WebMenuEntry] { [WebMenuEntry(kind: .label, title: title)] }
}

/// `MenuGroup` with its label.
struct WebMenuSection: WebMenuContent {
  let entries: [WebMenuEntry]

  init(_ title: String, @WebMenuBuilder content: () -> [WebMenuEntry]) {
    let content = content()
    entries = content.isEmpty ? [] : [WebMenuEntry(kind: .label, title: title)] + content
  }
}

/// `MenuCheckboxItem`. The menu stays open.
struct WebMenuToggle: WebMenuContent {
  enum Style { case check, trailingCheck, `switch` }
  let entries: [WebMenuEntry]

  init(_ title: String, icon: Lucide? = nil, isOn: Binding<Bool>, style: Style = .check, disabled: Bool = false) {
    let on = isOn.wrappedValue
    let mark: WebMenuEntry.Mark =
      switch style {
      case .check: .check(on)
      case .trailingCheck: .trailingCheck(on)
      case .switch: .toggle(on)
      }
    entries = [
      WebMenuEntry(title: title, icon: icon, disabled: disabled, mark: mark, staysOpen: true) { isOn.wrappedValue.toggle() }
    ]
  }
}

/// `MenuRadioGroup`: one of several, the chosen row filled. Closes the menu unless `staysOpen`.
struct WebMenuPicker<Value: Hashable>: WebMenuContent {
  let entries: [WebMenuEntry]

  /// `brightIcons`: the small icons in the text's colour that filter and sort menus have. `checks` also marks the choice.
  init(selection: Binding<Value>, options: [WebOption<Value>], staysOpen: Bool = false, brightIcons: Bool = false, checks: Bool = false) {
    entries = options.map { option in
      var entry = WebMenuEntry(
        title: option.title, icon: option.icon, detail: option.detail, description: option.description,
        disabled: option.disabled, mark: .selected(option.value == selection.wrappedValue), staysOpen: staysOpen
      ) { selection.wrappedValue = option.value }
      if brightIcons, let icon = option.icon { entry.image = AnyView(Icon(icon, size: 14).foregroundStyle(Theme.foreground)) }
      entry.showsCheck = checks
      return entry
    }
  }
}

/// `MenuSub`.
struct WebMenuSub: WebMenuContent {
  private var entry: WebMenuEntry

  init(
    _ title: String, icon: Lucide? = nil, detail: String? = nil, smallDetail: Bool = false, disabled: Bool = false,
    search: (@MainActor () -> WebMenuSearch)? = nil, @WebMenuBuilder content: @escaping @MainActor () -> [WebMenuEntry]
  ) {
    entry = WebMenuEntry(title: title, icon: icon, detail: detail, disabled: disabled, submenu: content)
    (entry.submenuSearch, entry.smallDetail) = (search, smallDetail)
  }

  func image(@ViewBuilder _ image: () -> some View) -> WebMenuSub {
    var item = self
    item.entry.image = AnyView(image())
    return item
  }

  var entries: [WebMenuEntry] { [entry] }
}

/// Any view inside a menu, with its own controls. `\.webDismiss` closes the menu.
struct WebMenuCustom: WebMenuContent {
  let entries: [WebMenuEntry]

  init(@ViewBuilder content: () -> some View) {
    entries = [WebMenuEntry(kind: .custom, custom: AnyView(content()))]
  }
}

// MARK: - Menu

/// `menu.tsx`, with the shape of SwiftUI's `Menu`:
/// `WebMenu { WebMenuItem("Rename", icon: .pencil) { … } } label: { WebButtonLabel(icon: .ellipsis) }.buttonStyle(.web(.ghost, size: .iconSm))`.
/// The button style around it styles the trigger. The content is built when the menu opens, and again while it is open.
struct WebMenu<Label: View>: View {
  private let placement: WebPopupPlacement
  private let options: WebMenuOptions
  private let external: Binding<Bool>?
  private let content: @MainActor () -> [WebMenuEntry]
  private let label: Label
  @State private var isOpen = false
  @State private var press = WebMenuPress()

  init(
    side: WebSide = .bottom, align: WebAlign = .center, minWidth: CGFloat = 160, isOpen: Binding<Bool>? = nil,
    @WebMenuBuilder content: @escaping @MainActor () -> [WebMenuEntry], @ViewBuilder label: () -> Label
  ) {
    self.init(
      placement: WebPopupPlacement(side: side, align: align), options: WebMenuOptions(minWidth: minWidth), isOpen: isOpen,
      content: content, label: label)
  }

  init(
    placement: WebPopupPlacement, options: WebMenuOptions, isOpen: Binding<Bool>? = nil,
    content: @escaping @MainActor () -> [WebMenuEntry], @ViewBuilder label: () -> Label
  ) {
    (self.placement, self.options, external, self.content) = (placement, options, isOpen, content)
    self.label = label()
  }

  var body: some View {
    let open = external ?? $isOpen
    // Opens on the press, like the web; the click that ends it would otherwise open the menu again.
    Button {
      if press.opened { press.opened = false } else { open.wrappedValue = true }
    } label: {
      label
    }
    .environment(\.webPopupOpen, open.wrappedValue)
    .simultaneousGesture(
      DragGesture(minimumDistance: 0)
        .onChanged { _ in
          guard !press.down else { return }
          press.down = true
          press.opened = !open.wrappedValue
          open.wrappedValue = true
        }
        .onEnded { _ in
          press.down = false
          // After the button's action, which comes with the same event.
          DispatchQueue.main.async { press.opened = false }
        }
    )
    .webMenu(isOpen: open, placement: placement, options: options, content: content)
    .accessibilityAddTraits(.isButton)
    .accessibilityHint(open.wrappedValue ? "" : "Opens a menu")
  }
}

private final class WebMenuPress {
  var down = false
  var opened = false
}

struct WebMenuOptions {
  /// Of the whole popup.
  var minWidth: CGFloat = 160
  var maxWidth: CGFloat?
  var width: CGFloat?
  var matchesAnchor = false
  var style = WebMenuStyle.menu
  var search: WebMenuSearch?
  /// Read again whenever the rows are, for a submenu.
  var liveSearch: (@MainActor () -> WebMenuSearch)?
  /// Limits the popup to 368 px, as comboboxes are.
  var maxHeight: CGFloat?
  /// Around the rows.
  var inset = CGSize(width: 4, height: 4)
  /// Stays under the scrolling rows.
  var footer: AnyView?
}

enum WebMenuStyle { case menu, context, combobox }

/// The search field over a menu's rows.
struct WebMenuSearch {
  var placeholder = "Search"
  var empty = "No results found."
  /// Yours to filter by. Without it the rows whose title contains the text are shown.
  var query: Binding<String>?
  var busy = false
}

extension View {
  /// Opens a menu beside the view while `isOpen` is set.
  func webMenu(
    isOpen: Binding<Bool>, placement: WebPopupPlacement = WebPopupPlacement(), options: WebMenuOptions = WebMenuOptions(),
    content: @escaping @MainActor () -> [WebMenuEntry]
  ) -> some View {
    background {
      if isOpen.wrappedValue {
        WebMenuHost(placement: placement, options: options, content: content) { isOpen.wrappedValue = false }
      }
    }
  }

  /// The menu a right click, a Control-click or VoiceOver's "show menu" opens (`contextMenuFallback.ts`).
  func webContextMenu(@WebMenuBuilder _ content: @escaping @MainActor () -> [WebMenuEntry]) -> some View {
    modifier(WebContextMenu(content: content))
  }
}

private struct WebContextMenu: ViewModifier {
  let content: @MainActor () -> [WebMenuEntry]
  @State private var point: CGPoint?

  func body(content view: Content) -> some View {
    view
      .overlay {
        WebRightClick { point = $0 }.accessibilityHidden(true)
        if let point {
          WebMenuHost(
            placement: WebPopupPlacement(align: .start, offset: 0, margin: 4),
            options: WebMenuOptions(minWidth: 128, maxWidth: 384, style: .context), point: point, content: content
          ) { self.point = nil }
        }
      }
      .accessibilityAction(.showMenu) { point = CGPoint(x: 8, y: 8) }
  }
}

/// Takes only the clicks that open a context menu; the rest reach the view under it.
private struct WebRightClick: NSViewRepresentable {
  let open: (CGPoint) -> Void

  func makeNSView(context: Context) -> ClickView { ClickView() }
  func updateNSView(_ view: ClickView, context: Context) { view.open = open }

  final class ClickView: NSView {
    var open: ((CGPoint) -> Void)?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent else { return nil }
      let opens = event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control)
      return opens ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) { rightMouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { open?(convert(event.locationInWindow, from: nil)) }
  }
}

private struct WebMenuHost: View {
  let placement: WebPopupPlacement
  let options: WebMenuOptions
  var point: CGPoint?
  let content: @MainActor () -> [WebMenuEntry]
  let close: () -> Void
  @State private var model = WebMenuModel()

  var body: some View {
    WebPopupAnchor(
      kind: .menu, placement: placement, takesKeys: options.search != nil, point: point,
      content: AnyView(WebMenuList(model: model, options: options, content: content)),
      configure: { popup in
        model.attach(popup)
        if options.style != .combobox, let event = NSApp.currentEvent, event.type == .keyDown { model.move(.first) }
      }, close: close)
  }
}

// MARK: - Behavior

/// What is highlighted and open in one level of a menu.
@MainActor @Observable final class WebMenuModel {
  enum Move { case first, last, next, previous }

  fileprivate(set) var highlighted: Int?
  fileprivate(set) var openSub: Int?
  /// Bumped after an action that leaves the menu open, to build its rows again.
  fileprivate(set) var version = 0
  fileprivate var query = ""
  @ObservationIgnored fileprivate var entries: [WebMenuEntry] = []
  @ObservationIgnored fileprivate var frames: [Int: CGRect] = [:]
  @ObservationIgnored fileprivate var scroll: ((Int) -> Void)?
  @ObservationIgnored fileprivate weak var rows: NSView?
  @ObservationIgnored private weak var popup: WebPopup?
  @ObservationIgnored private weak var parent: WebMenuModel?
  @ObservationIgnored private var child: WebPopup?
  @ObservationIgnored private var childModel: WebMenuModel?
  @ObservationIgnored private var pending: DispatchWorkItem?
  @ObservationIgnored private var lastPoint = CGPoint.zero
  @ObservationIgnored private var typed = ""
  @ObservationIgnored private var typedAt = Date.distantPast
  @ObservationIgnored fileprivate var environment = EnvironmentValues()
  @ObservationIgnored fileprivate var options = WebMenuOptions()

  func attach(_ popup: WebPopup) {
    self.popup = popup
    let started = Date()
    popup.onKey = { [weak self] in self?.key($0) ?? false }
    popup.onDrag = { [weak self] point, ended in
      guard let self, let index = index(at: point) else { return }
      hover(index, at: point)
      // A plain click also ends here when the menu opened under the pointer.
      if ended, Date().timeIntervalSince(started) > 0.2 { activate(index) }
    }
  }

  func closeAll() {
    if let parent { parent.closeAll() } else { popup?.close() }
  }

  // MARK: Pointer

  /// The row under a screen point.
  private func index(at point: CGPoint) -> Int? {
    guard let rows, let window = rows.window, popup?.contains(point) == true else { return nil }
    return index(in: rows.convert(window.convertPoint(fromScreen: point), from: nil))
  }

  fileprivate func index(in point: CGPoint) -> Int? { frames.first { $0.value.contains(point) }?.key }

  fileprivate func hover(_ index: Int?, at point: CGPoint) {
    // Crossing other rows on the way to the open submenu leaves it open for a moment.
    let toward = abs(point.x - lastPoint.x) > abs(point.y - lastPoint.y) / 2 && point.x != lastPoint.x
    lastPoint = point
    if let openSub, index != openSub {
      if toward {
        schedule(after: 0.25) { [weak self] in
          guard let self, let child, !child.contains(NSEvent.mouseLocation) else { return }
          closeSub()
          highlight(index)
        }
        return
      }
      schedule(after: 0.1) { [weak self] in self?.closeSub() }
    }
    guard index != highlighted else { return }
    highlight(index)
    if let index, index != openSub, entries.indices.contains(index), entries[index].submenu != nil, !entries[index].disabled {
      schedule(after: 0.1) { [weak self] in self?.openSub(index) }
    }
  }

  fileprivate func leave() {
    if openSub == nil {
      pending?.cancel()
      highlighted = nil
    }
  }

  private func highlight(_ index: Int?) {
    highlighted = index.flatMap { entries.indices.contains($0) && entries[$0].selectable ? $0 : nil }
  }

  private func schedule(after delay: Double, _ work: @escaping () -> Void) {
    pending?.cancel()
    let item = DispatchWorkItem(block: work)
    pending = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
  }

  // MARK: Actions

  func activate(_ index: Int) {
    guard entries.indices.contains(index), entries[index].selectable else { return }
    let entry = entries[index]
    if entry.submenu != nil, entry.shortcut == nil {
      highlighted = index
      openSub(index)
    } else if entry.staysOpen {
      entry.action()
      rebuild()
    } else {
      closeAll()
      // The action may open a dialog or move the focus, which must come after the menu gave it back.
      DispatchQueue.main.async { entry.action() }
    }
  }

  private func rebuild() {
    version += 1
    parent?.rebuild()
  }

  private func openSub(_ index: Int, first: Bool = false) {
    guard openSub != index, entries.indices.contains(index), let submenu = entries[index].submenu, let window = popup?.panel else { return }
    closeSub()
    let model = WebMenuModel()
    model.parent = self
    model.entries = submenu()
    var options = options
    options.liveSearch = entries[index].submenuSearch
    options.search = options.liveSearch?()
    if options.style == .combobox { options.style = .menu }
    (options.width, options.maxHeight, options.matchesAnchor) = (nil, nil, false)
    if options.search != nil { options.minWidth = max(options.minWidth, 209) }
    let context = options.style == .context
    let popup = WebPopup(
      kind: .menu,
      placement: WebPopupPlacement(
        side: .trailing, align: .start, offset: context ? 4 : 0, alignOffset: context ? 0 : -5, margin: context ? 4 : 5),
      parent: window, takesKeys: options.search != nil,
      content: AnyView(WebMenuList(model: model, options: options, content: submenu)), environment: environment,
      anchor: { [weak self] in
        guard let self, let rows, let window = rows.window, let frame = frames[index] else { return nil }
        return window.convertToScreen(rows.convert(frame, to: nil))
      },
      onClose: { [weak self] in
        self?.openSub = nil
        self?.child = nil
        self?.childModel = nil
      })
    model.attach(popup)
    (child, childModel, openSub) = (popup, model, index)
    if first { DispatchQueue.main.async { model.move(.first) } }
  }

  private func closeSub() { child?.close() }

  // MARK: Keyboard

  func move(_ move: Move) {
    let selectable = entries.indices.filter { entries[$0].selectable }
    guard let first = selectable.first, let last = selectable.last else { return }
    let next =
      switch move {
      case .first: first
      case .last: last
      case .next: highlighted.flatMap { current in selectable.first { $0 > current } } ?? first
      case .previous: highlighted.flatMap { current in selectable.last { $0 < current } } ?? last
      }
    focus(next)
  }

  /// After a search, so that Return picks the best match.
  fileprivate func highlightFirst() { highlighted = query.isEmpty && options.search?.query?.wrappedValue.isEmpty != false ? nil : entries.firstIndex(where: \.selectable) }

  private func focus(_ index: Int) {
    pending?.cancel()
    highlighted = index
    scroll?(index)
    let entry = entries[index]
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: [entry.title, entry.detail].compactMap { $0 }.joined(separator: ", "), .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  private func key(_ event: NSEvent) -> Bool {
    let searching = options.search != nil
    switch event.keyCode {
    case 125: move(.next)
    case 126: move(.previous)
    case 115 where !searching: move(.first)
    case 119 where !searching: move(.last)
    case 124 where !searching:
      if let highlighted, entries[highlighted].submenu != nil { openSub(highlighted, first: true) }
    case 123 where !searching:
      if parent != nil { popup?.close() }
    case 36, 76: if let highlighted { activate(highlighted) }
    case 49 where !searching && Date().timeIntervalSince(typedAt) > 0.75: if let highlighted { activate(highlighted) }
    case 48: closeAll()
    case 53: return false
    default:
      if searching { return false }
      type(event)
    }
    return true
  }

  /// Letters typed within a moment of each other look for the row that starts with them.
  private func type(_ event: NSEvent) {
    guard let text = event.charactersIgnoringModifiers?.lowercased(), !text.isEmpty,
      event.modifierFlags.isDisjoint(with: [.command, .control])
    else { return }
    // A row whose shortcut is one letter opens with it.
    if options.search == nil, let index = entries.firstIndex(where: { $0.selectable && $0.shortcut?.lowercased() == text }) {
      closeAll()
      let action = entries[index].action
      return DispatchQueue.main.async { action() }
    }
    typed = Date().timeIntervalSince(typedAt) > 0.75 ? text : typed + text
    typedAt = Date()
    let start = (highlighted ?? -1) + (typed.count == 1 ? 1 : 0)
    let order = entries.indices.map { ($0 + max(0, start)) % entries.count }
    if let match = order.first(where: { entries[$0].selectable && entries[$0].title.lowercased().hasPrefix(typed) }) { focus(match) }
  }

  // MARK: Scripted runs

  /// Picks the first row with this title in the open menus, for `menuitem:` steps.
  static func pick(_ title: String) -> Bool? {
    guard let popup = WebPopup.open.last(where: { $0.kind == .menu }), let model = popups.object(forKey: popup.panel) else { return nil }
    Debug.trace("menu items: \(model.entries.filter { $0.kind == .item }.map(\.title))")
    func find(_ entries: [WebMenuEntry]) -> WebMenuEntry? {
      for entry in entries where entry.kind == .item {
        if entry.title == title || entry.title.localizedCaseInsensitiveContains(title) { return entry }
        if let sub = entry.submenu, let found = find(sub()) { return found }
      }
      return nil
    }
    guard let entry = find(model.entries) else { return false }
    if !entry.staysOpen { model.closeAll() }
    entry.action()
    return true
  }

  fileprivate static let popups = NSMapTable<NSPanel, WebMenuModel>.weakToWeakObjects()
  fileprivate func register() { if let popup { Self.popups.setObject(self, forKey: popup.panel) } }
}

// MARK: - Rows

private struct WebMenuList: View {
  let model: WebMenuModel
  let options: WebMenuOptions
  let content: @MainActor () -> [WebMenuEntry]
  @Environment(\.webPopupSpace) private var space
  @Environment(\.self) private var environment

  var body: some View {
    let _ = model.version
    let entries = shown
    let _ = prepare(entries)
    let limit = min(space.maxHeight, options.maxHeight.map(Zoom.px) ?? .infinity)
    let width = options.width.map { Zoom.px($0) - 2 }
    let least = max(options.matchesAnchor ? space.anchorWidth : 0, Zoom.px(options.minWidth)) - 2
    VStack(alignment: .leading, spacing: 0) {
      if let search = options.liveSearch?() ?? options.search { WebMenuSearchRow(search: search, roomy: options.style == .combobox || options.liveSearch != nil, query: query) }
      if entries.isEmpty, let search = options.liveSearch?() ?? options.search {
        Text(search.empty).textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          .padding(Zoom.px(8)).frame(maxWidth: .infinity)
      } else {
        WebHugHeight(limit: limit - 2 - searchHeight) {
          ScrollViewReader { reader in
            ScrollView(.vertical) {
              rows(entries)
                .padding(.horizontal, Zoom.px(options.inset.width)).padding(.vertical, Zoom.px(options.inset.height))
                .coordinateSpace(.named(WebMenuTracker.space))
                .overlay { WebMenuTracker(model: model) }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
              model.scroll = { reader.scrollTo($0) }
              if let chosen = entries.firstIndex(where: { $0.mark == .selected(true) }), chosen > 8 {
                reader.scrollTo(chosen, anchor: .center)
              }
            }
          }
        }
      }
      options.footer
    }
    .frame(minWidth: width ?? least, maxWidth: width ?? options.maxWidth.map(Zoom.px))
    .fixedSize(horizontal: true, vertical: false)
    .padding(1)
    .background { WebPopupSurface(shadow: options.style != .context) }
    .onChange(of: query.wrappedValue) { model.highlightFirst() }
    .environment(\.webDismiss, WebDismissAction(owner: ObjectIdentifier(model)) { model.closeAll() })
  }

  /// Long lists build only the rows in view; they need a fixed width for it.
  @ViewBuilder private func rows(_ entries: [WebMenuEntry]) -> some View {
    let list = ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
      WebMenuRow(model: model, index: index, entry: entry, style: options.style).id(index)
    }
    if entries.count > 60 { LazyVStack(spacing: 0) { list } } else { VStack(spacing: 0) { list } }
  }

  private var searchHeight: CGFloat {
    options.search == nil ? 0 : Zoom.px(43)
  }

  private var query: Binding<String> {
    options.search?.query ?? Binding { model.query } set: { model.query = $0 }
  }

  private var shown: [WebMenuEntry] {
    var entries = content()
    if options.search != nil, options.search?.query == nil, !model.query.isEmpty {
      let query = model.query.trimmingCharacters(in: .whitespaces)
      entries = entries.filter {
        $0.kind == .item && (query.isEmpty || $0.title.localizedStandardContains(query) || $0.detail?.localizedStandardContains(query) == true)
      }
    }
    // Dividers belong between rows.
    var result: [WebMenuEntry] = []
    for entry in entries where entry.kind != .divider || result.last.map({ $0.kind != .divider }) == true { result.append(entry) }
    while result.last?.kind == .divider { result.removeLast() }
    return result
  }

  private func prepare(_ entries: [WebMenuEntry]) {
    model.entries = entries
    model.options = options
    model.environment = environment
    model.frames = model.frames.filter { $0.key < entries.count }
    model.register()
  }
}

private struct WebMenuSearchRow: View {
  let search: WebMenuSearch
  let roomy: Bool
  @Binding var query: String
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      if search.busy {
        WebSpinner(size: 16, color: Theme.mutedForeground)
      } else {
        Icon(.search, size: 16).foregroundStyle(Theme.mutedForeground.opacity(0.55)).offset(y: 1.5)
      }
      TextField(search.placeholder, text: $query, prompt: Text(search.placeholder).foregroundStyle(Theme.placeholder))
        .textFieldStyle(.plain)
        .textStyle(.sm)
        .foregroundStyle(Theme.foreground)
        .focused($focused)
        .tint(Theme.foreground)
        .focusEffectDisabled()
    }
    .frame(height: Zoom.px(26))
    .padding(.bottom, Zoom.px(6))
    .overlay(alignment: .bottom) {
      Rectangle().fill(focused ? Theme.ring : Theme.border.opacity(0.7)).frame(height: 1).offset(y: 1)
    }
    .padding(.horizontal, Zoom.px(roomy ? 12 : 8))
    .padding(.top, Zoom.px(roomy ? 9 : 5))
    .padding(.bottom, Zoom.px(roomy ? 2 : 6))
    .onAppear { focused = true }
  }
}

private struct WebMenuRow: View {
  let model: WebMenuModel
  let index: Int
  let entry: WebMenuEntry
  let style: WebMenuStyle

  var body: some View {
    switch entry.kind {
    case .divider:
      WebSeparator().padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(4))
    case .label:
      Text(entry.title).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground)
        .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    case .custom:
      entry.custom.frame(maxWidth: .infinity, alignment: .leading)
    case .item:
      item
        .frame(maxWidth: .infinity, minHeight: Zoom.px(28), alignment: .leading)
        .background { WebShape(radius: Zoom.px(4)).fill(fill) }
        .foregroundStyle(entry.destructive ? Theme.destructiveForeground : Theme.foreground)
        .webDisabled(entry.disabled)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(WebMenuTracker.space)) } action: { model.frames[index] = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([entry.title, entry.detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(entry.submenu == nil ? entry.description ?? "" : "Opens a submenu")
        .accessibilityAddTraits(checked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.activate(index) }
    }
  }

  private var checked: Bool {
    switch entry.mark {
    case .none: false
    case .check(let on), .trailingCheck(let on), .toggle(let on), .selected(let on): on
    }
  }

  private var fill: Color {
    if model.highlighted == index || model.openSub == index {
      if style == .combobox { return Theme.foreground.opacity(0.09) }
      return style == .context && entry.destructive ? Theme.destructive.opacity(0.1) : Theme.accent
    }
    return entry.mark == .selected(true) ? Theme.foreground.opacity(style == .combobox ? 0.06 : 0.08) : .clear
  }

  private var item: some View {
    let context = style == .context
    return HStack(spacing: Zoom.px(8)) {
      if case .check(let on) = entry.mark { check(on) }
      if let image = entry.image {
        image
      } else if let icon = entry.icon {
        Icon(icon, size: 16, strokeWidth: context ? 2 : 1.75)
          .foregroundStyle(entry.iconColor ?? (entry.destructive ? Theme.destructiveForeground : Theme.mutedForeground))
          .opacity(context || style == .combobox ? 1 : 0.8)
          .padding(.horizontal, context || style == .combobox ? 0 : -Zoom.px(2))
      }
      VStack(alignment: .leading, spacing: 0) {
        if let font = entry.titleFont {
          Text(entry.title).font(font(14 * Zoom.shared.factor)).lineLimit(1).frame(height: Zoom.px(20))
        } else {
          (Text(entry.title) + Text(entry.suffix).foregroundStyle(Theme.mutedForeground)).textStyle(.sm).lineLimit(1)
        }
        if let description = entry.description {
          Text(description).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let detail = entry.detail {
        let small = context || entry.smallDetail
        Text(detail).textStyle(small ? .xs : .sm).monospacedDigit().lineLimit(1)
          .foregroundStyle(entry.detailColor ?? (small ? Theme.mutedForeground : Theme.secondaryLabel))
          .modifier(WebMaxWidth(limit: entry.smallDetail ? 128 : nil))
          .padding(.leading, entry.smallDetail ? 0 : Zoom.px(16))
      }
      if let badge = entry.badge {
        Text(badge).textStyle(.xs3).foregroundStyle(Theme.mutedForeground.opacity(0.45)).lineLimit(1).fixedSize()
      }
      if let shortcut = entry.shortcut {
        Text(shortcut).tracking(1.2 * Zoom.shared.factor).textStyle(.xs, .medium).foregroundStyle(Theme.secondaryLabel).lineLimit(1)
      }
      entry.trailing.padding(.leading, Zoom.px(12))
      switch entry.mark {
      case .trailingCheck(let on) where style == .combobox:
        Icon(.check, size: 14).foregroundStyle(Theme.mutedForeground).opacity(on ? 1 : 0)
      case .trailingCheck(let on): check(on).padding(.leading, Zoom.px(4))
      case .toggle(let on): WebSwitchMark(isOn: on, thumb: 12, inset: 1, thumbColor: Theme.background).padding(.leading, Zoom.px(8))
      default: if entry.showsCheck, checked { Icon(.check, size: 14).padding(.trailing, -Zoom.px(2)) }
      }
      if entry.submenu != nil {
        Icon(.chevronRight, size: 16, strokeWidth: context ? 2 : 1.75)
          .foregroundStyle(Theme.mutedForeground).opacity(0.8).padding(.trailing, -Zoom.px(2))
      }
    }
    .padding(.vertical, Zoom.px(4))
    .padding(.leading, Zoom.px(8))
    .padding(.trailing, Zoom.px(trailing))
  }

  private var trailing: CGFloat {
    switch entry.mark {
    case .toggle: 6
    case .check: 16
    default: 8
    }
  }

  private func check(_ on: Bool) -> some View {
    WebPolyline(points: WebCheckboxMark.check, width: 1.75)
      .frame(width: Zoom.px(16), height: Zoom.px(16))
      .opacity(on ? 1 : 0)
  }
}

/// The pointer over the rows. SwiftUI's hover and buttons need the key window, which a menu never is.
private struct WebMenuTracker: NSViewRepresentable {
  nonisolated static let space = "web-menu-rows"
  let model: WebMenuModel

  func makeNSView(context: Context) -> TrackerView {
    let view = TrackerView()
    view.model = model
    model.rows = view
    return view
  }

  func updateNSView(_ view: TrackerView, context: Context) {}

  final class TrackerView: NSView {
    var model: WebMenuModel?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Custom rows get their own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = convert(point, from: superview)
      return bounds.contains(local) && model?.index(in: local) != nil ? self : nil
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(
        NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { follow(event) }
    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseDragged(with event: NSEvent) { follow(event) }
    override func mouseExited(with event: NSEvent) { model?.leave() }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
      if let index = model?.index(in: convert(event.locationInWindow, from: nil)) { model?.activate(index) }
    }

    override func scrollWheel(with event: NSEvent) {
      super.scrollWheel(with: event)
      follow(event)
    }

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .pointingHand) }

    private func follow(_ event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      model?.hover(model?.index(in: point), at: point)
    }
  }
}

// MARK: - Select, combobox

/// `select.tsx`: `WebSelect(selection: $theme, options: [.init(.dark, "Dark")], size: .sm)`.
/// At least 144 px wide; give it a frame and `fill` to set the width.
struct WebSelect<Value: Hashable>: View {
  @Binding private var selection: Value
  private let options: [WebOption<Value>]
  private let placeholder: String
  private let label: String
  private let style: WebSelectTriggerStyle
  private let align: WebAlign

  init(
    _ label: String = "", selection: Binding<Value>, options: [WebOption<Value>], placeholder: String = "",
    size: WebSelectSize = .default, variant: WebSelectTriggerStyle.Variant = .default, fill: Bool = false,
    align: WebAlign = .start
  ) {
    self.label = label
    _selection = selection
    (self.options, self.placeholder, self.align) = (options, placeholder, align)
    style = WebSelectTriggerStyle(size: size, variant: variant, fill: fill)
  }

  var body: some View {
    let chosen = options.first { $0.value == selection }
    WebMenu(
      placement: WebPopupPlacement(align: align), options: WebMenuOptions(minWidth: 0, matchesAnchor: true),
      content: { WebMenuPicker(selection: $selection, options: options).entries }
    ) {
      HStack(spacing: Zoom.px(8)) {
        if let icon = chosen?.icon { Icon(icon, size: 16).foregroundStyle(Theme.mutedForeground) }
        Text(chosen?.title ?? placeholder).foregroundStyle(chosen == nil ? AnyShapeStyle(Theme.placeholder) : AnyShapeStyle(.foreground))
      }
    }
    .buttonStyle(style)
    .accessibilityLabel(label.isEmpty ? chosen?.title ?? placeholder : label)
    .accessibilityValue(label.isEmpty ? "" : chosen?.title ?? placeholder)
  }
}

/// `combobox.tsx`: a searchable list under any trigger.
/// `WebCombobox(selection: $branch, options: branches, search: "Search branches...") { WebButtonLabel(title: branch) }.buttonStyle(.web(.outline))`.
/// For rows that need more than an option, or a search done elsewhere, use the builder form with `query`.
struct WebCombobox<Label: View>: View {
  private let menu: WebMenu<Label>

  init<Value: Hashable>(
    selection: Binding<Value>, options: [WebOption<Value>], search: String, empty: String = "No results found.",
    width: CGFloat = 256, side: WebSide = .bottom, align: WebAlign = .start, @ViewBuilder label: () -> Label
  ) {
    self.init(search: search, empty: empty, width: width, side: side, align: align, content: {
      WebMenuPicker(selection: selection, options: options)
    }, label: label)
  }

  init(
    search: String, empty: String = "No results found.", query: Binding<String>? = nil, busy: Bool = false,
    width: CGFloat = 256, side: WebSide = .bottom, align: WebAlign = .start, isOpen: Binding<Bool>? = nil,
    inset: CGSize = CGSize(width: 4, height: 4), footer: AnyView? = nil,
    @WebMenuBuilder content: @escaping @MainActor () -> [WebMenuEntry], @ViewBuilder label: () -> Label
  ) {
    menu = WebMenu(
      placement: WebPopupPlacement(side: side, align: align),
      options: WebMenuOptions(
        width: width, matchesAnchor: true, style: .combobox,
        search: WebMenuSearch(placeholder: search, empty: empty, query: query, busy: busy), maxHeight: 368,
        inset: inset, footer: footer),
      isOpen: isOpen, content: content, label: label)
  }

  var body: some View { menu }
}
