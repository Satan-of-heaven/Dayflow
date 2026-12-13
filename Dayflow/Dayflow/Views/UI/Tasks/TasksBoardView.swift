import SwiftUI

/// A pure board: fixture rendering never opens storage or starts a live task.
struct TasksBoardView: View {
  @Environment(\.dayflowTheme) private var theme
  let tasks: [DayflowTask]
  var isBusy = false
  var errorMessage: String?
  var onMutation: (String, [String: Any]) -> Bool = { _, _ in false }
  var onOpenSource: (TaskSource) -> Void = { _ in }

  @State private var quickTitle = ""
  @State private var quickStatus = TaskStatus.inbox
  @State private var showDismissed = false
  @FocusState private var quickAddFocused: Bool

  private var columns: [TaskStatus] {
    TaskStatus.allCases.filter { $0.rawValue != "dismissed" }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      header
      quickAdd
      if let errorMessage {
        Label(errorMessage, systemImage: "exclamationmark.triangle")
          .font(.custom("Figtree", size: 13))
          .foregroundStyle(theme.textPrimary)
          .padding(12)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(theme.controlFill, in: RoundedRectangle(cornerRadius: 8))
          .accessibilityLabel("Task error: \(errorMessage)")
      }
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: 14) {
          ForEach(columns, id: \.rawValue) { status in
            column(status)
          }
          if showDismissed {
            column(.dismissed)
          }
        }
        .padding(.bottom, 8)
      }
      .frame(maxHeight: .infinity)
    }
    .padding(24)
    .foregroundStyle(theme.textPrimary)
  }

  private var header: some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Tasks")
          .font(.custom("InstrumentSerif-Regular", size: 32))
        Text("A little structure for what’s next.")
          .font(.custom("Figtree", size: 13))
          .foregroundStyle(theme.textSecondary)
      }
      Spacer()
      if isBusy {
        ProgressView().controlSize(.small).accessibilityLabel("Saving tasks")
      }
      Toggle("Dismissed", isOn: $showDismissed)
        .toggleStyle(.button)
        .font(.custom("Figtree", size: 12))
        .help("Show dismissed tasks and move them back to the board")
    }
  }

  private var quickAdd: some View {
    HStack(spacing: 10) {
      Image(systemName: "plus")
        .foregroundStyle(theme.textSecondary)
        .accessibilityHidden(true)
      TextField("Add a task…", text: $quickTitle)
        .textFieldStyle(.plain)
        .font(.custom("Figtree", size: 14))
        .focused($quickAddFocused)
        .onSubmit(addTask)
        .accessibilityLabel("New task title")
      Picker("Add to", selection: $quickStatus) {
        ForEach(columns.filter { $0 != .done }, id: \.rawValue) { status in
          Text(status.displayName).tag(status)
        }
      }
      .labelsHidden()
      .frame(width: 140)
      .accessibilityLabel("New task column")
      Button("Add", action: addTask)
        .buttonStyle(.bordered)
        .disabled(isBusy || quickTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel("Add task")
    }
    .padding(12)
    .background(theme.cardFill, in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.cardBorder, lineWidth: 1))
    .disabled(isBusy)
  }

  private func column(_ status: TaskStatus) -> some View {
    let items = tasks.filter { $0.status == status }
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(status.displayName)
          .font(.custom("Figtree", size: 14).weight(.semibold))
        Spacer()
        Text("\(items.count)")
          .font(.custom("Figtree", size: 12))
          .foregroundStyle(theme.textSecondary)
      }
      .padding(.horizontal, 4)
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 10) {
          if items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              Text(status == .done ? "Room for a small win." : "Nothing here yet.")
                .font(.custom("InstrumentSerif-Regular", size: 20))
              Text(status == .dismissed ? "Dismissed tasks appear here." : "Drop a task here, or use its Move to menu.")
                .font(.custom("Figtree", size: 12))
                .foregroundStyle(theme.textSecondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          ForEach(items) { task in
            TaskBoardCard(
              task: task, isBusy: isBusy, onMutation: onMutation, onOpenSource: onOpenSource)
              .draggable(task.id)
          }
        }
        .padding(2)
      }
      .frame(maxHeight: .infinity)
    }
    .padding(12)
    .frame(width: 244)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(theme.segmentTrackFill, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.segmentTrackBorder, lineWidth: 1))
    .contentShape(Rectangle())
    .dropDestination(for: String.self) { ids, _ in
      guard !isBusy, let id = ids.first,
        let task = tasks.first(where: { $0.id == id }), task.status != status
      else { return false }
      return onMutation(
        status == .dismissed ? "task_dismiss" : "task_move",
        ["id": id, "status": status.rawValue, "user_locked": true])
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(status.displayName), \(items.count) tasks")
  }

  private func addTask() {
    let title = quickTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, !isBusy else { return }
    if onMutation("task_create", ["title": title, "status": quickStatus.rawValue, "user_locked": true]) {
      quickTitle = ""
    }
    quickAddFocused = true
  }
}

struct TasksView: View {
  @ObservedObject var store: TasksStore
  var onOpenSource: (TaskSource) -> Void
  @Binding var selectedTaskId: String?

  var body: some View {
    VStack(spacing: 0) {
      if store.isLoading && store.tasks.isEmpty {
        ProgressView("Loading tasks…").padding(.top, 16)
      }
      TasksBoardView(
        tasks: store.tasks, isBusy: store.isMutating,
        errorMessage: store.errorMessage,
        onMutation: store.mutate, onOpenSource: onOpenSource)
      if store.errorMessage != nil {
        Button("Reload tasks") { Task { await store.reload() } }
          .disabled(store.isLoading)
          .padding(.bottom, 16)
      }
    }
    .sheet(isPresented: Binding(
      get: { selectedTaskId != nil },
      set: { if !$0 { selectedTaskId = nil } }
    )) {
      VStack(alignment: .leading, spacing: 16) {
        if let task = store.tasks.first(where: { $0.id == selectedTaskId }) {
          TaskBoardCard(
            task: task, isBusy: store.isMutating,
            onMutation: store.mutate, onOpenSource: onOpenSource)
        } else {
          Text("This task is no longer on the board.")
        }
        Button("Done") { selectedTaskId = nil }
      }
      .padding(24)
      .frame(width: 380)
    }
  }
}
