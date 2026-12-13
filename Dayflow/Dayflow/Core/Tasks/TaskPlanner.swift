import Foundation
import GRDB

/// Deterministic day planner: no model involved. Keeps Today and urgent tasks in free gaps of
/// the working day, moves slots that passed without completion, and flags work that keeps slipping.
enum TaskPlanner {
  struct Input {
    var tasks: [DayflowTask]
    /// Meetings (recorded and expected) and recorded activity that slots must avoid.
    var busy: [TaskValidation.Interval]
    var slips: [String: StorageManager.TaskSlip] = [:]
    var now: Date
    var preferences = TaskAssistantPreferences()
    var focusWindow = TaskAssistantPreferences.defaultFocusWindow
    /// Placed first, into the focus window when possible.
    var focusTaskIds: [String] = []
    /// Plan this day instead of the current or next working day.
    var targetDay: Date?
    /// The evening review counts today's open work as slipped before moving it on.
    var countsTodayAsSlipped = false
  }

  struct Change: Equatable {
    var taskId: String
    var snapshotUpdatedAt: Date
    var status: TaskStatus?
    var plannedDay: String?
    var start: Date?
    var end: Date?
    var raisePriority = false
    var note: String?
  }

  struct Result: Equatable {
    var day: String
    var changes: [Change] = []
    var slips: [String: StorageManager.TaskSlip] = [:]
    var unscheduled: [String] = []
  }

  static let slipNote = "Slipped 2 working days: split it, delegate it or drop it."
  static let padding: TimeInterval = 5 * 60

  static func targetDay(
    now: Date, preferences: TaskAssistantPreferences, calendar: Calendar = .current
  ) -> Date {
    let minutes = TaskAssistantPreferences.minutesOfDay(now, calendar: calendar)
    if TaskAssistantPreferences.isWorkday(now, calendar: calendar),
      minutes < preferences.workdayEndMinutes - 15
    {
      return calendar.startOfDay(for: now)
    }
    return TaskAssistantPreferences.nextWorkday(after: now, calendar: calendar)
  }

  static func plan(_ input: Input, calendar: Calendar = .current) -> Result {
    let prefs = input.preferences
    let day = input.targetDay.map { calendar.startOfDay(for: $0) }
      ?? targetDay(now: input.now, preferences: prefs, calendar: calendar)
    let dayString = TaskAssistantPreferences.dayString(day, calendar: calendar)
    let todayString = TaskAssistantPreferences.dayString(input.now, calendar: calendar)
    var result = Result(day: dayString)
    let dayStart = TaskAssistantPreferences.date(day, minutes: prefs.workdayStartMinutes, calendar: calendar)
    let dayEnd = TaskAssistantPreferences.date(day, minutes: prefs.workdayEndMinutes, calendar: calendar)
    let windowStart = max(dayStart, roundUp(input.now, minutes: 5, calendar: calendar))
    guard windowStart < dayEnd else { return result }

    var occupied: [TaskValidation.Interval] = []
    var plannedMinutes = 0
    var candidates: [DayflowTask] = []
    var changes: [String: Change] = [:]

    for task in input.tasks where task.status.isActive {
      let aiOwned = task.createdBy != "user" && !task.userLocked
      // Record a slip once per working day that ended with the task still open.
      if let plannedDay = task.plannedDay,
        plannedDay < todayString || (input.countsTodayAsSlipped && plannedDay == todayString
          && (task.plannedEnd.map { $0 <= input.now } ?? true)),
        task.status == .today || task.status == .inProgress
      {
        var slip = input.slips[task.id] ?? .init(slipDays: 0, lastSlipDay: "", flagged: false)
        if slip.lastSlipDay < plannedDay {
          slip.slipDays += 1
          slip.lastSlipDay = plannedDay
          if slip.slipDays >= 2, !slip.flagged {
            slip.flagged = true
            if aiOwned {
              var change = changes[task.id] ?? Change(taskId: task.id, snapshotUpdatedAt: task.updatedAt)
              change.raisePriority = task.priority != "high"
              change.note = task.notes.contains(slipNote) ? nil : slipNote
              changes[task.id] = change
            }
          }
          result.slips[task.id] = slip
        }
      }

      let schedulable = task.status == .today || task.status == .inProgress
      let promotable = task.status == .inbox && aiOwned
        && (task.priority == "high" || task.dueDate.map { $0 < dayEnd } == true)
      guard schedulable || promotable else { continue }
      if let start = task.plannedStart, let end = task.plannedEnd, end > input.now {
        if task.plannedDay == dayString {
          occupied.append(.init(start: start, end: end))
          plannedMinutes += Int(end.timeIntervalSince(start) / 60)
          continue
        }
        // Future slots on other days (including later today, after hours) stay put.
        if let plannedDay = task.plannedDay, plannedDay > dayString || plannedDay >= todayString {
          continue
        }
      } else if let plannedDay = task.plannedDay, plannedDay > dayString {
        continue
      }
      candidates.append(task)
    }

    let free = gaps(
      in: .init(start: windowStart, end: dayEnd),
      busy: input.busy + occupied)
    let freeMinutes = free.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
    // Free time already excludes existing slots; keep a fifth of it as buffer.
    var budget = min(
      TaskAssistantPreferences.maxPlannedMinutesPerDay - plannedMinutes,
      Int(Double(freeMinutes) * (1 - TaskAssistantPreferences.bufferFraction)))

    let focusOrder = Dictionary(
      input.focusTaskIds.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    let rank = ["high": 0, "normal": 1, "low": 2]
    candidates.sort { lhs, rhs in
      let lf = focusOrder[lhs.id] ?? Int.max
      let rf = focusOrder[rhs.id] ?? Int.max
      if lf != rf { return lf < rf }
      let lp = rank[lhs.priority] ?? 1
      let rp = rank[rhs.priority] ?? 1
      if lp != rp { return lp < rp }
      if (lhs.status == .inProgress) != (rhs.status == .inProgress) { return lhs.status == .inProgress }
      let ld = lhs.dueDate ?? .distantFuture
      let rd = rhs.dueDate ?? .distantFuture
      if ld != rd { return ld < rd }
      return lhs.createdAt < rhs.createdAt
    }

    let focusStart = TaskAssistantPreferences.date(day, minutes: input.focusWindow.start, calendar: calendar)
    let focusEnd = TaskAssistantPreferences.date(day, minutes: input.focusWindow.end, calendar: calendar)
    var busy = input.busy + occupied
    for task in candidates {
      var change = changes[task.id] ?? Change(taskId: task.id, snapshotUpdatedAt: task.updatedAt)
      if task.status == .inbox { change.status = .today }
      let minutes = min(120, max(15, task.estimatedMinutes ?? 30))
      let prefersFocus = focusOrder[task.id] != nil || task.priority == "high"
      var slot: TaskValidation.Interval?
      if minutes <= budget {
        let open = gaps(in: .init(start: windowStart, end: dayEnd), busy: busy)
        if prefersFocus {
          slot = firstFit(minutes: minutes, in: open, within: .init(start: focusStart, end: focusEnd), calendar: calendar)
        }
        slot = slot ?? firstFit(minutes: minutes, in: open, within: nil, calendar: calendar)
      }
      if let slot {
        busy.append(slot)
        budget -= minutes
        change.plannedDay = dayString
        change.start = slot.start
        change.end = slot.end
      } else {
        result.unscheduled.append(task.id)
        // A passed or stale slot is cleared so the board shows it as unscheduled on the target day.
        guard task.plannedStart != nil || (task.plannedDay ?? "") < dayString || task.status == .inbox
        else {
          if change.raisePriority || change.note != nil { changes[task.id] = change }
          continue
        }
        change.plannedDay = dayString
        change.start = nil
        change.end = nil
      }
      if change.plannedDay == task.plannedDay && change.start == task.plannedStart
        && change.end == task.plannedEnd && change.status == nil && !change.raisePriority
        && change.note == nil
      { continue }
      changes[task.id] = change
    }
    result.changes = input.tasks.compactMap { changes[$0.id] }
    return result
  }

  /// Writes a plan atomically. A task edited since the plan was computed is left alone.
  @discardableResult
  static func apply(
    _ result: Result, in db: Database, now: Date = Date(), calendar: Calendar = .current
  ) throws -> Int {
    var applied = 0
    for change in result.changes {
      guard var task = try StorageManager.fetchTask(id: change.taskId, in: db),
        task.updatedAt == change.snapshotUpdatedAt, task.status.isActive
      else { continue }
      let previous = task
      if let status = change.status, task.createdBy != "user", !task.userLocked { task.status = status }
      if let day = change.plannedDay {
        task.plannedDay = day
        task.plannedStart = change.start
        task.plannedEnd = change.end
      }
      if task.createdBy != "user", !task.userLocked {
        if change.raisePriority { task.priority = "high" }
        if let note = change.note { task.notes = task.notes.isEmpty ? note : task.notes + "\n\n" + note }
      }
      guard task != previous else { continue }
      if task.status == .inbox || task.status == .waiting {
        task.plannedDay = nil
        task.plannedStart = nil
        task.plannedEnd = nil
      }
      do { try TaskValidation.validate(task, calendar: calendar) } catch { continue }
      if task.plannedStart != previous.plannedStart || task.plannedEnd != previous.plannedEnd
        || task.plannedDay != previous.plannedDay || task.status != previous.status
      {
        task.resetReminders()
      }
      task.updatedAt = now
      task.updatedBy = "agent"
      try StorageManager.saveTask(task, in: db)
      applied += 1
    }
    for (id, slip) in result.slips { try StorageManager.saveSlip(slip, taskId: id, in: db) }
    return applied
  }

  // MARK: Gaps

  static func gaps(
    in window: TaskValidation.Interval, busy: [TaskValidation.Interval]
  ) -> [TaskValidation.Interval] {
    let blocks = busy
      .map { TaskValidation.Interval(start: $0.start.addingTimeInterval(-padding), end: $0.end.addingTimeInterval(padding)) }
      .filter { $0.end > window.start && $0.start < window.end }
      .sorted { $0.start < $1.start }
    var result: [TaskValidation.Interval] = []
    var cursor = window.start
    for block in blocks {
      if block.start > cursor { result.append(.init(start: cursor, end: min(block.start, window.end))) }
      cursor = max(cursor, block.end)
      if cursor >= window.end { break }
    }
    if cursor < window.end { result.append(.init(start: cursor, end: window.end)) }
    return result
  }

  private static func firstFit(
    minutes: Int, in gaps: [TaskValidation.Interval], within limit: TaskValidation.Interval?,
    calendar: Calendar
  ) -> TaskValidation.Interval? {
    let length = TimeInterval(minutes * 60)
    for gap in gaps {
      let lower = max(gap.start, limit?.start ?? gap.start)
      let upper = min(gap.end, limit?.end ?? gap.end)
      let start = roundUp(lower, minutes: 5, calendar: calendar)
      if start.addingTimeInterval(length) <= upper {
        return .init(start: start, end: start.addingTimeInterval(length))
      }
    }
    return nil
  }

  static func roundUp(_ date: Date, minutes: Int, calendar: Calendar) -> Date {
    let step = TimeInterval(minutes * 60)
    let start = calendar.startOfDay(for: date)
    let offset = date.timeIntervalSince(start)
    return start.addingTimeInterval((offset / step).rounded(.up) * step)
  }

  // MARK: History

  /// The two-hour window with the most long uninterrupted activity over recent days.
  static func focusWindow(
    from cards: [TaskEvidenceCard], preferences: TaskAssistantPreferences,
    calendar: Calendar = .current
  ) -> (start: Int, end: Int) {
    let ignored = ["distract", "idle", "break", "personal", "entertainment", "social", "system"]
    let deep = cards.filter { card in
      card.minutes >= 30 && !ignored.contains { card.category.lowercased().contains($0) }
    }
    let days = Set(deep.map { TaskAssistantPreferences.dayString($0.start, calendar: calendar) })
    guard days.count >= 3, preferences.workdayEndMinutes - preferences.workdayStartMinutes >= 120 else {
      return TaskAssistantPreferences.defaultFocusWindow
    }
    var best = TaskAssistantPreferences.defaultFocusWindow
    var bestScore = 0
    var start = preferences.workdayStartMinutes
    while start + 120 <= preferences.workdayEndMinutes {
      var score = 0
      for card in deep {
        let from = TaskAssistantPreferences.minutesOfDay(card.start, calendar: calendar)
        let to = from + card.minutes
        score += max(0, min(to, start + 120) - max(from, start))
      }
      if score > bestScore {
        bestScore = score
        best = (start, start + 120)
      }
      start += 30
    }
    return best
  }

  struct ExpectedMeeting: Equatable, Sendable {
    var key: String
    var title: String
    var start: Date
    var end: Date
    var lastMeetingId: String
    var lastSummary: String
  }

  /// Meetings that recur weekly on this weekday or daily at a stable time. Inferred from
  /// recorded history, not from a calendar.
  static func expectedMeetings(
    on day: Date, history: [TaskDiscoveryMeeting], calendar: Calendar = .current
  ) -> [ExpectedMeeting] {
    let dayStart = calendar.startOfDay(for: day)
    guard let since = calendar.date(byAdding: .day, value: -28, to: dayStart),
      let recent = calendar.date(byAdding: .day, value: -10, to: dayStart)
    else { return [] }
    let weekday = calendar.component(.weekday, from: day)
    let grouped = Dictionary(
      grouping: history.filter { $0.start >= since && $0.start < dayStart && $0.end > $0.start }
    ) { TaskValidation.normalized($0.title) }
    var result: [ExpectedMeeting] = []
    for (key, meetings) in grouped where !key.isEmpty {
      let sameWeekday = meetings.filter { calendar.component(.weekday, from: $0.start) == weekday }
      let recentDays = Dictionary(
        grouping: meetings.filter { $0.start >= recent },
        by: { TaskAssistantPreferences.dayString($0.start, calendar: calendar) })
      let occurrences: [TaskDiscoveryMeeting]
      if Set(sameWeekday.map { TaskAssistantPreferences.dayString($0.start, calendar: calendar) }).count >= 2 {
        occurrences = sameWeekday
      } else if recentDays.count >= 3 {
        occurrences = recentDays.values.compactMap { $0.min { $0.start < $1.start } }
      } else {
        continue
      }
      let starts = occurrences.map { TaskAssistantPreferences.minutesOfDay($0.start, calendar: calendar) }.sorted()
      let median = starts[starts.count / 2]
      guard starts.filter({ abs($0 - median) <= 20 }).count >= 2 else { continue }
      let durations = occurrences.map { Int($0.end.timeIntervalSince($0.start) / 60) }.sorted()
      let duration = min(180, max(15, durations[durations.count / 2]))
      guard let last = meetings.max(by: { $0.start < $1.start }) else { continue }
      let start = TaskAssistantPreferences.date(day, minutes: median, calendar: calendar)
      result.append(.init(
        key: key, title: last.title, start: start,
        end: start.addingTimeInterval(TimeInterval(duration * 60)),
        lastMeetingId: last.id, lastSummary: last.summary))
    }
    return result.sorted { $0.start < $1.start }
  }
}
