import Foundation
import GRDB

/// A timeline card as the task assistant sees it. All text is untrusted screen-derived data.
struct TaskEvidenceCard: Equatable, Sendable {
  let id: Int64
  let start: Date
  let end: Date
  let title: String
  let summary: String
  let detail: String
  let category: String

  var minutes: Int { max(0, Int(end.timeIntervalSince(start) / 60)) }
}

extension StorageManager {
  static func remappedEvidence(_ ids: [Int64], in db: Database) throws -> [Int64] {
    var seen = Set<Int64>()
    var result: [Int64] = []
    for id in ids {
      let replacements = try Int64.fetchAll(
        db, sql: """
          SELECT live.id FROM timeline_cards old JOIN timeline_cards live
            ON live.start_ts < old.end_ts AND live.end_ts > old.start_ts
          WHERE old.id = ? AND old.is_deleted = 1 AND live.is_deleted = 0
            AND live.category != 'System' AND live.end_ts > live.start_ts
          ORDER BY live.start_ts, live.id
          """, arguments: [id])
      // Keep the anchor if reprocessing hasn't produced a replacement yet.
      for candidate in replacements.isEmpty ? [id] : replacements where seen.insert(candidate).inserted {
        result.append(candidate)
      }
    }
    return result
  }

  @discardableResult
  static func repairTaskEvidence(from start: Int, to end: Int, in db: Database) throws -> Int {
    let rows = try String.fetchAll(db, sql: """
      SELECT payload FROM tasks WHERE EXISTS (
        SELECT 1 FROM json_each(tasks.payload, '$.sourceActivityIds') evidence
        JOIN timeline_cards old ON old.id = evidence.value
        WHERE old.is_deleted = 1 AND old.start_ts < ? AND old.end_ts > ?
        UNION ALL
        SELECT 1 FROM json_each(tasks.payload, '$.completionActivityIds') evidence
        JOIN timeline_cards old ON old.id = evidence.value
        WHERE old.is_deleted = 1 AND old.start_ts < ? AND old.end_ts > ?
      )
      """, arguments: [end, start, end, start])
    var changed = 0
    for payload in rows {
      var task = try DayflowTask.decoder().decode(DayflowTask.self, from: Data(payload.utf8))
      let sources = try remappedEvidence(task.sourceActivityIds, in: db)
      let completions = try remappedEvidence(task.completionActivityIds, in: db)
      guard sources != task.sourceActivityIds || completions != task.completionActivityIds else { continue }
      task.sourceActivityIds = sources
      task.completionActivityIds = completions
      try saveTask(task, in: db)
      changed += 1
    }
    return changed
  }

  /// Only suppress a rewrite if scanned predecessors cover its entire span, without gaps.
  static func alreadyScanned(_ card: TaskEvidenceCard, legacyCursor: Int64, in db: Database) throws -> Bool {
    var covered = Int(card.start.timeIntervalSince1970)
    let end = Int(card.end.timeIntervalSince1970)
    let spans = try Row.fetchAll(db, sql: """
      SELECT start_ts, end_ts FROM timeline_cards
      WHERE is_deleted = 1 AND category != 'System'
        AND (id <= ? OR id IN (SELECT card_id FROM task_scanned_cards))
        AND start_ts < ? AND end_ts > ?
      ORDER BY start_ts
      """, arguments: [legacyCursor, end, covered])
    for span in spans {
      guard (span["start_ts"] as Int) <= covered else { break }
      covered = max(covered, span["end_ts"])
      if covered >= end { return true }
    }
    return false
  }

  static func fetchEvidenceCards(
    afterId: Int64? = nil, from: Date? = nil, to: Date? = nil, limit: Int = 200, in db: Database
  ) throws -> [TaskEvidenceCard] {
    var clauses = ["is_deleted = 0", "start_ts IS NOT NULL", "end_ts IS NOT NULL", "category != 'System'"]
    var arguments: [DatabaseValueConvertible] = []
    if let afterId {
      clauses.append("id > ?")
      arguments.append(afterId)
    }
    if let from {
      clauses.append("end_ts > ?")
      arguments.append(Int(from.timeIntervalSince1970))
    }
    if let to {
      clauses.append("start_ts < ?")
      arguments.append(Int(to.timeIntervalSince1970))
    }
    arguments.append(limit)
    let order = afterId != nil ? "id ASC" : "start_ts ASC"
    return try Row.fetchAll(
      db,
      sql: """
        SELECT id, start_ts, end_ts, title, summary, detailed_summary, category
        FROM timeline_cards WHERE \(clauses.joined(separator: " AND "))
        ORDER BY \(order) LIMIT ?
        """, arguments: StatementArguments(arguments)
    ).map { row in
      TaskEvidenceCard(
        id: row["id"],
        start: Date(timeIntervalSince1970: TimeInterval(row["start_ts"] as Int)),
        end: Date(timeIntervalSince1970: TimeInterval(row["end_ts"] as Int)),
        title: row["title"] ?? "", summary: row["summary"] ?? "",
        detail: row["detailed_summary"] ?? "", category: row["category"] ?? "")
    }
  }

  static func latestEvidenceCardId(in db: Database) throws -> Int64 {
    try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM timeline_cards WHERE is_deleted = 0") ?? 0
  }

  // MARK: Assistant state

  static func assistantState(_ key: String, in db: Database) throws -> String? {
    try String.fetchOne(db, sql: "SELECT value FROM task_assistant_state WHERE key = ?", arguments: [key])
  }

  static func setAssistantState(_ key: String, _ value: String, in db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO task_assistant_state(key, value) VALUES (?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        """, arguments: [key, value])
  }

  // MARK: Check-ins

  static func fetchCheckIn(day: String, kind: DailyCheckIn.Kind, in db: Database) throws -> DailyCheckIn? {
    guard let payload = try String.fetchOne(
      db, sql: "SELECT payload FROM task_check_ins WHERE day = ? AND kind = ?",
      arguments: [day, kind.rawValue])
    else { return nil }
    return try DailyCheckIn.decoder().decode(DailyCheckIn.self, from: Data(payload.utf8))
  }

  static func saveCheckIn(_ checkIn: DailyCheckIn, in db: Database) throws {
    let data = try DailyCheckIn.encoder().encode(checkIn)
    try db.execute(
      sql: """
        INSERT INTO task_check_ins(day, kind, payload, created_at) VALUES (?, ?, ?, ?)
        ON CONFLICT(day, kind) DO UPDATE SET payload = excluded.payload, created_at = excluded.created_at
        """,
      arguments: [
        checkIn.day, checkIn.kind.rawValue, String(decoding: data, as: UTF8.self),
        checkIn.createdAt.timeIntervalSince1970,
      ])
  }

  func fetchCheckIns(day: String) -> [DailyCheckIn] {
    (try? timedRead("fetchCheckIns") { db in
      try DailyCheckIn.Kind.allCases.compactMap { try Self.fetchCheckIn(day: day, kind: $0, in: db) }
    }) ?? []
  }

  // MARK: Slips

  struct TaskSlip: Equatable, Sendable {
    var slipDays: Int
    var lastSlipDay: String
    var flagged: Bool
  }

  static func fetchSlips(in db: Database) throws -> [String: TaskSlip] {
    var result: [String: TaskSlip] = [:]
    for row in try Row.fetchAll(db, sql: "SELECT * FROM task_slips") {
      result[row["task_id"]] = TaskSlip(
        slipDays: row["slip_days"], lastSlipDay: row["last_slip_day"], flagged: row["flagged"])
    }
    return result
  }

  static func saveSlip(_ slip: TaskSlip, taskId: String, in db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO task_slips(task_id, slip_days, last_slip_day, flagged) VALUES (?, ?, ?, ?)
        ON CONFLICT(task_id) DO UPDATE SET slip_days = excluded.slip_days,
          last_slip_day = excluded.last_slip_day, flagged = excluded.flagged
        """, arguments: [taskId, slip.slipDays, slip.lastSlipDay, slip.flagged])
  }
}
