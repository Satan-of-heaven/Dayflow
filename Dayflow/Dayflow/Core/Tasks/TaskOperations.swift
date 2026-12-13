import Foundation
import CoreFoundation
import GRDB

/// Runs entirely inside the caller's write transaction, including evidence and overlap checks.
enum TaskOperations {
  static func perform(
    _ operation: String, arguments: [String: Any], actor: String, in db: Database,
    meetings: [TaskValidation.Interval] = [], now: Date = Date(),
    calendar: Calendar = .current
  ) throws -> [String: Any] {
    guard ["agent", "user", "assistant"].contains(actor) else { throw TaskValidation.error("Invalid actor.") }
    // The in-app assistant acts with agent permissions, plus evidence-only completion of pins.
    let isAssistant = actor == "assistant"
    let actor = isAssistant ? "agent" : actor
    if operation == "task_plan_day" {
      return try plan(arguments, actor: actor, in: db, meetings: meetings, now: now, calendar: calendar)
    }
    guard ["task_create", "task_update", "task_move", "task_complete", "task_dismiss"].contains(operation)
    else { throw TaskValidation.error("unknown_operation", "Unknown task operation.") }
    if operation == "task_update", arguments.count <= 1 {
      throw TaskValidation.error("Nothing to update.")
    }
    if actor == "agent" {
      if operation == "task_complete" {
        guard let evidence = arguments["completion_activity_ids"] as? [Any], !evidence.isEmpty,
          let reason = arguments["completion_reason"] as? String,
          !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          throw TaskValidation.error("evidence_required", "Supply completion activities and a reason for this completion.")
        }
      } else if arguments["status"] as? String == TaskStatus.done.rawValue {
        throw TaskValidation.error("evidence_required", "Use complete_task with completion evidence.")
      }
    }
    let creating = operation == "task_create"
    var task: DayflowTask
    if creating {
      task = DayflowTask(title: "")
      task.createdBy = actor
      task.createdAt = now
      if let id = arguments["id"] {
        task.id = try string(id, field: "id")
        guard !task.id.isEmpty else { throw TaskValidation.error("id must not be empty.") }
        guard try StorageManager.fetchTask(id: task.id, in: db) == nil else {
          throw TaskValidation.error("already_exists", "Task id already exists.")
        }
      }
    } else {
      guard let id = arguments["id"] else { throw TaskValidation.error("id is required.") }
      guard let existing = try StorageManager.fetchTask(id: string(id, field: "id"), in: db) else {
        throw TaskValidation.error("not_found", "Task not found.")
      }
      // Pinned tasks stay the user's, but the in-app assistant may complete them with evidence: it may
      // only supply the evidence and reason, never other fields. MCP agents never get this.
      let evidenceOnlyCompletion = operation == "task_complete" && isAssistant
        && existing.status.isActive
        && Set(arguments.keys).isSubset(of: ["id", "completion_activity_ids", "completion_reason"])
      if !evidenceOnlyCompletion { try TaskValidation.canEdit(existing, actor: actor) }
      task = existing
    }
    let previous = task
    try apply(arguments, to: &task, actor: actor)
    switch operation {
    case "task_move":
      guard arguments["status"] != nil else { throw TaskValidation.error("status is required.") }
      if actor == "user" { task.userLocked = true }
    case "task_complete": task.status = .done
    case "task_dismiss": task.status = .dismissed
    default: break
    }
    if task.status == .done && previous.status != .done {
      task.completedAt = now
    } else if task.status != .done {
      task.completedAt = nil
    }
    if actor == "user", task.status != previous.status { task.userLocked = true }
    try TaskValidation.validate(task, calendar: calendar)
    if task.status != .today && task.status != .inProgress,
      ["planned_day", "planned_start", "planned_end"].contains(where: {
        arguments[$0] != nil && !(arguments[$0] is NSNull)
      }) {
      throw TaskValidation.error("Only Today or In progress tasks can be planned.")
    }
    if task.status == .inbox || task.status == .waiting || task.status == .dismissed {
      task.plannedDay = nil
      task.plannedStart = nil
      task.plannedEnd = nil
    }
    if actor == "agent" && task.status == .done {
      guard !task.completionActivityIds.isEmpty,
        task.completionReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
      else { throw TaskValidation.error("evidence_required", "Agent completion needs activities and a reason.") }
    }
    try verifyActivities(task.sourceActivityIds + task.completionActivityIds, in: db)
    let duplicates = try StorageManager.fetchTasks(in: db).filter {
      $0.id != task.id && TaskValidation.likelyDuplicate(task, $0)
    }
    if actor == "agent", duplicates.contains(where: { $0.status == .dismissed }) {
      throw TaskValidation.error("dismissed_duplicate", "A matching task was dismissed; it cannot be recreated.")
    }
    if creating, let duplicate = duplicates.first(where: { actor != "user" || $0.status.isActive }) {
      return [
        "task": try duplicate.toolDictionary(),
        "likely_duplicates": try duplicates.map { try $0.toolDictionary() },
        "created": false,
      ]
    }
    if task.status != previous.status || task.plannedDay != previous.plannedDay
      || task.plannedStart != previous.plannedStart || task.plannedEnd != previous.plannedEnd {
      task.resetReminders()
    }
    if task.status.isActive, let start = task.plannedStart, let end = task.plannedEnd {
      try validateConflicts(
        excluding: [task.id], in: db, meetings: meetings,
        additional: [TaskValidation.Interval(start: start, end: end)])
    }
    task.updatedBy = actor
    task.updatedAt = now
    try StorageManager.saveTask(task, in: db)
    var result: [String: Any] = ["task": try task.toolDictionary()]
    if creating {
      result["likely_duplicates"] = try duplicates.map { try $0.toolDictionary() }
      result["created"] = true
    }
    return result
  }

  private static func string(_ value: Any, field: String) throws -> String {
    guard let string = value as? String else { throw TaskValidation.error("\(field) must be text.") }
    return string
  }

  private static func activityIds(_ value: Any, field: String) throws -> [Int64] {
    guard let values = value as? [Any], values.count <= 1000 else {
      throw TaskValidation.error("\(field) must be an array of integer ids.")
    }
    return try values.map {
      guard let number = $0 as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
        number.doubleValue.isFinite, number.doubleValue > 0,
        number.doubleValue.rounded() == number.doubleValue,
        number.doubleValue < Double(Int64.max)
      else { throw TaskValidation.error("\(field) must contain positive integer ids.") }
      return number.int64Value
    }
  }

  private static func apply(_ args: [String: Any], to task: inout DayflowTask, actor: String) throws {
    let allowed: Set<String> = [
      "id", "title", "notes", "status", "priority", "due_date", "planned_day",
      "planned_start", "planned_end", "estimated_minutes", "source_activity_ids",
      "source_meeting_ids", "source_quote", "external_calendar_event_id", "user_locked",
      "completion_activity_ids", "completion_reason",
    ]
    guard Set(args.keys).isSubset(of: allowed) else { throw TaskValidation.error("Unknown task field.") }
    if let value = args["title"] { task.title = try string(value, field: "title").trimmingCharacters(in: .whitespacesAndNewlines) }
    if let value = args["notes"] { task.notes = try string(value, field: "notes") }
    if let value = args["priority"] { task.priority = try string(value, field: "priority") }
    if let value = args["status"] {
      guard let status = TaskStatus(rawValue: try string(value, field: "status")) else {
        throw TaskValidation.error("Invalid status.")
      }
      task.status = status
    }
    for (key, path) in [
      ("due_date", \DayflowTask.dueDate), ("planned_start", \DayflowTask.plannedStart),
      ("planned_end", \DayflowTask.plannedEnd),
    ] {
      if let value = args[key] { task[keyPath: path] = value is NSNull ? nil : try TaskValidation.date(value, field: key) }
    }
    for (key, path) in [
      ("planned_day", \DayflowTask.plannedDay), ("source_quote", \DayflowTask.sourceQuote),
      ("completion_reason", \DayflowTask.completionReason),
      ("external_calendar_event_id", \DayflowTask.externalCalendarEventId),
    ] {
      if let value = args[key] { task[keyPath: path] = value is NSNull ? nil : try string(value, field: key) }
    }
    if let value = args["estimated_minutes"] {
      if value is NSNull { task.estimatedMinutes = nil }
      else {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
          (1...1440).contains(number.intValue) else { throw TaskValidation.error("Invalid estimated_minutes.") }
        task.estimatedMinutes = number.intValue
      }
    }
    if let value = args["source_activity_ids"] { task.sourceActivityIds = try activityIds(value, field: "source_activity_ids") }
    if let value = args["completion_activity_ids"] { task.completionActivityIds = try activityIds(value, field: "completion_activity_ids") }
    if let value = args["source_meeting_ids"] {
      guard let ids = value as? [String], ids.count <= 1000,
        ids.allSatisfy({ UUID(uuidString: $0) != nil }) else { throw TaskValidation.error("Invalid source_meeting_ids.") }
      task.sourceMeetingIds = ids.compactMap { UUID(uuidString: $0)?.uuidString }
    }
    if let value = args["user_locked"] {
      guard actor == "user" else { throw TaskValidation.error("permission_denied", "Only the user can change a pin.") }
      guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
        throw TaskValidation.error("user_locked must be boolean.")
      }
      task.userLocked = number.boolValue
    }
  }

  private static func verifyActivities(_ ids: [Int64], in db: Database) throws {
    for id in Set(ids) {
      guard try Bool.fetchOne(
        db, sql: "SELECT EXISTS(SELECT 1 FROM timeline_cards WHERE id = ? AND is_deleted = 0)",
        arguments: [id]) == true else {
        throw TaskValidation.error("invalid_evidence", "Activity \(id) does not exist or was deleted.")
      }
    }
  }

  private static func plan(
    _ args: [String: Any], actor: String, in db: Database, meetings: [TaskValidation.Interval],
    now: Date, calendar: Calendar
  ) throws -> [String: Any] {
    guard let day = args["day"] as? String, let slots = args["slots"] as? [[String: Any]],
      !slots.isEmpty, slots.count <= 1000, Set(args.keys).isSubset(of: ["day", "slots"])
    else { throw TaskValidation.error("day and non-empty slots are required.") }
    _ = try TaskValidation.dayDate(day, calendar: calendar)
    var ids = Set<String>()
    var tasks: [DayflowTask] = []
    for slot in slots {
      guard let id = slot["id"] as? String, let start = slot["start"], let end = slot["end"],
        Set(slot.keys) == Set(["id", "start", "end"]), ids.insert(id).inserted
      else { throw TaskValidation.error("Each slot needs a unique id, start, and end.") }
      guard var task = try StorageManager.fetchTask(id: id, in: db) else {
        throw TaskValidation.error("not_found", "Task not found.")
      }
      try TaskValidation.canEdit(task, actor: actor)
      guard task.status == .today else { throw TaskValidation.error("Tasks must be in Today before planning.") }
      task.plannedDay = day
      task.plannedStart = try TaskValidation.date(start, field: "start")
      task.plannedEnd = try TaskValidation.date(end, field: "end")
      try TaskValidation.validate(task, calendar: calendar)
      tasks.append(task)
    }
    let intervals = tasks.compactMap { task -> TaskValidation.Interval? in
      guard let start = task.plannedStart, let end = task.plannedEnd else { return nil }
      return .init(start: start, end: end)
    }
    for index in intervals.indices {
      for other in intervals.indices where other > index {
        guard !intervals[index].overlaps(intervals[other]) else {
          throw TaskValidation.error("overlap", "Planned tasks overlap.")
        }
      }
    }
    try validateConflicts(excluding: ids, in: db, meetings: meetings, additional: intervals)
    for index in tasks.indices {
      let previous = try StorageManager.fetchTask(id: tasks[index].id, in: db)
      if previous?.plannedStart != tasks[index].plannedStart || previous?.plannedEnd != tasks[index].plannedEnd
        || previous?.plannedDay != day { tasks[index].resetReminders() }
      tasks[index].updatedAt = now
      tasks[index].updatedBy = actor
      if actor == "user" { tasks[index].userLocked = true }
      try StorageManager.saveTask(tasks[index], in: db)
    }
    return ["tasks": try tasks.map { try $0.toolDictionary() }]
  }

  private static func validateConflicts(
    excluding ids: Set<String>, in db: Database,
    meetings: [TaskValidation.Interval], additional intervals: [TaskValidation.Interval]
  ) throws {
    var occupied = meetings
    for existing in try StorageManager.fetchTasks(in: db) where existing.status.isActive && !ids.contains(existing.id) {
      if let start = existing.plannedStart, let end = existing.plannedEnd {
        occupied.append(.init(start: start, end: end))
      }
    }
    for interval in intervals {
      let conflict = try Bool.fetchOne(db, sql: """
        SELECT EXISTS(SELECT 1 FROM timeline_cards
          WHERE is_deleted = 0 AND start_ts < ? AND end_ts > ?)
        """, arguments: [interval.end.timeIntervalSince1970, interval.start.timeIntervalSince1970]) ?? false
      guard !conflict && !occupied.contains(where: { $0.overlaps(interval) }) else {
        throw TaskValidation.error("overlap", "The plan overlaps an activity, meeting, or another task.")
      }
    }
  }
}
