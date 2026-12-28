extension Lucide {
  /// `ThreadMenuItem` and `RowStatus` still name SF Symbols, which their own menus and rows draw.
  init(symbol: String) { self = Self.symbols[symbol] ?? .circle }

  private static let symbols: [String: Lucide] = [
    "pin": .pin, "pin.slash": .pinOff, "moon.zzz": .alarmClock, "checkmark.circle": .circleCheck,
    "arrow.uturn.backward": .undo2, "envelope.badge": .mail, "envelope.open": .mailOpen, "pencil": .pencil, "trash": .trash2,
    "rectangle.stack.badge.plus": .layers, "rectangle.stack.badge.minus": .ungroup, "folder": .folder,
    "folder.badge.plus": .folderPlus, "arrow.triangle.branch": .gitFork, "doc.on.doc": .copy, "square.and.pencil": .squarePen,
    "timer": .timer, "calendar": .calendar, "link": .link, "circle.dashed": .circleDashed, "circle.dotted": .circleDotDashed, "exclamationmark.bubble": .messageSquareWarning,
    "person.crop.circle.badge.questionmark": .userRound, "exclamationmark.shield": .shieldQuestion,
    "questionmark.bubble": .messageCircleQuestion, "exclamationmark.circle": .circleAlert,
  ]
}
