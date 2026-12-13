import Foundation

struct DailyStandupBoardSnapshot: Sendable {
  var tasks: [DayflowTask]
  var morning: DailyCheckIn?
}

/// Pure projection of board state; neither syncing nor editing a linked bullet changes its task.
enum DailyStandupBoardMapper {
  static func sourceDay(before target: Date, calendar: Calendar = .current) -> Date {
    calendar.date(byAdding: .day, value: -1, to: target) ?? target
  }

  static func map(
    board: DailyStandupBoardSnapshot, targetStart: Date, targetDay: String,
    fallback: DailyStandupDraft, calendar: Calendar = .current
  ) -> DailyStandupDraft {
    let sourceStart = sourceDay(before: targetStart, calendar: calendar)
    let completed = board.tasks.filter {
      let completion = $0.completedAt ?? $0.updatedAt
      return $0.status == .done && completion >= sourceStart && completion < targetStart
    }.sorted {
      let lhs = $0.completedAt ?? $0.updatedAt
      let rhs = $1.completedAt ?? $1.updatedAt
      return lhs == rhs ? $0.id < $1.id : lhs < rhs
    }
    let byId = Dictionary(board.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let focus: [DayflowTask]
    if let morning = board.morning, morning.day == targetDay {
      var seen = Set<String>()
      focus = morning.focus.compactMap {
        guard seen.insert($0.taskId).inserted, let task = byId[$0.taskId],
          task.status != .dismissed else { return nil }
        return task
      }
    } else {
      focus = board.tasks.filter {
        $0.status.isActive && ($0.plannedDay == targetDay
          || ($0.status == .today && ($0.plannedDay == nil || $0.plannedDay == targetDay)))
      }.sorted {
        let lhs = $0.plannedStart ?? .distantFuture
        let rhs = $1.plannedStart ?? .distantFuture
        if lhs != rhs { return lhs < rhs }
        let ranks = ["high": 0, "normal": 1, "low": 2]
        if ranks[$0.priority] != ranks[$1.priority] {
          return (ranks[$0.priority] ?? 1) < (ranks[$1.priority] ?? 1)
        }
        return $0.id < $1.id
      }
    }
    var result = fallback
    result.highlights = completed.prefix(5).map {
      bullet($0, detail: $0.completionReason)
    }
    for item in fallback.highlights where clean(item.text) != nil {
      guard !board.tasks.contains(where: { overlaps(item.text, $0.title) }),
        !result.highlights.contains(where: { overlaps(item.text, $0.text) })
      else { continue }
      var complement = item
      complement.generatedText = item.text
      result.highlights.append(complement)
      if result.highlights.count >= 5 { break }
    }
    if result.highlights.count > 5 { result.highlights = Array(result.highlights.prefix(5)) }
    result.tasks = focus.isEmpty
      ? Array(fallback.tasks.filter { clean($0.text) != nil }.prefix(1)).map(generated)
      : focus.prefix(5).map { bullet($0) }
    let waiting = board.tasks.filter { $0.status == .waiting }.sorted {
      $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
    }
    result.blockers = waiting.isEmpty
      ? lines(fallback.blockersBody).map { DailyBulletItem(text: $0, generatedText: $0) }
      : waiting.prefix(5).map { bullet($0, detail: $0.notes) }
    result.updateBlockersBody()
    result.timelineFallback = DailyStandupDraft.TimelineFallback(
      highlights: fallback.highlights.filter { $0.taskId == nil && $0.isUserAdded != true },
      tasks: fallback.tasks.filter { $0.taskId == nil && $0.isUserAdded != true },
      blockersBody: fallback.blockersBody)
    return result
  }

  static func sync(_ current: DailyStandupDraft, with projection: DailyStandupDraft)
    -> DailyStandupDraft
  {
    var result = current
    result.prepareBlockers()
    let omitted = Set(current.omittedTaskLinks ?? [])
    result.highlights = merge(result.highlights, projection.highlights, section: "highlights", omitted: omitted)
    result.tasks = merge(result.tasks, projection.tasks, section: "tasks", omitted: omitted)
    result.blockers = merge(result.blockers ?? [], projection.blockers ?? [], section: "blockers", omitted: omitted)
    result.generation = projection.generation ?? current.generation
    result.timelineFallback = projection.timelineFallback ?? current.timelineFallback
    result.updateBlockersBody()
    return result
  }

  private static func merge(
    _ current: [DailyBulletItem], _ incoming: [DailyBulletItem], section: String,
    omitted: Set<String>
  ) -> [DailyBulletItem] {
    var remaining = incoming.filter {
      $0.taskId.map { !omitted.contains("\(section):\($0)") } ?? true
    }
    var result: [DailyBulletItem] = []
    for old in current where clean(old.text) != nil || old.isUserAdded == true {
      let match = remaining.firstIndex {
        if let id = old.taskId { return $0.taskId == id }
        return TaskValidation.normalized($0.text) == TaskValidation.normalized(old.text)
      }
      if let match {
        var updated = remaining.remove(at: match)
        updated.id = old.id
        if old.preservesText {
          updated.text = old.text
          updated.isUserAdded = old.isUserAdded
          updated.isUserEdited = old.isUserEdited
        }
        result.append(updated)
      } else if old.preservesText || old.taskId == nil && old.generatedText == nil {
        result.append(old)
      }
    }
    result.append(contentsOf: remaining)
    return result
  }

  static func lines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).compactMap { clean(String($0)) }
  }

  static func clean(_ text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, ![
      DailyStandupPlaceholder.notGeneratedMessage,
      DailyStandupPlaceholder.todayNotGeneratedMessage,
      DailyStandupPlaceholder.insufficientHistoryMessage,
      DailyStandupPlaceholder.noProviderSelectedMessage,
    ].contains(value) else { return nil }
    return value
  }

  private static func generated(_ item: DailyBulletItem) -> DailyBulletItem {
    var result = item
    result.generatedText = item.text
    return result
  }

  private static func bullet(_ task: DayflowTask, detail: String? = nil) -> DailyBulletItem {
    let phrase = detail.map {
      $0.split(whereSeparator: \.isWhitespace).prefix(16).joined(separator: " ")
    } ?? ""
    let text = phrase.isEmpty ? task.title : "\(task.title) - \(phrase)"
    return DailyBulletItem(
      text: text, taskId: task.id, taskStatus: task.status, generatedText: text)
  }

  private static func overlaps(_ lhs: String, _ rhs: String) -> Bool {
    let a = TaskValidation.normalized(lhs)
    let b = TaskValidation.normalized(rhs)
    guard !a.isEmpty, !b.isEmpty else { return false }
    if a == b || a.contains(b) || b.contains(a) { return true }
    let words = Set(a.split(separator: " "))
    let other = Set(b.split(separator: " "))
    return Double(words.intersection(other).count) / Double(words.union(other).count) >= 0.6
  }
}
