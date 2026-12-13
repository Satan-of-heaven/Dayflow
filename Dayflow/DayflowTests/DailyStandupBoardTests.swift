import AppKit
import Foundation
import GRDB
import SwiftUI
import XCTest

@testable import Dayflow

final class DailyStandupBoardTests: XCTestCase {
  private var calendar: Calendar {
    var result = Calendar(identifier: .gregorian)
    result.timeZone = TimeZone(secondsFromGMT: 0)!
    return result
  }

  private var target: Date {
    ISO8601DateFormatter().date(from: "2026-12-14T04:00:00Z")!
  }

  private var fallback: DailyStandupDraft {
    DailyStandupDraft(
      highlightsTitle: "Yesterday's highlights",
      highlights: [
        DailyBulletItem(text: "Published release notes."),
        DailyBulletItem(text: "Agreed the next milestone."),
      ],
      tasksTitle: "Today's tasks", tasks: [DailyBulletItem(text: "Finish the draft.")],
      blockersTitle: "Blockers", blockersBody: "Awaiting approval.")
  }

  private func project(_ tasks: [DayflowTask], morning: DailyCheckIn? = nil) -> DailyStandupDraft {
    DailyStandupBoardMapper.map(
      board: .init(tasks: tasks, morning: morning), targetStart: target,
      targetDay: "2026-12-14", fallback: fallback, calendar: calendar)
  }

  func testCompletionBoundaryEvidenceAndComplementDeduplication() {
    let tasks = [
      DayflowTask(
        id: "done", title: "Published release notes", status: .done,
        completionReason: "The published notes are linked from the release card.",
        completedAt: target.addingTimeInterval(-60), updatedAt: target.addingTimeInterval(60)),
      DayflowTask(
        id: "early", title: "Too early", status: .done,
        completedAt: target.addingTimeInterval(-86401)),
      DayflowTask(id: "boundary", title: "Next day", status: .done, completedAt: target),
      DayflowTask(
        id: "legacy", title: "Closed the review", status: .done,
        updatedAt: target.addingTimeInterval(-86400)),
    ]
    let draft = project(tasks)
    XCTAssertEqual(draft.highlights.compactMap(\.taskId), ["legacy", "done"])
    XCTAssertTrue(draft.highlights[1].text.contains("published notes are linked"))
    XCTAssertEqual(draft.highlights.count, 3)
    XCTAssertEqual(draft.highlights.last?.text, "Agreed the next milestone.")
  }

  func testMorningFocusWinsAndBoardFallbackSortsAndCaps() {
    let tasks = (0..<8).map {
      DayflowTask(
        id: "\($0)", title: "Task \($0)", status: .today,
        priority: $0 == 7 ? "high" : "normal", plannedDay: "2026-12-14",
        plannedStart: $0 == 5 ? target.addingTimeInterval(3600) : nil)
    }
    var morning = DailyCheckIn(kind: .morning, day: "2026-12-14", createdAt: target)
    morning.focus = [
      .init(taskId: "4", title: "Outdated title", start: nil, end: nil),
      .init(taskId: "2", title: "Task 2", start: nil, end: nil),
      .init(taskId: "4", title: "Duplicate", start: nil, end: nil),
      .init(taskId: "missing", title: "Missing", start: nil, end: nil),
    ]
    XCTAssertEqual(project(tasks, morning: morning).tasks.compactMap(\.taskId), ["4", "2"])
    XCTAssertEqual(project(tasks, morning: morning).tasks.first?.text, "Task 4")
    XCTAssertEqual(project(tasks).tasks.compactMap(\.taskId), ["5", "7", "0", "1", "2"])
    XCTAssertEqual(project([]).tasks.map(\.text), ["Finish the draft."])
    XCTAssertEqual(project([]).blockersBody, "Awaiting approval.")
    let waiting = project([DayflowTask(
      id: "wait", title: "Confirm the contract", notes: "Waiting for Morgan's review.", status: .waiting)])
    XCTAssertEqual(waiting.blockers?.first?.taskId, "wait")
    XCTAssertEqual(waiting.blockersBody, "Confirm the contract - Waiting for Morgan's review.")
  }

  func testResyncProtectsEditsOrderTypedBulletsAndDeletions() {
    let board = [
      DayflowTask(id: "a", title: "Draft", status: .today),
      DayflowTask(id: "b", title: "Review", status: .today),
    ]
    var draft = project(board)
    draft.tasks.reverse()
    draft.tasks[0].text = "Review with my own wording"
    draft.tasks[0].isUserEdited = true
    draft.tasks.append(DailyBulletItem(text: "My extra item", isUserAdded: true))
    var changed = board
    changed[0].title = "Draft the checklist"
    changed[1].title = "Review the checklist"
    let projection = project(changed)
    let synced = DailyStandupBoardMapper.sync(draft, with: projection)
    XCTAssertEqual(synced.tasks.map(\.text), [
      "Review with my own wording", "Draft the checklist", "My extra item",
    ])
    XCTAssertEqual(synced.tasks[0].id, draft.tasks[0].id)
    XCTAssertEqual(synced, DailyStandupBoardMapper.sync(synced, with: projection))
    var deleted = synced
    deleted.tasks.removeAll { $0.taskId == "a" }
    deleted.rememberDeletions(from: synced)
    let refreshed = DailyStandupBoardMapper.sync(deleted, with: projection)
    XCTAssertFalse(refreshed.tasks.contains { $0.taskId == "a" })
    XCTAssertEqual(changed[0].title, "Draft the checklist")
  }

  func testTypedBulletsCreateUserTasksAndReuseOpenTitlesAtomically() throws {
    let queue = try DatabaseQueue()
    try StorageManager.taskMigrator().migrate(queue)
    var draft = fallback
    draft.tasks = [
      DailyBulletItem(text: "Review resume!", isUserAdded: true),
      DailyBulletItem(text: " REVIEW resume ", isUserAdded: true),
    ]
    draft.blockers = [DailyBulletItem(text: "Waiting for approval", isUserAdded: true)]
    draft.highlights = [DailyBulletItem(text: "Text only", isUserAdded: true)]
    let linked = try queue.write {
      try StorageManager.linkStandupTasks(draft, day: "2026-12-14", in: $0)
    }
    XCTAssertEqual(linked.tasks[0].taskId, linked.tasks[1].taskId)
    XCTAssertNil(linked.highlights[0].taskId)
    try queue.read { db in
      let tasks = try StorageManager.fetchTasks(in: db)
      XCTAssertEqual(tasks.count, 2)
      XCTAssertTrue(tasks.allSatisfy { $0.createdBy == "user" && $0.userLocked })
      XCTAssertEqual(tasks.first { $0.status == .today }?.plannedDay, "2026-12-14")
      XCTAssertEqual(tasks.first { $0.status == .waiting }?.title, "Waiting for approval")
    }
    var edited = linked
    edited.tasks[0].text = "Only the standup changes"
    _ = try queue.write {
      try StorageManager.linkStandupTasks(edited, day: "2026-12-14", in: $0)
    }
    try queue.read {
      XCTAssertEqual(try StorageManager.fetchTasks(in: $0).count, 2)
      XCTAssertEqual(
        try StorageManager.fetchTask(id: linked.tasks[0].taskId!, in: $0)?.title, "Review resume!")
    }
    edited.tasks = []
    edited.blockers = []
    _ = try queue.write {
      try StorageManager.linkStandupTasks(edited, day: "2026-12-14", in: $0)
    }
    XCTAssertEqual(try queue.read { try StorageManager.fetchTasks(in: $0).count }, 2)
  }

  func testOriginalTimelineFallbackReturnsWhenBoardItemsLeave() throws {
    let mapped = project([
      DayflowTask(id: "today", title: "Today's board task", status: .today),
      DayflowTask(id: "waiting", title: "Board blocker", status: .waiting),
    ])
    let saved = try XCTUnwrap(mapped.timelineFallback)
    var original = fallback
    original.highlights = saved.highlights
    original.tasks = saved.tasks
    original.blockersBody = saved.blockersBody
    let projection = DailyStandupBoardMapper.map(
      board: .init(tasks: [], morning: nil), targetStart: target,
      targetDay: "2026-12-14", fallback: original, calendar: calendar)
    let synced = DailyStandupBoardMapper.sync(mapped, with: projection)
    XCTAssertEqual(synced.tasks.map(\.text), ["Finish the draft."])
    XCTAssertEqual(synced.blockersBody, "Awaiting approval.")
  }

  func testLegacyDraftLoadsUnchangedAndLinkMetadataRoundTrips() throws {
    let payload = """
      {"highlightsTitle":"Highlights","highlights":[{"id":"00000000-0000-0000-0000-000000000001","text":"Original"}],
      "tasksTitle":"Tasks","tasks":[],"blockersTitle":"Blockers","blockersBody":"Original blocker"}
      """
    let draft = try JSONDecoder().decode(DailyStandupDraft.self, from: Data(payload.utf8))
    XCTAssertEqual(draft.highlights[0].text, "Original")
    XCTAssertNil(draft.highlights[0].taskId)
    XCTAssertNil(draft.blockers)
    XCTAssertEqual(draft.blockersBody, "Original blocker")
    XCTAssertEqual(draft, try JSONDecoder().decode(
      DailyStandupDraft.self, from: Data(try XCTUnwrap(draft.encodedJSONString()).utf8)))
    var linked = draft
    linked.tasks = [DailyBulletItem(
      text: "My edit", taskId: "task", taskStatus: .today,
      generatedText: "Generated", isUserEdited: true)]
    linked.omittedTaskLinks = ["tasks:removed"]
    XCTAssertEqual(linked, try JSONDecoder().decode(
      DailyStandupDraft.self, from: Data(try XCTUnwrap(linked.encodedJSONString()).utf8)))
  }

  func testGeneratorWorksWithoutProviderOrCards() async throws {
    let context = DailyRecapGenerationContext(
      targetDayString: "2026-12-14", sourceDayString: "2026-12-13",
      cards: [], observations: [], priorEntries: [],
      highlightsTitle: "Highlights", tasksTitle: "Tasks", blockersTitle: "Blockers",
      board: .init(tasks: [DayflowTask(id: "a", title: "Draft", status: .today)], morning: nil))
    let draft = try await DailyRecapGenerator().generate(context: context, provider: DailyRecapProvider.none)
    XCTAssertEqual(draft.tasks.first?.taskId, "a")
    XCTAssertEqual(draft.generation?.runtime, "tasks_board")
  }

  @MainActor
  func testClipboardPlainTextIgnoresLinks() {
    let draft = project([DayflowTask(id: "a", title: "Draft", status: .today)])
    let view = DailyView(selectedDate: .constant(target), standupDraft: draft)
    let text = view.standupClipboardText(for: target)
    let titles = view.standupSectionTitles(for: target, sourceDay: view.boardSourceDay(
      for: view.workflowDayInfo(for: target)))
    XCTAssertEqual(text, [
      titles.highlights, "- Published release notes.", "- Agreed the next milestone.", "",
      titles.tasks, "- Draft", "", titles.blockers, "- Awaiting approval.",
    ].joined(separator: "\n"))
    XCTAssertFalse(text.contains("taskId"))
  }
}

@MainActor
final class DailyStandupLinkedRenderingTests: XCTestCase {
  func testSyntheticLinkedStandupInLightAndDark() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowLinkedStandupSnapshots-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let highlights = [DailyBulletItem(
      text: "Published release notes - The release card confirms publication.",
      taskId: "done", taskStatus: .done)]
    let tasks = [DailyBulletItem(text: "Review the onboarding flow", taskId: "today", taskStatus: .today)]
    let blockers = [DailyBulletItem(
      text: "Confirm the API contract - Waiting for Morgan's review.",
      taskId: "waiting", taskStatus: .waiting)]
    for (name, theme, scheme) in [
      ("standup-linked-light", DayflowTheme.light, ColorScheme.light),
      ("standup-linked-dark", DayflowTheme.dark, ColorScheme.dark),
    ] {
      let root = HStack(alignment: .top, spacing: -1) {
        DailyBulletCard(
          style: .highlights, seamMode: .joinedLeading, title: "Highlights from Yesterday",
          items: .constant(highlights), blockersTitle: .constant("Blockers"),
          blockersBody: .constant(""), blockerItems: .constant(blockers), scale: 1)
        DailyBulletCard(
          style: .tasks, seamMode: .joinedTrailing, title: "Tasks for Today",
          items: .constant(tasks), blockersTitle: .constant("Blockers"),
          blockersBody: .constant(""), blockerItems: .constant(blockers), scale: 1)
      }
      .padding(32)
      .dayflowTheme(theme)
      .environment(\.colorScheme, scheme)
      .background(theme.panelSolid)
      .frame(width: 1100, height: 520)
      let view = NSHostingView(rootView: root)
      view.frame = NSRect(x: 0, y: 0, width: 1100, height: 520)
      view.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try png.write(
        to: directory.appendingPathComponent("\(name).png"),
        options: .completeFileProtectionUntilFirstUserAuthentication)
      XCTAssertLessThanOrEqual(view.fittingSize.width, 1100)
      XCTAssertLessThanOrEqual(view.fittingSize.height, 520)
    }
    print("Synthetic linked standup screenshots: \(directory.path)")
  }
}
