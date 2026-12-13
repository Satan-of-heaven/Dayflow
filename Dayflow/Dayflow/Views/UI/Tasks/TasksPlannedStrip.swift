import SwiftUI

struct TasksPlannedStrip: View {
  @Environment(\.dayflowTheme) private var theme
  let tasks: [DayflowTask]
  let day: Date
  var onOpenTasks: () -> Void

  private var planned: [DayflowTask] {
    let dayString = DateFormatter.yyyyMMdd.string(from: day)
    return tasks.filter {
      $0.status != .dismissed
        && ($0.plannedDay == dayString
          || ($0.plannedStart.map { Calendar.current.isDate($0, inSameDayAs: day) } == true)
          || ($0.status == .today && $0.plannedDay == nil && $0.plannedStart == nil
            && Calendar.current.isDateInToday(day)))
    }.sorted {
      ($0.plannedStart ?? .distantFuture) < ($1.plannedStart ?? .distantFuture)
    }
  }

  var body: some View {
    HStack(spacing: 10) {
      Button(action: onOpenTasks) {
        Label(Calendar.current.isDateInToday(day) ? "Today’s plan" : "Planned tasks",
              systemImage: "checklist")
          .font(.custom("Figtree", size: 12).weight(.semibold))
      }
      .buttonStyle(.plain)
      .foregroundStyle(theme.textPrimary)
      .accessibilityLabel("Open Tasks board")
      if planned.isEmpty {
        Text("No tasks planned")
          .font(.custom("Figtree", size: 12))
          .foregroundStyle(theme.textSecondary)
      } else {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(planned) { task in
              Button(action: onOpenTasks) {
                HStack(spacing: 5) {
                  if task.status == .done {
                    Image(systemName: "checkmark.circle.fill")
                  }
                  if let start = task.plannedStart {
                    Text(start.formatted(date: .omitted, time: .shortened))
                    if let end = task.plannedEnd {
                      Text("– \(end.formatted(date: .omitted, time: .shortened))")
                    }
                  } else {
                    Text("Unscheduled")
                  }
                  Text(task.title).lineLimit(1).strikethrough(task.status == .done)
                }
                .font(.custom("Figtree", size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(theme.chipFill, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.chipBorder, lineWidth: 1))
              }
              .buttonStyle(.plain)
              .foregroundStyle(theme.chipText)
              .help(task.title)
              .accessibilityLabel("Planned task: \(task.title). Open Tasks board.")
            }
          }
        }
      }
      Spacer(minLength: 0)
    }
    .padding(10)
    .background(theme.targetsFill, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.targetsBorder, lineWidth: 1))
  }
}
