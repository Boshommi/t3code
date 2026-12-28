import SwiftUI
import T3Core

/// PullRequestGuideTab.tsx: a tour of the change, one stop at a time.
struct PullRequestGuideTab: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let width: CGFloat
  let openFile: (String) -> Void
  let finishReview: () -> Void

  private var settings: String { "Check the review guide model in Settings → Source control & issues." }

  var body: some View {
    let guide = model.guide?["guide"] ?? .null
    let head = model.guide?["currentHeadSha"]?.string
    let run = model.guide?["run"]
    let failure = run?["_tag"]?.string == "Failed" && run?["headSha"]?.string == head ? run?["detail"]?.string : nil
    Group {
      if guide.isNull {
        empty(failure)
      } else {
        PullRequestTour(model: model, handoffs: handoffs, guide: guide, width: width, openFile: openFile, finishReview: finishReview) {
          if model.writingGuide || failure != nil || head.map({ $0 != guide["headSha"]?.string }) == true { banner(failure) }
        }
        .task { if model.files == nil { await model.loadDiff() } }
      }
    }
    .onAppear { model.showsGuide = true }
    .onDisappear { model.showsGuide = false }
  }

  private func write(_ label: String, size: WebButtonSize) -> some View {
    WebButton(
      model.writingGuide ? "Reading the change..." : label, icon: .scrollText, variant: .outline, size: size, loading: model.writingGuide
    ) { Task { await model.generateGuide() } }
    .disabled(model.busy || model.writingGuide)
  }

  private func empty(_ failure: String?) -> some View {
    VStack(spacing: Zoom.px(8)) {
      Text(model.writingGuide ? "Writing a review guide" : failure == nil ? "No review guide yet" : "Could not write a review guide")
        .textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
      Text(
        model.writingGuide
          ? "An agent is reading the change. A large one takes a few minutes. You can leave; you will be told when it is ready."
          : failure == nil
            ? "A guide is a tour of the change: stops through the code in reading order, with the calls only a maintainer can make." : settings
      )
      .textStyle(.xs).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center).frame(maxWidth: Zoom.px(448))
      if model.canOperate { write(failure == nil ? "Write guide" : "Try again", size: .sm) }
      if let failure, !model.writingGuide { PullRequestTechnicalDetails(text: failure).frame(maxWidth: Zoom.px(512)) }
    }
    .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(40))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func banner(_ failure: String?) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      WebCallout(
        nil, icon: model.writingGuide ? .loaderCircle : .triangleAlert,
        description: model.writingGuide
          ? "Rewriting this guide. You will be told when the new one is ready."
          : failure == nil ? "Written before the latest push." : "Could not rewrite this guide. \(settings)",
        variant: model.writingGuide ? .info : .warning
      ) {
        if !model.writingGuide, model.canOperate { write("Rewrite", size: .xs) }
      }
      if let failure, !model.writingGuide { PullRequestTechnicalDetails(text: failure) }
    }
  }
}

@MainActor private enum PullRequestTourProgress { static var kept: [String: (Int, Set<Int>)] = [:] }

/// GuideTour.tsx.
private struct PullRequestTour<Banner: View>: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let guide: JSON
  let width: CGFloat
  let openFile: (String) -> Void
  let finishReview: () -> Void
  @ViewBuilder let banner: Banner
  @State private var railOpen = false
  @State private var progress = Progress()
  @State private var keys: Any?
  @FocusState private var focused: Bool

  /// Where the reader is, kept while the app runs.
  private struct Progress {
    var position = 0
    var seen: Set<Int> = []
  }

  private var key: String { "\(model.ref.storageKey)|\(guide["headSha"]?.string ?? "")" }

  var body: some View {
    let stops = guide["stops"]?.array ?? []
    let position = max(0, min(progress.position, stops.count - 1))
    let wide = width >= Zoom.px(896)
    ScrollViewReader { proxy in
      ScrollView {
        HStack(alignment: .top, spacing: Zoom.px(24)) {
          if wide { rail(stops, position, proxy).frame(width: Zoom.px(256)) }
          VStack(alignment: .leading, spacing: Zoom.px(16)) {
            banner
            if let error = model.diffError {
              Text("The diff could not be loaded, so excerpts are missing: \(error)").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            }
            if stops.indices.contains(position) {
              VStack(alignment: .leading, spacing: Zoom.px(20)) {
                head(stops, position, wide, proxy)
                PullRequestStop(model: model, handoffs: handoffs, stop: stops[position], index: position, openFile: openFile)
                foot(stops, position, proxy)
              }
              .id(position)
            } else {
              Text("This change has no files to tour.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Zoom.px(16)).frame(maxWidth: Zoom.px(1600)).frame(maxWidth: .infinity)
        .id("top")
      }
      .onAppear { watch(stops.count, proxy) }
      .onDisappear {
        keys.map(NSEvent.removeMonitor)
        keys = nil
      }
    }
    .onAppear { if let kept = PullRequestTourProgress.kept[key] { progress = Progress(position: kept.0, seen: kept.1) } }
  }

  private func go(_ next: Int, _ count: Int, _ proxy: ScrollViewProxy) {
    let next = max(0, min(next, count - 1))
    if next > progress.position { progress.seen.insert(progress.position) }
    progress.position = next
    PullRequestTourProgress.kept[key] = (next, progress.seen)
    railOpen = false
    proxy.scrollTo("top", anchor: .top)
  }

  /// J and K step through the stops, while nothing takes typing.
  private func watch(_ count: Int, _ proxy: ScrollViewProxy) {
    guard keys == nil else { return }
    keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard let step = ["j": 1, "k": -1][event.charactersIgnoringModifiers ?? ""], event.window?.isKeyWindow == true,
        event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, !(event.window?.firstResponder is NSText)
      else { return event }
      go(progress.position + step, count, proxy)
      return nil
    }
  }

  private func head(_ stops: [JSON], _ position: Int, _ wide: Bool, _ proxy: ScrollViewProxy) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(spacing: Zoom.px(4)) {
        if wide {
          Text("Stop \(position + 1) of \(stops.count)").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
        } else {
          Button { railOpen.toggle() } label: {
            HStack(spacing: Zoom.px(6)) {
              Text("Stop \(position + 1) of \(stops.count)").textStyle(.xs, .medium).monospacedDigit()
              Icon(.chevronDown, size: 14).rotationEffect(.degrees(railOpen ? 180 : 0))
            }
          }
          .buttonStyle(.web(.ghostMuted, size: .xs))
        }
        Spacer(minLength: 0)
        WebButton(icon: .chevronUp, label: "Previous stop", variant: .outline, size: .iconXs) { go(position - 1, stops.count, proxy) }
          .disabled(position == 0)
        WebButton(icon: .chevronDown, label: "Next stop", variant: .outline, size: .iconXs) { go(position + 1, stops.count, proxy) }
          .disabled(position == stops.count - 1)
        if width >= Zoom.px(480) {
          HStack(spacing: Zoom.px(2)) {
            WebKbd("J")
            WebKbd("K")
          }
          .padding(.leading, Zoom.px(4)).accessibilityHidden(true)
        }
      }
      if railOpen, !wide { rail(stops, position, proxy) }
    }
  }

  @ViewBuilder private func foot(_ stops: [JSON], _ position: Int, _ proxy: ScrollViewProxy) -> some View {
    HStack {
      Spacer(minLength: 0)
      if stops.indices.contains(position + 1) {
        WebButton("Next: \(stops[position + 1]["title"]?.string ?? "")", trailingIcon: .arrowRight, size: .multiline) {
          go(position + 1, stops.count, proxy)
        }
      } else if model.canReview || model.canComment {
        WebButton("Finish review", icon: .messageSquare) {
          progress.seen.insert(position)
          PullRequestTourProgress.kept[key] = (position, progress.seen)
          finishReview()
        }
      }
    }
    .padding(.top, Zoom.px(16))
    .overlay(alignment: .top) { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
  }

  private func rail(_ stops: [JSON], _ position: Int, _ proxy: ScrollViewProxy) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      if width >= Zoom.px(896) {
        Text("\(progress.seen.count) of \(stops.count) read").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
      }
      VStack(spacing: Zoom.px(2)) {
        ForEach(Array(stops.enumerated()), id: \.offset) { index, stop in
          PullRequestHovering { hovering in
            Button { go(index, stops.count, proxy) } label: {
              HStack(alignment: .top, spacing: Zoom.px(8)) {
                bullet(index)
                VStack(alignment: .leading, spacing: Zoom.px(2)) {
                  Text(stop["title"]?.string ?? "").textStyle(.sm).foregroundStyle(Theme.foreground).multilineTextAlignment(.leading)
                  HStack(spacing: Zoom.px(6)) {
                    if stop["attention"]?.isNull == false { WebBadge("Look closely", variant: .warning, size: .sm) }
                    let count = PullRequestStop.paths(stop).count
                    Text(count == 0 ? "Context, no code" : PullRequestLook.plural(count, "file"))
                  }
                  .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
                }
                Spacer(minLength: 0)
              }
              .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
              .background(index == position ? Theme.accent : hovering ? Theme.accent.opacity(0.5) : .clear, in: rounded(Theme.Radius.md))
              .contentShape(Rectangle())
            }
            .buttonStyle(.webBare)
            .accessibilityAddTraits(index == position ? .isSelected : [])
          }
        }
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Review tour")
  }

  private func bullet(_ index: Int) -> some View {
    let seen = progress.seen.contains(index)
    return ZStack {
      Circle().strokeBorder(seen ? Theme.success.opacity(0.4) : Theme.border, lineWidth: Theme.borderWidth)
      if seen {
        Icon(.check, size: 12).foregroundStyle(Theme.successForeground).accessibilityLabel("Stop \(index + 1), read")
      } else {
        Text("\(index + 1)").textStyle(.xs2).monospacedDigit().foregroundStyle(Theme.mutedForeground)
      }
    }
    .frame(width: Zoom.px(20), height: Zoom.px(20))
  }
}

struct PullRequestNoteMarker: View {
  let marker: String
  init(_ marker: String) { self.marker = marker }

  var body: some View {
    Text(marker).textStyle(.xs3, .medium).monospacedDigit().foregroundStyle(Theme.infoForeground)
      .frame(width: Zoom.px(18), height: Zoom.px(18)).background(Theme.info.opacity(0.16), in: Circle())
      .accessibilityHidden(true)
  }
}

/// GuideStop.tsx: what one stop says, and the code it is about.
private struct PullRequestStop: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let stop: JSON
  let index: Int
  let openFile: (String) -> Void
  @State private var opened: Set<String> = []

  static func paths(_ stop: JSON) -> [String] {
    var seen: Set<String> = []
    return ((stop["excerpts"]?.array ?? []) + (stop["files"]?.array ?? [])).compactMap { $0["path"]?.string }.filter { seen.insert($0).inserted }
  }

  private static let calls = [
    "tradeoff": "A tradeoff to weigh", "contract": "A contract to check", "product": "A product call", "risk": "A risk to judge",
    "accessibility": "An accessibility call",
  ]

  private static func marker(_ index: Int) -> String { index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : "\(index + 1)" }

  var body: some View {
    let excerpts = stop["excerpts"]?.array ?? []
    let notes = (stop["notes"]?.array ?? []).enumerated().map { (marker: Self.marker($0.offset), note: $0.element) }
    let shown = Set(excerpts.compactMap { $0["path"]?.string })
    let others = (stop["files"]?.array ?? []).filter { !shown.contains($0["path"]?.string ?? "") }
    let questions = (stop["questions"]?.array ?? []).compactMap(\.string)
    VStack(alignment: .leading, spacing: Zoom.px(20)) {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        Text(stop["title"]?.string ?? "").textStyle(.lg, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
        if let summary = stop["summary"]?.string, !summary.isEmpty {
          MarkdownView(text: summary).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
        }
      }
      .frame(maxWidth: Zoom.px(960), alignment: .leading)
      if let attention = stop["attention"], !attention.isNull {
        WebCallout(Self.calls[attention["kind"]?.string ?? ""], icon: .eye, description: attention["note"]?.string)
      }
      if !excerpts.isEmpty {
        VStack(alignment: .leading, spacing: Zoom.px(16)) {
          ForEach(Array(excerpts.enumerated()), id: \.offset) { _, excerpt in
            PullRequestExcerpt(
              model: model, handoffs: handoffs, excerpt: excerpt,
              notes: notes.filter { $0.note["path"]?.string == excerpt["path"]?.string }
                .map { (marker: $0.marker, line: $0.note["line"]?.int ?? 0, title: $0.note["title"]?.string ?? "") }, openFile: openFile)
          }
        }
      }
      if !notes.isEmpty { noteList(notes) }
      if !others.isEmpty {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          heading(excerpts.isEmpty ? "Files in this stop" : "Also in this stop")
          WebList { ForEach(others, id: \.self["path"]) { file in otherFile(file) } }
        }
      }
      if !questions.isEmpty || handoffs.app != nil {
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          if !questions.isEmpty { heading("Questions to consider") }
          ForEach(questions, id: \.self) { question in self.question(question) }
          if handoffs.app != nil {
            WebButton("Ask about this stop", icon: .messageCircleQuestion, variant: .ghostMuted, size: .sm) { ask("") }
          }
        }
      }
    }
  }

  private func heading(_ text: String) -> some View { Text(text).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground) }

  private func ask(_ question: String) {
    if let detail = model.detail { handoffs.ask(question, about: stop, at: index, of: detail) }
  }

  @ViewBuilder private func question(_ text: String) -> some View {
    if handoffs.app == nil {
      Text(text).textStyle(.sm).foregroundStyle(Theme.foreground)
    } else {
      PullRequestHovering { hovering in
        Button { ask(text) } label: {
          HStack(alignment: .top, spacing: Zoom.px(8)) {
            Icon(.messageCircleQuestion, size: 14).foregroundStyle(Theme.mutedForeground).frame(height: Zoom.px(20))
            Text(text).textStyle(.sm).foregroundStyle(Theme.foreground).multilineTextAlignment(.leading)
          }
          .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
          .background(hovering ? Theme.accent.opacity(0.5) : .clear, in: rounded(Theme.Radius.lg))
          .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
        }
        .buttonStyle(.webBare)
        .accessibilityLabel("Ask an agent: \(text)")
      }
    }
  }

  private func noteList(_ notes: [(marker: String, note: JSON)]) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack {
        Text("Notes on this stop").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
        Spacer(minLength: 0)
        Text(PullRequestLook.plural(notes.count, "note")).textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
      }
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        ForEach(notes, id: \.marker) { marker, note in
          HStack(alignment: .top, spacing: Zoom.px(8)) {
            PullRequestNoteMarker(marker)
            VStack(alignment: .leading, spacing: Zoom.px(2)) {
              HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
                Text(note["title"]?.string ?? "").textStyle(.xs, .medium).foregroundStyle(Theme.foreground)
                Text("\(note["path"]?.string?.split(separator: "/").last.map(String.init) ?? ""):\(note["line"]?.int ?? 0)")
                  .textStyle(.xs2, mono: true).foregroundStyle(Theme.mutedForeground).lineLimit(1)
              }
              if let body = note["body"]?.string, !body.isEmpty {
                Text(.init(body)).textStyle(.xs).foregroundStyle(Theme.mutedForeground).textSelection(.enabled)
              }
            }
          }
        }
      }
    }
  }

  private func otherFile(_ entry: JSON) -> some View {
    let path = entry["path"]?.string ?? ""
    let file = model.files?.first { $0.path == path }
    let isOpen = opened.contains(path)
    return VStack(spacing: 0) {
      PullRequestHovering { hovering in
        Button { opened.formSymmetricDifference([path]) } label: {
          HStack(spacing: Zoom.px(8)) {
            Icon(.chevronRight, size: 14).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(isOpen ? 90 : 0))
            Icon(.file, size: 14).foregroundStyle(Theme.mutedForeground)
            Text(path).textStyle(.xs, mono: true).foregroundStyle(Theme.foreground).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: Zoom.px(8))
            if let note = entry["note"]?.string { Text(note).foregroundStyle(Theme.mutedForeground).lineLimit(1) }
            if let file { PullRequestStat(additions: file.additions, deletions: file.deletions).textStyle(.xs, mono: true) }
          }
          .textStyle(.xs).padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
          .background(hovering ? Theme.accent.opacity(0.5) : .clear)
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .accessibilityValue(isOpen ? "expanded" : "collapsed")
      }
      if isOpen {
        if let file {
          PullRequestGuideLines(model: model, handoffs: handoffs, file: file)
            .overlay(alignment: .top) { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
        } else {
          Text(model.files == nil ? "Loading the diff..." : "This file is not in the loaded diff.").textStyle(.xs)
            .foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }
}

/// A file or a part of it inside the guide, where lines take comments as in the Code tab.
private struct PullRequestGuideLines: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let file: ReviewDiffFile
  var notes: [Int: [(marker: String, title: String)]] = [:]
  @State private var state = PullRequestFilesState()

  var body: some View {
    let drafts = Dictionary(grouping: model.drafts.filter { $0.path == file.path }) { draft in
      file.rows.first { $0.position == draft.position }?.id ?? -1
    }
    LazyVStack(alignment: .leading, spacing: 0) {
      PullRequestFileLines(model: model, handoffs: handoffs, state: state, file: file, threads: [:], drafts: drafts, notes: notes)
    }
  }
}

/// GuideExcerpt.tsx.
private struct PullRequestExcerpt: View {
  let model: PullRequestModel
  let handoffs: PullRequestHandoffs
  let excerpt: JSON
  let notes: [(marker: String, line: Int, title: String)]
  let openFile: (String) -> Void

  var body: some View {
    let path = excerpt["path"]?.string ?? ""
    let old = excerpt["side"]?.string == "old"
    let (start, end) = (excerpt["start"]?.int ?? 1, excerpt["end"]?.int ?? 1)
    let file = model.files?.first { $0.path == path || $0.oldPath == path }
    let slice = file?.excerpt(old: old, start...max(start, end))
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      if let caption = excerpt["caption"]?.string, !caption.isEmpty { Text(caption).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
      if let file, let slice {
        let total = file.rows.count { $0.kind != .hunk && $0.kind != .note }
        let marks = Dictionary(grouping: notes.filter { (start...max(start, end)).contains($0.line) }) { slice.row(line: $0.line, left: old) ?? -1 }
        VStack(spacing: 0) {
          HStack(spacing: Zoom.px(8)) {
            DiffChangeIcon(change: file.change).frame(width: Zoom.px(16), height: Zoom.px(16))
            Text(file.path).textStyle(.xs).foregroundStyle(Theme.codeForeground).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 0)
            PullRequestStat(additions: slice.additions, deletions: slice.deletions).textStyle(.xs2, mono: true)
            Text("\(old ? "removed code, " : "")showing \(slice.rows.count) of \(total) diff line\(total == 1 ? "" : "s")")
              .textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground).fixedSize()
            WebButton(icon: .arrowUpRight, label: "Open \(path) in Code", variant: .ghostMuted, size: .iconXs) { openFile(file.path) }
          }
          .padding(.leading, Zoom.px(16)).padding(.trailing, Zoom.px(12)).frame(height: Zoom.px(44))
          PullRequestGuideLines(
            model: model, handoffs: handoffs, file: slice, notes: marks.mapValues { $0.map { (marker: $0.marker, title: $0.title) } })
        }
        .clipShape(rounded(Theme.Radius.lg))
        .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
      } else {
        HStack(spacing: Zoom.px(12)) {
          Text(
            model.files == nil
              ? "Loading \(path)..." : "\(Text(path).font(.scaled(12, design: .monospaced)).foregroundStyle(Theme.foreground)) lines \(start)-\(end) are not in the loaded diff."
          )
          .lineLimit(1)
          Spacer(minLength: 0)
          if model.files != nil { WebButton("Open in Code", variant: .outline, size: .xs) { openFile(path) } }
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
        .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
      }
    }
  }
}
