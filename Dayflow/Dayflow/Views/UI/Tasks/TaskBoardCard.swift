import SwiftUI

struct TaskBoardCard: View {
  @Environment(\.dayflowTheme) private var theme
  let task: DayflowTask
  let isBusy: Bool
  let onMutation: (String, [String: Any]) -> Bool
  let onOpenSource: (TaskSource) -> Void
  @State private var title: String
  @State private var notes: String
  @State private var priority: String
  @State private var hasDueDate: Bool
  @State private var dueDate: Date
  @State private var hasPlan: Bool
  @State private var plannedStart: Date
  @State private var plannedEnd: Date
  @State private var expanded = false
  @FocusState private var titleFocused: Bool

  init(
    task: DayflowTask, isBusy: Bool,
    onMutation: @escaping (String, [String: Any]) -> Bool,
    onOpenSource: @escaping (TaskSource) -> Void
  ) {
    self.task = task
    self.isBusy = isBusy
    self.onMutation = onMutation
    self.onOpenSource = onOpenSource
    _title = State(initialValue: task.title)
    _notes = State(initialValue: task.notes)
    _priority = State(initialValue: task.priority)
    _hasDueDate = State(initialValue: task.dueDate != nil)
    _dueDate = State(initialValue: task.dueDate ?? Date())
    _hasPlan = State(initialValue: task.plannedStart != nil)
    _plannedStart = State(initialValue: task.plannedStart ?? Date())
    _plannedEnd = State(initialValue: task.plannedEnd ?? Date().addingTimeInterval(1800))
  }

  private var overdue: Bool {
    task.status.isActive
      && (task.dueDate.map { $0 < Date() } == true
        || task.plannedEnd.map { $0 < Date() } == true)
  }

  private var validPlan: Bool {
    guard hasPlan else { return true }
    let nextDay = Calendar.current.date(
      byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: plannedStart))
      ?? plannedStart
    return plannedEnd > plannedStart && plannedEnd <= nextDay
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Label(task.updatedBy == "user" ? "You" : "AI",
              systemImage: task.updatedBy == "user" ? "person" : "sparkles")
          .font(.custom("Figtree", size: 11))
          .foregroundStyle(theme.textSecondary)
          .accessibilityLabel(task.updatedBy == "user" ? "Last updated by you" : "Last updated by AI")
          .help(task.updatedBy == "user" ? "Last updated by you" : "Last updated by AI")
        Spacer()
        Button {
          _ = onMutation("task_update", ["id": task.id, "user_locked": !task.userLocked])
        } label: {
          Image(systemName: task.userLocked ? "pin.fill" : "pin.slash")
        }
        .buttonStyle(.plain)
        .foregroundStyle(task.userLocked ? theme.textPrimary : theme.textSecondary)
        .disabled(isBusy)
        .accessibilityLabel(task.userLocked ? "Unpin task, allow AI updates" : "Pin task, protect from AI updates")
        .help(task.userLocked ? "Pinned by you. Unpin to allow AI updates." : "AI may update this task. Pin to protect it.")
      }
      TextField("Task title", text: $title, axis: .vertical)
        .font(.custom("Figtree", size: 14).weight(overdue ? .semibold : .medium))
        .foregroundStyle(theme.cardTitle)
        .textFieldStyle(.plain)
        .lineLimit(1...4)
        .focused($titleFocused)
        .onSubmit(saveTitle)
        .onChange(of: titleFocused) { _, focused in
          if !focused && !expanded { saveTitle() }
        }
        .disabled(isBusy)
        .accessibilityLabel("Task title")
      if task.priority == "high" {
        Label("High priority", systemImage: "exclamationmark")
          .font(.custom("Figtree", size: 11).weight(.semibold))
          .foregroundStyle(theme.textPrimary)
      }
      if let due = task.dueDate {
        let dueIsOverdue = task.status.isActive && due < Date()
        Label {
          Text("\(dueIsOverdue ? "Overdue ·" : "Due") \(due.formatted(date: .abbreviated, time: .shortened))")
        } icon: {
          Image(systemName: dueIsOverdue ? "exclamationmark.circle" : "calendar")
        }
        .font(.custom("Figtree", size: 11).weight(dueIsOverdue ? .semibold : .regular))
        .foregroundStyle(dueIsOverdue ? theme.textPrimary : theme.textSecondary)
      }
      if let start = task.plannedStart {
        Label {
          Text("Planned \(start.formatted(date: .abbreviated, time: .shortened))")
        } icon: {
          Image(systemName: "clock")
        }
        .font(.custom("Figtree", size: 11))
        .foregroundStyle(theme.textSecondary)
      } else if let day = task.plannedDay {
        Text("Planned \(day)")
          .font(.custom("Figtree", size: 11))
          .foregroundStyle(theme.textSecondary)
      }
      if task.status.isActive, let end = task.plannedEnd, end < Date(),
        task.dueDate.map({ $0 < Date() }) != true {
        Label("Overdue · planned end \(end.formatted(date: .abbreviated, time: .shortened))",
              systemImage: "exclamationmark.circle")
          .font(.custom("Figtree", size: 11).weight(.semibold))
          .foregroundStyle(theme.textPrimary)
      }
      sourceLinks
      if task.status == .done {
        completionEvidence
      }
      DisclosureGroup("Details", isExpanded: $expanded) {
        details
      }
      .font(.custom("Figtree", size: 12))
      .foregroundStyle(theme.textSecondary)
      HStack {
        Menu {
          moveActions
        } label: {
          Label("Move to", systemImage: "arrow.right")
            .font(.custom("Figtree", size: 12))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(isBusy)
        .accessibilityLabel("Move \(task.title) to another column")
        Spacer()
        if task.status != .done && task.status != .dismissed {
          Button {
            _ = onMutation("task_complete", ["id": task.id, "user_locked": true])
          } label: {
            Image(systemName: "checkmark.circle")
          }
          .buttonStyle(.plain)
          .disabled(isBusy)
          .accessibilityLabel("Mark \(task.title) done")
          .help("Mark done yourself")
        }
      }
    }
    .padding(14)
    .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.cardBorder, lineWidth: 1))
    .contextMenu { moveActions }
    .onChange(of: task) { _, updated in
      guard !titleFocused && !expanded else { return }
      title = updated.title
      notes = updated.notes
      priority = updated.priority
      hasDueDate = updated.dueDate != nil
      dueDate = updated.dueDate ?? Date()
      hasPlan = updated.plannedStart != nil
      plannedStart = updated.plannedStart ?? Date()
      plannedEnd = updated.plannedEnd ?? Date().addingTimeInterval(1800)
    }
  }

  @ViewBuilder
  private var sourceLinks: some View {
    if let quote = task.sourceQuote, !quote.isEmpty {
      Text("“\(quote)”")
        .font(.custom("Figtree", size: 12))
        .foregroundStyle(theme.textSecondary)
        .lineLimit(3)
        .help(quote)
    }
    ForEach(task.sourceActivityIds, id: \.self) { id in
      sourceButton("Source activity #\(id)", source: .activity(id))
    }
    ForEach(task.sourceMeetingIds, id: \.self) { id in
      sourceButton("Source meeting", source: .meeting(id))
    }
  }

  private var completionEvidence: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Done", systemImage: "checkmark.circle.fill")
        .font(.custom("Figtree", size: 12).weight(.semibold))
      if let reason = task.completionReason, !reason.isEmpty {
        Text(reason)
          .font(.custom("Figtree", size: 12))
          .fixedSize(horizontal: false, vertical: true)
      } else if task.completionActivityIds.isEmpty {
        Text(task.updatedBy == "user" ? "Marked done by you." : "No completion evidence attached.")
          .font(.custom("Figtree", size: 11))
      }
      ForEach(task.completionActivityIds, id: \.self) { id in
        sourceButton("Completion activity #\(id)", source: .activity(id))
      }
    }
    .foregroundStyle(theme.textSecondary)
  }

  private func sourceButton(_ title: String, source: TaskSource) -> some View {
    Button { onOpenSource(source) } label: {
      Label {
        Text(title).underline()
      } icon: {
        Image(systemName: "arrow.up.right")
      }
      .font(.custom("Figtree", size: 11))
      .multilineTextAlignment(.leading)
    }
    .buttonStyle(.plain)
    .foregroundStyle(theme.textPrimary)
    .accessibilityLabel("Open \(title)")
  }

  @ViewBuilder
  private var moveActions: some View {
    ForEach(TaskStatus.allCases.filter { $0 != task.status && $0 != .dismissed }, id: \.rawValue) { status in
      Button(status.displayName) {
        _ = onMutation("task_move", ["id": task.id, "status": status.rawValue, "user_locked": true])
      }
      .disabled(isBusy)
    }
    if task.status != .dismissed {
      Divider()
      Button("Dismiss task") {
        _ = onMutation("task_dismiss", ["id": task.id, "user_locked": true])
      }
      .disabled(isBusy)
    }
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("Notes", text: $notes, axis: .vertical)
        .textFieldStyle(.roundedBorder)
        .lineLimit(3...8)
        .accessibilityLabel("Task notes")
      Picker("Priority", selection: $priority) {
        Text("Low").tag("low")
        Text("Normal").tag("normal")
        Text("High").tag("high")
      }
      Toggle("Due date", isOn: $hasDueDate)
      if hasDueDate {
        DatePicker("Due", selection: $dueDate)
          .labelsHidden()
          .accessibilityLabel("Task due date")
      }
      Toggle("Plan a time", isOn: $hasPlan)
        .disabled(task.status == .done || task.status == .dismissed)
      if hasPlan {
        DatePicker("Start", selection: $plannedStart)
          .disabled(!task.status.isActive)
        DatePicker("End", selection: $plannedEnd)
          .disabled(!task.status.isActive)
        if !validPlan {
          Text("End must follow start, within the same day.")
            .foregroundStyle(theme.textPrimary)
        }
        if task.status.isActive && task.status != .today && task.status != .inProgress {
          Text("Planning moves this task to Today.")
            .font(.custom("Figtree", size: 11))
        }
      }
      if let minutes = task.estimatedMinutes {
        Text("Estimate: \(minutes) min")
      }
      Text("Last updated by \(task.updatedBy == "user" ? "you" : "AI")")
        .font(.custom("Figtree", size: 11))
      Button("Save details", action: saveDetails)
        .buttonStyle(.bordered)
        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  || !validPlan)
    }
    .padding(.top, 8)
    .disabled(isBusy)
  }

  private func saveTitle() {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isBusy, trimmed != task.title else { return }
    guard !trimmed.isEmpty else {
      title = task.title
      return
    }
    _ = onMutation("task_update", ["id": task.id, "title": trimmed, "user_locked": true])
  }

  private func saveDetails() {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isBusy, !trimmed.isEmpty, validPlan else { return }
    let formatter = ISO8601DateFormatter()
    var arguments: [String: Any] = [
      "id": task.id, "title": trimmed, "notes": notes, "priority": priority,
      "due_date": hasDueDate ? formatter.string(from: dueDate) as Any : NSNull(),
      "user_locked": true,
    ]
    if task.status.isActive {
      arguments["planned_start"] = hasPlan ? formatter.string(from: plannedStart) as Any : NSNull()
      arguments["planned_end"] = hasPlan ? formatter.string(from: plannedEnd) as Any : NSNull()
      if hasPlan {
        arguments["planned_day"] = DateFormatter.yyyyMMdd.string(from: plannedStart)
        arguments["status"] = task.status == .inProgress ? TaskStatus.inProgress.rawValue : TaskStatus.today.rawValue
      } else if task.plannedStart != nil {
        arguments["planned_day"] = NSNull()
      }
    }
    if onMutation("task_update", arguments) {
      expanded = false
    }
  }
}
