import Foundation
import GRDB
import XCTest

@testable import Dayflow

final class TaskOperationsTests: XCTestCase {
  private var calendar: Calendar {
    var result = Calendar(identifier: .gregorian)
    result.timeZone = TimeZone(secondsFromGMT: 0)!
    return result
  }

  private func database() throws -> DatabaseQueue {
    let queue = try DatabaseQueue()
    try StorageManager.taskMigrator().migrate(queue)
    try queue.write { db in
      try db.execute(sql: """
        CREATE TABLE timeline_cards (
          id INTEGER PRIMARY KEY, start_ts INTEGER, end_ts INTEGER, is_deleted INTEGER DEFAULT 0
        );
        INSERT INTO timeline_cards VALUES (1, 100, 200, 0), (2, 300, 400, 1);
        """)
    }
    return queue
  }

  @discardableResult
  private func perform(
    _ queue: DatabaseQueue, _ operation: String, _ args: [String: Any],
    actor: String = "agent", meetings: [TaskValidation.Interval] = []
  ) throws -> [String: Any] {
    try queue.write {
      try TaskOperations.perform(
        operation, arguments: args, actor: actor, in: $0, meetings: meetings, calendar: calendar)
    }
  }

  private func fetch(_ queue: DatabaseQueue, _ id: String) throws -> DayflowTask {
    try queue.read { try XCTUnwrap(StorageManager.fetchTask(id: id, in: $0)) }
  }

  func testMigrationIsRepeatableAndPayloadUsesEpochSeconds() throws {
    let queue = try database()
    try perform(queue, "task_create", ["id": "a", "title": "Build", "due_date": "2026-12-14T12:00:00Z"])
    try StorageManager.taskMigrator().migrate(queue)
    try queue.read { db in
      let payload = try XCTUnwrap(String.fetchOne(db, sql: "SELECT payload FROM tasks"))
      let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
      XCTAssertEqual(json["dueDate"] as? Double, 1_797_249_600)
      XCTAssertNotNil(json["sourceActivityIds"])
      XCTAssertEqual(try StorageManager.fetchTasks(in: db).count, 1)
    }
    let output = try fetch(queue, "a").toolDictionary()
    XCTAssertEqual(output["due_date"] as? String, "2026-12-14T12:00:00Z")
  }

  func testCompletionDateSurvivesLaterEditsAndResetsWhenReopened() throws {
    let queue = try database()
    let completed = Date(timeIntervalSince1970: 1000)
    try perform(queue, "task_create", ["id": "completion-date", "title": "Finish review"], actor: "user")
    try queue.write {
      _ = try TaskOperations.perform(
        "task_complete", arguments: ["id": "completion-date"], actor: "user", in: $0, now: completed)
    }
    XCTAssertEqual(try fetch(queue, "completion-date").completedAt, completed)
    try perform(queue, "task_update", ["id": "completion-date", "notes": "Extra context"], actor: "user")
    XCTAssertEqual(try fetch(queue, "completion-date").completedAt, completed)
    try perform(queue, "task_move", ["id": "completion-date", "status": "today"], actor: "user")
    XCTAssertNil(try fetch(queue, "completion-date").completedAt)
  }

  func testAgentCannotAlterUserMoveUntilExplicitlyUnpinned() throws {
    let queue = try database()
    try perform(queue, "task_create", ["id": "a", "title": "Build"])
    try perform(queue, "task_move", ["id": "a", "status": "today"], actor: "user")
    XCTAssertTrue(try fetch(queue, "a").userLocked)
    for operation in ["task_update", "task_complete", "task_dismiss", "task_move"] {
      XCTAssertThrowsError(try perform(queue, operation, ["id": "a", "status": "waiting"]))
    }
    XCTAssertThrowsError(try perform(queue, "task_update", ["id": "a", "user_locked": false]))
    try perform(queue, "task_update", ["id": "a", "user_locked": false], actor: "user")
    try perform(queue, "task_move", ["id": "a", "status": "waiting"])
    XCTAssertEqual(try fetch(queue, "a").status, .waiting)
  }

  func testDismissedNormalizedDuplicateCannotBeRecreatedOrUpdatedByAgent() throws {
    let queue = try database()
    try perform(queue, "task_create", ["id": "a", "title": "Review résumé!"])
    try perform(queue, "task_dismiss", ["id": "a"], actor: "user")
    XCTAssertThrowsError(try perform(queue, "task_create", ["title": "  REVIEW resume "])) {
      XCTAssertEqual(($0 as? AgentWriteError)?.code, "dismissed_duplicate")
    }
    XCTAssertThrowsError(try perform(queue, "task_update", ["id": "a", "title": "Changed"]))
    XCTAssertEqual(try queue.read { try StorageManager.fetchTasks(in: $0).count }, 1)
  }

  func testLikelyDuplicatesReturnExistingTaskWithoutAnotherInsert() throws {
    let queue = try database()
    try perform(queue, "task_create", ["id": "a", "title": "Prepare release notes", "source_activity_ids": [1]])
    let result = try perform(queue, "task_create", ["title": "Prepare release notes draft", "source_activity_ids": [1]])
    XCTAssertEqual(result["created"] as? Bool, false)
    XCTAssertEqual((result["task"] as? [String: Any])?["id"] as? String, "a")
    XCTAssertEqual((result["likely_duplicates"] as? [[String: Any]])?.count, 1)
  }

  func testAgentCompletionRequiresExistingActiveEvidenceAndReasonOnAllPaths() throws {
    let queue = try database()
    try perform(queue, "task_create", ["id": "a", "title": "Build"])
    let invalid: [[String: Any]] = [
      ["id": "a"], ["id": "a", "completion_reason": "Done"],
      ["id": "a", "completion_activity_ids": [1], "completion_reason": " \n"],
      ["id": "a", "completion_activity_ids": [2], "completion_reason": "Done"],
      ["id": "a", "completion_activity_ids": [999], "completion_reason": "Done"],
    ]
    for args in invalid { XCTAssertThrowsError(try perform(queue, "task_complete", args)) }
    XCTAssertThrowsError(try perform(queue, "task_update", ["id": "a", "status": "done"]))
    XCTAssertThrowsError(try perform(queue, "task_create", ["title": "Other", "status": "done"]))
    XCTAssertEqual(try fetch(queue, "a").status, .inbox)
    try perform(queue, "task_complete", [
      "id": "a", "completion_activity_ids": [1], "completion_reason": "The activity contains the finished work",
    ])
    XCTAssertEqual(try fetch(queue, "a").status, .done)
    XCTAssertEqual(try fetch(queue, "a").completionActivityIds, [1])
  }

  func testPlanValidatesEverySlotBeforeWriting() throws {
    let queue = try database()
    for id in ["a", "b"] { try perform(queue, "task_create", ["id": id, "title": id, "status": "today"]) }
    let original = try fetch(queue, "a")
    let invalidSlots: [[String: Any]] = [
      ["id": "missing", "start": "2026-12-14T11:00:00Z", "end": "2026-12-14T12:00:00Z"],
      ["id": "b", "start": "2026-12-15T11:00:00Z", "end": "2026-12-15T12:00:00Z"],
      ["id": "b", "start": "2026-12-14T09:30:00Z", "end": "2026-12-14T12:00:00Z"],
      ["id": "b", "start": "2026-12-14T12:00:00Z", "end": "2026-12-14T11:00:00Z"],
      ["id": "a", "start": "2026-12-14T11:00:00Z", "end": "2026-12-14T12:00:00Z"],
    ]
    for invalid in invalidSlots {
      XCTAssertThrowsError(try perform(queue, "task_plan_day", [
        "day": "2026-12-14", "slots": [
          ["id": "a", "start": "2026-12-14T09:00:00Z", "end": "2026-12-14T10:00:00Z"], invalid,
        ],
      ]))
      XCTAssertEqual(try fetch(queue, "a"), original)
    }
  }

  func testReopenedTaskNeedsFreshExplicitCompletionEvidence() throws {
    let queue = try database()
    try perform(queue, "task_create", ["id": "a", "title": "Build"])
    try perform(queue, "task_complete", [
      "id": "a", "completion_activity_ids": [1], "completion_reason": "Finished the first pass",
    ])
    try perform(queue, "task_move", ["id": "a", "status": "today"])
    for operation in ["task_complete", "task_update", "task_move"] {
      XCTAssertThrowsError(
        try perform(queue, operation, ["id": "a", "status": "done"])
      ) {
        XCTAssertEqual(($0 as? AgentWriteError)?.code, "evidence_required")
      }
    }
    XCTAssertEqual(try fetch(queue, "a").status, .today)
    try perform(queue, "task_complete", [
      "id": "a", "completion_activity_ids": [1], "completion_reason": "Confirmed the second pass",
    ])
    XCTAssertEqual(try fetch(queue, "a").completionReason, "Confirmed the second pass")
  }

  func testPlanRejectsExistingTaskTimelineAndMeetingConflictsAllowsAdjacency() throws {
    let queue = try database()
    for id in ["a", "b"] { try perform(queue, "task_create", ["id": id, "title": id, "status": "today"]) }
    let start = try TaskValidation.date("2026-12-14T09:00:00Z", field: "start")
    let end = start.addingTimeInterval(3600)
    let args: [String: Any] = [
      "day": "2026-12-14", "slots": [
        ["id": "a", "start": "2026-12-14T09:00:00Z", "end": "2026-12-14T10:00:00Z"],
      ],
    ]
    XCTAssertThrowsError(try perform(queue, "task_plan_day", args, meetings: [.init(start: start, end: end)]))
    try queue.write {
      try $0.execute(sql: "INSERT INTO timeline_cards VALUES (3, ?, ?, 0)", arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970])
    }
    XCTAssertThrowsError(try perform(queue, "task_plan_day", args))
    try queue.write { try $0.execute(sql: "DELETE FROM timeline_cards WHERE id = 3") }
    try perform(queue, "task_update", [
      "id": "b", "planned_day": "2026-12-14",
      "planned_start": "2026-12-14T09:30:00Z", "planned_end": "2026-12-14T10:30:00Z",
    ])
    XCTAssertThrowsError(try perform(queue, "task_plan_day", args))
    try perform(queue, "task_update", [
      "id": "b", "planned_start": "2026-12-14T10:00:00Z", "planned_end": "2026-12-14T11:00:00Z",
    ])
    XCTAssertEqual((try perform(queue, "task_plan_day", args)["tasks"] as? [[String: Any]])?.count, 1)
  }

  func testReminderStateSurvivesFetchAndResetsOnlyOnRelevantChanges() throws {
    let queue = try database()
    try perform(queue, "task_create", [
      "id": "a", "title": "Build", "status": "today", "planned_day": "2026-12-14",
      "planned_start": "2026-12-14T09:00:00Z", "planned_end": "2026-12-14T10:00:00Z",
    ])
    var task = try fetch(queue, "a")
    let dates = TaskValidation.reminderDates(for: task, calendar: calendar)
    XCTAssertEqual(dates.count, 2)
    XCTAssertEqual(dates[1].timeIntervalSince(dates[0]), 86400)
    task.plannedReminderScheduledAt = dates[0]
    task.morningReminderScheduledAt = dates[1]
    try queue.write { try StorageManager.saveTask(task, in: $0) }
    try perform(queue, "task_update", ["id": "a", "notes": "More context"])
    XCTAssertEqual(try fetch(queue, "a").plannedReminderScheduledAt, dates[0])
    XCTAssertEqual(try fetch(queue, "a").reminderGeneration, task.reminderGeneration)
    try perform(queue, "task_move", ["id": "a", "status": "waiting"])
    let changed = try fetch(queue, "a")
    XCTAssertNil(changed.plannedStart)
    XCTAssertNil(changed.plannedReminderScheduledAt)
    XCTAssertNotEqual(changed.reminderGeneration, task.reminderGeneration)
    XCTAssertTrue(TaskValidation.reminderDates(for: changed, calendar: calendar).isEmpty)
  }

  func testInvalidArgumentsDoNotWrite() throws {
    let queue = try database()
    let invalid: [[String: Any]] = [
      ["title": " "], ["title": "Build", "priority": "urgent"],
      ["title": "Build", "due_date": "tomorrow"],
      ["title": "Build", "estimated_minutes": true],
      ["title": "Build", "source_activity_ids": [1.5]],
      ["title": "Build", "source_activity_ids": [true]],
      ["title": "Build", "planned_day": "2026-02-30"],
      ["title": "Build", "unexpected": "ignored"],
    ]
    for args in invalid {
      XCTAssertThrowsError(try perform(queue, "task_create", args))
    }
    XCTAssertEqual(try queue.read { try StorageManager.fetchTasks(in: $0).count }, 0)
  }

  func testCompletionRetainsPlannedSlotButStopsReminders() throws {
    let queue = try database()
    try perform(queue, "task_create", [
      "id": "a", "title": "Build", "status": "today", "planned_day": "2026-12-14",
      "planned_start": "2026-12-14T09:00:00Z", "planned_end": "2026-12-14T10:00:00Z",
    ])
    let original = try fetch(queue, "a")
    try perform(queue, "task_complete", [
      "id": "a", "completion_activity_ids": [1], "completion_reason": "Published the completed work",
    ])
    let completed = try fetch(queue, "a")
    XCTAssertEqual(completed.plannedDay, original.plannedDay)
    XCTAssertEqual(completed.plannedStart, original.plannedStart)
    XCTAssertEqual(completed.plannedEnd, original.plannedEnd)
    XCTAssertTrue(TaskValidation.reminderDates(for: completed, calendar: calendar).isEmpty)
    XCTAssertNotEqual(completed.reminderGeneration, original.reminderGeneration)
  }

  func testFollowingMorningUsesLocalNineAMEvenAcrossDST() throws {
    var local = Calendar(identifier: .gregorian)
    local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
    var task = DayflowTask(title: "Build")
    task.status = .today
    task.plannedStart = try TaskValidation.date("2026-10-31T17:00:00Z", field: "start")
    let dates = TaskValidation.reminderDates(for: task, calendar: local)
    XCTAssertEqual(dates[1], try TaskValidation.date("2026-11-01T14:00:00Z", field: "morning"))
    task.status = .done
    XCTAssertTrue(TaskValidation.reminderDates(for: task, calendar: local).isEmpty)
  }

  func testNormalizedQuoteDuplicatesAndUserCompletionNeedsNoEvidence() throws {
    let queue = try database()
    try perform(queue, "task_create", ["id": "a", "title": "Prepare draft", "source_quote": "Ship the proposal!"])
    let duplicate = try perform(queue, "task_create", [
      "title": "Write document", "source_quote": "  ship THE proposal ",
    ])
    XCTAssertEqual(duplicate["created"] as? Bool, false)
    try perform(queue, "task_complete", ["id": "a"], actor: "user")
    XCTAssertEqual(try fetch(queue, "a").status, .done)
    XCTAssertTrue(try fetch(queue, "a").userLocked)
  }
}
