import Foundation
import GRDB

/// A finished meeting as the task assistant sees it. All text is untrusted.
struct TaskDiscoveryMeeting: Equatable, Sendable {
  let id: String
  let title: String
  let start: Date
  let end: Date
  let summary: String
  let notes: String
  let transcript: String

  init(
    id: String, title: String, start: Date, end: Date, summary: String = "", notes: String = "",
    transcript: String = ""
  ) {
    self.id = id
    self.title = title
    self.start = start
    self.end = end
    self.summary = summary
    self.notes = notes
    self.transcript = transcript
  }

  init(_ meeting: Meeting) {
    let lines = meeting.lines.map { "\(String(describing: $0.speaker)): \($0.text)" }
    self.init(
      id: meeting.id.uuidString, title: meeting.displayTitle, start: meeting.startDate,
      end: meeting.endDate, summary: meeting.record.summary ?? "", notes: meeting.record.notes,
      transcript: lines.joined(separator: "\n"))
  }
}

enum TaskAssistantJSON {
  /// The first balanced JSON object in a model reply, ignoring fences and surrounding prose.
  static func object(from raw: String) -> [String: Any]? {
    guard raw.count <= 200_000 else { return nil }
    var depth = 0
    var start: String.Index?
    var inString = false
    var escaped = false
    for index in raw.indices {
      let character = raw[index]
      if inString {
        if escaped { escaped = false }
        else if character == "\\" { escaped = true }
        else if character == "\"" { inString = false }
        continue
      }
      switch character {
      case "\"": if start != nil { inString = true }
      case "{":
        if start == nil { start = index }
        depth += 1
      case "}":
        guard start != nil else { continue }
        depth -= 1
        if depth == 0, let begin = start {
          let text = String(raw[begin...index])
          if let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
            return object
          }
          start = nil
        }
      default: break
      }
    }
    return nil
  }

  static func string(_ value: Any?, limit: Int) -> String? {
    guard let text = value as? String else { return nil }
    let clipped = TaskAssistantPrompts.clip(text, limit)
    return clipped.isEmpty ? nil : clipped
  }

  static func ids(_ value: Any?, allowed: Set<Int64>) -> [Int64] {
    guard let values = value as? [Any] else { return [] }
    var seen = Set<Int64>()
    return values.prefix(100).compactMap { item -> Int64? in
      guard let number = item as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
        return nil
      }
      let id = number.int64Value
      guard Double(id) == number.doubleValue, allowed.contains(id), seen.insert(id).inserted else {
        return nil
      }
      return id
    }
  }

  static func strings(_ value: Any?, allowed: Set<String>) -> [String] {
    guard let values = value as? [Any] else { return [] }
    var seen = Set<String>()
    return values.prefix(100).compactMap { item -> String? in
      guard let text = item as? String, allowed.contains(text), seen.insert(text).inserted else {
        return nil
      }
      return text
    }
  }

  static func array(_ value: Any?, limit: Int) -> [[String: Any]] {
    Array(((value as? [Any]) ?? []).compactMap { $0 as? [String: Any] }.prefix(limit))
  }
}

/// A validated set of board changes. Nothing here has been written yet.
struct TaskDiscoveryPlan: Equatable, Sendable {
  struct Create: Equatable, Sendable {
    var title: String
    var notes: String
    var status: TaskStatus
    var priority: String
    var dueDay: String?
    var estimatedMinutes: Int?
    var activityIds: [Int64]
    var meetingIds: [String]
    var quote: String?
  }

  struct Merge: Equatable, Sendable {
    var taskId: String
    var activityIds: [Int64]
    var meetingIds: [String]
    var note: String?
  }

  struct Progress: Equatable, Sendable {
    var taskId: String
    var status: TaskStatus
    var activityIds: [Int64]
  }

  struct Complete: Equatable, Sendable {
    var taskId: String
    var activityIds: [Int64]
    var reason: String
  }

  var creates: [Create] = []
  var merges: [Merge] = []
  var progress: [Progress] = []
  var completes: [Complete] = []
  var rejected = 0

  var isEmpty: Bool { creates.isEmpty && merges.isEmpty && progress.isEmpty && completes.isEmpty }
}

struct TaskDiscoveryOutcome: Equatable, Sendable {
  var created = 0
  var merged = 0
  var moved = 0
  var completed = 0
  var skipped = 0

  var summary: String {
    var parts: [String] = []
    if created > 0 { parts.append("\(created) new") }
    if merged > 0 { parts.append("\(merged) updated") }
    if moved > 0 { parts.append("\(moved) moved") }
    if completed > 0 { parts.append("\(completed) done") }
    return parts.isEmpty ? "no task changes" : parts.joined(separator: ", ")
  }
}

enum TaskDiscovery {
  static let maxCreates = 8
  static let maxUpdates = 20

  // MARK: Prompt

  static func prompt(
    cards: [TaskEvidenceCard], meetings: [TaskDiscoveryMeeting], tasks: [DayflowTask],
    now: Date = Date()
  ) -> String {
    let formatter = ISO8601DateFormatter()
    let activityData = cards.suffix(80).map { card -> [String: Any] in
      [
        "id": card.id, "start": formatter.string(from: card.start),
        "end": formatter.string(from: card.end),
        "title": TaskAssistantPrompts.clip(card.title, 160),
        "summary": TaskAssistantPrompts.clip(card.summary, 600),
        "details": TaskAssistantPrompts.clip(card.detail, 1200),
      ]
    }
    let meetingData = meetings.suffix(6).map { meeting -> [String: Any] in
      [
        "id": meeting.id, "title": TaskAssistantPrompts.clip(meeting.title, 160),
        "start": formatter.string(from: meeting.start), "end": formatter.string(from: meeting.end),
        "summary": TaskAssistantPrompts.clip(meeting.summary, 4000),
        "notes": TaskAssistantPrompts.clip(meeting.notes, 1500),
        "transcript_excerpt": TaskAssistantPrompts.clip(meeting.transcript, 6000),
      ]
    }
    return TaskAssistantPrompts.render(
      TaskAssistantPrompts.discovery,
      data: [
        "EXISTING_TASKS": taskContext(tasks), "NEW_ACTIVITIES": Array(activityData),
        "FINISHED_MEETINGS": Array(meetingData),
      ], now: now)
  }

  /// Recent active tasks plus every dismissed one, so the model can avoid recreating them.
  static func taskContext(_ tasks: [DayflowTask]) -> [[String: Any]] {
    let dismissed = tasks.filter { $0.status == .dismissed }.suffix(150)
    let active = tasks.filter { $0.status.isActive }.suffix(150)
    let done = tasks.filter { $0.status == .done }.sorted { $0.updatedAt > $1.updatedAt }.prefix(40)
    return (Array(active) + Array(done) + Array(dismissed)).map { task in
      var entry: [String: Any] = [
        "id": task.id, "title": TaskAssistantPrompts.clip(task.title, 160),
        "status": task.status.rawValue, "origin": task.createdBy == "user" ? "user" : "ai",
        "pinned": task.userLocked,
      ]
      if let quote = task.sourceQuote { entry["quote"] = TaskAssistantPrompts.clip(quote, 160) }
      return entry
    }
  }

  // MARK: Validation

  static func parse(
    _ raw: String, cards: [TaskEvidenceCard], meetings: [TaskDiscoveryMeeting],
    tasks: [DayflowTask], now: Date = Date(), calendar: Calendar = .current
  ) throws -> TaskDiscoveryPlan {
    guard let object = TaskAssistantJSON.object(from: raw) else {
      throw TaskValidation.error("invalid_output", "The model did not return a JSON object.")
    }
    let cardIds = Set(cards.map(\.id))
    let meetingIds = Set(meetings.map(\.id))
    let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var plan = TaskDiscoveryPlan()

    func aiOwned(_ id: Any?) -> DayflowTask? {
      guard let id = id as? String, let task = byId[id], task.status.isActive,
        task.createdBy != "user", !task.userLocked
      else { return nil }
      return task
    }

    let today = calendar.startOfDay(for: now)
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
    var planned: [DayflowTask] = []
    for item in TaskAssistantJSON.array(object["create"], limit: 30) {
      guard plan.creates.count < maxCreates,
        let title = TaskAssistantJSON.string(item["title"], limit: 120)
      else { plan.rejected += 1; continue }
      let activities = TaskAssistantJSON.ids(item["source_activity_ids"], allowed: cardIds)
      let sources = TaskAssistantJSON.strings(item["source_meeting_ids"], allowed: meetingIds)
      let delegated = item["delegated_status"] as? String
      guard !activities.isEmpty || !sources.isEmpty, delegated != "done" else {
        plan.rejected += 1
        continue
      }
      let priority = ["low", "normal", "high"].contains(item["priority"] as? String ?? "")
        ? item["priority"] as! String : "normal"
      var dueDay: String?
      var due: Date?
      if let text = item["due_date"] as? String, let date = try? TaskValidation.dayDate(text, calendar: calendar) {
        dueDay = text
        due = date
      }
      var estimate: Int?
      if let number = item["estimated_minutes"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
        estimate = min(480, max(5, number.intValue))
      }
      let status: TaskStatus
      if item["kind"] as? String == "follow_up" || delegated == "unclear" {
        status = .waiting
      } else if priority == "high" || (due.map { $0 <= tomorrow } ?? false) {
        status = .today
      } else {
        status = .inbox
      }
      let create = TaskDiscoveryPlan.Create(
        title: title, notes: TaskAssistantJSON.string(item["notes"], limit: 1000) ?? "",
        status: status, priority: priority, dueDay: dueDay, estimatedMinutes: estimate,
        activityIds: activities, meetingIds: sources,
        quote: TaskAssistantJSON.string(item["source_quote"], limit: 200))
      var candidate = DayflowTask(title: title)
      candidate.sourceActivityIds = activities
      candidate.sourceMeetingIds = sources
      candidate.sourceQuote = create.quote
      if let match = (tasks + planned).first(where: { isDuplicate(candidate, of: $0) }) {
        if match.status.isActive, match.createdBy != "user", !match.userLocked,
          tasks.contains(where: { $0.id == match.id })
        {
          plan.merges.append(.init(taskId: match.id, activityIds: activities, meetingIds: sources, note: nil))
        } else {
          plan.rejected += 1
        }
        continue
      }
      planned.append(candidate)
      plan.creates.append(create)
    }

    for item in TaskAssistantJSON.array(object["merge"], limit: 40) {
      guard plan.merges.count < maxUpdates, let task = aiOwned(item["task_id"]) else {
        plan.rejected += 1
        continue
      }
      let activities = TaskAssistantJSON.ids(item["source_activity_ids"], allowed: cardIds)
      let sources = TaskAssistantJSON.strings(item["source_meeting_ids"], allowed: meetingIds)
      let note = TaskAssistantJSON.string(item["note"], limit: 300)
      let newActivities = activities.filter { !task.sourceActivityIds.contains($0) }
      let newMeetings = sources.filter { !task.sourceMeetingIds.contains($0) }
      guard !newActivities.isEmpty || !newMeetings.isEmpty else { continue }
      plan.merges.append(.init(taskId: task.id, activityIds: newActivities, meetingIds: newMeetings, note: note))
    }

    for item in TaskAssistantJSON.array(object["progress"], limit: 40) {
      guard plan.progress.count < maxUpdates, let task = aiOwned(item["task_id"]),
        let raw = item["status"] as? String, let status = TaskStatus(rawValue: raw),
        status == .inProgress || status == .waiting, status != task.status
      else { plan.rejected += 1; continue }
      plan.progress.append(.init(
        taskId: task.id, status: status,
        activityIds: TaskAssistantJSON.ids(item["activity_ids"], allowed: cardIds)))
    }

    for item in TaskAssistantJSON.array(object["complete"], limit: 40) {
      guard plan.completes.count < maxUpdates, let id = item["task_id"] as? String,
        let task = byId[id], task.status.isActive,
        let reason = TaskAssistantJSON.string(item["reason"], limit: 300)
      else { plan.rejected += 1; continue }
      let evidence = TaskAssistantJSON.ids(item["activity_ids"], allowed: cardIds)
      guard !evidence.isEmpty else { plan.rejected += 1; continue }
      plan.completes.append(.init(taskId: task.id, activityIds: evidence, reason: reason))
    }
    plan.merges = mergedByTask(plan.merges)
    return plan
  }

  private static func mergedByTask(_ merges: [TaskDiscoveryPlan.Merge]) -> [TaskDiscoveryPlan.Merge] {
    var order: [String] = []
    var result: [String: TaskDiscoveryPlan.Merge] = [:]
    for merge in merges {
      if var existing = result[merge.taskId] {
        existing.activityIds += merge.activityIds.filter { !existing.activityIds.contains($0) }
        existing.meetingIds += merge.meetingIds.filter { !existing.meetingIds.contains($0) }
        existing.note = existing.note ?? merge.note
        result[merge.taskId] = existing
      } else {
        order.append(merge.taskId)
        result[merge.taskId] = merge
      }
    }
    return order.compactMap { result[$0] }
  }

  /// Exact rules from task operations plus a stricter word-overlap check. Dismissed tasks
  /// match more loosely so a reworded version of dismissed work is not recreated.
  static func isDuplicate(_ candidate: DayflowTask, of existing: DayflowTask) -> Bool {
    if TaskValidation.likelyDuplicate(candidate, existing) { return true }
    let stop: Set<String> = ["the", "a", "an", "to", "for", "and", "on", "with", "of", "der", "die", "das", "und", "mit", "an", "zu", "fur"]
    func words(_ text: String) -> Set<String> {
      Set(TaskValidation.normalized(text).split(separator: " ").map(String.init)).subtracting(stop)
    }
    let lhs = words(candidate.title)
    let rhs = words(existing.title)
    guard !lhs.isEmpty, !rhs.isEmpty else { return false }
    let overlap = Double(lhs.intersection(rhs).count) / Double(lhs.union(rhs).count)
    return overlap >= (existing.status == .dismissed ? 0.6 : 0.75)
  }

  // MARK: Apply

  /// Applies every validated change through the regular task operations as the agent, so pins,
  /// dismissal protection and evidence checks still hold. Each change stands alone.
  static func apply(
    _ plan: TaskDiscoveryPlan, in db: Database, meetings: [TaskValidation.Interval] = [],
    now: Date = Date(), calendar: Calendar = .current
  ) throws -> TaskDiscoveryOutcome {
    var outcome = TaskDiscoveryOutcome()
    outcome.skipped = plan.rejected
    func run(_ operation: String, _ arguments: [String: Any]) -> [String: Any]? {
      do {
        let savepoint = "task_discovery_change"
        try db.execute(sql: "SAVEPOINT \(savepoint)")
        do {
          let result = try TaskOperations.perform(
            operation, arguments: arguments, actor: "assistant", in: db, meetings: meetings, now: now,
            calendar: calendar)
          try db.execute(sql: "RELEASE SAVEPOINT \(savepoint)")
          return result
        } catch {
          try db.execute(sql: "ROLLBACK TO SAVEPOINT \(savepoint)")
          try db.execute(sql: "RELEASE SAVEPOINT \(savepoint)")
          throw error
        }
      } catch {
        outcome.skipped += 1
        return nil
      }
    }
    for create in plan.creates {
      var arguments: [String: Any] = [
        "title": create.title, "notes": create.notes, "status": create.status.rawValue,
        "priority": create.priority, "source_activity_ids": try StorageManager.remappedEvidence(create.activityIds, in: db),
        "source_meeting_ids": create.meetingIds,
      ]
      if let quote = create.quote { arguments["source_quote"] = quote }
      if let minutes = create.estimatedMinutes { arguments["estimated_minutes"] = minutes }
      if let day = create.dueDay, let date = try? TaskValidation.dayDate(day, calendar: calendar),
        let noon = calendar.date(byAdding: .hour, value: 12, to: date)
      {
        arguments["due_date"] = ISO8601DateFormatter().string(from: noon)
      }
      if let result = run("task_create", arguments) {
        if result["created"] as? Bool == true { outcome.created += 1 } else { outcome.skipped += 1 }
      }
    }
    let day = TaskAssistantPreferences.dayString(now, calendar: calendar)
    for merge in plan.merges {
      guard let task = try StorageManager.fetchTask(id: merge.taskId, in: db) else { continue }
      var arguments: [String: Any] = [
        "id": task.id,
        "source_activity_ids": try StorageManager.remappedEvidence(task.sourceActivityIds + merge.activityIds, in: db),
        "source_meeting_ids": task.sourceMeetingIds + merge.meetingIds.filter { !task.sourceMeetingIds.contains($0) },
      ]
      if let note = merge.note {
        arguments["notes"] = (task.notes.isEmpty ? "" : task.notes + "\n\n") + "\(day): \(note)"
      }
      if run("task_update", arguments) != nil { outcome.merged += 1 }
    }
    for change in plan.progress {
      var arguments: [String: Any] = ["id": change.taskId, "status": change.status.rawValue]
      if !change.activityIds.isEmpty, let task = try StorageManager.fetchTask(id: change.taskId, in: db) {
        arguments["source_activity_ids"] =
          try StorageManager.remappedEvidence(task.sourceActivityIds + change.activityIds, in: db)
      }
      if run("task_move", arguments) != nil { outcome.moved += 1 }
    }
    for completion in plan.completes {
      if run("task_complete", [
        "id": completion.taskId, "completion_activity_ids": try StorageManager.remappedEvidence(completion.activityIds, in: db),
        "completion_reason": completion.reason,
      ]) != nil { outcome.completed += 1 }
    }
    return outcome
  }
}
