import SwiftUI
import T3Core

/// CustomSnoozeDialog.tsx: a wake time, or a duration from now.
struct CustomSnoozeSheet: View {
  let title: String
  let snooze: (Date) -> Void
  let cancel: () -> Void
  @State private var byDuration = false
  @State private var until = Date().addingTimeInterval(2 * 3600)
  @State private var amount = 2
  @State private var unit = Calendar.Component.hour

  private var wake: Date {
    byDuration ? Calendar.current.date(byAdding: unit, value: amount, to: Date()) ?? Date() : until
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(14)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("Custom snooze").font(.ui(.headline))
        Text("Choose when “\(title)” returns to the active list.").font(Theme.Text.xs)
          .foregroundStyle(Theme.mutedForeground)
      }
      Picker("Schedule type", selection: $byDuration) {
        Text("Date and time").tag(false)
        Text("Duration").tag(true)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      if byDuration {
        HStack {
          Stepper(value: $amount, in: 1...999) { Text("\(amount)").monospacedDigit() }
          Picker("Unit", selection: $unit) {
            Text("Minutes").tag(Calendar.Component.minute)
            Text("Hours").tag(Calendar.Component.hour)
            Text("Days").tag(Calendar.Component.day)
          }
          .labelsHidden()
          .fixedSize()
        }
      } else {
        // The automatic style opens its calendar on Return; the field leaves Return to the Snooze button.
        DatePicker("Wake at", selection: $until, in: Date()..., displayedComponents: [.date, .hourAndMinute])
          .datePickerStyle(.stepperField)
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        Button("Snooze") { snooze(wake) }.keyboardShortcut(.defaultAction).disabled(wake <= Date())
      }
    }
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(360))
    // A focused control can claim Return before the default button sees it.
    .onKeyPress(.return) {
      guard wake > Date() else { return .ignored }
      snooze(wake)
      return .handled
    }
  }
}
