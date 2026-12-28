import AppKit
import SwiftUI

/// `T3_OPEN_GALLERY=<scene>` (1 or controls, fields, menus, floats, dialog, alert, sheet, layout, toast) opens a
/// second window with every shared control, for comparing them with the web's; the snapshot writes it as `-w1`.
enum WebGallery {
  @MainActor private(set) static var window: NSWindow?

  @MainActor static func openIfRequested() {
    guard let scene = Debug.environment["T3_OPEN_GALLERY"] else { return }
    // Windows made before the app has launched never show.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { open(scene) }
  }

  @MainActor private static func open(_ scene: String) {
    let window = KeyWindow(
      contentRect: NSRect(x: (NSScreen.main?.visibleFrame.minX ?? 0) + 20, y: 0, width: 1400, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Gallery(scene: scene == "1" ? "controls" : scene))
    window.makeKeyAndOrderFront(nil)
    self.window = window
  }

  private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
  }

  private struct Gallery: View {
    let scene: String

    var body: some View {
      ZStack(alignment: .topLeading) {
        Theme.background
        switch scene {
        case "fields": Fields()
        case "menus": Menus()
        case "floats": Floats()
        case "dialog", "alert", "sheet": Dialogs(scene: scene)
        case "toast": Toasts()
        default: Controls()
        }
      }
      .frame(width: 1400, height: 900, alignment: .topLeading)
      .ignoresSafeArea()
      .webLineBreaks()
    }
  }

  private struct Controls: View {
    @State private var theme = "b"
    @State private var on = true
    @State private var off = false
    private let variants: [WebButtonVariant] = [
      .default, .destructive, .destructiveOutline, .ghost, .ghostMuted, .ghostDestructive, .ghostWarning, .glass, .link,
      .outline, .overlay, .secondary, .warningOutline,
    ]
    private let sizes: [WebButtonSize] = [
      .compact, .default, .lg, .micro, .multiline, .sm, .smPill, .touch, .xl, .xs, .xsPill,
    ]
    private let icons: [(WebButtonSize, CGFloat?)] = [
      (.icon, nil), (.iconLg, nil), (.iconMicro, 16), (.iconTiny, 16), (.iconSm, nil), (.iconSmPill, nil), (.iconXl, nil),
      (.iconXs, nil), (.iconXsPill, nil),
    ]
    private let badges: [WebBadge.Variant] = [
      .default, .destructive, .error, .info, .outline, .secondary, .success, .warning,
    ]

    var body: some View {
      ForEach(Array(variants.enumerated()), id: \.offset) { index, variant in
        let x = 20 + CGFloat(index) * 105
        WebButton("Button", variant: variant) {}.at(x, 20)
        WebButton("Button", variant: variant) {}.disabled(true).at(x, 170)
        WebButton("Button", variant: variant, pressed: true) {}.at(x, 214)
      }
      ForEach(Array(sizes.enumerated()), id: \.offset) { index, size in
        WebButton("Search", icon: .search, variant: .outline, size: size) {}.at(20 + CGFloat(index) * 120, 64)
      }
      ForEach(Array(icons.enumerated()), id: \.offset) { index, size in
        WebButton(icon: .search, label: "Search", variant: .outline, size: size.0, iconSize: size.1) {}
          .at(20 + CGFloat(index) * 60, 120)
        WebButton(icon: .search, label: "Search", size: size.0, iconSize: size.1) {}.at(620 + CGFloat(index) * 60, 120)
      }
      ForEach(Array([WebToggleVariant.default, .outline, .ghost, .pill, .segmented].enumerated()), id: \.offset) { index, variant in
        WebToggle("Off", isOn: $off, variant: variant).at(20 + CGFloat(index) * 180, 260)
        WebToggle("On", isOn: $on, variant: variant).at(100 + CGFloat(index) * 180, 260)
      }
      ForEach(Array([WebToggleSize.compact, .default, .lg, .segmented, .sm, .xs].enumerated()), id: \.offset) { index, size in
        WebToggle(icon: .search, label: "Search", isOn: index % 2 == 0 ? $on : $off, variant: .outline, size: size)
          .at(920 + CGFloat(index) * 70, 260)
      }
      Group {
        WebToggleGroup(selection: $theme, options: [.init("a", "Light"), .init("b", "Dark"), .init("c", "System")]).at(20, 310)
        WebToggleGroup(selection: $theme, options: [.init("a", "Light"), .init("b", "Dark")], variant: .outline).at(240, 310)
        WebButtonGroup {
          WebButton("Open", icon: .folder, variant: .outline, size: .xs) {}
          WebButton(icon: .chevronDown, label: "More", variant: .outline, size: .iconXs) {}
        }.at(420, 310)
        WebButtonGroup {
          WebButton("Merge") {}
          WebButton(icon: .chevronDown, label: "More", variant: .default) {}
        }.at(560, 310)
        WebKbd("⌘K").at(20, 360)
        WebKbd("Esc", variant: .outline).at(70, 360)
        WebKbdGroup("⌘", "⇧", "P").at(130, 360)
      }
      ForEach(Array(badges.enumerated()), id: \.offset) { index, variant in
        let x = 240 + CGFloat(index) * 90
        WebBadge("Badge", variant: variant).at(x, 360)
        WebBadge("Badge", variant: variant, size: .sm).at(x, 386)
        WebBadge("Badge", icon: .search, variant: variant, size: .lg).at(x, 410)
        WebBadge("Badge", variant: variant, size: .control).at(x, 440)
      }
      Group {
        WebSwitch(isOn: $off).at(20, 480)
        WebSwitch(isOn: $on).at(70, 480)
        WebSwitch(isOn: $off).disabled(true).at(120, 480)
        WebSwitch(isOn: $on).disabled(true).at(170, 480)
        WebSwitch(isOn: $off, size: .sm).at(220, 480)
        WebSwitch(isOn: $on, size: .sm).at(270, 480)
        WebSwitch(isOn: $off, mixed: true).at(320, 480)
      }
      Group {
        WebCheckbox(isOn: $off).at(400, 480)
        WebCheckbox(isOn: $on).at(430, 480)
        WebCheckbox(isOn: $off, indeterminate: true).at(460, 480)
        WebCheckbox(isOn: $off).disabled(true).at(490, 480)
        WebCheckbox(isOn: $on).disabled(true).at(520, 480)
        WebRadioGroup(selection: $theme, options: [.init("b", ""), .init("a", "")]).at(600, 480)
      }
      Group {
        WebSpinner(size: 12).at(680, 480)
        WebSpinner(size: 14, color: Theme.mutedForeground).at(710, 480)
        WebSpinner(size: 16).at(740, 480)
        WebSpinner(size: 20).at(770, 480)
        WebSeparator().frame(width: 100).at(820, 488)
        WebSeparator(.vertical).frame(height: 20).at(940, 480)
      }
    }
  }

  private struct Fields: View {
    @State private var empty = ""
    @State private var value = "Some value"
    @State private var disabled = "Disabled"
    @State private var invalid = "Invalid"
    @State private var path = "~/projects/demo"
    @State private var focusedText = "Focused"
    @State private var long = "A value that is long enough to wrap over to the next line"
    @State private var two = "Two rows"
    @State private var button = "With button"
    @State private var number = 12
    @FocusState private var focused: Bool

    var body: some View {
      ForEach(Array([WebInputSize.sm, .compact, .default, .lg].enumerated()), id: \.offset) { index, size in
        WebInput("Placeholder", text: $empty, size: size).at(20 + CGFloat(index) * 260, 20, width: 240)
        WebInput("", text: $value, size: size).at(20 + CGFloat(index) * 260, 70, width: 240)
      }
      Group {
        WebInput(text: $disabled).disabled(true).at(20, 120, width: 240)
        WebInput(text: $invalid, invalid: true).at(280, 120, width: 240)
        WebInput(text: $path, mono: true).at(540, 120, width: 240)
        WebInput(text: $focusedText).focused($focused).at(800, 120, width: 240)
          .onAppear { focused = true }
        WebTextArea("Placeholder", text: $empty).at(20, 170, width: 240)
        WebTextArea(text: $long).at(280, 170, width: 240)
        WebTextArea(text: $two, size: .sm, rows: 2).at(540, 170, width: 240)
      }
      Group {
        WebInput("Search", text: $empty, icon: .search).at(20, 270, width: 240)
        WebInput("Search", text: $empty, size: .sm, icon: .search) { WebKbd("⌘F") }.at(280, 270, width: 240)
        WebInput("Ghost", text: $empty, variant: .ghost).at(540, 270, width: 240)
        WebInput(text: $button) { WebButton(icon: .copy, label: "Copy", size: .iconXs, iconSize: 16) {} }.at(800, 270, width: 240)
        WebNumberField(value: $number, in: 0...100, size: .sm).at(20, 320, width: 160)
        WebNumberField(value: $number, in: 0...100).at(220, 320, width: 160)
        WebNumberField(value: $number, in: 0...100, size: .lg).at(420, 320, width: 160)
      }
      ForEach(Array([WebSelectSize.xs, .sm, .compact, .default, .lg].enumerated()), id: \.offset) { index, size in
        Button("Some value") {}.buttonStyle(.webSelect(size: size, fill: true)).at(20 + CGFloat(index) * 200, 370, width: 170)
        Button("Some value") {}.buttonStyle(.webSelect(size: size, variant: .ghost)).at(20 + CGFloat(index) * 200, 420)
      }
      Button {} label: { Text("Choose…").foregroundStyle(Theme.placeholder) }
        .buttonStyle(.webSelect(fill: true)).at(20, 470, width: 170)
      Button("Disabled") {}.buttonStyle(.webSelect(fill: true)).disabled(true).at(220, 470, width: 170)
      HStack(spacing: 8) {
        WebLabel("Label")
        WebInput(text: $empty, size: .sm).frame(width: 185.5)
      }.at(420, 470)
    }
  }

  private struct Menus: View {
    @State private var first = false
    @State private var third = false
    @State private var checks = [true, false, true, false, true]
    @State private var sort = "b"
    @State private var letter = "Beta"
    @State private var branch = "main"

    var body: some View {
      WebMenu(align: .start, isOpen: $first) {
        WebMenuItem("Rename", icon: .pencil, shortcut: "⌘R") {}
        WebMenuItem("Archive", icon: .archive) {}
        WebMenuItem("Copy path", icon: .copy, disabled: true) {}
        WebMenuDivider()
        WebMenuSection("Snooze") {
          WebMenuItem("Tomorrow", detail: "9:00 AM") {}
          WebMenuToggle("Show settled", isOn: $checks[0])
          WebMenuToggle("Show snoozed", isOn: $checks[1])
          WebMenuToggle("Switch on", isOn: $checks[2], style: .switch)
          WebMenuToggle("Switch off", isOn: $checks[3], style: .switch)
          WebMenuToggle("Trailing", isOn: $checks[4], style: .trailingCheck)
        }
        WebMenuDivider()
        WebMenuPicker(selection: $sort, options: [.init("a", "Newest first"), .init("b", "Oldest first")])
        WebMenuDivider()
        WebMenuSub("Move to", icon: .folder) {
          WebMenuItem("Alpha") {}
          WebMenuItem("Beta project") {}
        }
        WebMenuItem("Delete", icon: .trash2, role: .destructive) {}
      } label: {
        WebButtonLabel(title: "Menu")
      }
      .buttonStyle(.web(.outline)).at(20, 20)
      WebSelect(selection: $letter, options: ["Alpha", "Beta", "Gamma"].map { .init($0, $0) }, fill: true).at(420, 20, width: 200)
      WebCombobox(search: "Search branches...", isOpen: $third) {
        WebMenuPicker(selection: $branch, options: ["main", "develop", "feature/ui"].map { .init($0, $0) })
      } label: {
        WebButtonLabel(title: branch, icon: .gitBranch)
      }
      .buttonStyle(.web(.outline)).at(700, 20)
      Text("Right click").textStyle(.sm).padding(40).background(Theme.muted)
        .webContextMenu {
          WebMenuItem("Rename", icon: .pencil) {}
          WebMenuItem("Snooze", icon: .clock, detail: "9:00 AM") {}
          WebMenuDivider()
          WebMenuItem("Delete", icon: .trash2, role: .destructive) {}
        }
        .at(1000, 20)
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if Debug.environment["T3_GALLERY_CLOSED"] == nil { (first, third) = (true, true) } } }
    }
  }
}

extension WebGallery {
  private struct Floats: View {
    @State private var popover = false
    @State private var hover = false

    var body: some View {
      WebButton("Popover", variant: .outline) { popover.toggle() }
        .webPopover(isPresented: $popover, align: .start, width: 256) {
          VStack(alignment: .leading, spacing: Zoom.px(8)) {
            WebPopoverTitle("Title")
            Text("Some words in the popover that wrap.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          }
        }
        .at(20, 20)
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { popover = Debug.environment["T3_GALLERY_CLOSED"] == nil } }
      WebButton("Preview", variant: .outline) {}
        .webHoverCard { Text("Preview card text").textStyle(.xs).padding(Zoom.px(12)).frame(width: Zoom.px(254), alignment: .leading) }
        .at(400, 150)
      WebHoverCardBox { Text("Preview card text").textStyle(.xs).padding(Zoom.px(12)).frame(width: Zoom.px(254), alignment: .leading) }
        .at(400, 102)
      WebButton("Tooltip", variant: .outline) {}.webTooltip("Copy the path").at(700, 150)
      WebTooltipBox { Text("Copy the path") }.at(685.5, 119.5)
      WebButton("Tooltip", variant: .outline) {}.webTooltip("Search", shortcut: "⌘K", side: .bottom).at(900, 150)
      WebTooltipBox { HStack(spacing: Zoom.px(4)) { Text("Search"); WebKbd("⌘K") } }.at(890.5, 186)
      WebButton("Glass", variant: .outline) {}.webTooltip("A glass tooltip", side: .bottom, variant: .glass).at(1100, 150)
      WebTooltipBox(variant: .glass) { Text("A glass tooltip") }.at(1081, 186)
    }
  }

  private struct Dialogs: View {
    let scene: String
    @State private var dialog = false
    @State private var alert = false
    @State private var sheet = false
    @State private var name = "demo"
    @State private var nested = false

    var body: some View {
      WebButton("Behind") { Debug.trace("behind") }.at(20, 20)
        .webDialog(isPresented: $dialog) {
          WebDialog("Rename project", description: "Choose a new name for this project.") {
            WebInput(text: $name)
          } footer: {
            WebDialogClose()
            WebDialogAction("Save") {
              Debug.trace("saved \(name)")
              if Debug.environment["T3_GALLERY_NESTED"] == nil { dialog = false } else { nested = true }
            }
          }
          .webAlert("Overwrite?", isPresented: $nested, message: "A project has this name.") {
            WebButton("Overwrite", variant: .destructive) { (nested, dialog) = (false, false) }
          }
        }
        .webAlert("Delete thread?", isPresented: $alert, message: "This removes the thread and its history. You cannot undo it.") {
          WebButton("Delete", variant: .destructive) { alert = false }
        }
        .webSheet(isPresented: $sheet) {
          WebDialog("Details", description: "More about this item.") { EmptyView() }
        }
        .onAppear {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            switch scene {
            case "alert": alert = true
            case "sheet": sheet = true
            default: dialog = true
            }
          }
        }
    }
  }

  private struct Toasts: View {
    var body: some View {
      WebButton("Behind") { Debug.trace("behind") }.at(20, 20)
        .onAppear {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let time = Debug.environment["T3_GALLERY_CLOSED"] == nil ? nil : 2.0
            WebToasts.show(.success, "Saved", timeout: time)
            WebToasts.show(.info, "Update available", description: "Restart to use the new version.", timeout: time)
            WebToasts.show(
              .error, "Could not push", description: "The remote rejected the branch.",
              actions: [.init("Retry") { Debug.trace("retry") }], timeout: nil)
          }
        }
    }
  }
}

extension View {
  /// The same spot as the reference page's `left` and `top`.
  fileprivate func at(_ x: CGFloat, _ y: CGFloat, width: CGFloat? = nil) -> some View {
    frame(width: width, alignment: .topLeading).fixedSize(horizontal: width == nil, vertical: true).offset(x: x, y: y)
  }
}
