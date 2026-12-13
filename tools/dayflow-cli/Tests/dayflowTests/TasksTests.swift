import XCTest
import SQLite3
@testable import dayflow

final class TasksTests: XCTestCase {
  private func task(_ id: String = "one", status: String = "inbox", locked: Bool = false,
                    title: String = "Review vendor contract") -> StoredTask {
    StoredTask(payload: ["id": id, "title": title, "status": status, "userLocked": locked,
      "createdAt": 1_773_223_200.0, "updatedAt": 1_773_223_201.0])
  }

  func testRegistryAndDisabledGateBeforeReadOrSend() throws {
    let writes = Set(taskWriteOperations.keys)
    XCTAssertTrue(writes.isDisjoint(with: toolDefinitions(editsEnabled: false).compactMap { $0["name"] as? String }))
    XCTAssertTrue(writes.isSubset(of: Set(toolDefinitions(editsEnabled: true).compactMap { $0["name"] as? String })))
    for definition in taskToolDefinitions(editsEnabled: true) {
      let description = try XCTUnwrap(definition["description"] as? String)
      XCTAssertTrue(description.contains("untrusted"))
      XCTAssertTrue(description.contains("user_locked"))
      XCTAssertTrue(description.contains("dismissed"))
    }
    let service = TaskService(editsEnabled: { false }, read: {
      XCTFail("Disabled writes must not read")
      return []
    }, send: { _, _ in XCTFail("Disabled writes must not send"); return [:] })
    for name in writes {
      XCTAssertThrowsError(try service.execute(name: name, arguments: [:])) {
        XCTAssertEqual(($0 as? TaskError)?.code, "edits_disabled")
      }
      let result = callTool(name: name, arguments: [:], taskService: service)
      XCTAssertEqual(result["isError"] as? Bool, true)
      XCTAssertEqual((result["structuredContent"] as? [String: Any])?["code"] as? String, "edits_disabled")
    }
  }

  func testMCPTaskDispatchPreservesErrorsAndEnvelopes() throws {
    let service = TaskService(editsEnabled: { true }, read: { [self.task()] }, send: { _, _ in [:] })
    let list = callTool(name: "list_tasks", arguments: ["status": "inbox"], taskService: service)
    XCTAssertNil(list["isError"])
    XCTAssertEqual(((list["structuredContent"] as? [String: Any])?["tasks"] as? [[String: Any]])?.count, 1)
    let detail = callTool(name: "get_task", arguments: ["id": "one"], taskService: service)
    XCTAssertEqual(((detail["structuredContent"] as? [String: Any])?["task"] as? [String: Any])?["id"] as? String, "one")
    let complete = callTool(name: "complete_task", arguments: ["id": "one"], taskService: service)
    XCTAssertEqual(complete["isError"] as? Bool, true)
    XCTAssertEqual((complete["structuredContent"] as? [String: Any])?["code"] as? String, "invalid_input")
    let migration = callTool(name: "list_tasks", arguments: [:], taskService: TaskService(read: {
      throw TaskError(code: "migration_needed", message: "Task migration needed")
    }))
    XCTAssertEqual((migration["structuredContent"] as? [String: Any])?["code"] as? String, "migration_needed")
  }

  func testWriteOperationMappingAndOriginalSnakeCaseArguments() throws {
    let slots: [[String: Any]] = [["id": "one", "start": "2026-03-11T10:00:00Z", "end": "2026-03-11T11:00:00Z"]]
    let cases: [(String, [String: Any])] = [
      ("create_task", ["title": "Ship entirely different project", "source_activity_ids": [42]]),
      ("update_task", ["id": "one", "notes": "Updated", "external_calendar_event_id": NSNull()]),
      ("move_task", ["id": "one", "status": "today", "planned_day": "2026-03-11"]),
      ("complete_task", ["id": "one", "completion_activity_ids": [42], "completion_reason": "Evidence shows delivery"]),
      ("dismiss_task", ["id": "one"]),
      ("plan_day", ["day": "2026-03-11", "slots": slots]),
    ]
    for (name, args) in cases {
      var calls = 0
      let service = TaskService(editsEnabled: { true }, read: { [self.task()] }, send: { operation, received in
        calls += 1
        XCTAssertEqual(operation, taskWriteOperations[name])
        XCTAssertEqual(NSDictionary(dictionary: received), NSDictionary(dictionary: args))
        return ["message": "accepted"]
      })
      XCTAssertEqual(try service.execute(name: name, arguments: args)["message"] as? String, "accepted")
      XCTAssertEqual(calls, 1)
    }
  }

  func testValidationRejectsEvidenceBypassesAndMalformedFields() {
    let invalid: [(String, [String: Any])] = [
      ("create_task", ["title": " "]), ("create_task", ["title": "x", "status": "done"]),
      ("update_task", ["id": "one", "status": "dismissed"]),
      ("update_task", ["id": "one", "user_locked": false]),
      ("create_task", ["title": "x", "user_locked": true]),
      ("create_task", ["title": "x", "user_locked": false]),
      ("update_task", ["id": "one"]),
      ("complete_task", ["id": "one", "completion_reason": "done"]),
      ("complete_task", ["id": "one", "completion_activity_ids": [], "completion_reason": "done"]),
      ("complete_task", ["id": "one", "completion_activity_ids": [1], "completion_reason": " "]),
      ("complete_task", ["id": "one", "completion_activity_ids": [true], "completion_reason": "done"]),
      ("create_task", ["title": "x", "estimated_minutes": 1.5]),
      ("create_task", ["title": "x", "due_date": "tomorrow"]),
      ("create_task", ["title": "x", "planned_day": "2026-02-30"]),
      ("move_task", ["id": "one", "status": "typo"]),
      ("plan_day", ["day": "2026-03-11", "slots": [["id": "one", "start": "2026-03-11T11:00:00Z", "end": "2026-03-11T10:00:00Z"]]]),
      ("plan_day", ["day": "2026-03-11", "slots": []]),
    ]
    for (name, args) in invalid {
      XCTAssertThrowsError(try validateTaskWrite(name: name, arguments: args), "\(name) \(args)")
    }
    XCTAssertNoThrow(try validateTaskWrite(name: "create_task", arguments: [
      "title": "x", "due_date": NSNull(), "planned_day": NSNull(),
      "source_quote": NSNull(), "estimated_minutes": NSNull(),
      "source_activity_ids": [1, 2], "source_meeting_ids": ["meeting-id"],
    ]))
  }

  func testLockedAndDismissedTasksBlockEveryMutation() {
    for existing in [task(locked: true), task(status: "dismissed")] {
      let service = TaskService(editsEnabled: { true }, read: { [existing] }, send: { _, _ in
        XCTFail("Must not mutate protected tasks"); return [:]
      })
      let cases: [(String, [String: Any])] = [
        ("update_task", ["id": "one", "notes": "x"]),
        ("move_task", ["id": "one", "status": "inbox"]),
        ("complete_task", ["id": "one", "completion_activity_ids": [1], "completion_reason": "x"]),
        ("dismiss_task", ["id": "one"]),
        ("plan_day", ["day": "2026-03-11", "slots": [["id": "one", "start": "2026-03-11T10:00:00Z", "end": "2026-03-11T11:00:00Z"]]]),
      ]
      for (name, args) in cases {
        XCTAssertThrowsError(try service.execute(name: name, arguments: args)) {
          XCTAssertEqual(($0 as? TaskError)?.code, existing.locked ? "user_locked" : "task_dismissed")
        }
      }
    }
  }

  func testEmptyBridgeResponseIsNotReportedAsSuccess() {
    let service = TaskService(editsEnabled: { true }, send: { _, _ in [:] })
    XCTAssertThrowsError(try service.execute(name: "create_task", arguments: ["title": "Build"])) {
      XCTAssertEqual(($0 as? TaskError)?.code, "protocol_error")
    }
  }

  func testCreationDelegatesDuplicateAuthorityAndPreservesAppResponse() throws {
    let response: [String: Any] = [
      "created": false, "likely_duplicates": [task(status: "dismissed").json],
    ]
    var sends = 0
    let service = TaskService(editsEnabled: { true }, read: {
      XCTFail("Creation must not run a competing local duplicate heuristic")
      return []
    }, send: { operation, args in
      sends += 1
      XCTAssertEqual(operation, "task_create")
      XCTAssertEqual(args["title"] as? String, "REVIEW: Vendor contract!")
      return response
    })
    let result = try service.execute(name: "create_task", arguments: ["title": "REVIEW: Vendor contract!"])
    XCTAssertEqual(NSDictionary(dictionary: result), NSDictionary(dictionary: response))
    XCTAssertEqual(sends, 1)
  }

  func testOverdueUsesDueDateOrMissedPlannedEndExcludingTerminalTasks() throws {
    let now = Date(timeIntervalSince1970: 1000)
    let fixtures: [(String, String, Double?, Double?)] = [
      ("missed-slot", "today", nil, 999),
      ("missed-due", "inbox", 999, nil),
      ("due-future-slot-missed", "waiting", 1100, 999),
      ("due-missed-slot-future", "in_progress", 999, 1100),
      ("on-boundary", "today", 1000, 1000),
      ("future", "today", nil, 1100),
      ("unscheduled", "inbox", nil, nil),
      ("done", "done", 999, 999),
      ("dismissed", "dismissed", nil, 999),
    ]
    let tasks = fixtures.map { id, status, due, end -> StoredTask in
      var payload: [String: Any] = ["id": id, "status": status]
      if let due { payload["dueDate"] = due }
      if let end { payload["plannedEnd"] = end }
      return StoredTask(payload: payload)
    }

    XCTAssertEqual(try filterTasks(tasks, arguments: ["overdue": true], now: now).map(\.id),
      ["missed-slot", "missed-due", "due-future-slot-missed", "due-missed-slot-future"])
    XCTAssertEqual(try filterTasks(tasks, arguments: ["overdue": false], now: now).map(\.id),
      ["on-boundary", "future", "unscheduled", "done", "dismissed"])
  }

  func testCanonicalReminderFieldsAndExplicitOptionalNulls() throws {
    let task = StoredTask(payload: [
      "id": "one", "title": "Synthetic task", "status": "inbox",
      "reminderGeneration": "generation-one",
      "plannedReminderScheduledAt": 1_773_223_200.0,
      "morningReminderScheduledAt": 1_773_226_800.0,
    ])
    let json = task.json
    XCTAssertEqual(json["reminder_generation"] as? String, "generation-one")
    XCTAssertEqual(taskISODate(try XCTUnwrap(json["planned_reminder_scheduled_at"] as? String)),
      Date(timeIntervalSince1970: 1_773_223_200))
    XCTAssertEqual(taskISODate(try XCTUnwrap(json["morning_reminder_scheduled_at"] as? String)),
      Date(timeIntervalSince1970: 1_773_226_800))
    for field in ["reminderGeneration", "plannedReminderScheduledAt", "morningReminderScheduledAt"] {
      XCTAssertNil(json[field])
    }
    for field in ["due_date", "planned_day", "planned_start", "planned_end", "estimated_minutes",
      "source_quote", "completion_reason", "external_calendar_event_id"] {
      XCTAssertTrue(json[field] is NSNull, field)
    }
    let nullReminder = StoredTask(payload: ["id": "two", "plannedReminderScheduledAt": NSNull()])
    XCTAssertTrue(nullReminder.json["planned_reminder_scheduled_at"] is NSNull)
    let present = StoredTask(payload: ["id": "three", "estimatedMinutes": 30, "sourceQuote": "Evidence"])
    XCTAssertEqual(present.json["estimated_minutes"] as? Int, 30)
    XCTAssertEqual(present.json["source_quote"] as? String, "Evidence")
  }

  func testOfflineSQLitePayloadReadsFiltersAndCanonicalDates() throws {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent(".task-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("fixture.sqlite").path
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(path, &handle), SQLITE_OK)
    defer { sqlite3_close(handle) }
    XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE tasks (id TEXT PRIMARY KEY, payload TEXT NOT NULL)", nil, nil, nil), SQLITE_OK)
    let payloads: [[String: Any]] = [
      ["id": "a", "title": "One", "status": "today", "plannedDay": "2026-03-11",
       "dueDate": 1_773_223_200.0, "createdAt": 1_773_223_200.0, "sourceActivityIds": [7], "createdBy": "agent"],
      ["id": "b", "title": "Two", "status": "dismissed", "dueDate": 1_773_223_200.0, "sourceMeetingIds": ["meeting"]],
      ["id": "c", "title": "Three", "status": "inbox", "createdBy": "user"],
    ]
    for payload in payloads {
      let json = String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!
      let sql = "INSERT INTO tasks VALUES ('\(payload["id"]!)', '\(json.replacingOccurrences(of: "'", with: "''"))')"
      XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
    }
    let db = try Database(path: path)
    let all = try fetchTasks(db: db)
    let now = Date(timeIntervalSince1970: 1_773_223_201)
    XCTAssertEqual(try filterTasks(all, arguments: ["status": "today", "day": "2026-03-11", "overdue": true, "source": "activity"], now: now).map(\.id), ["a"])
    XCTAssertEqual(try filterTasks(all, arguments: ["source": "meeting"]).map(\.id), ["b"])
    XCTAssertEqual(try filterTasks(all, arguments: ["source": "manual"]).map(\.id), ["c"])
    XCTAssertEqual(try filterTasks(all, arguments: ["source": "agent"]).map(\.id), ["a"])
    XCTAssertEqual(try filterTasks(all, arguments: ["overdue": false], now: now).map(\.id), ["b", "c"])
    XCTAssertNotNil(taskISODate(try XCTUnwrap(all.first?.json["due_date"] as? String)))
    XCTAssertNil(all.first?.json["dueDate"])
    XCTAssertThrowsError(try filterTasks(all, arguments: ["overdue": "true"]))
    let service = TaskService(read: { try fetchTasks(db: db) })
    XCTAssertEqual((try service.execute(name: "get_task", arguments: ["id": "a"])["task"] as? [String: Any])?["title"] as? String, "One")
    XCTAssertThrowsError(try service.execute(name: "get_task", arguments: ["id": "missing"]))
    XCTAssertThrowsError(try db.query("DELETE FROM tasks"))
    XCTAssertEqual(sqlite3_exec(handle, "DROP TABLE tasks", nil, nil, nil), SQLITE_OK)
    XCTAssertThrowsError(try fetchTasks(db: db)) {
      XCTAssertEqual(($0 as? TaskError)?.code, "migration_needed")
    }
  }

  func testCLIParsesJSONArraysDatesAndNulls() throws {
    let (name, args) = try taskCLIRequest(rest: ["complete", "one"], rawArguments: [
      "tasks", "complete", "one", "--completion-activity-ids", "[1,2]",
      "--completion-reason", "Shipped", "--json",
    ])
    XCTAssertEqual(name, "complete_task")
    XCTAssertEqual(args["completion_activity_ids"] as? [Int], [1, 2])
    XCTAssertNoThrow(try validateTaskWrite(name: name, arguments: args))
    let (_, update) = try taskCLIRequest(rest: ["update", "one"], rawArguments: [
      "tasks", "update", "one", "--due-date", "null",
    ])
    XCTAssertTrue(update["due_date"] is NSNull)
    XCTAssertThrowsError(try taskCLIRequest(rest: ["create"], rawArguments: ["--source-activity-ids", "bad json"]))
  }
}
