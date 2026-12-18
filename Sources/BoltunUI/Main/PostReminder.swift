import BoltunKit
import SwiftUI

enum ReminderPreset: String, CaseIterable {
    case halfHour = "30 minutes"
    case oneHour = "1 hour"
    case twoHours = "2 hours"
    case tomorrow = "Tomorrow at 9:00 AM"

    func date(from now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .halfHour: return now.addingTimeInterval(30 * 60)
        case .oneHour: return now.addingTimeInterval(60 * 60)
        case .twoHours: return now.addingTimeInterval(120 * 60)
        case .tomorrow:
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
        }
    }
}

extension Workspace {
    var reminderCalendar: Calendar {
        var result = calendar
        if let name = session.me?.currentTimezone, let zone = TimeZone(identifier: name) {
            result.timeZone = zone
        }
        return result
    }
}

struct PostReminderPicker: View {
    let workspace: Workspace
    let onConfirm: (Date) -> Void
    @State private var selectedDate: Date
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace, onConfirm: @escaping (Date) -> Void) {
        self.workspace = workspace
        self.onConfirm = onConfirm
        let initial = workspace.now().addingTimeInterval(30 * 60)
        _selectedDate = State(initialValue: workspace.reminderCalendar.dateInterval(of: .minute, for: initial)?.start ?? initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set a reminder").scaledFont(16, weight: .semibold)
            DatePicker("Remind me on", selection: $selectedDate, in: workspace.now()..., displayedComponents: [.date, .hourAndMinute])
                .environment(\.timeZone, workspace.reminderCalendar.timeZone)
            Text(workspace.reminderCalendar.timeZone.identifier)
                .scaledFont(12)
                .foregroundStyle(Theme.textSecondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Reminder") {
                    dismiss()
                    onConfirm(selectedDate)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedDate <= workspace.now())
            }
        }
        .padding(20)
        .frame(minWidth: 360)
        .background(Theme.content)
        .preferredColorScheme(.dark)
    }
}
