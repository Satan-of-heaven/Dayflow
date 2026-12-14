import Foundation
import GRDB

extension Notification.Name {
  static let tasksUpdated = Notification.Name("tasksUpdated")
}

extension StorageManager {
  /// Separate versioned migration, without changing legacy migrations or file protection.
  static func taskMigrator() -> DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("createTasksV1") { db in
      try db.execute(sql: """
        CREATE TABLE tasks (
          id TEXT PRIMARY KEY NOT NULL,
          payload TEXT NOT NULL,
          status TEXT NOT NULL,
          normalized_title TEXT NOT NULL,
          planned_start REAL,
          planned_end REAL
        );
        CREATE INDEX tasks_status ON tasks(status);
        CREATE INDEX tasks_title ON tasks(normalized_title);
        CREATE INDEX tasks_planning ON tasks(planned_start, planned_end);
        """)
    }
    migrator.registerMigration("createTaskAssistantV1") { db in
      try db.execute(sql: """
        CREATE TABLE task_check_ins (
          day TEXT NOT NULL,
          kind TEXT NOT NULL,
          payload TEXT NOT NULL,
          created_at REAL NOT NULL,
          PRIMARY KEY (day, kind)
        );
        CREATE TABLE task_assistant_state (
          key TEXT PRIMARY KEY NOT NULL,
          value TEXT NOT NULL
        );
        CREATE TABLE task_slips (
          task_id TEXT PRIMARY KEY NOT NULL,
          slip_days INTEGER NOT NULL,
          last_slip_day TEXT NOT NULL,
          flagged INTEGER NOT NULL DEFAULT 0
        );
        """)
    }
    migrator.registerMigration("trackScannedActivitiesV1") { db in
      try db.execute(sql: """
        CREATE TABLE task_scanned_cards (card_id INTEGER PRIMARY KEY);
        INSERT INTO task_assistant_state(key, value)
          SELECT 'legacy_card_cursor', value FROM task_assistant_state WHERE key = 'card_cursor';
        """)
    }
    return migrator
  }

  func fetchTasks() throws -> [DayflowTask] {
    try timedRead("fetchTasks") { try Self.fetchTasks(in: $0) }
  }

  func fetchTask(id: String) throws -> DayflowTask? {
    try timedRead("fetchTask") { try Self.fetchTask(id: id, in: $0) }
  }

  static func fetchTasks(in db: Database) throws -> [DayflowTask] {
    try String.fetchAll(db, sql: "SELECT payload FROM tasks ORDER BY rowid").map {
      try DayflowTask.decoder().decode(DayflowTask.self, from: Data($0.utf8))
    }
  }

  static func fetchTask(id: String, in db: Database) throws -> DayflowTask? {
    guard let payload = try String.fetchOne(
      db, sql: "SELECT payload FROM tasks WHERE id = ?", arguments: [id])
    else { return nil }
    return try DayflowTask.decoder().decode(DayflowTask.self, from: Data(payload.utf8))
  }

  static func saveTask(_ task: DayflowTask, in db: Database) throws {
    let data = try DayflowTask.encoder().encode(task)
    guard let payload = String(data: data, encoding: .utf8) else {
      throw TaskValidation.error("encoding_failed", "Could not encode task.")
    }
    try db.execute(sql: """
      INSERT INTO tasks(id, payload, status, normalized_title, planned_start, planned_end)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET payload=excluded.payload, status=excluded.status,
        normalized_title=excluded.normalized_title, planned_start=excluded.planned_start,
        planned_end=excluded.planned_end
      """, arguments: [
        task.id, payload, task.status.rawValue, TaskValidation.normalized(task.title),
        task.plannedStart?.timeIntervalSince1970, task.plannedEnd?.timeIntervalSince1970,
      ])
  }

  func performTaskOperation(
    _ operation: String, arguments: [String: Any], actor: String,
    meetings: [TaskValidation.Interval] = []
  ) throws -> [String: Any] {
    try timedWrite(operation) { db in
      try TaskOperations.perform(operation, arguments: arguments, actor: actor, in: db, meetings: meetings)
    }
  }

  func markTaskReminderScheduled(id: String, generation: String, index: Int, date: Date) throws {
    try timedWrite("markTaskReminderScheduled") { db in
      guard var task = try Self.fetchTask(id: id, in: db),
        task.reminderGeneration == generation, task.status.isActive else { return }
      if index == 0 { task.plannedReminderScheduledAt = date }
      else { task.morningReminderScheduledAt = date }
      try Self.saveTask(task, in: db)
    }
  }
}
