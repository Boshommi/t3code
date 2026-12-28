import SwiftUI
import T3Core

/// CustomSnoozeDialog.tsx: a wake time, or a duration from now.
struct CustomSnoozeDialog: View {
  let snooze: (Date) -> Void
  @State private var byDuration = false
  @State private var until = Date().addingTimeInterval(3600)
  @State private var amount = 2.0
  @State private var unit = 3600.0
  @State private var choosingDay = false
  @State private var error: String?
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    WebDialog("Custom snooze", description: "Choose when snoozed threads return to your inbox.") {
      WebToggleGroup(
        selection: $byDuration, options: [.init(false, "Date and time"), .init(true, "Duration")], fill: true
      )
      .accessibilityLabel("Schedule type")
      HStack(alignment: .top, spacing: Zoom.px(12)) {
        if byDuration {
          field("Snooze for") { WebNumberField(value: $amount, range: 0...Double.greatestFiniteMagnitude, label: "Snooze for") }
          field("Unit") {
            WebSelect("Unit", selection: $unit, options: [.init(60, "Minutes"), .init(3600, "Hours"), .init(86_400, "Days")], fill: true)
          }
        } else {
          field("Date") {
            Button { choosingDay = true } label: {
              HStack {
                Text(until.formatted(.dateTime.month(.abbreviated).day().year()))
                Spacer(minLength: 0)
                Icon(.calendar, size: 16).foregroundStyle(Theme.mutedForeground)
              }
            }
            .buttonStyle(.web(.outline, fill: true))
            .webPopover(isPresented: $choosingDay, align: .start, padding: .none) {
              WebCalendar(day: until, from: Date()) { day in
                until = day.at(until)
                choosingDay = false
              }
            }
          }
          field("Time") {
            DatePicker("Time", selection: $until, displayedComponents: .hourAndMinute).datePickerStyle(.field).labelsHidden()
              .textStyle(.sm)
              .frame(maxWidth: .infinity, alignment: .leading)
              .overlay(alignment: .trailing) { Icon(.clock, size: 16).padding(.trailing, Zoom.px(4)) }
              .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(32))
              .background { WebFieldSurface(shape: WebShape(radius: Zoom.px(8)), focused: false, invalid: false) }
          }
        }
      }
      if let error { Text(error).textStyle(.sm).foregroundStyle(Theme.destructive) }
    } footer: {
      WebButton("Edit snooze options", icon: .settings2, variant: .ghostMuted) {
        dismiss()
        NotificationCenter.default.post(name: .showSettings, object: SettingsPage.general)
      }
      Spacer(minLength: 0)
      WebDialogClose()
      WebDialogAction("Snooze", action: submit)
    }
    .onChange(of: byDuration) { error = nil }
    .onChange(of: until) { error = nil }
    .onChange(of: amount) { error = nil }
  }

  private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      WebLabel(title)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func submit() {
    let now = Date()
    let wake = byDuration ? now.addingTimeInterval(amount * unit) : Calendar.current.dateInterval(of: .minute, for: until)?.start ?? until
    guard wake > now else {
      error = byDuration ? "Enter a positive duration." : "Choose a valid date and time in the future."
      return
    }
    dismiss()
    snooze(wake)
  }
}

private extension Date {
  /// This day at `time`'s hour and minute.
  func at(_ time: Date) -> Date {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
    return Calendar.current.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: self) ?? self
  }
}

/// calendar.tsx: one month of 36 px days.
private struct WebCalendar: View {
  let day: Date
  /// Earlier days cannot be picked.
  let from: Date
  let pick: (Date) -> Void
  @State private var month: Date

  init(day: Date, from: Date, pick: @escaping (Date) -> Void) {
    (self.day, self.from, self.pick) = (day, from, pick)
    _month = State(initialValue: Calendar.current.dateInterval(of: .month, for: day)?.start ?? day)
  }

  var body: some View {
    let calendar = Calendar.current
    let first = calendar.dateInterval(of: .weekOfMonth, for: month)?.start ?? month
    let weeks = calendar.range(of: .weekOfMonth, in: .month, for: month)?.count ?? 5
    let columns = Array(repeating: GridItem(.fixed(Zoom.px(36)), spacing: 0), count: 7)
    VStack(spacing: Zoom.px(4)) {
      HStack(spacing: 0) {
        WebButton(icon: .chevronLeft, label: "Previous month") { step(-1) }.frame(width: Zoom.px(36), height: Zoom.px(36))
        Text(month.formatted(.dateTime.month(.wide).year())).textStyle(.sm, .medium).frame(maxWidth: .infinity)
        WebButton(icon: .chevronRight, label: "Next month") { step(1) }.frame(width: Zoom.px(36), height: Zoom.px(36))
      }
      LazyVGrid(columns: columns, spacing: 0) {
        ForEach(0..<7, id: \.self) { index in
          Text(calendar.shortWeekdaySymbols[(calendar.firstWeekday - 1 + index) % 7].prefix(2))
            .textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground.opacity(0.72)).frame(height: Zoom.px(36))
        }
        ForEach(7..<(weeks + 1) * 7, id: \.self) { index in
          let date = calendar.date(byAdding: .day, value: index - 7, to: first) ?? first
          DayCell(
            date: date, chosen: calendar.isDate(date, inSameDayAs: day), today: calendar.isDateInToday(date),
            outside: !calendar.isDate(date, equalTo: month, toGranularity: .month),
            disabled: date < calendar.startOfDay(for: from)
          ) { pick(date) }
        }
      }
    }
    .frame(width: Zoom.px(252))
    .padding(Zoom.px(8))
  }

  private func step(_ months: Int) { month = Calendar.current.date(byAdding: .month, value: months, to: month) ?? month }
}

private struct DayCell: View {
  let date: Date
  let chosen: Bool
  let today: Bool
  let outside: Bool
  let disabled: Bool
  let pick: () -> Void
  @State private var hovered = false

  var body: some View {
    let muted = Theme.mutedForeground.opacity(0.72)
    Button(action: pick) {
      Text(date.formatted(.dateTime.day())).textStyle(.sm).strikethrough(disabled)
        .foregroundStyle(chosen ? Theme.primaryForeground : outside || disabled ? muted : Theme.foreground)
        .frame(width: Zoom.px(36), height: Zoom.px(36))
        .background(chosen ? Theme.primary : hovered && !disabled ? Theme.accent : .clear, in: rounded(Theme.Radius.lg))
        .overlay(alignment: .bottom) {
          if today { Circle().fill(chosen ? Theme.background : Theme.primary).frame(width: 3, height: 3).padding(.bottom, Zoom.px(4)) }
        }
        .opacity(disabled ? 0.64 : 1)
    }
    .buttonStyle(.webBare).disabled(disabled)
    .onHover { hovered = $0 }
    .accessibilityLabel(date.formatted(date: .complete, time: .omitted)).accessibilityAddTraits(chosen ? .isSelected : [])
  }
}
