import Foundation
import SwiftUI

struct TaskMeetingSelection: Identifiable {
  let id: UUID
}

extension MainView {
  func openTaskSource(_ source: TaskSource) {
    switch source {
    case .activity(let id):
      guard let card = StorageManager.shared.fetchTimelineCard(byId: id),
        let date = DateFormatter.yyyyMMdd.date(from: card.day),
        let activity = TimelineActivityLoader.dayPayload(for: date).activities.first(where: {
          $0.recordId == id
        })
      else {
        taskSourceError = "This activity is no longer available."
        return
      }
      setSelectedDate(date)
      setTimelineMode(.day)
      selectedIcon = .timeline
      // A week-to-day switch clears the inspector on the next main-loop turn.
      DispatchQueue.main.async { selectedActivity = activity }
    case .meeting(let id):
      guard let uuid = UUID(uuidString: id) else {
        taskSourceError = "This meeting link is not valid."
        return
      }
      MeetingInsights.shared.reload()
      guard MeetingInsights.shared.meeting(id: uuid) != nil else {
        taskSourceError = "This meeting is no longer available."
        return
      }
      taskMeetingSelection = TaskMeetingSelection(id: uuid)
    }
  }
}
