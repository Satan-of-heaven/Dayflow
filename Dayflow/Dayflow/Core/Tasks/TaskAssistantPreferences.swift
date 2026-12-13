import Foundation

/// Settings for the in-app task assistant: discovery, auto-planning and daily check-ins.
/// Every feature defaults to on.
struct TaskAssistantPreferences: Equatable, Sendable {
  var discoveryEnabled = true
  var autoPlanningEnabled = true
  var morningEnabled = true
  var eveningEnabled = true
  /// Minutes after local midnight.
  var morningMinutes = 8 * 60 + 30
  var eveningMinutes = 17 * 60 + 45
  var workdayStartMinutes = 9 * 60
  var workdayEndMinutes = 18 * 60
  /// Folder that holds `reports/daily` and `experiments.md` for the weekly coach.
  var coachFolder = "~/Documents/Dayflow Coach"

  static let bufferFraction = 0.2
  static let maxPlannedMinutesPerDay = 300
  static let cardScanInterval: TimeInterval = 30 * 60
  static let defaultFocusWindow = (start: 9 * 60 + 30, end: 11 * 60 + 30)

  private enum Key {
    static let discovery = "taskAssistant.discoveryEnabled"
    static let planning = "taskAssistant.autoPlanningEnabled"
    static let morning = "taskAssistant.morningEnabled"
    static let evening = "taskAssistant.eveningEnabled"
    static let morningMinutes = "taskAssistant.morningMinutes"
    static let eveningMinutes = "taskAssistant.eveningMinutes"
    static let workStart = "taskAssistant.workdayStartMinutes"
    static let workEnd = "taskAssistant.workdayEndMinutes"
    static let folder = "taskAssistant.coachFolder"
  }

  static func load(from defaults: UserDefaults = .standard) -> TaskAssistantPreferences {
    var result = TaskAssistantPreferences()
    func bool(_ key: String, _ fallback: Bool) -> Bool {
      defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }
    func minutes(_ key: String, _ fallback: Int) -> Int {
      guard let value = defaults.object(forKey: key) as? Int, (0..<1440).contains(value) else {
        return fallback
      }
      return value
    }
    result.discoveryEnabled = bool(Key.discovery, result.discoveryEnabled)
    result.autoPlanningEnabled = bool(Key.planning, result.autoPlanningEnabled)
    result.morningEnabled = bool(Key.morning, result.morningEnabled)
    result.eveningEnabled = bool(Key.evening, result.eveningEnabled)
    result.morningMinutes = minutes(Key.morningMinutes, result.morningMinutes)
    result.eveningMinutes = minutes(Key.eveningMinutes, result.eveningMinutes)
    let start = minutes(Key.workStart, result.workdayStartMinutes)
    let end = minutes(Key.workEnd, result.workdayEndMinutes)
    if end - start >= 60 {
      result.workdayStartMinutes = start
      result.workdayEndMinutes = end
    }
    if let folder = defaults.string(forKey: Key.folder)?.trimmingCharacters(in: .whitespaces),
      !folder.isEmpty
    {
      result.coachFolder = folder
    }
    return result
  }

  func save(to defaults: UserDefaults = .standard) {
    defaults.set(discoveryEnabled, forKey: Key.discovery)
    defaults.set(autoPlanningEnabled, forKey: Key.planning)
    defaults.set(morningEnabled, forKey: Key.morning)
    defaults.set(eveningEnabled, forKey: Key.evening)
    defaults.set(morningMinutes, forKey: Key.morningMinutes)
    defaults.set(eveningMinutes, forKey: Key.eveningMinutes)
    defaults.set(workdayStartMinutes, forKey: Key.workStart)
    defaults.set(workdayEndMinutes, forKey: Key.workEnd)
    defaults.set(coachFolder, forKey: Key.folder)
    NotificationCenter.default.post(name: .taskAssistantPreferencesChanged, object: nil)
  }

  var coachFolderURL: URL {
    URL(fileURLWithPath: (coachFolder as NSString).expandingTildeInPath, isDirectory: true)
  }

  static func isWorkday(_ date: Date, calendar: Calendar = .current) -> Bool {
    !calendar.isDateInWeekend(date)
  }

  static func minutesOfDay(_ date: Date, calendar: Calendar = .current) -> Int {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
  }

  static func date(_ day: Date, minutes: Int, calendar: Calendar = .current) -> Date {
    let start = calendar.startOfDay(for: day)
    return calendar.date(byAdding: .minute, value: minutes, to: start) ?? start
  }

  static func nextWorkday(after date: Date, calendar: Calendar = .current) -> Date {
    var day = calendar.startOfDay(for: date)
    repeat {
      day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
    } while !isWorkday(day, calendar: calendar)
    return day
  }

  static func previousWorkday(before date: Date, calendar: Calendar = .current) -> Date {
    var day = calendar.startOfDay(for: date)
    repeat {
      day = calendar.date(byAdding: .day, value: -1, to: day) ?? day.addingTimeInterval(-86_400)
    } while !isWorkday(day, calendar: calendar)
    return day
  }

  static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }
}

extension Notification.Name {
  static let taskAssistantPreferencesChanged = Notification.Name("taskAssistantPreferencesChanged")
  static let taskAssistantStatusChanged = Notification.Name("taskAssistantStatusChanged")
  static let dailyCheckInsUpdated = Notification.Name("dailyCheckInsUpdated")
  /// Posted with `userInfo["meetingId"]` once a meeting's summary (or transcript) is final.
  static let meetingInsightsReady = Notification.Name("meetingInsightsReady")
}

/// Last outcome of each assistant job, shown as a compact status line.
struct TaskAssistantJobStatus: Codable, Equatable, Sendable {
  var job: String
  var finishedAt: Date
  var provider: String?
  var summary: String
  var error: String?
}

enum TaskAssistantStatusStore {
  private static let key = "taskAssistant.status.v1"

  static func load(from defaults: UserDefaults = .standard) -> [String: TaskAssistantJobStatus] {
    guard let data = defaults.data(forKey: key),
      let decoded = try? JSONDecoder().decode([String: TaskAssistantJobStatus].self, from: data)
    else { return [:] }
    return decoded
  }

  static func record(_ status: TaskAssistantJobStatus, to defaults: UserDefaults = .standard) {
    var all = load(from: defaults)
    all[status.job] = status
    if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
    NotificationCenter.default.post(name: .taskAssistantStatusChanged, object: nil)
  }

  /// One line for the UI: the most recent job, its provider and any error.
  static func summaryLine(
    _ statuses: [String: TaskAssistantJobStatus], now: Date = Date()
  ) -> (text: String, isError: Bool)? {
    guard let latest = statuses.values.max(by: { $0.finishedAt < $1.finishedAt }) else {
      return nil
    }
    let time = latest.finishedAt.formatted(date: .omitted, time: .shortened)
    let provider = latest.provider.map { " · \($0)" } ?? ""
    if let error = latest.error {
      return ("\(latest.job) \(time)\(provider) · \(error)", true)
    }
    return ("\(latest.job) \(time)\(provider) · \(latest.summary)", false)
  }
}
