import Flutter
import UIKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
  private var temporaryDirectory: URL!
  private var store: PrintNoteSharedStore!

  override func setUpWithError() throws {
    try super.setUpWithError()
    temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PrintNoteSharedStoreTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: temporaryDirectory,
      withIntermediateDirectories: true
    )
    store = try PrintNoteSharedStore(baseURL: temporaryDirectory)
  }

  override func tearDownWithError() throws {
    store = nil
    if let temporaryDirectory {
      try? FileManager.default.removeItem(at: temporaryDirectory)
    }
    temporaryDirectory = nil
    try super.tearDownWithError()
  }

  func testPendingItemsPreserveInputOrderWithinBatch() throws {
    let batchID = UUID().uuidString
    _ = try store.stageData(
      Data("third".utf8),
      batchId: batchID,
      inputIndex: 2,
      type: .text,
      name: "third.txt"
    )
    _ = try store.stageData(
      Data("first".utf8),
      batchId: batchID,
      inputIndex: 0,
      type: .text,
      name: "first.txt"
    )
    _ = try store.stageData(
      Data("second".utf8),
      batchId: batchID,
      inputIndex: 1,
      type: .text,
      name: "second.txt"
    )

    let pending = try store.pendingItems()

    XCTAssertEqual(pending.map(\.batchId), [batchID, batchID, batchID])
    XCTAssertEqual(pending.map(\.inputIndex), [0, 1, 2])
    XCTAssertEqual(pending.map(\.name), ["first.txt", "second.txt", "third.txt"])
  }

  func testCompleteRemovesOnlySuccessfulItemsAndTheirPayloads() throws {
    let batchID = UUID().uuidString
    let completed = try store.stageData(
      Data("completed".utf8),
      batchId: batchID,
      inputIndex: 0,
      type: .text,
      name: "completed.txt"
    )
    let retained = try store.stageData(
      Data("retained".utf8),
      batchId: batchID,
      inputIndex: 1,
      type: .text,
      name: "retained.txt"
    )
    let completedPath = try XCTUnwrap(completed.path)
    let retainedPath = try XCTUnwrap(retained.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: completedPath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: retainedPath))

    try store.complete(ids: [completed.id, completed.id, "invalid-id"])

    let pending = try store.pendingItems()
    XCTAssertEqual(pending.map(\.id), [retained.id])
    XCTAssertFalse(FileManager.default.fileExists(atPath: completedPath))
    XCTAssertTrue(FileManager.default.fileExists(atPath: retainedPath))
  }

  func testQuickActionIsConsumedExactlyOnce() throws {
    try store.setPendingQuickAction(.blank)

    XCTAssertEqual(store.takePendingQuickAction(), .blank)
    XCTAssertNil(store.takePendingQuickAction())
  }

  func testCorruptWidgetSnapshotFallsBackWithoutLeakingPreviousContent() throws {
    try store.updateWidgetSnapshot(arguments: [
      "totalNotes": 4,
      "totalPages": 12,
      "dueReviews": 7,
      "streakDays": 5,
      "lastNoteId": "private-note",
      "lastNoteTitle": "非公開ノート",
      "updatedAt": "2026-07-19T12:00:00.000Z",
      "recentNotes": [
        ["id": "private-note", "title": "非公開ノート", "subject": "理科"]
      ],
    ])
    let snapshotURL = temporaryDirectory
      .appendingPathComponent("PrintNoteIntegration", isDirectory: true)
      .appendingPathComponent("widget-snapshot.json")
    try Data("{not-valid-json".utf8).write(to: snapshotURL, options: [.atomic])

    let fallback = store.widgetSnapshot()

    XCTAssertEqual(fallback.version, PrintNoteWidgetSnapshot.currentVersion)
    XCTAssertEqual(fallback.totalNotes, 0)
    XCTAssertEqual(fallback.totalPages, 0)
    XCTAssertEqual(fallback.dueReviews, 0)
    XCTAssertEqual(fallback.streakDays, 0)
    XCTAssertNil(fallback.lastNoteId)
    XCTAssertNil(fallback.lastNoteTitle)
    XCTAssertTrue(fallback.recentNotes.isEmpty)
  }
}
