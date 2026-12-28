import AppKit
import SwiftUI
import T3Core
import T3Net

/// The chat transcript as one text document in one `NSTextView`.
///
/// Messages, Markdown, code and tables are attributed text, so TextKit lays
/// the whole loaded window out exactly and AppKit scrolls it natively, with
/// no row heights to guess. The few interactive rows (dividers with actions,
/// command output, plans) are SwiftUI views floated over an attachment of
/// their measured size, and they scroll with the text as subviews.
struct TranscriptDocument: NSViewRepresentable {
  struct Segment {
    enum Body {
      case text((inout TranscriptTextBuilder) -> Void)
      case widget(() -> AnyView)
    }

    let id: String
    /// Changes whenever the segment would render differently.
    let version: Int
    let body: Body
    /// Space under it, in CSS pixels.
    var spacing: CGFloat = 16
    /// Context menu items.
    var menu: [TranscriptMenuItem] = []
    /// The assistant message this text renders; a selection in it can be cited.
    var citeMessageId: String?
  }

  struct Layout: Equatable {
    var canvas: ChatCanvasMetrics
    var verticalPadding: CGFloat
    var zoom: CGFloat
    /// Room for the composer floating over the transcript's bottom edge.
    var bottomInset: CGFloat = 0
  }

  /// Scrolls `id` to the center once per new `serial`, or, with `top`, puts
  /// its top that far below the viewport's with an animation.
  struct Reveal: Equatable {
    let id: String
    let serial: Int
    var top: CGFloat?
  }

  /// Find-in-thread: rows with matches, and the active one.
  struct Find: Equatable {
    var query = ""
    var rows: Set<String> = []
    var active: String?
  }

  static let loaderId = "transcript-loader"

  let segments: [Segment]
  let layout: Layout
  var reveal: Reveal?
  var endSerial = 0
  var find = Find()
  let connection: RpcConnection?
  /// One per prompt in the loaded history, oldest first, for the prompt rail.
  var prompts: [PromptRailView.Item] = []
  var jump: (String) -> Void = { _ in }
  /// Whether the reader is at the latest message; the composer rests while they read back.
  var onFollowing: (Bool) -> Void = { _ in }
  /// Where a citation of this transcript points, and what takes it (the composer).
  var citeSource: (environmentId: String, threadId: String)?
  var onCite: (AssistantCitation) -> Void = { _ in }
  /// Nil where a side chat cannot start.
  var onAsk: ((AssistantCitation) -> Void)?
  /// Links in the text: opening one (false leaves it to the system), and its menu items.
  var openLink: (String) -> Bool = { _ in false }
  var linkMenu: (String) -> [TranscriptMenuItem] = { _ in [] }
  /// The reader neared the top while a loader segment is present.
  let reachedTop: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
  func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }

  /// Takes whatever SwiftUI offers; asking AppKit returns the text's current width.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  /// One placed segment: its text length and what it was built from.
  private struct Placed {
    let id: String
    var version: Int
    var length: Int
    var embeds: [(key: String, offset: Int)]
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate, @MainActor NSLayoutManagerDelegate {
    let scrollView = NSScrollView()
    private let storage = NSTextStorage()
    private let layoutManager = TranscriptLayoutManager()
    private let container = NSTextContainer()
    private let textView: TranscriptTextView
    private var placed: [Placed] = []
    /// Each placed segment's first character, in order.
    private var starts: [Int] = []
    private var links: [String: [String: () -> Void]] = [:]
    private var segmentsById: [String: Segment] = [:]
    private var widgets: [String: Widget] = [:]
    private var style: TranscriptStyle?
    private var layout: Layout?
    private var connection: RpcConnection?
    private var reachedTop: () -> Void = {}
    private var reveal: Reveal?
    private var endSerial = 0
    private var find = Find()
    /// Pinned to the bottom: growth scrolls along. Only the reader's own
    /// scrolling changes it.
    private var following = true {
      didSet {
        guard following != oldValue else { return }
        let following = following
        DispatchQueue.main.async { [weak self] in self?.onFollowing(following) }
      }
    }
    private var onFollowing: (Bool) -> Void = { _ in }
    private var citeSource: (environmentId: String, threadId: String)?
    private var onCite: (AssistantCitation) -> Void = { _ in }
    private var onAsk: ((AssistantCitation) -> Void)?
    private var openLink: (String) -> Bool = { _ in false }
    private var linkMenu: (String) -> [TranscriptMenuItem] = { _ in [] }
    private let toolbar = NSHostingView(rootView: SelectionToolbar(tooLong: false, cite: {}, ask: nil))
    private var pendingCitation: AssistantCitation?
    /// Set while this coordinator moves content, so the bounds observer does
    /// not mistake it for the reader scrolling.
    private var adjusting = false
    private var topRequested = false
    private var restyleScheduled = false
    private let rail = PromptRailView()
    private var promptIds: [String] = []
    private var railRows: [Int] = []
    private var railAtEnd = true
    private var visibleRows: NSRange?
    /// The segment and the link or button under the pointer.
    private var hovered: String?
    private var hoveredLink: NSRange?
    private var hoveredButton: Int?
    private var tipped: NSRange?
    private let tip = TipView(rootView: WebTooltipAnchor(key: nil, text: ""))
    /// The reader just opened or closed something here: what follows moves, not what they look at.
    private var holding = false

    override init() {
      storage.addLayoutManager(layoutManager)
      layoutManager.addTextContainer(container)
      layoutManager.allowsNonContiguousLayout = false
      container.lineFragmentPadding = 0
      container.widthTracksTextView = false
      container.heightTracksTextView = false
      textView = TranscriptTextView(frame: .zero, textContainer: container)
      super.init()
      layoutManager.delegate = self
      textView.delegate = self
      textView.isEditable = false
      textView.isSelectable = true
      textView.isRichText = true
      textView.drawsBackground = false
      textView.allowsUndo = false
      textView.usesFindBar = false
      textView.isVerticallyResizable = true
      textView.isHorizontallyResizable = false
      textView.autoresizingMask = [.width]
      textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
      textView.textContainerInset = .zero
      textView.hover = { [weak self] point in self?.hover(at: point) }
      textView.extraMenu = { [weak self] point in self?.menuItems(at: point) ?? [] }
      toolbar.isHidden = true
      textView.addSubview(toolbar)
      textView.addSubview(tip)
      textView.appearanceChanged = { [weak self] in self?.scheduleRestyle() }
      textView.selectionSettled = { [weak self] release in self?.updateToolbar(release: release) }

      scrollView.documentView = textView
      scrollView.addSubview(rail)
      scrollView.hasVerticalScroller = true
      scrollView.hasHorizontalScroller = false
      scrollView.horizontalScrollElasticity = .none
      scrollView.drawsBackground = false
      scrollView.contentView.drawsBackground = false
      scrollView.automaticallyAdjustsContentInsets = false
      scrollView.contentView.automaticallyAdjustsContentInsets = false
      let clip = scrollView.contentView
      clip.postsBoundsChangedNotifications = true
      clip.postsFrameChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
      NotificationCenter.default.addObserver(
        self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: clip)
    }

    // MARK: Update

    func update(_ next: TranscriptDocument) {
      reachedTop = next.reachedTop
      onFollowing = next.onFollowing
      citeSource = next.citeSource
      (onCite, onAsk) = (next.onCite, next.onAsk)
      (openLink, linkMenu) = (next.openLink, next.linkMenu)
      connection = next.connection
      rail.select = next.jump
      let reinset = next.layout != layout
      if reinset {
        layout = next.layout
        adjusting = true
        defer { adjusting = false }
        scrollView.contentInsets = NSEdgeInsets(
          top: next.layout.verticalPadding, left: 0,
          bottom: next.layout.bottomInset,
          right: 0)
        // The clip view otherwise takes them at its next layout, and until then stops every
        // scroll short of the end.
        scrollView.contentView.contentInsets = scrollView.contentInsets
      }
      segmentsById = Dictionary(next.segments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      adjusting = true
      let restyled = applyLane()
      adjusting = false
      apply(next.segments, rebuildAll: restyled)
      if reinset, following {
        // The composer is measured after the first scroll and grows later (a banner, a long
        // draft). AppKit keeps the old offset then, which leaves the last lines under it.
        adjusting = true
        scrollToBottom()
        adjusting = false
        refreshRail()
      }
      if let reveal = next.reveal, reveal != self.reveal { show(reveal) }
      reveal = next.reveal
      if next.endSerial != endSerial {
        endSerial = next.endSerial
        glide(to: textView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
      }
      if next.find != find || restyled {
        find = next.find
        highlightMatches()
      }
      let promptIds = next.prompts.map(\.id)
      if promptIds != self.promptIds || railRows.count != promptIds.count {
        self.promptIds = promptIds
        let index = Dictionary(placed.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        railRows = promptIds.map { index[$0] ?? -1 }
        visibleRows = nil
      }
      updateRail(next.prompts)
      checkTop()
    }

    /// Replaces only the segments whose id or version changed, keeping the
    /// reader's place (or the bottom, when following).
    private func apply(_ segments: [Segment], rebuildAll: Bool) {
      guard let style else { return }
      let oldIds = placed.map(\.id)
      let newIds = segments.map(\.id)
      let unchanged =
        !rebuildAll && oldIds == newIds && zip(placed, segments).allSatisfy { $0.version == $1.version }
      guard !unchanged else { return }
      adjusting = true
      defer { adjusting = false }
      let held = holding && following
      if held { following = false }
      defer { if held { following = atBottom } }
      let anchor = following ? nil : topAnchor()
      var prefix = 0
      while prefix < min(oldIds.count, newIds.count), oldIds[prefix] == newIds[prefix] { prefix += 1 }
      var suffix = 0
      while suffix < min(oldIds.count, newIds.count) - prefix,
        oldIds[oldIds.count - 1 - suffix] == newIds[newIds.count - 1 - suffix]
      {
        suffix += 1
      }
      storage.beginEditing()
      var next = placed
      // Last to first, so each edit leaves the offsets before it valid.
      for offset in 0..<suffix {
        let old = placed.count - 1 - offset
        replace(old, with: segments[newIds.count - 1 - offset], style: style, force: rebuildAll, in: &next)
      }
      let middleOld = prefix..<(placed.count - suffix)
      let start = middleOld.lowerBound < starts.count ? starts[middleOld.lowerBound] : storage.length
      let length = middleOld.reduce(0) { $0 + placed[$1].length }
      let built = NSMutableAttributedString()
      var middle: [Placed] = []
      for segment in segments[prefix..<(newIds.count - suffix)] {
        let (text, embeds) = render(segment, style: style)
        built.append(text)
        middle.append(Placed(id: segment.id, version: segment.version, length: text.length, embeds: embeds))
      }
      storage.replaceCharacters(in: NSRange(location: start, length: length), with: built)
      next.replaceSubrange(middleOld, with: middle)
      for index in stride(from: prefix - 1, through: 0, by: -1) {
        replace(index, with: segments[index], style: style, force: rebuildAll, in: &next)
      }
      storage.endEditing()
      placed = next
      reindex()
      let present = Set(newIds)
      // An answered card's row lives on as text, without its view.
      let hosted = Set(next.flatMap { $0.embeds.map(\.key) })
      for (key, widget) in widgets where !hosted.contains(key) {
        widget.host.view.removeFromSuperview()
        widgets[key] = nil
      }
      links = links.filter { present.contains($0.key) }
      if oldIds != newIds { topRequested = false }
      relayout(keeping: anchor)
    }

    /// Re-renders placed segment `index` in place if `segment` differs.
    private func replace(_ index: Int, with segment: Segment, style: TranscriptStyle, force: Bool, in next: inout [Placed]) {
      guard force || placed[index].version != segment.version else { return }
      let range = NSRange(location: starts[index], length: placed[index].length)
      let (text, embeds) = render(segment, style: style)
      storage.replaceCharacters(in: range, with: text)
      next[index] = Placed(id: segment.id, version: segment.version, length: text.length, embeds: embeds)
    }

    private func render(_ segment: Segment, style: TranscriptStyle) -> (NSAttributedString, [(key: String, offset: Int)]) {
      var builder = TranscriptTextBuilder(style: style, id: segment.id)
      builder.refresh = { [weak self] in self?.refresh(segment.id) }
      switch segment.body {
      case .text(let build): build(&builder)
      case .widget(let content):
        (builder.leading, builder.trailing) = (0, 0)
        builder.embed("", content)
      }
      builder.dropMargin()
      builder.space(style.px(segment.spacing))
      builder.flushGap()
      links[segment.id] = builder.links
      let text = builder.text
      for embed in builder.embeds {
        let widget = configureWidget("\(segment.id)/\(embed.key)", embed)
        text.addAttribute(.attachment, value: widget.attachment, range: NSRange(location: embed.offset, length: 1))
      }
      return (text, builder.embeds.map { ("\(segment.id)/\($0.key)", $0.offset) })
    }

    /// Renders one segment again as it is, keeping the reader's place.
    private func refresh(_ id: String) {
      guard let style, let index = placed.firstIndex(where: { $0.id == id }), let segment = segmentsById[id] else { return }
      let wasFollowing = following
      following = false
      let anchor = topAnchor()
      var next = placed
      replace(index, with: segment, style: style, force: true, in: &next)
      placed = next
      reindex()
      relayout(keeping: anchor)
      following = wasFollowing && atBottom
    }

    private func reindex() {
      starts = []
      starts.reserveCapacity(placed.count)
      var offset = 0
      for segment in placed {
        starts.append(offset)
        offset += segment.length
      }
    }

    /// Lays out the whole document, places the widgets and restores the view.
    private func relayout(keeping anchor: Anchor?) {
      adjusting = true
      defer { adjusting = false }
      layoutManager.ensureLayout(for: container)
      textView.sizeToFit()
      placeWidgets()
      if following { scrollToBottom() } else if let anchor { restore(anchor) }
      refreshRail()
      (hoveredLink, hoveredButton) = (nil, nil)
      showTip(nil)
      reveal(hovered, true)
    }

    // MARK: Lane

    /// Sizes the text to the lane. Returns whether the style changed, which
    /// rebuilds every segment.
    @discardableResult private func applyLane() -> Bool {
      guard let layout else { return false }
      let clip = scrollView.contentView.bounds
      let lane = layout.canvas.lane(width: clip.width)
      textView.frame.size.width = clip.width
      textView.textContainerInset = NSSize(width: lane.x, height: 0)
      container.size = NSSize(width: max(lane.width, 1), height: .greatestFiniteMagnitude)
      let next = TranscriptStyle(laneWidth: lane.width, zoom: layout.zoom, theme: ThemeStore.shared.look, dark: TranscriptTextBuilder.isDark)
      guard next != style else { return false }
      // A live resize reflows the text as it is; bubbles and widgets catch up when it settles.
      if style != nil, next.zoom == style?.zoom, next.theme == style?.theme, next.dark == style?.dark, scrollView.inLiveResize {
        scheduleRestyle()
        return false
      }
      style = next
      return true
    }

    private func scheduleRestyle() {
      guard !restyleScheduled else { return }
      restyleScheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
        guard let self else { return }
        restyleScheduled = false
        if scrollView.inLiveResize { return scheduleRestyle() }
        adjusting = true
        let restyled = applyLane()
        adjusting = false
        guard restyled else { return }
        apply(placed.compactMap { self.segmentsById[$0.id] }, rebuildAll: true)
        highlightMatches()
      }
    }

    // MARK: Widgets

    private func configureWidget(_ key: String, _ embed: TranscriptTextBuilder.Embed) -> Widget {
      let widget = widgets[key] ?? Widget()
      if widgets[key] == nil {
        widgets[key] = widget
        widget.resized = { [weak self] widget in self?.widgetResized(widget) }
        textView.addSubview(widget.host.view, positioned: .below, relativeTo: toolbar)
      }
      widget.host.rootView = AnyView(
        WidgetHover { embed.content() }
          .id(style?.zoom)
          .frame(width: embed.width, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
          .font(Theme.Text.sm)
          .webLineBreaks()
          .environment(\.rpcConnection, connection)
          .environment(\.openURL, OpenURLAction { [weak self] in self?.openLink($0.absoluteString) == true ? .handled : .systemAction }))
      widget.measure(width: embed.width)
      return widget
    }

    private func widgetResized(_ widget: Widget) {
      DispatchQueue.main.async { [weak self] in
        guard let self, let character = character(of: widget), widget.measure(width: widget.cell.size.width) else { return }
        let anchor = following ? nil : topAnchor()
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: character, length: 1), actualCharacterRange: nil)
        relayout(keeping: anchor)
      }
    }

    private func character(of widget: Widget) -> Int? {
      for (index, segment) in placed.enumerated() {
        if let embed = segment.embeds.first(where: { widgets[$0.key] === widget }) { return starts[index] + embed.offset }
      }
      return nil
    }

    private func placeWidgets() {
      let origin = textView.textContainerOrigin
      for (index, segment) in placed.enumerated() {
        for embed in segment.embeds {
          guard let widget = widgets[embed.key] else { continue }
          let glyph = layoutManager.glyphIndexForCharacter(at: starts[index] + embed.offset)
          let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
          widget.host.view.frame = NSRect(
            x: origin.x + line.minX + layoutManager.location(forGlyphAt: glyph).x, y: origin.y + line.minY,
            width: widget.cell.size.width, height: widget.cell.size.height)
        }
      }
    }

    /// Puts each line's baseline where its style says.
    func layoutManager(
      _ manager: NSLayoutManager, shouldSetLineFragmentRect line: UnsafeMutablePointer<NSRect>,
      lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
      in container: NSTextContainer, forGlyphRange glyphs: NSRange
    ) -> Bool {
      layoutManager.place(line, used, baseline: baselineOffset, glyphs: glyphs)
    }

    // MARK: Citations

    /// AssistantSelectionToolbar: a settled selection inside one assistant message can be cited.
    func textViewDidChangeSelection(_ notification: Notification) {
      // A drag shows the toolbar once the mouse is up (`selectionSettled`).
      if NSApp.currentEvent?.type == .leftMouseDragged || NSApp.currentEvent?.type == .leftMouseDown {
        toolbar.isHidden = true
        return
      }
      updateToolbar(release: nil)
    }

    private func updateToolbar(release: NSPoint?) {
      pendingCitation = citation(for: textView.selectedRange())
      guard let citation = pendingCitation else {
        toolbar.isHidden = true
        return
      }
      let tooLong = citation.text.utf16.count > AssistantCitation.maxText
      toolbar.rootView = SelectionToolbar(
        tooLong: tooLong, cite: { [weak self] in self?.finish { self?.onCite($0) } },
        ask: onAsk.map { ask in { [weak self] in self?.finish(ask) } })
      let glyphs = layoutManager.glyphRange(forCharacterRange: textView.selectedRange(), actualCharacterRange: nil)
      let origin = textView.textContainerOrigin
      let selected = layoutManager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
      let first = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 1), in: container)
      let size = toolbar.fittingSize
      let insets = scrollView.contentView.contentInsets
      var room = textView.visibleRect
      room = NSRect(x: room.minX, y: room.minY + insets.top, width: room.width, height: room.height - insets.top - insets.bottom)
      toolbar.frame = NSRect(
        origin: Self.toolbarOrigin(size: size, selected: selected, left: first.minX + origin.x, release: release, room: room, zoom: Zoom.shared.factor),
        size: size)
      toolbar.isHidden = false
    }

    /// `resolveSelectionToolbarPosition`: its first action under the pointer where a drag let go, else
    /// over the selection.
    private static func toolbarOrigin(
      size: NSSize, selected: NSRect, left: CGFloat, release: NSPoint?, room: NSRect, zoom: CGFloat
    ) -> NSPoint {
      let (gap, margin) = (6 * zoom, 8 * zoom)
      let right = room.maxX - margin - size.width
      let (top, bottom) = (room.minY + margin, room.maxY - margin - size.height)
      let x = max(room.minX + margin, min(release.map { $0.x - 16 * zoom } ?? left, right))
      if let release {
        let under = release.y - 14 * zoom
        if release.x - 16 * zoom <= right, under >= top, under <= bottom { return NSPoint(x: x, y: under) }
        let below = release.y + gap
        return NSPoint(x: x, y: max(top, min(below <= bottom ? below : release.y - gap - size.height, bottom)))
      }
      let above = max(selected.minY, room.minY) - gap - size.height
      let below = min(selected.maxY, room.maxY) + gap
      return NSPoint(x: x, y: above >= top ? above : below <= bottom ? below : top)
    }

    private func citation(for selection: NSRange) -> AssistantCitation? {
      guard let source = citeSource, selection.length > 0, let index = segmentIndex(atCharacter: selection.location),
        let messageId = segmentsById[placed[index].id]?.citeMessageId
      else { return nil }
      let start = starts[index]
      let end = start + placed[index].length
      guard NSMaxRange(selection) <= end else { return nil }
      let string = storage.string as NSString
      let text = TranscriptTextView.plain(storage, selection)
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      let before = max(start, selection.location - AssistantCitation.context)
      let after = min(end, NSMaxRange(selection) + AssistantCitation.context)
      return AssistantCitation(
        environmentId: source.environmentId, threadId: source.threadId, messageId: messageId, text: text,
        start: selection.location - start, end: NSMaxRange(selection) - start,
        prefix: string.substring(with: NSRange(location: before, length: selection.location - before)),
        suffix: string.substring(with: NSRange(location: NSMaxRange(selection), length: after - NSMaxRange(selection))))
    }

    private func finish(_ action: (AssistantCitation) -> Void) {
      guard let citation = pendingCitation else { return }
      action(citation)
      textView.setSelectedRange(NSRange(location: NSMaxRange(textView.selectedRange()), length: 0))
      toolbar.isHidden = true
    }

    private func segmentIndex(atCharacter character: Int) -> Int? {
      guard !starts.isEmpty else { return nil }
      var (low, high) = (0, starts.count - 1)
      while low < high {
        let middle = (low + high + 1) / 2
        if starts[middle] <= character { low = middle } else { high = middle - 1 }
      }
      return low
    }

    private func segmentIndex(at point: NSPoint) -> Int? {
      guard storage.length > 0 else { return nil }
      let origin = textView.textContainerOrigin
      let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
      let glyph = layoutManager.glyphIndex(for: local, in: container)
      return segmentIndex(atCharacter: layoutManager.characterIndexForGlyph(at: glyph))
    }

    /// The segment's rect in text view coordinates, including its spacing.
    private func rect(ofSegment index: Int) -> NSRect {
      let range = layoutManager.glyphRange(
        forCharacterRange: NSRange(location: starts[index], length: placed[index].length), actualCharacterRange: nil)
      var rect = layoutManager.boundingRect(forGlyphRange: range, in: container)
      rect.origin.x += textView.textContainerOrigin.x
      rect.origin.y += textView.textContainerOrigin.y
      return rect
    }

    // MARK: Scrolling

    private var clip: NSClipView { scrollView.contentView }

    private var atBottom: Bool {
      clip.bounds.maxY >= textView.frame.height + scrollView.contentInsets.bottom - 48
    }

    private func scroll(to y: CGFloat) {
      clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
      scrollView.reflectScrolledClipView(clip)
    }

    private func scrollToBottom() {
      scroll(to: textView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
    }

    private struct Anchor {
      let id: String
      let offset: CGFloat
      let height: CGFloat
      let style: TranscriptStyle?
    }

    /// The first segment in view and how far the viewport's top sits into it.
    private func topAnchor() -> Anchor? {
      let top = clip.bounds.minY
      guard let index = segmentIndex(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: max(top, 0))) else {
        return nil
      }
      let rect = rect(ofSegment: index)
      return Anchor(id: placed[index].id, offset: top - rect.minY, height: rect.height, style: style)
    }

    /// Puts the anchor segment back where it was. After a reflow (zoom or
    /// width), the offset scales with the segment's height.
    private func restore(_ anchor: Anchor) {
      guard let index = placed.firstIndex(where: { $0.id == anchor.id }) else { return }
      let rect = rect(ofSegment: index)
      let offset = anchor.style == style ? anchor.offset : anchor.offset * rect.height / max(anchor.height, 1)
      scroll(to: rect.minY + offset)
    }

    private func show(_ reveal: Reveal) {
      guard let index = placed.firstIndex(where: { $0.id == reveal.id }) else { return }
      let rect = rect(ofSegment: index)
      guard let top = reveal.top else {
        adjusting = true
        scroll(to: rect.midY - clip.bounds.height / 2)
        adjusting = false
        following = atBottom
        return
      }
      following = false
      glide(to: rect.minY - top)
    }

    private func glide(to y: CGFloat) {
      let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin
      if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return scroll(to: target.y) }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.3
        context.allowsImplicitAnimation = true
        clip.animator().setBoundsOrigin(target)
        scrollView.reflectScrolledClipView(clip)
      }
    }

    private func checkTop() {
      guard !topRequested, placed.first?.id == TranscriptDocument.loaderId, clip.bounds.minY < clip.bounds.height
      else { return }
      topRequested = true
      DispatchQueue.main.async { [weak self] in self?.reachedTop() }
    }

    @objc private func boundsChanged() {
      guard !adjusting else { return }
      following = atBottom
      refreshRail()
      checkTop()
    }

    @objc private func frameChanged() {
      let anchor = following ? nil : topAnchor()
      adjusting = true
      let restyled = applyLane()
      adjusting = false
      if restyled {
        apply(placed.compactMap { segmentsById[$0.id] }, rebuildAll: true)
        highlightMatches()
      } else {
        relayout(keeping: anchor)
      }
      rail.frame.size.height = scrollView.bounds.height
      refreshRail()
      checkTop()
    }

    // MARK: Find

    /// Tints the query in matching segments, more strongly in the active one.
    private func highlightMatches() {
      let whole = NSRange(location: 0, length: storage.length)
      layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
      let query = find.query
      guard !query.isEmpty else { return }
      let string = storage.string as NSString
      for (index, segment) in placed.enumerated() where find.rows.contains(segment.id) {
        let color = Theme.ns(segment.id == find.active ? .searchMatchActive : .searchMatch)
        let end = starts[index] + segment.length
        var from = starts[index]
        while from < end {
          let found = string.range(
            of: query, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: end - from))
          guard found.location != NSNotFound, found.length > 0 else { break }
          layoutManager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: found)
          from = NSMaxRange(found)
        }
      }
    }

    // MARK: Hover actions

    private func hover(at point: NSPoint?) {
      let id = point.flatMap { segmentIndex(at: $0) }.map { placed[$0].id }
      if id != hovered {
        reveal(hovered, false)
        hovered = id
        reveal(id, true)
      }
      let character = point.flatMap { character(at: $0) }
      hoverButton(character)
      hoverLink(character)
      showTip(character)
    }

    /// The web's tooltip for what the pointer is on: a `.toolTip`, or a link's address.
    private func showTip(_ character: Int?) {
      var (range, text) = (NSRange(), "")
      if let character, character < storage.length {
        let whole = NSRange(location: 0, length: storage.length)
        if let help = storage.attribute(.toolTip, at: character, longestEffectiveRange: &range, in: whole) as? String {
          text = help
        } else if let link = storage.attribute(.link, at: character, longestEffectiveRange: &range, in: whole) as? URL,
          link.scheme != TranscriptTextBuilder.scheme
        {
          text = link.absoluteString
        }
      }
      let next = text.isEmpty ? nil : range
      guard next != tipped else { return }
      tipped = next
      if let character, next != nil {
        let glyph = layoutManager.glyphIndexForCharacter(at: character)
        var line = NSRange()
        _ = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        let glyphs = NSIntersectionRange(line, layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil))
        let origin = textView.textContainerOrigin
        tip.frame = layoutManager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
      }
      tip.rootView = WebTooltipAnchor(key: next?.location, text: text, variant: text.contains("/") ? .path : .default)
    }

    /// `showTip` draws the web's instead.
    func textView(_ textView: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt index: Int) -> String? { nil }

    /// Shows what a segment keeps for the pointer: timestamps, chevrons and message actions.
    private func reveal(_ id: String?, _ on: Bool) {
      guard let id, let index = placed.firstIndex(where: { $0.id == id }) else { return }
      let range = NSRange(location: starts[index], length: placed[index].length)
      storage.enumerateAttribute(.transcriptReveal, in: range) { color, range, _ in
        guard let color else { return }
        if on {
          layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
        } else {
          layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        }
      }
      storage.enumerateAttribute(.attachment, in: range) { value, range, _ in
        guard let cell = (value as? NSTextAttachment)?.attachmentCell as? TranscriptIconCell, cell.reveals, cell.revealed != on else { return }
        cell.revealed = on
        layoutManager.invalidateDisplay(forCharacterRange: range)
      }
    }

    private func button(at character: Int) -> TranscriptButtonCell? {
      guard character < storage.length else { return nil }
      return (storage.attribute(.attachment, at: character, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell as? TranscriptButtonCell
    }

    private func set(_ character: Int, _ look: TranscriptButtonCell.Look) {
      guard let cell = button(at: character), cell.look != look else { return }
      cell.look = look
      layoutManager.invalidateDisplay(forCharacterRange: NSRange(location: character, length: 1))
    }

    private func hoverButton(_ character: Int?) {
      let next = character.flatMap { button(at: $0) == nil ? nil : $0 }
      guard next != hoveredButton else { return }
      if let old = hoveredButton, button(at: old)?.look == .hovered { set(old, .idle) }
      hoveredButton = next
      if let next, button(at: next)?.look == .idle { set(next, .hovered) }
    }

    private func hoverLink(_ character: Int?) {
      var range: NSRange?
      if let character, storage.attribute(.link, at: character, effectiveRange: nil) != nil {
        var whole = NSRange()
        _ = storage.attribute(.link, at: character, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
        range = whole
      }
      guard range != hoveredLink else { return }
      let whole = NSRange(location: 0, length: storage.length)
      if let old = hoveredLink.map({ NSIntersectionRange($0, whole) }), old.length > 0 {
        layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: old)
        storage.enumerateAttribute(.transcriptHoverInk, in: old) { color, range, _ in
          if color != nil { layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range) }
        }
      }
      hoveredLink = range
      guard let range else { return }
      storage.enumerateAttribute(.transcriptUnderline, in: range) { on, range, _ in
        guard on != nil else { return }
        let dotted = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
        layoutManager.addTemporaryAttribute(.underlineStyle, value: dotted, forCharacterRange: range)
      }
      storage.enumerateAttribute(.transcriptHoverInk, in: range) { color, range, _ in
        guard let color else { return }
        layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
      }
    }

    private func menuItems(at point: NSPoint) -> [NSMenuItem] {
      guard let index = segmentIndex(at: point), let segment = segmentsById[placed[index].id] else { return [] }
      var entries: [TranscriptMenuItem] = []
      if let character = character(at: point) {
        if let link = storage.attribute(.link, at: character, effectiveRange: nil) as? URL, link.scheme != TranscriptTextBuilder.scheme {
          entries += linkMenu(link.absoluteString)
        }
        if let box = storage.attribute(.transcriptTable, at: character, effectiveRange: nil) as? TableBox {
          entries += TableCopy.items(box.table)
        }
      }
      entries += segment.menu
      return entries.map(MenuAction.item)
    }

    /// The character drawn under `point`; nil past the end of a line.
    private func character(at point: NSPoint) -> Int? {
      let origin = textView.textContainerOrigin
      let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
      let glyph = layoutManager.glyphIndex(for: local, in: container)
      guard storage.length > 0,
        layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local)
      else { return nil }
      return layoutManager.characterIndexForGlyph(at: glyph)
    }

    // MARK: Links

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)),
        url.scheme == TranscriptTextBuilder.scheme
      else {
        return openLink((link as? URL)?.absoluteString ?? link as? String ?? "")
      }
      let path = url.pathComponents
      guard path.count == 3, let action = links[path[1]]?[path[2]] else { return true }
      holding = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.holding = false }
      action()
      if button(at: charIndex)?.confirms == true {
        set(charIndex, .confirmed)
        let cell = button(at: charIndex)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
          guard let cell, cell.look == .confirmed else { return }
          cell.look = .idle
          textView.needsDisplay = true
        }
      }
      return true
    }

    // MARK: Prompt rail

    private func updateRail(_ prompts: [PromptRailView.Item]) {
      guard let layout else { return }
      rail.frame = NSRect(x: 0, y: 0, width: Zoom.px(376), height: scrollView.bounds.height)
      rail.paneHeight = layout.canvas.height
      rail.update(
        items: prompts, rows: railRows,
        gutter: layout.canvas.lane(width: scrollView.bounds.width).x / layout.zoom, zoom: layout.zoom)
      refreshRail()
    }

    /// Hands the rail the segments in view when they change.
    private func refreshRail() {
      let bounds = clip.bounds
      guard let first = segmentIndex(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: max(bounds.minY, 0))),
        let last = segmentIndex(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: max(bounds.maxY - 1, 0)))
      else { return }
      let rows = NSRange(location: first, length: last - first + 1)
      guard rows != visibleRows || atBottom != railAtEnd else { return }
      railAtEnd = atBottom
      visibleRows = rows
      rail.setVisible(first...last, atEnd: atBottom)
    }
  }
}

/// The transcript's text view: reports the segment under the pointer and
/// adds the segment's actions to its context menu.
final class TranscriptTextView: NSTextView {
  var hover: (NSPoint?) -> Void = { _ in }
  var extraMenu: (NSPoint) -> [NSMenuItem] = { _ in [] }
  /// After a mouse selection ends (NSTextView tracks a drag inside `mouseDown`), with where a
  /// single click's drag let go.
  var selectionSettled: (NSPoint?) -> Void = { _ in }
  var appearanceChanged: () -> Void = {}
  private var tracking: NSTrackingArea?

  /// A double-click on inline code takes the whole snippet, not one word of it.
  override func selectionRange(forProposedRange proposed: NSRange, granularity: NSSelectionGranularity) -> NSRange {
    if granularity == .selectByWord, let storage = textStorage, proposed.location < storage.length {
      let whole = NSRange(location: 0, length: storage.length)
      var code = NSRange()
      if storage.attribute(.transcriptCode, at: proposed.location, longestEffectiveRange: &code, in: whole) != nil {
        return proposed.length == 0 ? code : NSUnionRange(code, super.selectionRange(forProposedRange: proposed, granularity: granularity))
      }
    }
    return super.selectionRange(forProposedRange: proposed, granularity: granularity)
  }

  /// Buttons and labels drawn in the text stay out of copies, and the space between blocks is one blank line.
  override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    guard type == .string, let storage = textStorage else { return super.writeSelection(to: board, type: type) }
    let text = selectedRanges.map { TranscriptTextView.plain(storage, $0.rangeValue) }.joined(separator: "\n")
    return board.setString(text, forType: .string)
  }

  static func plain(_ storage: NSAttributedString, _ range: NSRange) -> String {
    var result = ""
    var afterGap = true
    storage.enumerateAttributes(in: range) { attributes, range, _ in
      if attributes[.transcriptSkip] != nil { return }
      if attributes[.transcriptGap] != nil {
        if !afterGap { result += "\n" }
        afterGap = true
        return
      }
      afterGap = false
      result += (storage.string as NSString).substring(with: range)
    }
    return result.replacing("\u{2028}", with: "\n").replacing("\u{A0}", with: " ").trimmingCharacters(in: .newlines)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    appearanceChanged()
  }

  override func mouseDown(with event: NSEvent) {
    super.mouseDown(with: event)
    let last = NSApp.currentEvent.flatMap { $0.type == .leftMouseUp ? convert($0.locationInWindow, from: nil) : nil }
    selectionSettled(event.clickCount == 1 ? last : nil)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  /// A panel floating over the text (the composer, the details panel) covers it:
  /// AppKit still finds this view's I-beam under it, so the cursor turns back to an arrow.
  private func covered(_ event: NSEvent) -> Bool {
    guard let root = window?.contentView?.superview, let hit = root.hitTest(root.convert(event.locationInWindow, from: nil))
    else { return false }
    return !(hit === self || hit.isDescendant(of: self))
  }

  override func mouseMoved(with event: NSEvent) {
    if covered(event) {
      NSCursor.arrow.set()
      hover(nil)
      return
    }
    super.mouseMoved(with: event)
    hover(convert(event.locationInWindow, from: nil))
  }

  override func cursorUpdate(with event: NSEvent) {
    if covered(event) { NSCursor.arrow.set() } else { super.cursorUpdate(with: event) }
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    hover(nil)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event) ?? NSMenu()
    let items = extraMenu(convert(event.locationInWindow, from: nil))
    guard !items.isEmpty else { return menu }
    menu.insertItem(.separator(), at: 0)
    for item in items.reversed() { menu.insertItem(item, at: 0) }
    return menu
  }
}

/// Runs a closure from an `NSMenuItem`.
@MainActor final class MenuAction: NSObject {
  let run: () -> Void
  init(_ run: @escaping () -> Void) { self.run = run }
  @objc func runAction() { run() }

  static func item(_ entry: TranscriptMenuItem) -> NSMenuItem {
    let action = MenuAction(entry.run)
    let item = NSMenuItem(title: entry.title, action: #selector(runAction), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    return item
  }
}

/// A SwiftUI row floated over its attachment in the text.
@MainActor private final class Widget {
  let host = NSHostingController(rootView: AnyView(EmptyView()))
  let cell = WidgetCell()
  let attachment = NSTextAttachment()
  var resized: ((Widget) -> Void)?
  private var observation: NSKeyValueObservation?

  init() {
    attachment.attachmentCell = cell
    host.sizingOptions = [.preferredContentSize]
    host.safeAreaRegions = []
    host.sceneBridgingOptions = []
    observation = host.observe(\.preferredContentSize) { [weak self] host, _ in
      MainActor.assumeIsolated {
        guard let self, abs(host.preferredContentSize.height - self.cell.size.height) > 0.5 else { return }
        self.resized?(self)
      }
    }
  }

  /// Measures the view at `width`. Returns whether its size changed.
  @discardableResult func measure(width: CGFloat) -> Bool {
    let height = max(1, host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up))
    let size = NSSize(width: width, height: height)
    guard size != cell.size else { return false }
    cell.size = size
    return true
  }
}

/// Reserves a widget's space in the text; the widget's own view draws it.
private final class WidgetCell: NSTextAttachmentCell {
  var size = NSSize.zero
  override func cellSize() -> NSSize { size }
  override func cellBaselineOffset() -> NSPoint { .zero }
  override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
  override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int, layoutManager: NSLayoutManager) {}
  override func wantsToTrackMouse() -> Bool { false }
}

/// Tooltips and text selection only for the widget under the pointer: each
/// costs AppKit work on every scrolled frame.
private struct WidgetHover<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @State private var hovered = false

  var body: some View {
    content()
      .environment(\.transcriptSelectable, hovered)
      .environment(\.transcriptRowHovered, hovered)
      .onHover { hovered = $0 }
  }
}

private final class TipView: NSHostingView<WebTooltipAnchor> {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// AssistantSelectionToolbar.tsx.
private struct SelectionToolbar: View {
  let tooLong: Bool
  let cite: () -> Void
  let ask: (() -> Void)?

  var body: some View {
    HStack(spacing: Zoom.px(2)) {
      WebButton(tooLong ? "Shorten selection" : "Cite", icon: .quote, variant: .ghost, size: .sm, action: cite)
        .accessibilityLabel(tooLong ? "Selection is too long to cite" : "Cite selection in composer")
      if let ask { WebButton("Ask in side chat", icon: .messagesSquare, variant: .ghost, size: .sm, action: ask) }
    }
    .disabled(tooLong)
    .padding(Zoom.px(4) + Theme.borderWidth)
    .box(Theme.popover, border: Theme.border, radius: Theme.Radius.lg, shadow: .lg)
    .fixedSize()
    .accessibilityElement(children: .contain).accessibilityLabel("Selection actions")
    .webLineBreaks()
  }
}
