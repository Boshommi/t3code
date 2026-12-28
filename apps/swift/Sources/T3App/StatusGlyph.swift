import SwiftUI
import T3Core

/// The filled status marks of Icons.tsx (`CircleCheckFilledIcon`, …): a solid Lucide outline
/// with its inner drawing cut out. Lucide itself has no filled set.
struct StatusGlyph: Shape {
  enum Kind: CaseIterable { case done, failed, input, approval, action, request, woke }
  let kind: Kind

  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width, rect.height) / 24
    return Path(Self.ink[kind]!).applying(
      CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: rect.midX - 12 * scale, ty: rect.midY - 12 * scale))
  }

  /// Drawn once and only read.
  nonisolated(unsafe) private static let ink = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, draw($0)) })

  private static func draw(_ kind: Kind) -> CGPath {
    let (body, cut, accent) = (CGMutablePath(), CGMutablePath(), CGMutablePath())
    let circle = { (x: CGFloat, y: CGFloat, r: CGFloat) in
      body.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    let line = { (path: CGMutablePath, points: [(CGFloat, CGFloat)]) in
      path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    }
    switch kind {
    case .done:
      circle(12, 12, 10)
      line(cut, [(7.5, 12), (10.5, 15), (16.5, 9)])
    case .failed:
      circle(12, 12, 10)
      line(cut, [(12, 7), (12, 12.5)])
      line(cut, [(12, 16.5), (12.01, 16.5)])
    case .input:
      circle(12, 12, 10)
      cut.addArc(center: CGPoint(x: 11.93, y: 10), radius: 3, startAngle: -2.8, endAngle: 0, clockwise: false)
      cut.addCurve(to: CGPoint(x: 12.01, y: 13), control1: CGPoint(x: 14.92, y: 12), control2: CGPoint(x: 12.01, y: 13))
      line(cut, [(12, 17), (12.01, 17)])
    case .approval:
      body.move(to: CGPoint(x: 20, y: 13))
      body.addCurve(to: CGPoint(x: 12.34, y: 21.95), control1: CGPoint(x: 20, y: 18), control2: CGPoint(x: 16.5, y: 20.5))
      body.addQuadCurve(to: CGPoint(x: 11.67, y: 21.94), control: CGPoint(x: 12, y: 22.06))
      body.addCurve(to: CGPoint(x: 4, y: 13), control1: CGPoint(x: 7.5, y: 20.5), control2: CGPoint(x: 4, y: 18))
      body.addLine(to: CGPoint(x: 4, y: 6))
      body.addQuadCurve(to: CGPoint(x: 5, y: 5), control: CGPoint(x: 4, y: 5))
      body.addCurve(to: CGPoint(x: 11.24, y: 2.28), control1: CGPoint(x: 7, y: 5), control2: CGPoint(x: 9.5, y: 3.8))
      body.addQuadCurve(to: CGPoint(x: 12.76, y: 2.28), control: CGPoint(x: 12, y: 1.72))
      body.addCurve(to: CGPoint(x: 19, y: 5), control1: CGPoint(x: 14.51, y: 3.81), control2: CGPoint(x: 17, y: 5))
      body.addQuadCurve(to: CGPoint(x: 20, y: 6), control: CGPoint(x: 20, y: 5))
      body.closeSubpath()
      line(cut, [(12, 8), (12, 12)])
      line(cut, [(12, 16), (12.01, 16)])
    case .action:
      circle(10, 8, 4)
      shoulders(body, center: 10, end: -0.96, right: 14)
      line(accent, [(20, 13), (20, 17.5)])
      line(accent, [(20, 21), (20.01, 21)])
    case .request:
      circle(12, 8, 4)
      shoulders(body, center: 12, end: 0, right: 20)
    case .woke:
      circle(12, 13, 8)
      line(cut, [(12, 9.5), (12, 13), (14.25, 15)])
      line(accent, [(5, 3), (2, 6)])
      line(accent, [(22, 6), (19, 3)])
    }
    let stroke = { (path: CGPath, width: CGFloat) in
      path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4)
    }
    return body.union(stroke(body, 2)).subtracting(stroke(cut, 2.5)).union(stroke(accent, 2))
  }

  /// The bust under a head: an arc of radius 8 from the left, closed along y 21.
  private static func shoulders(_ path: CGMutablePath, center: CGFloat, end: CGFloat, right: CGFloat) {
    path.move(to: CGPoint(x: center - 8, y: 21))
    path.addArc(center: CGPoint(x: center, y: 21), radius: 8, startAngle: .pi, endAngle: end, clockwise: false)
    path.addLine(to: CGPoint(x: right, y: 21))
    path.closeSubpath()
  }
}

/// A thread's status as its row shows it (SidebarThreadRow.tsx `resolveThreadStatusPresentation`).
struct ThreadBadge: Equatable {
  enum Mark: Equatable {
    case line(Lucide)
    case filled(StatusGlyph.Kind)
  }
  enum Tone { case muted, info, warning, error, success, question, guest }

  let label: String
  let mark: Mark
  let tone: Tone
  /// Counts up beside the label.
  var since: Double?

  /// Nil leaves the row's slot to its time.
  init?(_ thread: ThreadRow, connection: ConnectionPhase? = .live) {
    let busy = thread.running || thread.status == "waiting"
    if busy, let connection, connection != .live {
      // threadStatus.ts: work on an unreachable machine shows the connection instead.
      (label, mark, tone) = (connection == .connecting ? "Reconnecting" : "Offline", .line(.unplug), .muted)
      return
    }
    switch thread.status {
    case "preparing": (label, mark, tone, since) = ("Setting up", .line(.circleDashed), .info, thread.since)
    case "working":
      (label, mark, tone, since) = (thread.goal ? "Goal" : "Working", .line(.circleDashed), .info, thread.since)
    case "waiting": (label, mark, tone, since) = ("Waiting", .line(.circleDotDashed), .muted, thread.since)
    case "approval": (label, mark, tone) = ("Approval", .filled(.approval), .warning)
    case "input": (label, mark, tone) = ("Input", .filled(.input), .question)
    case "action": (label, mark, tone) = ("Needs you", .filled(.action), .question)
    case "request": (label, mark, tone) = ("Request", .filled(.request), .guest)
    case "limited": (label, mark, tone) = ("Limited", .filled(.failed), .warning)
    case "failed": (label, mark, tone) = ("Failed", .filled(.failed), .error)
    default:
      if thread.woke {
        (label, mark, tone) = ("Woke", .filled(.woke), .info)
      } else if thread.unread {
        (label, mark, tone) = ("Done", .filled(.done), .success)
      } else {
        return nil
      }
    }
  }

  var color: Color {
    switch tone {
    case .muted: Theme.mutedForeground
    case .info: Tone.infoText
    case .warning: Tone.warningText
    case .error: Tone.errorText
    case .success: Tone.successText
    case .question: Tone.questionText
    case .guest: Tone.guestText
    }
  }
}

extension ThreadBadge.Tone {
  /// index.css `--info-foreground` and its siblings, and the indigo rows use for questions.
  static let infoText = Theme.adaptive(light: 0x1447E6, dark: 0x51A2FF)
  static let warningText = Theme.adaptive(light: 0xBB4D00, dark: 0xFFB900)
  static let errorText = Theme.adaptive(light: 0xC10007, dark: 0xFF6467)
  static let successText = Theme.adaptive(light: 0x007A55, dark: 0x00D492)
  static let questionText = Theme.adaptive(light: 0x4F39F6, dark: 0xA3B3FF)
  static let guestText = Theme.adaptive(light: 0xA800B7, dark: 0xF4A8FF)
}

struct ThreadBadgeIcon: View {
  let badge: ThreadBadge
  var size: CGFloat = 14

  var body: some View {
    let side = Zoom.px(size)
    Group {
      switch badge.mark {
      case .line(let glyph): Icon(glyph, size: size)
      case .filled(let kind): StatusGlyph(kind: kind).frame(width: side, height: side)
      }
    }
    .foregroundStyle(badge.color)
    .accessibilityLabel(badge.label)
  }
}

/// WorkingDuration.tsx: seconds for the first minute, then minutes, so a long run redraws once a minute.
struct WorkingDuration: View {
  let since: Double

  var body: some View {
    TimelineView(Ticks(start: Date(timeIntervalSince1970: since / 1000))) { context in
      Text(Self.label(context.date.timeIntervalSince1970 * 1000 - since)).monospacedDigit()
    }
    .accessibilityHidden(true)
  }

  static func label(_ elapsed: Double) -> String {
    let seconds = max(0, Int((elapsed / 1000).rounded(.down)))
    if seconds < 60 { return "\(seconds)s" }
    let minutes = seconds / 60
    return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
  }

  private struct Ticks: TimelineSchedule {
    let start: Date

    func entries(from date: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
      var elapsed = max(0, date.timeIntervalSince(start).rounded(.down))
      if elapsed >= 60 { elapsed = (elapsed / 60).rounded(.down) * 60 }
      return AnyIterator {
        defer { elapsed += elapsed < 60 ? 1 : 60 }
        return start.addingTimeInterval(elapsed)
      }
    }
  }
}
