import AppKit
import SwiftUI
import T3Core

/// What the theme editor starts from.
struct ThemeEditorSeed {
  let theme: ThemePalette
  let name: String
  let dark: Bool
  var editing = false
}

/// ThemeEditorPanel.tsx: floats over the app, which wears the colors while they are picked.
@MainActor @Observable final class ThemeEditorModel {
  static let shared = ThemeEditorModel()

  fileprivate struct Draft {
    var colors: [Bool: [String: String]]
    /// Hand-made colors that the two simple ones would replace.
    var tuned: Bool
  }

  fileprivate var name = "" { didSet { error = nil } }
  fileprivate private(set) var dark = false
  fileprivate private(set) var advanced = false
  fileprivate private(set) var draft = Draft(colors: [:], tuned: false)
  fileprivate private(set) var error: String?
  fileprivate var minimized = false
  fileprivate var query = ""
  fileprivate var size: CGSize?
  @ObservationIgnored private var beforeEdit: Draft?
  @ObservationIgnored private var seed: ThemeEditorSeed?
  @ObservationIgnored private var panel: ThemeEditorWindow?

  fileprivate var editing: ThemePalette? { seed.flatMap { $0.editing ? $0.theme : nil } }
  fileprivate var colors: [String: String] { draft.colors[dark] ?? [:] }

  func open(_ seed: ThemeEditorSeed) {
    guard let parent = WebOverlay.front else { return }
    close()
    self.seed = seed
    name = seed.name
    dark = seed.theme.has(dark: seed.dark) ? seed.dark : !seed.dark
    let tuned = !seed.theme.isStandard && seed.theme.managed != true
    (advanced, minimized, query, error) = (tuned, false, "", nil)
    draft = Draft(colors: [false: seed.theme.roles(dark: false), true: seed.theme.roles(dark: true)], tuned: tuned)
    paint()
    panel = ThemeEditorWindow(model: self, parent: parent)
  }

  /// The command palette's and the shortcut's way in: a new theme from the current one, or close.
  func toggle() {
    let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    if panel == nil { open(ThemeEditorSeed(theme: ThemeStore.shared.current(dark: dark), name: "", dark: dark)) } else { close() }
  }

  func close() {
    guard let panel else { return }
    self.panel = nil
    panel.dismiss()
    ThemeStore.shared.preview = nil
    AppearanceSettingsView.apply(UserDefaults.standard.string(forKey: "appearance") ?? "system")
  }

  private func paint() {
    guard let seed else { return }
    ThemeStore.shared.preview = ThemePalette(
      id: seed.theme.isStandard ? "draft" : seed.theme.id, label: seed.theme.label, appearance: dark ? "dark" : "light", light: draft.colors[false],
      dark: draft.colors[true], syntax: seed.theme.has(dark: dark) ? seed.theme.syntax : nil)
    AppearanceSettingsView.apply(dark ? "dark" : "light")
  }

  // MARK: Colors

  fileprivate func setDark(_ dark: Bool) {
    guard lockReason(dark: dark) == nil else { return }
    self.dark = dark
    paint()
  }

  fileprivate func set(_ role: String, to value: String) {
    if advanced {
      draft.colors[dark] = ThemePalette.updated(colors, role: role, to: value, dark: dark)
      draft.tuned = true
    } else {
      var next = colors
      next[role] = value
      draft.colors[dark] = ThemePalette.seeded(dark: dark, canvas: next["canvas"] ?? "", accent: next["accent"] ?? "") ?? next
    }
    paint()
  }

  /// An edit also rewrites the roles that follow, so canceling brings all of them back.
  fileprivate func beginEdit() { beforeEdit = draft }

  fileprivate func cancelEdit() {
    guard let beforeEdit else { return }
    draft = beforeEdit
    paint()
  }

  fileprivate func setAdvanced(_ on: Bool) {
    advanced = on
    guard !on, draft.tuned else { return }
    let both = editing.map { $0.onlyAppearance == nil } ?? false
    for dark in both ? [false, true] : [dark] {
      let (own, standard) = (draft.colors[dark] ?? [:], dark ? ThemePalette.standardDark : ThemePalette.standardLight)
      let color = { (role: String) in own[role].flatMap { CSSColor(css: $0) == nil ? nil : $0 } ?? standard[role] ?? "" }
      draft.colors[dark] = ThemePalette.seeded(dark: dark, canvas: color("canvas"), accent: color("accent")) ?? own
    }
    draft.tuned = false
    paint()
  }

  // MARK: Saving

  /// Another of the user's themes with this name, which then gets the missing appearance.
  fileprivate var namesake: ThemePalette? {
    let label = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased() }
    let wanted = label(name)
    guard !wanted.isEmpty else { return nil }
    let id = ThemePalette.id(name: name)
    return ThemeStore.shared.custom.first { $0.id != editing?.id && ($0.id == id || label($0.label) == wanted) }
  }

  fileprivate func lockReason(dark: Bool) -> String? {
    let mode = dark ? "dark" : "light"
    if let editing {
      return editing.has(dark: dark) ? nil : "“\(editing.label)” has no \(mode) palette. Create a theme with the same name to add one."
    }
    return namesake.flatMap { $0.has(dark: dark) ? "“\($0.label)” already has a \(mode) palette." : nil }
  }

  /// A name whose theme has the appearance being made: move to the free one.
  fileprivate func settleAppearance() {
    if lockReason(dark: dark) != nil, lockReason(dark: !dark) == nil { setDark(!dark) }
  }

  fileprivate func save() {
    let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !label.isEmpty, let seed else { return error = "Name your theme first." }
    let store = ThemeStore.shared
    let modes = editing.map { theme in [false, true].filter { theme.has(dark: $0) } } ?? [dark]
    let managed = advanced ? nil : true
    var syntax = seed.theme.syntax?.filter { modes.contains($0.key == "dark") }
    if syntax?.isEmpty == true { syntax = nil }
    do {
      if let target = namesake {
        let taken = [false, true].filter { target.has(dark: $0) }
        if let clash = modes.first(where: taken.contains) {
          error = taken.count == 2 && editing == nil
            ? "“\(target.label)” already has light and dark palettes. Pick another name."
            : "“\(target.label)” already has a \(clash ? "dark" : "light") palette. Pick another name."
          return
        }
        let merged = ThemePalette(
          id: target.id, label: target.label, appearance: target.appearance, light: modes.contains(false) ? draft.colors[false] : target.light,
          dark: modes.contains(true) ? draft.colors[true] : target.dark,
          syntax: (target.syntax ?? [:]).merging(syntax ?? [:]) { _, own in own }, collection: target.collection,
          managed: target.managed == true ? managed : nil)
        store.save([try ThemePalette.parse(JSON.parse(merged.fileText))])
        if let editing { store.remove([editing.id]) }
        store.use(target.id, dark: false)
        store.use(target.id, dark: true)
      } else {
        let theme = ThemePalette(
          id: editing?.id ?? ThemePalette.id(name: label), label: label, appearance: editing?.appearance ?? (dark ? "dark" : "light"),
          light: modes.contains(false) ? draft.colors[false] : nil, dark: modes.contains(true) ? draft.colors[true] : nil,
          syntax: editing?.syntax ?? syntax, collection: editing?.collection, managed: managed)
        store.save([try ThemePalette.parse(JSON.parse(theme.fileText))])
        if editing == nil { store.use(theme.id, dark: dark) }
      }
      close()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

// MARK: - Window

@MainActor private final class ThemeEditorWindow: NSPanel {
  /// Room for the shadow.
  static let margin: CGFloat = 60
  private let model: ThemeEditorModel
  private var moved = false
  private var watch: NSObjectProtocol?

  init(model: ThemeEditorModel, parent: NSWindow) {
    self.model = model
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    let hosting = NSHostingView(rootView: ThemeEditorPanel(model: model, height: parent.frame.height) { [weak self] in self?.fit($0) })
    hosting.sizingOptions = []
    contentView = hosting
    if Debug.unseen { (alphaValue, ignoresMouseEvents) = (0, true) }
    parent.addChildWindow(self, ordered: .above)
    fit(hosting.fittingSize)
    makeKey()
    watch = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: parent, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.fit(self?.contentView?.fittingSize ?? .zero) }
    }
  }

  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { model.close() }

  func dismiss() {
    if let watch { NotificationCenter.default.removeObserver(watch) }
    let wasKey = isKeyWindow
    let parent = parent
    parent?.removeChildWindow(self)
    orderOut(nil)
    if wasKey { parent?.makeKey() }
  }

  /// At the window's bottom right until it is dragged, then its top left stays.
  private func fit(_ size: CGSize) {
    guard let parent, size.width > 0 else { return }
    var origin = CGPoint(x: frame.minX, y: frame.maxY - size.height)
    if !moved && model.size == nil {
      let gap = Zoom.px(16) - Self.margin
      origin = CGPoint(x: parent.frame.maxX - size.width - gap, y: parent.frame.minY + gap)
    }
    let target = CGRect(origin: origin, size: size)
    if frame != target { setFrame(target, display: true) }
  }

  override func performDrag(with event: NSEvent) {
    moved = true
    super.performDrag(with: event)
  }
}

private struct ThemeEditorDragArea: NSViewRepresentable {
  final class Area: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  }

  func makeNSView(context: Context) -> Area { Area() }
  func updateNSView(_ view: Area, context: Context) {}
}

// MARK: - Panel

private struct ThemeRoleFamily: Identifiable {
  let label, role, roles: String
  var id: String { role }

  init(_ label: String, _ role: String, _ others: String = "") { (self.label, self.role, roles) = (label, role, others) }
}

private struct ThemeEditorPanel: View {
  @Bindable var model: ThemeEditorModel
  let height: CGFloat
  let resized: (CGSize) -> Void
  @State private var content: CGFloat = 0
  @State private var grip: CGSize?
  @State private var shown: CGSize = .zero
  @FocusState private var naming: Bool

  private static let groups: [(String, [ThemeRoleFamily])] = [
    ("Foundation", [
      .init("Background", "canvas", "chrome toolbar background"), .init("Surface", "surface"), .init("Raised surface", "surfaceRaised"),
      .init("Overlay", "surfaceOverlay"), .init("Text", "text", "toolbar text toolbar control text"),
      .init("Muted text", "mutedForeground", "text muted muted foreground placeholder secondary label icon muted sidebar muted foreground"),
      .init("Border", "border", "toolbar border sidebar border"), .init("Input", "input"),
    ]),
    ("Brand & content", [
      .init("Subtle surface", "secondary", "secondary foreground muted toolbar control"),
      .init("Highlight surface", "accentSurface", "accent surface foreground toolbar control hover"),
      .init("Accent", "accent", "accent color accent foreground focus update text update background terminal cursor"),
      .init("Action", "messageAction", "message action foreground message action hover"),
      .init("Message surface", "messageSurface", "message foreground"), .init("Code surface", "codeBackground", "code background code foreground"),
    ]),
    ("Search", [
      .init("Search matches", "searchMatchBackground", "search match background search match foreground"),
      .init("Current match", "searchMatchActiveBackground", "search match active background search match active foreground"),
    ]),
    ("Context", [
      .init("Sidebar background", "sidebar", "sidebar foreground"), .init("Sidebar controls", "sidebarControlSurface", "sidebar control surface"),
      .init("Sidebar selection", "sidebarRowSelected", "sidebar row hover sidebar row active sidebar row selected"),
      .init("Terminal background", "terminalBackground", "terminal foreground terminal selection terminal scrollbar terminal scrollbar hover"),
    ]),
    ("Status", [
      .init("Error", "error", "error text error background"), .init("Warning", "warning", "warning text warning background"),
    ]),
  ]

  var body: some View {
    VStack(spacing: 0) {
      header
      if !model.minimized {
        ScrollView {
          fields.padding(.vertical, Zoom.px(12)).padding(.leading, Zoom.px(12)).padding(.trailing, Zoom.px(18))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { content = $0 }
        }
        .frame(height: model.size.map { max(0, $0.height - Zoom.px(82)) } ?? min(content, min(Zoom.px(672), height - Zoom.px(96)) - Zoom.px(82)))
        footer
      }
    }
    .frame(width: model.size?.width ?? Zoom.px(416) - 2 * Theme.borderWidth)
    .padding(Theme.borderWidth)
    .glass(.dialog, radius: Theme.Radius.xl)
    .outline(Theme.border, radius: Theme.Radius.xl)
    .overlay(alignment: .bottomTrailing) { if !model.minimized { resizeHandle } }
    .onGeometryChange(for: CGSize.self) { $0.size } action: { shown = $0 }
    .fixedSize()
    .padding(ThemeEditorWindow.margin)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in DispatchQueue.main.async { resized(size) } }
    .foregroundStyle(Theme.popoverForeground)
    .onAppear { naming = true }
    .accessibilityElement(children: .contain).accessibilityLabel(title)
  }

  private var title: String { model.editing == nil ? "Create theme" : "Edit theme" }

  private var header: some View {
    HStack(spacing: Zoom.px(4)) {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        Text(title).textStyle(.sm, .medium).fixedSize().accessibilityAddTraits(.isHeader)
        if !model.minimized { Text("Select a color below").textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebButton(
        icon: model.minimized ? .chevronUp : .chevronDown, label: model.minimized ? "Expand the theme editor" : "Minimize the theme editor",
        size: .iconXs
      ) { model.minimized.toggle() }
      WebButton(icon: .x, label: "Close the theme editor", size: .iconXs) { model.close() }
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .background { ThemeEditorDragArea() }
    .overlay(alignment: .bottom) { Theme.border.opacity(0.7).frame(height: 1) }
  }

  private var fields: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      row("Theme name") {
        WebInput(model.editing == nil ? "e.g. Rosewood" : "Theme name", text: $model.name, size: .sm).focused($naming)
          .onSubmit { model.save() }.onChange(of: model.name) { model.settleAppearance() }.accessibilityLabel("Theme name")
      }
      if let error = model.error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructive) }
      row("Appearance") {
        let locks = [model.lockReason(dark: false), model.lockReason(dark: true)]
        WebToggleGroup(
          selection: Binding { model.dark } set: { model.setDark($0) },
          options: [WebOption(false, "Light", disabled: locks[0] != nil), WebOption(true, "Dark", disabled: locks[1] != nil)]
        )
        .webTooltip(locks.compactMap(\.self).joined(separator: "\n"), describes: false)
        .accessibilityLabel("Theme appearance")
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        VStack(alignment: .leading, spacing: 0) {
          Text("Colors").textStyle(.sm, .medium).accessibilityAddTraits(.isHeader)
          if !model.advanced { Text("Two colors, rest derived").textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
        }
        .fixedSize().frame(width: Zoom.px(119), alignment: .leading)
        if model.advanced {
          WebInput("Filter colors", text: $model.query, size: .sm).onKeyPress(.escape) {
            guard !model.query.isEmpty else { return .ignored }
            model.query = ""
            return .handled
          }
        }
        Spacer(minLength: 0)
        HStack(spacing: Zoom.px(8)) {
          Text("Advanced").textStyle(.sm, .medium).fixedSize()
          WebSwitch(isOn: Binding { model.advanced } set: { model.setAdvanced($0) }, label: "Use advanced theme colors")
        }
        .padding(.top, Zoom.px(2))
      }
      if model.advanced { families } else {
        VStack(spacing: Zoom.px(4)) {
          ThemeColorField(model: model, role: "canvas", label: "Background")
          ThemeColorField(model: model, role: "accent", label: "Accent")
        }
      }
    }
  }

  private func row(_ label: String, @ViewBuilder control: () -> some View) -> some View {
    HStack(spacing: Zoom.px(12)) {
      Text(label).textStyle(.sm, .medium).frame(width: Zoom.px(119), alignment: .leading)
      control()
    }
  }

  private var families: some View {
    let query = model.query.trimmingCharacters(in: .whitespaces)
    let groups = Self.groups.map { group in
      (group.0, group.1.filter { query.isEmpty || "\($0.label) \($0.roles)".localizedStandardContains(query) })
    }.filter { !$0.1.isEmpty }
    return VStack(alignment: .leading, spacing: Zoom.px(20)) {
      ForEach(groups, id: \.0) { title, families in
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
          VStack(spacing: Zoom.px(4)) { ForEach(families) { ThemeColorField(model: model, role: $0.role, label: $0.label) } }
        }
      }
      if groups.isEmpty { Text("No matches.").textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
    }
  }

  private var footer: some View {
    HStack(spacing: Zoom.px(8)) {
      WebButton("Cancel", variant: .ghost, size: .sm) { model.close() }
      let target = model.namesake
      let title =
        if let target { model.editing != nil ? "Merge into “\(target.label)”" : "Add \(model.dark ? "dark" : "light") palette" } else {
          model.editing != nil ? "Save changes" : "Create theme"
        }
      WebButton(title, icon: model.editing != nil ? nil : target == nil ? .paintbrush : .plus, size: .sm) { model.save() }
        .disabled(model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
    .overlay(alignment: .top) { Theme.border.opacity(0.7).frame(height: 1) }
  }

  private var resizeHandle: some View {
    Path { path in
      for (from, to) in [((7.0, 1.0), (1.0, 7.0)), ((7, 4.5), (4.5, 7))] {
        path.move(to: CGPoint(x: Zoom.px(from.0 * 1.25), y: Zoom.px(from.1 * 1.25)))
        path.addLine(to: CGPoint(x: Zoom.px(to.0 * 1.25), y: Zoom.px(to.1 * 1.25)))
      }
    }
    .stroke(Theme.mutedForeground.opacity(0.7), style: StrokeStyle(lineWidth: Zoom.px(1.5), lineCap: .round))
    .frame(width: Zoom.px(10), height: Zoom.px(10)).padding(Zoom.px(4))
    .frame(width: Zoom.px(20), height: Zoom.px(20), alignment: .bottomTrailing)
    .contentShape(Rectangle())
    .pointerStyle(.frameResize(position: .bottomTrailing))
    .gesture(
      DragGesture(coordinateSpace: .global)
        .onChanged {
          let start = grip ?? shown
          grip = start
          model.size = CGSize(width: max(280, start.width + $0.translation.width), height: max(220, start.height + $0.translation.height))
        }
        .onEnded { _ in grip = nil })
    .accessibilityHidden(true)
  }
}

// MARK: - Color field

private struct ThemeColorField: View {
  let model: ThemeEditorModel
  let role: String
  let label: String
  @State private var typed: String?
  @State private var picking = false
  @FocusState private var focused: Bool

  private var value: String { model.colors[role] ?? "" }

  /// `themeColorToHex`: with the alpha, when there is any.
  static func hex(_ css: String) -> String? {
    guard let color = CSSColor(css: css)?.rounded else { return nil }
    return String(format: "#%06x", color.hex) + (color.a < 1 ? String(format: "%02x", Int((color.a * 255).rounded())) : "")
  }

  var body: some View {
    let shown = value.lowercased().hasPrefix("oklch(") ? Self.hex(value) ?? value : value
    let text = Binding { typed ?? shown } set: { next in
      guard focused else { return }
      typed = next
      // A short hex is usually a longer one being deleted, so it waits for the end.
      if !Self.isShort(next) { model.set(role, to: next) }
    }
    HStack(spacing: Zoom.px(8)) {
      Text(label).textStyle(.sm).foregroundStyle(Theme.mutedForeground).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      Button { picking.toggle() } label: {
        Circle().fill(Color(CSSColor(css: value) ?? .black)).overlay { Circle().strokeBorder(Theme.foreground.opacity(0.3), lineWidth: 1) }
          .frame(width: Zoom.px(24), height: Zoom.px(24)).contentShape(Circle())
      }
      .buttonStyle(.webBare).webPointer()
      .webPopover(isPresented: $picking, align: .end, offset: 10, padding: .none) {
        ThemeColorPicker(label: label, value: value) { model.set(role, to: $0) }
      }
      .webTooltip("Choose \(label) color", describes: false)
      .accessibilityLabel("Choose \(label) color")
      WebInput(text: text, size: .compact, mono: true, invalid: CSSColor(css: typed ?? shown) == nil).focused($focused)
        .frame(width: Zoom.px(112)).accessibilityLabel("\(label) hex value")
    }
    .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6)).frame(minHeight: Zoom.px(44))
    .onChange(of: focused) {
      if !focused, let typed, Self.isShort(typed) { model.set(role, to: typed) }
      typed = nil
    }
    .onChange(of: picking) {
      if picking { model.beginEdit() } else if NSApp.currentEvent?.type == .keyDown, NSApp.currentEvent?.keyCode == 53 { model.cancelEdit() }
    }
  }

  private static func isShort(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(?i)#[0-9a-f]{3,4}/) != nil
  }
}

struct HSV: Equatable {
  /// Hue in degrees, the rest 0 to 1.
  var h, s, v: Double

  init(h: Double, s: Double, v: Double) { (self.h, self.s, self.v) = (h, s, v) }

  init(_ color: CSSColor) {
    let (high, low) = (max(color.r, color.g, color.b), min(color.r, color.g, color.b))
    let delta = high - low
    var hue = 0.0
    if delta != 0 {
      hue = high == color.r ? (color.g - color.b) / delta : high == color.g ? (color.b - color.r) / delta + 2 : (color.r - color.g) / delta + 4
      hue = hue < 0 ? hue * 60 + 360 : hue * 60
    }
    self.init(h: hue, s: high == 0 ? 0 : delta / high, v: high)
  }

  var color: CSSColor {
    let channel = { (n: Double) -> Double in
      let k = (n + h / 60).truncatingRemainder(dividingBy: 6)
      return v - v * s * max(0, min(k, 4 - k, 1))
    }
    return CSSColor(r: channel(5), g: channel(3), b: channel(1)).rounded
  }

  var hex: String { String(format: "#%06x", color.hex) }
}

/// ThemeColorPicker.tsx, the popover of a swatch.
private struct ThemeColorPicker: View {
  let label: String
  let value: String
  let change: (String) -> Void
  /// Kept beside the value, which loses the hue of greys.
  @State private var hsv: HSV
  @State private var typed: (rgb: Bool, text: String)?
  @FocusState private var focus: String?

  init(label: String, value: String, change: @escaping (String) -> Void) {
    (self.label, self.value, self.change) = (label, value, change)
    _hsv = State(initialValue: HSV((CSSColor(css: value) ?? .black).rounded))
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 0) {
          Text(label).textStyle(.xs, .semibold).foregroundStyle(Theme.foreground).lineLimit(1)
          Text("Choose a color").textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
        }
        Spacer()
        Circle().fill(Color(hsv.color)).frame(width: Zoom.px(28), height: Zoom.px(28)).shadow(color: .black.opacity(0.1), radius: 1, y: 1)
      }
      .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
      .overlay(alignment: .bottom) { Theme.border.opacity(0.7).frame(height: 1) }
      VStack(spacing: Zoom.px(12)) {
        plane
        hue
        HStack(spacing: Zoom.px(8)) {
          field("HEX", text: hsv.hex, width: 115.6)
          field("RGB", text: Self.rgb(hsv.color), width: 138.7)
        }
      }
      .padding(Zoom.px(12))
    }
    .frame(width: Zoom.px(288))
    .onChange(of: value) {
      let color = (CSSColor(css: value) ?? .black).rounded
      if color.hex != hsv.color.hex { hsv = HSV(color) }
    }
  }

  private func set(_ next: HSV) {
    hsv = next
    change(next.hex + alpha)
  }

  /// The opacity of a translucent role stays as it is.
  private var alpha: String {
    guard let color = CSSColor(css: value)?.rounded, color.a < 1 else { return "" }
    return String(format: "%02x", Int((color.a * 255).rounded()))
  }

  private var plane: some View {
    GeometryReader { proxy in
      let (width, height, thumb) = (proxy.size.width, proxy.size.height, Zoom.px(12))
      ZStack(alignment: .topLeading) {
        Color(HSV(h: hsv.h, s: 1, v: 1).color)
        LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
        LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
        Self.thumb(size: thumb).offset(x: hsv.s * (width - thumb), y: (1 - hsv.v) * (height - thumb))
      }
      .clipShape(rounded(Theme.Radius.lg))
      .overlay { if focus == "plane" { rounded(Theme.Radius.lg).strokeBorder(Theme.ring, lineWidth: 2) } }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged {
          focus = "plane"
          set(HSV(h: hsv.h, s: min(1, max(0, $0.location.x / width)), v: 1 - min(1, max(0, $0.location.y / height))))
        })
    }
    .frame(height: Zoom.px(128))
    .focusable(interactions: .activate).focused($focus, equals: "plane").focusEffectDisabled()
    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
      let step = press.modifiers.contains(.shift) ? 0.1 : 0.02
      var next = hsv
      switch press.key {
      case .leftArrow: next.s = max(0, next.s - step)
      case .rightArrow: next.s = min(1, next.s + step)
      case .upArrow: next.v = min(1, next.v + step)
      default: next.v = max(0, next.v - step)
      }
      set(next)
      return .handled
    }
    .accessibilityElement().accessibilityLabel("\(label) saturation and brightness")
    .accessibilityValue("Saturation \(Int((hsv.s * 100).rounded()))%, brightness \(Int((hsv.v * 100).rounded()))%")
  }

  private var hue: some View {
    GeometryReader { proxy in
      let thumb = Zoom.px(16)
      ZStack(alignment: .leading) {
        LinearGradient(colors: stride(from: 0.0, through: 360, by: 60).map { Color(HSV(h: $0, s: 1, v: 1).color) }, startPoint: .leading, endPoint: .trailing)
          .frame(height: Zoom.px(10)).clipShape(Capsule()).overlay { Capsule().strokeBorder(.black.opacity(0.12), lineWidth: 1) }
        Self.thumb(size: thumb, fill: Color(HSV(h: hsv.h, s: 1, v: 1).color)).offset(x: hsv.h / 360 * (proxy.size.width - thumb))
      }
      .frame(maxHeight: .infinity)
      .overlay { if focus == "hue" { Capsule().strokeBorder(Theme.ring, lineWidth: 2) } }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged {
          focus = "hue"
          set(HSV(h: min(1, max(0, $0.location.x / proxy.size.width)) * 360, s: hsv.s, v: hsv.v))
        })
    }
    .frame(height: Zoom.px(24)).webPointer()
    .focusable(interactions: .activate).focused($focus, equals: "hue").focusEffectDisabled()
    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
      let step = (press.modifiers.contains(.shift) ? 10.0 : 1) * (press.key == .rightArrow || press.key == .upArrow ? 1 : -1)
      set(HSV(h: (hsv.h + step + 360).truncatingRemainder(dividingBy: 360), s: hsv.s, v: hsv.v))
      return .handled
    }
    .accessibilityElement().accessibilityLabel("\(label) hue").accessibilityValue("\(Int(hsv.h.rounded()))")
  }

  private static func thumb(size: CGFloat, fill: Color = .clear) -> some View {
    Circle().fill(fill).overlay { Circle().strokeBorder(.white, lineWidth: Zoom.px(2)) }
      .background { Circle().inset(by: -1).strokeBorder(.black.opacity(0.4), lineWidth: 1) }
      .frame(width: size, height: size)
  }

  private func field(_ title: String, text: String, width: CGFloat) -> some View {
    let isRGB = title == "RGB"
    return VStack(alignment: .leading, spacing: Zoom.px(4)) {
      Text(title).textStyle(.xs3, .semibold).tracking(Zoom.px(1)).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(4))
      HStack(spacing: Zoom.px(8)) {
        if !isRGB { Circle().fill(Color(hsv.color)).frame(width: Zoom.px(14), height: Zoom.px(14)) }
        TextField(
          "", text: Binding { typed.flatMap { $0.rgb == isRGB ? $0.text : nil } ?? text } set: { next in
            guard focus == title else { return }
            typed = (isRGB, next)
            guard let color = isRGB ? Self.parse(next) : next.wholeMatch(of: /(?i)#[0-9a-f]{6}/).flatMap({ _ in CSSColor(css: next) }) else { return }
            set(HSV(color))
          }
        )
        .textFieldStyle(.plain).textStyle(.xs, mono: true).foregroundStyle(Theme.foreground).focused($focus, equals: title).focusEffectDisabled()
        .accessibilityLabel("\(label) picker \(isRGB ? "RGB" : "hex") value")
      }
      .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(34))
      .box(Theme.background, border: focus == title ? Theme.ring : Theme.input, radius: Theme.Radius.lg)
    }
    .frame(width: Zoom.px(width))
    .onChange(of: focus) { if focus != title { typed = nil } }
  }

  private static func rgb(_ color: CSSColor) -> String { "\(color.hex >> 16), \(color.hex >> 8 & 255), \(color.hex & 255)" }

  private static func parse(_ text: String) -> CSSColor? {
    let bare = text.trimmingCharacters(in: .whitespaces).replacing(/(?i)^rgb\(\s*|\s*\)$/, with: "")
    let channels = bare.split { $0 == "," || $0.isWhitespace }.map { UInt32($0) }
    guard channels.count == 3, channels.allSatisfy({ $0 ?? 256 < 256 }) else { return nil }
    return CSSColor(hex: channels[0]! << 16 | channels[1]! << 8 | channels[2]!)
  }
}
