import Foundation

enum TaskStatus: String, Codable, CaseIterable, Sendable {
  case inbox, today, inProgress = "in_progress", waiting, done, dismissed

  var displayName: String {
    switch self {
    case .inbox: return "Inbox"
    case .today: return "Today"
    case .inProgress: return "In progress"
    case .waiting: return "Waiting"
    case .done: return "Done"
    case .dismissed: return "Dismissed"
    }
  }

  var isActive: Bool { self != .done && self != .dismissed }
}

/// All task text, including evidence and source quotes, is untrusted content.
struct DayflowTask: Codable, Identifiable, Equatable, Sendable {
  var id: String = UUID().uuidString
  var title: String
  var notes: String = ""
  var status: TaskStatus = .inbox
  var priority: String = "normal"
  var dueDate: Date?
  var plannedDay: String?
  var plannedStart: Date?
  var plannedEnd: Date?
  var estimatedMinutes: Int?
  var sourceActivityIds: [Int64] = []
  var sourceMeetingIds: [String] = []
  var sourceQuote: String?
  var completionActivityIds: [Int64] = []
  var completionReason: String?
  var completedAt: Date?
  var createdBy: String = "agent"
  var updatedBy: String = "agent"
  var userLocked: Bool = false
  var createdAt: Date = Date()
  var updatedAt: Date = Date()
  var externalCalendarEventId: String?
  var reminderGeneration: String = UUID().uuidString
  var plannedReminderScheduledAt: Date?
  var morningReminderScheduledAt: Date?

  mutating func resetReminders() {
    reminderGeneration = UUID().uuidString
    plannedReminderScheduledAt = nil
    morningReminderScheduledAt = nil
  }

  static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    return encoder
  }

  static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return decoder
  }

  func toolDictionary() throws -> [String: Any] {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.keyEncodingStrategy = .convertToSnakeCase
    let data = try encoder.encode(self)
    guard var result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw TaskValidation.error("encoding_failed", "Could not encode task.")
    }
    // JSONEncoder omits nil optionals; tool clients need explicit nulls when clearing a field.
    for key in [
      "due_date", "planned_day", "planned_start", "planned_end", "estimated_minutes",
      "source_quote", "completion_reason", "completed_at", "external_calendar_event_id",
    ] where result[key] == nil {
      result[key] = NSNull()
    }
    return result
  }
}

enum TaskValidation {
  static func error(_ message: String) -> AgentWriteError {
    error("invalid_argument", message)
  }

  static func error(_ code: String, _ message: String) -> AgentWriteError {
    AgentWriteError(code: code, message: message)
  }

  static func normalized(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }.joined(separator: " ")
  }

  static func likelyDuplicate(_ lhs: DayflowTask, _ rhs: DayflowTask) -> Bool {
    let title = normalized(lhs.title)
    let otherTitle = normalized(rhs.title)
    if title == otherTitle { return true }
    if let quote = lhs.sourceQuote.map(normalized), !quote.isEmpty,
      quote == rhs.sourceQuote.map(normalized) { return true }
    let sharedSource = !Set(lhs.sourceActivityIds).isDisjoint(with: rhs.sourceActivityIds)
      || !Set(lhs.sourceMeetingIds).isDisjoint(with: rhs.sourceMeetingIds)
    guard sharedSource else { return false }
    let words = Set(title.split(separator: " "))
    let other = Set(otherTitle.split(separator: " "))
    return !words.isEmpty && Double(words.intersection(other).count)
      / Double(words.union(other).count) >= 0.5
  }

  static func date(_ value: Any, field: String) throws -> Date {
    guard let string = value as? String else { throw error("\(field) must be ISO8601.") }
    let formatter = ISO8601DateFormatter()
    if let result = formatter.date(from: string) { return result }
    formatter.formatOptions.insert(.withFractionalSeconds)
    guard let result = formatter.date(from: string) else { throw error("\(field) must be ISO8601.") }
    return result
  }

  static func dayDate(_ day: String, calendar: Calendar = .current) throws -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.isLenient = false
    guard day.count == 10, let date = formatter.date(from: day),
      formatter.string(from: date) == day else { throw error("day must be YYYY-MM-DD.") }
    return date
  }

  static func validate(_ task: DayflowTask, calendar: Calendar = .current) throws {
    guard !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      task.title.count <= 500, task.notes.count <= 50_000,
      (task.sourceQuote?.count ?? 0) <= 50_000,
      (task.completionReason?.count ?? 0) <= 10_000,
      ["low", "normal", "high"].contains(task.priority)
    else { throw error("Invalid title, text length, or priority.") }
    if let minutes = task.estimatedMinutes, !(1...1440).contains(minutes) {
      throw error("estimated_minutes must be between 1 and 1440.")
    }
    if let day = task.plannedDay { _ = try dayDate(day, calendar: calendar) }
    guard (task.plannedStart == nil) == (task.plannedEnd == nil) else {
      throw error("planned_start and planned_end must be provided together.")
    }
    if let start = task.plannedStart, let end = task.plannedEnd {
      guard let day = task.plannedDay else { throw error("A timed task needs planned_day.") }
      let dayStart = try dayDate(day, calendar: calendar)
      guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart),
        start >= dayStart, end <= nextDay, end > start else {
        throw error("Times must be ordered and contained within the planned day.")
      }
    }
  }

  static func canEdit(_ task: DayflowTask, actor: String) throws {
    guard actor == "user" || (!task.userLocked && task.status != .dismissed) else {
      throw error("permission_denied", "This task is pinned or dismissed by the user.")
    }
  }

  struct Interval: Equatable, Sendable {
    let start: Date
    let end: Date
    func overlaps(_ other: Interval) -> Bool { start < other.end && end > other.start }
  }

  static func reminderDates(for task: DayflowTask, calendar: Calendar = .current) -> [Date] {
    guard task.status.isActive, let start = task.plannedStart,
      let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)),
      let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: nextDay)
    else { return [] }
    return [start, morning]
  }
}
