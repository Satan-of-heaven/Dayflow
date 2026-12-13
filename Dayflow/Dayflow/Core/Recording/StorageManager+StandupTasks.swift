import Foundation
import GRDB

extension StorageManager {
  func fetchStandupBoard(day: String) throws -> DailyStandupBoardSnapshot {
    try timedRead("fetchStandupBoard") { db in
      DailyStandupBoardSnapshot(
        tasks: try Self.fetchTasks(in: db),
        morning: try Self.fetchCheckIn(day: day, kind: .morning, in: db))
    }
  }

  func linkStandupTasks(_ draft: DailyStandupDraft, day: String) throws -> DailyStandupDraft {
    try timedWrite("linkStandupTasks") {
      try Self.linkStandupTasks(draft, day: day, in: $0)
    }
  }

  static func linkStandupTasks(
    _ draft: DailyStandupDraft, day: String, in db: Database
  ) throws -> DailyStandupDraft {
    var result = draft
    result.prepareBlockers()
    func link(_ items: [DailyBulletItem], status: TaskStatus) throws -> [DailyBulletItem] {
      try items.map { item in
        guard item.isUserAdded == true, item.taskId == nil,
          let title = DailyStandupBoardMapper.clean(item.text) else { return item }
        let tasks = try Self.fetchTasks(in: db)
        var task = tasks.first {
          $0.status.isActive && TaskValidation.normalized($0.title) == TaskValidation.normalized(title)
        }
        if task == nil {
          let id = UUID().uuidString
          var arguments: [String: Any] = [
            "id": id, "title": title, "status": status.rawValue, "user_locked": true,
          ]
          if status == .today { arguments["planned_day"] = day }
          let operation = try TaskOperations.perform(
            "task_create", arguments: arguments, actor: "user", in: db)
          guard let dictionary = operation["task"] as? [String: Any],
            let savedId = dictionary["id"] as? String,
            let saved = try Self.fetchTask(id: savedId, in: db) else {
            throw TaskValidation.error("Could not link the standup task.")
          }
          task = saved
        }
        guard let task else { throw TaskValidation.error("Could not find the standup task.") }
        var linked = item
        linked.taskId = task.id
        linked.taskStatus = task.status
        return linked
      }
    }
    result.tasks = try link(result.tasks, status: .today)
    result.blockers = try link(result.blockers ?? [], status: .waiting)
    result.updateBlockersBody()
    return result
  }
}
