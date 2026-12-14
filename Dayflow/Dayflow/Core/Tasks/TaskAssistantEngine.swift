import Foundation
import GRDB

/// Text model used by the task assistant. Only the user's configured provider is ever used.
struct TaskAssistantModel: Sendable {
  let label: String
  let generate: @Sendable (String) async throws -> String
}

enum TaskAssistantJob: String, CaseIterable, Sendable {
  case meetings = "Meeting scan"
  case cards = "Task discovery"
  case plan = "Planner"
  case morning = "Morning plan"
  case evening = "Evening review"
}

/// When each job is due. Pure so the triggers can be tested without timers.
enum TaskAssistantTriggers {
  struct State: Equatable {
    var lastCardScan: Date?
    var cardCursor: Int64?
    var latestCardId: Int64
    var pendingMeetings: Int
    var lastPlan: Date?
    var morningDone: Bool
    var eveningDone: Bool
  }

  static let planInterval: TimeInterval = 15 * 60

  static func due(
    now: Date, preferences: TaskAssistantPreferences, state: State, calendar: Calendar = .current
  ) -> [TaskAssistantJob] {
    var jobs: [TaskAssistantJob] = []
    let minutes = TaskAssistantPreferences.minutesOfDay(now, calendar: calendar)
    let workday = TaskAssistantPreferences.isWorkday(now, calendar: calendar)
    if preferences.discoveryEnabled {
      if state.pendingMeetings > 0 { jobs.append(.meetings) }
      let hasNewCards = state.latestCardId > (state.cardCursor ?? 0)
      let waited = state.lastCardScan.map { now.timeIntervalSince($0) >= TaskAssistantPreferences.cardScanInterval } ?? true
      if hasNewCards && waited { jobs.append(.cards) }
    }
    if preferences.morningEnabled, workday, !state.morningDone,
      minutes >= preferences.morningMinutes, minutes < preferences.eveningMinutes
    {
      jobs.append(.morning)
    }
    if preferences.eveningEnabled, workday, !state.eveningDone, minutes >= preferences.eveningMinutes {
      jobs.append(.evening)
    }
    if preferences.autoPlanningEnabled, !jobs.contains(.morning), !jobs.contains(.evening),
      state.lastPlan.map({ now.timeIntervalSince($0) >= planInterval }) ?? true
        || jobs.contains(.cards) || jobs.contains(.meetings)
    {
      jobs.append(.plan)
    }
    return jobs
  }
}

/// Discovery, planning and check-ins over an injected database and model, so the whole flow
/// runs in tests with synthetic data and a stub provider.
final class TaskAssistantEngine: @unchecked Sendable {
  struct Environment {
    var database: () -> DatabaseWriter
    var model: () -> Result<TaskAssistantModel, TaskAssistantUnavailable>
    var preferences: () -> TaskAssistantPreferences = { .load() }
    /// Recorded meetings, newest last. Called off the main thread.
    var meetings: () async -> [TaskDiscoveryMeeting] = { [] }
    var actualFocusMinutes: (_ day: String, _ cards: [TaskEvidenceCard]) async -> Int? = { _, cards in
      TaskAssistantEngine.deepWorkMinutes(cards)
    }
    /// Sets a focus-minutes day goal when none exists for the day.
    var setDayGoal: (_ day: String, _ minutes: Int) async -> Void = { _, _ in }
    var calendar: Calendar = .current
    var fileManager: FileManager = .default
  }

  struct TaskAssistantUnavailable: Error, Equatable {
    let reason: String
  }

  let environment: Environment
  private var calendar: Calendar { environment.calendar }

  init(environment: Environment) {
    self.environment = environment
  }

  private enum StateKey {
    static let cardCursor = "card_cursor"
    static let lastCardScan = "last_card_scan"
    static let lastPlan = "last_plan"
    static let processedMeetings = "processed_meetings"
    static let meetingFloor = "meeting_floor"
  }

  // MARK: State

  func triggerState(now: Date) async throws -> TaskAssistantTriggers.State {
    let day = TaskAssistantPreferences.dayString(now, calendar: calendar)
    let pending = try await pendingMeetings(now: now).count
    return try await environment.database().read { db in
      TaskAssistantTriggers.State(
        lastCardScan: try Self.date(StorageManager.assistantState(StateKey.lastCardScan, in: db)),
        cardCursor: try StorageManager.assistantState(StateKey.cardCursor, in: db).flatMap(Int64.init),
        latestCardId: try StorageManager.latestEvidenceCardId(in: db),
        pendingMeetings: pending,
        lastPlan: try Self.date(StorageManager.assistantState(StateKey.lastPlan, in: db)),
        morningDone: try StorageManager.fetchCheckIn(day: day, kind: .morning, in: db) != nil,
        eveningDone: try StorageManager.fetchCheckIn(day: day, kind: .evening, in: db) != nil)
    }
  }

  private static func date(_ text: String?) -> Date? {
    text.flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
  }

  /// Meetings that finished since discovery started, have a summary or a settled transcript,
  /// and were not scanned yet.
  func pendingMeetings(now: Date) async throws -> [TaskDiscoveryMeeting] {
    let meetings = await environment.meetings()
    let (processed, floor) = try await environment.database().write { db -> (Set<String>, Date) in
      let processed = try StorageManager.assistantState(StateKey.processedMeetings, in: db)
        .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
      if let floor = Self.date(try StorageManager.assistantState(StateKey.meetingFloor, in: db)) {
        return (Set(processed), floor)
      }
      let floor = self.calendar.startOfDay(for: now)
      try StorageManager.setAssistantState(StateKey.meetingFloor, "\(floor.timeIntervalSince1970)", in: db)
      return (Set(processed), floor)
    }
    let since = max(floor, now.addingTimeInterval(-48 * 3600))
    return meetings.filter { meeting in
      guard meeting.end >= since, meeting.end <= now, !processed.contains(meeting.id) else { return false }
      if !meeting.summary.isEmpty { return true }
      let settled = now.timeIntervalSince(meeting.end) >= 15 * 60
      return settled && (!meeting.transcript.isEmpty || !meeting.notes.isEmpty)
    }
  }

  // MARK: Discovery

  /// Scans new cards (or the given meetings) and applies validated board changes.
  func discover(
    now: Date = Date(), meetingsOnly: Bool = false
  ) async -> TaskAssistantJobStatus {
    let job: TaskAssistantJob = meetingsOnly ? .meetings : .cards
    let model: TaskAssistantModel
    switch environment.model() {
    case .success(let value): model = value
    case .failure(let unavailable):
      return .init(job: job.rawValue, finishedAt: now, provider: nil, summary: "skipped", error: unavailable.reason)
    }
    do {
      let database = environment.database()
      let meetings = try await pendingMeetings(now: now)
      let (cards, cursor, tasks) = try await database.read { db -> ([TaskEvidenceCard], Int64, [DayflowTask]) in
        let latest = try StorageManager.latestEvidenceCardId(in: db)
        let tasks = try StorageManager.fetchTasks(in: db)
        if meetingsOnly {
          var cards: [TaskEvidenceCard] = []
          for meeting in meetings.suffix(6) {
            cards += try StorageManager.fetchEvidenceCards(from: meeting.start, to: meeting.end, limit: 20, in: db)
          }
          return (cards, latest, tasks)
        }
        let cursor = try StorageManager.assistantState(StateKey.cardCursor, in: db).flatMap(Int64.init)
        let start = cursor == nil ? self.calendar.startOfDay(for: now) : nil
        let limit = 80
        let page = try StorageManager.fetchEvidenceCards(afterId: cursor ?? 0, from: start, limit: limit, in: db)
        // Advance by the raw ID-ordered page, not the number of unseen spans.
        let next = page.count == limit ? (page.last?.id ?? latest) : max(cursor ?? 0, latest)
        let legacy = try StorageManager.assistantState("legacy_card_cursor", in: db).flatMap(Int64.init) ?? 0
        let unseen = try page.filter { try !StorageManager.alreadyScanned($0, legacyCursor: legacy, in: db) }
        return (unseen, next, tasks)
      }
      let newCursor = meetingsOnly ? nil : cursor
      var outcome = TaskDiscoveryOutcome()
      if !cards.isEmpty || !meetings.isEmpty {
        let raw = try await model.generate(
          TaskDiscovery.prompt(cards: cards, meetings: meetings, tasks: tasks, now: now))
        let plan = try TaskDiscovery.parse(
          raw, cards: cards, meetings: meetings, tasks: tasks, now: now, calendar: calendar)
        let intervals = await environment.meetings().map { TaskValidation.Interval(start: $0.start, end: $0.end) }
        outcome = try await database.write { db in
          try TaskDiscovery.apply(plan, in: db, meetings: intervals, now: now, calendar: self.calendar)
        }
      }
      try await database.write { db in
        if let newCursor, newCursor > 0 {
          for card in cards {
            try db.execute(sql: "INSERT OR IGNORE INTO task_scanned_cards VALUES (?)", arguments: [card.id])
          }
          try StorageManager.setAssistantState(StateKey.cardCursor, "\(newCursor)", in: db)
        }
        if !meetingsOnly {
          try StorageManager.setAssistantState(StateKey.lastCardScan, "\(now.timeIntervalSince1970)", in: db)
        }
        if !meetings.isEmpty {
          var processed = try StorageManager.assistantState(StateKey.processedMeetings, in: db)
            .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
          processed += meetings.map(\.id)
          let data = try JSONEncoder().encode(Array(processed.suffix(300)))
          try StorageManager.setAssistantState(StateKey.processedMeetings, String(decoding: data, as: UTF8.self), in: db)
        }
      }
      let scanned = meetingsOnly ? "\(meetings.count) meeting(s)" : "\(cards.count) activities"
      return .init(job: job.rawValue, finishedAt: now, provider: model.label, summary: "\(scanned): \(outcome.summary)", error: nil)
    } catch {
      if !meetingsOnly {
        try? await environment.database().write { db in
          try StorageManager.setAssistantState(StateKey.lastCardScan, "\(now.timeIntervalSince1970)", in: db)
        }
      }
      return .init(job: job.rawValue, finishedAt: now, provider: model.label, summary: "failed", error: Self.message(error))
    }
  }

  // MARK: Planning

  private func busyIntervals(
    on day: Date, meetings: [TaskDiscoveryMeeting], db: Database
  ) throws -> [TaskValidation.Interval] {
    let start = calendar.startOfDay(for: day)
    let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    var busy = meetings.filter { $0.end > start && $0.start < end }.map { TaskValidation.Interval(start: $0.start, end: $0.end) }
    busy += TaskPlanner.expectedMeetings(on: day, history: meetings, calendar: calendar)
      .map { TaskValidation.Interval(start: $0.start, end: $0.end) }
    busy += try StorageManager.fetchEvidenceCards(from: start, to: end, limit: 500, in: db)
      .map { TaskValidation.Interval(start: $0.start, end: $0.end) }
    return busy
  }

  @discardableResult
  func plan(
    now: Date = Date(), focusTaskIds: [String] = [], targetDay: Date? = nil,
    countsTodayAsSlipped: Bool = false
  ) async -> TaskAssistantJobStatus {
    let preferences = environment.preferences()
    let meetings = await environment.meetings()
    let calendar = self.calendar
    do {
      let applied = try await environment.database().write { db -> (Int, Int, String) in
        let tasks = try StorageManager.fetchTasks(in: db)
        let day = targetDay ?? TaskPlanner.targetDay(now: now, preferences: preferences, calendar: calendar)
        let history = try StorageManager.fetchEvidenceCards(
          from: calendar.date(byAdding: .day, value: -14, to: now), to: now, limit: 2000, in: db)
        let input = TaskPlanner.Input(
          tasks: tasks, busy: try self.busyIntervals(on: day, meetings: meetings, db: db),
          slips: try StorageManager.fetchSlips(in: db), now: now, preferences: preferences,
          focusWindow: TaskPlanner.focusWindow(from: history, preferences: preferences, calendar: calendar),
          focusTaskIds: focusTaskIds, targetDay: targetDay, countsTodayAsSlipped: countsTodayAsSlipped)
        let result = TaskPlanner.plan(input, calendar: calendar)
        let count = try TaskPlanner.apply(result, in: db, now: now, calendar: calendar)
        try StorageManager.setAssistantState(StateKey.lastPlan, "\(now.timeIntervalSince1970)", in: db)
        return (count, result.unscheduled.count, result.day)
      }
      var summary = applied.0 == 0 ? "plan unchanged for \(applied.2)" : "\(applied.0) slot(s) updated for \(applied.2)"
      if applied.1 > 0 { summary += ", \(applied.1) without a free slot" }
      return .init(job: TaskAssistantJob.plan.rawValue, finishedAt: now, provider: "local", summary: summary, error: nil)
    } catch {
      return .init(job: TaskAssistantJob.plan.rawValue, finishedAt: now, provider: "local", summary: "failed", error: Self.message(error))
    }
  }

  // MARK: Morning

  func morning(now: Date = Date()) async -> (DailyCheckIn?, TaskAssistantJobStatus) {
    let job = TaskAssistantJob.morning.rawValue
    let preferences = environment.preferences()
    let calendar = self.calendar
    let day = TaskAssistantPreferences.dayString(now, calendar: calendar)
    let database = environment.database()
    do {
      let meetings = await environment.meetings()
      let expected = TaskPlanner.expectedMeetings(on: now, history: meetings, calendar: calendar)
      let previous = TaskAssistantPreferences.previousWorkday(before: now, calendar: calendar)
      let (tasks, yesterdayCards) = try await database.read { db in
        (try StorageManager.fetchTasks(in: db),
         try StorageManager.fetchEvidenceCards(
          from: previous, to: calendar.date(byAdding: .day, value: 1, to: previous), limit: 120, in: db))
      }
      let candidates = Self.focusCandidates(tasks)
      var parsed: DailyCheckInParsing.Morning?
      var provider: String?
      var aiNote: String?
      switch environment.model() {
      case .failure(let unavailable): aiNote = unavailable.reason
      case .success(let model):
        provider = model.label
        do {
          let prompt = TaskAssistantPrompts.render(TaskAssistantPrompts.morning, data: [
            "CANDIDATE_TASKS": candidates.prefix(40).map(Self.taskSummary),
            "EXPECTED_MEETINGS": expected.map { meeting -> [String: Any] in
              let open = tasks.filter { $0.status.isActive && $0.sourceMeetingIds.contains(meeting.lastMeetingId) }
              return [
                "meeting_key": meeting.key, "title": meeting.title,
                "expected_start": ISO8601DateFormatter().string(from: meeting.start),
                "last_summary": TaskAssistantPrompts.clip(meeting.lastSummary, 1500),
                "open_items": open.map { TaskAssistantPrompts.clip($0.title, 120) },
              ]
            },
            "PREVIOUS_WORKDAY": Self.cardDigest(yesterdayCards),
          ], now: now)
          parsed = try DailyCheckInParsing.morning(
            try await model.generate(prompt), candidateIds: Set(candidates.map(\.id)),
            meetingKeys: Set(expected.map(\.key)))
        } catch {
          aiNote = "AI part failed: \(Self.message(error))"
        }
      }
      var focusIds = parsed?.focusTaskIds ?? []
      if focusIds.isEmpty { focusIds = Array(candidates.prefix(3).map(\.id)) }
      // Focus work belongs in Today; pinned or user-created tasks keep their column.
      try await database.write { db in
        for id in focusIds {
          guard let task = try StorageManager.fetchTask(id: id, in: db), task.status == .inbox,
            task.createdBy != "user", !task.userLocked else { continue }
          _ = try? TaskOperations.perform(
            "task_move", arguments: ["id": id, "status": "today"], actor: "assistant", in: db,
            now: now, calendar: calendar)
        }
      }
      if preferences.autoPlanningEnabled { await plan(now: now, focusTaskIds: focusIds) }
      let planned = try await database.read { db in try StorageManager.fetchTasks(in: db) }
      let byId = Dictionary(planned.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      var checkIn = DailyCheckIn(kind: .morning, day: day, createdAt: now, provider: provider)
      checkIn.aiNote = aiNote
      checkIn.focus = focusIds.compactMap { byId[$0] }.map {
        .init(taskId: $0.id, title: $0.title, start: $0.plannedStart, end: $0.plannedEnd)
      }
      checkIn.goal = parsed?.goal ?? checkIn.focus.first.map { "Move forward: \($0.title)" }
      checkIn.timeSink = parsed?.timeSink
      checkIn.friction = parsed?.friction
      checkIn.tip = parsed?.tip
      checkIn.preBriefs = expected.map { meeting in
        let open = planned.filter { $0.status.isActive && $0.sourceMeetingIds.contains(meeting.lastMeetingId) }
        let fallback = meeting.lastSummary.isEmpty
          ? "Last time had no summary." : "Last time: " + TaskAssistantPrompts.clip(
            meeting.lastSummary.replacingOccurrences(of: "\n", with: " "), 140)
        return .init(
          title: meeting.title + " (expected)", expectedStart: meeting.start,
          brief: parsed?.preBriefs[meeting.key] ?? fallback, openItems: open.map(\.title))
      }
      let focusMinutes = checkIn.focus.compactMap { item -> Int? in
        guard let start = item.start, let end = item.end else { return nil }
        return Int(end.timeIntervalSince(start) / 60)
      }.reduce(0, +)
      checkIn.plannedFocusMinutes = focusMinutes
      if focusMinutes > 0 { await environment.setDayGoal(day, max(60, focusMinutes)) }
      try await save(checkIn, preferences: preferences)
      return (checkIn, .init(
        job: job, finishedAt: now, provider: provider ?? "local",
        summary: "\(checkIn.focus.count) focus task(s), \(checkIn.preBriefs.count) expected meeting(s)",
        error: aiNote))
    } catch {
      return (nil, .init(job: job, finishedAt: now, provider: nil, summary: "failed", error: Self.message(error)))
    }
  }

  // MARK: Evening

  func evening(now: Date = Date()) async -> (DailyCheckIn?, TaskAssistantJobStatus) {
    let job = TaskAssistantJob.evening.rawValue
    let preferences = environment.preferences()
    let calendar = self.calendar
    let day = TaskAssistantPreferences.dayString(now, calendar: calendar)
    let database = environment.database()
    if preferences.discoveryEnabled { _ = await discover(now: now) }
    do {
      let start = calendar.startOfDay(for: now)
      let (morning, tasks, cards) = try await database.read { db in
        (try StorageManager.fetchCheckIn(day: day, kind: .morning, in: db),
         try StorageManager.fetchTasks(in: db),
         try StorageManager.fetchEvidenceCards(from: start, to: now, limit: 300, in: db))
      }
      let focusIds = Set(morning?.focus.map(\.taskId) ?? [])
      let done = tasks.filter { $0.status == .done && calendar.isDate($0.updatedAt, inSameDayAs: now) }
      let slipped = tasks.filter { task in
        (task.status == .today || task.status == .inProgress)
          && (task.plannedDay == day || focusIds.contains(task.id))
          && (task.plannedEnd.map { $0 <= now } ?? true)
      }
      let plannedMinutes = tasks.filter { $0.plannedDay == day }.compactMap { task -> Int? in
        guard let start = task.plannedStart, let end = task.plannedEnd else { return nil }
        return Int(end.timeIntervalSince(start) / 60)
      }.reduce(0, +)
      let actual = await environment.actualFocusMinutes(day, cards)

      var parsed: DailyCheckInParsing.Evening?
      var provider: String?
      var aiNote: String?
      switch environment.model() {
      case .failure(let unavailable): aiNote = unavailable.reason
      case .success(let model):
        provider = model.label
        do {
          let prompt = TaskAssistantPrompts.render(TaskAssistantPrompts.evening, data: [
            "MORNING_GOAL": morning?.goal ?? "",
            "FOCUS_TASKS": morning?.focus.map(\.title) ?? [],
            "DONE": done.map { ["title": $0.title, "reason": $0.completionReason ?? ""] },
            "SLIPPED": slipped.map(Self.taskSummary),
            "TODAY": Self.cardDigest(cards),
            "PLANNED_FOCUS_MINUTES": plannedMinutes,
            "ACTUAL_FOCUS_MINUTES": actual.map { $0 as Any } ?? NSNull(),
            "RUNNING_EXPERIMENTS": CoachReportWriter.runningExperiments(
              folder: preferences.coachFolderURL, fileManager: environment.fileManager),
          ], now: now)
          parsed = try DailyCheckInParsing.evening(
            try await model.generate(prompt), slippedIds: Set(slipped.map(\.id)))
        } catch {
          aiNote = "AI part failed: \(Self.message(error))"
        }
      }

      let next = TaskAssistantPreferences.nextWorkday(after: now, calendar: calendar)
      if preferences.autoPlanningEnabled {
        await plan(now: now, targetDay: next, countsTodayAsSlipped: true)
      }
      let (after, slips) = try await database.read { db in
        (try StorageManager.fetchTasks(in: db), try StorageManager.fetchSlips(in: db))
      }
      let byId = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      var checkIn = DailyCheckIn(kind: .evening, day: day, createdAt: now, provider: provider)
      checkIn.aiNote = aiNote
      checkIn.goal = morning?.goal
      checkIn.goalAchieved = parsed?.goalAchieved
      checkIn.done = done.map { task in
        var detail = task.completionReason ?? (task.updatedBy == "user" ? "marked done" : "")
        if !task.completionActivityIds.isEmpty {
          detail += (detail.isEmpty ? "" : "; ") + "evidence " + task.completionActivityIds.map { "#\($0)" }.joined(separator: ", ")
        }
        return .init(taskId: task.id, title: task.title, detail: detail)
      }
      checkIn.carried = slipped.map { task in
        let current = byId[task.id] ?? task
        var parts: [String] = []
        if let reason = parsed?.slipReasons[task.id] { parts.append(reason) }
        if let start = current.plannedStart {
          parts.append("replanned \(start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
        } else if let plannedDay = current.plannedDay, plannedDay > day {
          parts.append("moved to \(plannedDay)")
        }
        if (slips[task.id]?.slipDays ?? 0) >= 2 { parts.append("slipped 2+ days: split, delegate or drop") }
        return .init(taskId: task.id, title: task.title, detail: parts.joined(separator: "; "))
      }
      checkIn.plannedFocusMinutes = plannedMinutes
      checkIn.actualFocusMinutes = actual
      checkIn.tip = parsed?.tip
      checkIn.experimentEvidence = parsed?.experimentEvidence
      if let evidence = checkIn.experimentEvidence {
        CoachReportWriter.appendExperimentEvidence(
          evidence, day: day, folder: preferences.coachFolderURL, fileManager: environment.fileManager)
      }
      try await save(checkIn, preferences: preferences)
      return (checkIn, .init(
        job: job, finishedAt: now, provider: provider ?? "local",
        summary: "\(checkIn.done.count) done, \(checkIn.carried.count) carried over", error: aiNote))
    } catch {
      return (nil, .init(job: job, finishedAt: now, provider: nil, summary: "failed", error: Self.message(error)))
    }
  }

  private func save(_ checkIn: DailyCheckIn, preferences: TaskAssistantPreferences) async throws {
    try await environment.database().write { db in try StorageManager.saveCheckIn(checkIn, in: db) }
    CoachReportWriter.write(
      checkIn, folder: preferences.coachFolderURL, fileManager: environment.fileManager,
      calendar: calendar)
  }

  // MARK: Helpers

  static func focusCandidates(_ tasks: [DayflowTask]) -> [DayflowTask] {
    let rank = ["high": 0, "normal": 1, "low": 2]
    let statusRank: [TaskStatus: Int] = [.inProgress: 0, .today: 1, .inbox: 2]
    return tasks.filter { statusRank[$0.status] != nil }.sorted { lhs, rhs in
      let lp = rank[lhs.priority] ?? 1
      let rp = rank[rhs.priority] ?? 1
      if lp != rp { return lp < rp }
      let ls = statusRank[lhs.status] ?? 3
      let rs = statusRank[rhs.status] ?? 3
      if ls != rs { return ls < rs }
      return (lhs.dueDate ?? .distantFuture) < (rhs.dueDate ?? .distantFuture)
    }
  }

  static func taskSummary(_ task: DayflowTask) -> [String: Any] {
    var entry: [String: Any] = [
      "id": task.id, "title": TaskAssistantPrompts.clip(task.title, 160),
      "status": task.status.rawValue, "priority": task.priority,
    ]
    if let due = task.dueDate { entry["due"] = ISO8601DateFormatter().string(from: due) }
    if let minutes = task.estimatedMinutes { entry["estimated_minutes"] = minutes }
    if !task.sourceMeetingIds.isEmpty { entry["from_meeting"] = true }
    return entry
  }

  static func cardDigest(_ cards: [TaskEvidenceCard]) -> [[String: Any]] {
    let formatter = ISO8601DateFormatter()
    return cards.suffix(60).map {
      [
        "id": $0.id, "start": formatter.string(from: $0.start), "minutes": $0.minutes,
        "category": TaskAssistantPrompts.clip($0.category, 40),
        "title": TaskAssistantPrompts.clip($0.title, 140),
        "summary": TaskAssistantPrompts.clip($0.summary, 300),
      ]
    }
  }

  /// Minutes in long, non-distracting activity blocks, used when no focus goal is configured.
  static func deepWorkMinutes(_ cards: [TaskEvidenceCard]) -> Int? {
    guard !cards.isEmpty else { return nil }
    let ignored = ["distract", "idle", "break", "personal", "entertainment", "social"]
    return cards.filter { card in card.minutes >= 25 && !ignored.contains { card.category.lowercased().contains($0) } }
      .reduce(0) { $0 + $1.minutes }
  }

  static func message(_ error: Error) -> String {
    let text = (error as? AgentWriteError)?.message ?? error.localizedDescription
    return TaskAssistantPrompts.clip(text.components(separatedBy: "\n").first ?? text, 160)
  }
}
