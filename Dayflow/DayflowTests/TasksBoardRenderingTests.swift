import AppKit
import SwiftUI
import XCTest

@testable import Dayflow

@MainActor
final class TasksBoardRenderingTests: XCTestCase {
  func testBoardRendersSyntheticTasksInBothAppearancesAndCompactWindow() throws {
    let now = Date()
    let day = DateFormatter.yyyyMMdd.string(from: now)
    let tasks = [
      DayflowTask(
        id: "fixture-inbox", title: "Draft the release checklist",
        notes: "Capture the decisions from the planning meeting.",
        sourceMeetingIds: ["00000000-0000-0000-0000-000000000001"],
        sourceQuote: "Could you prepare the checklist before the next review?"),
      DayflowTask(
        id: "fixture-today", title: "Review the onboarding flow", status: .today,
        priority: "high", dueDate: now.addingTimeInterval(-3600), plannedDay: day,
        plannedStart: now.addingTimeInterval(-5400),
        plannedEnd: now.addingTimeInterval(-3600), estimatedMinutes: 30,
        sourceActivityIds: [101], updatedBy: "user", userLocked: true),
      DayflowTask(
        id: "fixture-progress", title: "Write migration regression tests", status: .inProgress,
        estimatedMinutes: 45, sourceActivityIds: [102]),
      DayflowTask(
        id: "fixture-waiting", title: "Confirm the API contract",
        notes: "Waiting for the review feedback.", status: .waiting),
      DayflowTask(
        id: "fixture-done", title: "Publish the meeting notes", status: .done,
        sourceActivityIds: [103], completionActivityIds: [104],
        completionReason: "The notes were published and linked from the review card."),
    ]
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowTaskBoardSnapshots-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    for (name, width, theme, scheme) in [
      ("tasks-light", 1440.0, DayflowTheme.light, ColorScheme.light),
      ("tasks-dark", 1440.0, DayflowTheme.dark, ColorScheme.dark),
      ("tasks-compact", 980.0, DayflowTheme.light, ColorScheme.light),
    ] {
      let root = TasksBoardView(tasks: tasks)
        .dayflowTheme(theme)
        .environment(\.colorScheme, scheme)
        .background(theme.panelSolid)
        .frame(width: width, height: 760)
      let view = NSHostingView(rootView: root)
      view.frame = NSRect(x: 0, y: 0, width: width, height: 760)
      view.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try png.write(to: directory.appendingPathComponent("\(name).png"))
      let image = NSImage(size: view.bounds.size)
      image.addRepresentation(bitmap)
      let attachment = XCTAttachment(image: image)
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
      XCTAssertLessThanOrEqual(view.fittingSize.width, width)
      XCTAssertLessThanOrEqual(view.fittingSize.height, 760)
    }
    print("Synthetic Tasks screenshots: \(directory.path)")
  }
}
