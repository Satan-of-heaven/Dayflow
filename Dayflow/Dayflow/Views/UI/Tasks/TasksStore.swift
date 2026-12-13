import Foundation
import SwiftUI

enum TaskSource: Hashable {
  case activity(Int64)
  case meeting(String)
}

@MainActor
final class TasksStore: ObservableObject {
  @Published private(set) var tasks: [DayflowTask] = []
  @Published private(set) var isLoading = false
  @Published private(set) var isMutating = false
  @Published var errorMessage: String?
  private var reloadRequested = false
  private var mutationErrorMessage: String?

  func reload() async {
    guard !isLoading else {
      reloadRequested = true
      return
    }
    isLoading = true
    defer {
      isLoading = false
      if reloadRequested {
        reloadRequested = false
        Task { await reload() }
      }
    }
    do {
      let loaded = try await Task.detached(priority: .userInitiated) {
        try StorageManager.shared.fetchTasks()
      }.value
      guard !Task.isCancelled else { return }
      tasks = loaded
      errorMessage = mutationErrorMessage
    } catch {
      errorMessage = "Couldn’t load tasks: \(Self.message(for: error))"
    }
  }

  @discardableResult
  func mutate(_ operation: String, arguments: [String: Any]) -> Bool {
    guard !isMutating else { return false }
    isMutating = true
    mutationErrorMessage = nil
    errorMessage = nil
    do {
      let result = try AgentWriteHandlers.taskOperation(operation, arguments: arguments, actor: "user")
      if operation == "task_create", result["created"] as? Bool == false {
        let duplicates = result["likely_duplicates"] as? [[String: Any]] ?? []
        let existing = duplicates.first ?? (result["task"] as? [String: Any])
        let name = (existing?["title"] as? String).map { " “\($0)”" } ?? ""
        mutationErrorMessage = "A matching task\(name) already exists. Your draft was kept; change the title or use the existing task."
        errorMessage = mutationErrorMessage
        isMutating = false
        return false
      }
      Task {
        await reload()
        isMutating = false
      }
      return true
    } catch {
      mutationErrorMessage = "Couldn’t save task: \(Self.message(for: error))"
      errorMessage = mutationErrorMessage
      isMutating = false
      return false
    }
  }

  private static func message(for error: Error) -> String {
    (error as? AgentWriteError)?.message ?? error.localizedDescription
  }
}
