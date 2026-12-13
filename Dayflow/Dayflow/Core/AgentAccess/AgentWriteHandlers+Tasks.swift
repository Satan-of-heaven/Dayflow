import Foundation

extension AgentWriteHandlers {
  @MainActor
  static func taskOperation(
    _ operation: String, arguments: [String: Any], actor: String = "agent"
  ) throws -> [String: Any] {
    let insights = MeetingInsights.shared
    insights.reload()
    let intervals = insights.meetings.map {
      TaskValidation.Interval(start: $0.startDate, end: $0.endDate)
    }
    let result = try StorageManager.shared.performTaskOperation(
      operation, arguments: arguments, actor: actor, meetings: intervals)
    NotificationCenter.default.post(name: .tasksUpdated, object: nil)
    return result
  }
}
