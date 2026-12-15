import XCTest
@testable import AuditCore

private func fixture(_ scope: Scope) -> ResultFile {
    let report = Report(scope: scope, started: Date(), rows: [], previous: nil, freeBytes: nil)
    return ResultFile(report: report, url: URL(fileURLWithPath: "/fixture/\(report.scanID).json"))
}

// A canceled worker still owns the lock until the scanner unwinds. The test
// explicitly releases it so a premature second start is observable.
private actor Gate {
    private var waiters = [CheckedContinuation<Void, Never>]()
    private(set) var starts = [Scope]()
    private(set) var peak = 0
    private var progress = [ScanQueue.Progress]()

    func run(_ scope: Scope, _ callback: @escaping ScanQueue.Progress) async throws -> ResultFile {
        starts.append(scope)
        progress.append(callback)
        callback(scope.title)
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            peak = max(peak, waiters.count)
        }
        try Task.checkCancellation()
        return fixture(scope)
    }

    func release() {
        guard !waiters.isEmpty else { return XCTFail("Missing worker") }
        waiters.removeFirst().resume()
    }

    func sendStaleProgress() { progress.first?("Stale status") }
}

@MainActor
final class ScanQueueTests: XCTestCase {
    private enum Timeout: Error { case waiting }

    private func waitFor(_ predicate: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await predicate()) {
            if ContinuousClock.now > deadline { throw Timeout.waiting }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testReorderingRemovingAndCoalescingWhileBrowsing() async throws {
        let gate = Gate()
        let saved = fixture(.caches)
        let queue = ScanQueue(history: { [saved] }, worker: { try await gate.run($0, $1) })
        queue.start(.interactive) { XCTFail("Interactive window should stay open") }
        queue.start(.interactive) { XCTFail("Duplicate launch") }
        queue.selection = .caches
        try await waitFor { queue.results[.caches] != nil }
        try await waitFor { await gate.starts == [.protected] }
        XCTAssertEqual(queue.results[.caches]?.url, saved.url)
        XCTAssertEqual(queue.pending, [.library, .caches])
        queue.enqueue(.caches)
        queue.enqueue(.protected)
        queue.enqueue(.protected)
        XCTAssertEqual(queue.pending, [.library, .caches, .protected])
        queue.moveNext(.caches)
        queue.remove(.library)
        XCTAssertEqual(queue.pending, [.caches, .protected])
        await gate.release()
        try await waitFor { await gate.starts.count == 2 }
        try await waitFor { queue.activity == Scope.caches.title }
        await gate.sendStaleProgress()
        await Task.yield()
        XCTAssertEqual(queue.activity, Scope.caches.title)
        XCTAssertEqual(queue.results[.caches]?.url, saved.url)
        XCTAssertNotNil(queue.results[.protected])
        XCTAssertEqual(queue.selection, .caches)
        await gate.release()
        try await waitFor { await gate.starts.count == 3 }
        XCTAssertNotEqual(queue.results[.caches]?.url, saved.url)
        await gate.release()
        try await waitFor { queue.active == nil }
        let starts = await gate.starts
        let peak = await gate.peak
        XCTAssertEqual(starts, [.protected, .caches, .protected])
        XCTAssertEqual(peak, 1)
    }

    func testCancelCurrentWaitsForUnwindAndCancelAllDropsPending() async throws {
        let gate = Gate()
        let queue = ScanQueue(history: { [] }, worker: { try await gate.run($0, $1) })
        queue.start(.interactive) {}
        try await waitFor { await gate.starts.count == 1 }
        queue.cancelCurrent()
        queue.cancelCurrent()
        XCTAssertTrue(queue.stopping)
        XCTAssertEqual(queue.active, .protected)
        XCTAssertEqual(queue.pending, [.library, .caches])
        await gate.release()
        try await waitFor { await gate.starts.count == 2 }
        XCTAssertEqual(queue.active, .library)
        XCTAssertFalse(queue.stopping)
        XCTAssertNil(queue.results[.protected])
        queue.cancelAll()
        XCTAssertEqual(queue.pending, [])
        await gate.release()
        try await waitFor { queue.active == nil }
        let starts = await gate.starts
        XCTAssertEqual(starts, [.protected, .library])
        XCTAssertTrue(queue.results.isEmpty)
        queue.enqueue(.caches)
        try await waitFor { await gate.starts.count == 3 }
        await gate.release()
        try await waitFor { queue.results[.caches] != nil }
    }

    func testOneShotIsFixedAndExitsOnlyAfterCompletion() async throws {
        let gate = Gate()
        var exits = 0
        let queue = ScanQueue(history: { XCTFail("Unrequested history"); return [] },
                              worker: { try await gate.run($0, $1) })
        queue.start(.once([.caches, .protected])) { exits += 1 }
        try await waitFor { await gate.starts.count == 1 }
        queue.remove(.protected)
        queue.enqueue(.library)
        XCTAssertEqual(queue.pending, [.protected])
        await gate.release()
        try await waitFor { await gate.starts.count == 2 }
        XCTAssertEqual(exits, 0)
        await gate.release()
        try await waitFor { exits == 1 }
        XCTAssertNil(queue.active)
        XCTAssertEqual(queue.results.count, 2)
        XCTAssertEqual(queue.selection, .caches)
    }

    func testBusyRetryCancellationAndFailureHandling() async throws {
        let queue = ScanQueue(history: { [] }, worker: { scope, _ in
            if scope == .protected { throw AuditError.busy }
            if scope == .library { throw AuditError.write }
            return fixture(scope)
        })
        queue.start(.interactive) {}
        try await waitFor { queue.activity == "Waiting for another scan" }
        queue.cancelCurrent()
        try await waitFor { queue.active == nil }
        XCTAssertNotNil(queue.results[.caches])
        XCTAssertTrue(queue.message.contains("Library"))
        XCTAssertNil(queue.results[.protected])

        let unsafe = ScanQueue(history: { [] }, worker: { _, _ in throw AuditError.unsafeDestination })
        unsafe.start(.interactive) {}
        try await waitFor { unsafe.active == nil }
        XCTAssertTrue(unsafe.pending.isEmpty)
        XCTAssertTrue(unsafe.results.isEmpty)
    }

    func testLateHistoryCannotReplaceNewResults() async throws {
        let load = Gate()
        let old = fixture(.protected)
        let fresh = fixture(.protected)
        let queue = ScanQueue(history: {
            let cached = try await load.run(.caches, { _ in })
            return [old, cached]
        }, worker: { _, _ in fresh })
        queue.start(.interactive) {}
        queue.remove(.library)
        queue.remove(.caches)
        try await waitFor { await load.starts.count == 1 }
        try await waitFor { queue.active == nil }
        XCTAssertEqual(queue.results[.protected]?.url, fresh.url)
        await load.release()
        try await waitFor { queue.results[.caches] != nil }
        XCTAssertEqual(queue.results[.protected]?.url, fresh.url)
    }

    func testHistoryOnlyDisplaysPrivatePairsAndCannotPublish() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent(".tmp/queue-\(UUID())")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        XCTAssertThrowsError(try Audit.recent(in: home.path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: home.path).isEmpty)
        let file = try Audit.run(.protected, in: home.path)
        let reader = try Storage(path: home.path, access: .history)
        XCTAssertEqual(reader.previous(.protected)?.url, file.url)
        XCTAssertThrowsError(try reader.publish(file.report))
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.analyticsURL.path)
        XCTAssertNil(reader.previous(.protected))
        try fm.removeItem(at: file.analyticsURL)
        XCTAssertNil(reader.previous(.protected))
        try fm.createSymbolicLink(at: file.analyticsURL, withDestinationURL: file.url)
        XCTAssertNil(reader.previous(.protected))
    }

    func testLockWaitAndHistoryReadWithRealReports() async throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent(".tmp/queue-\(UUID())")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let path = home.path
        let first = try Audit.run(.protected, in: path)
        let queue = ScanQueue(history: { try Audit.recent(in: path) },
                              worker: { scope, _ in try Audit.run(scope, in: path) })
        var lock: Storage? = try Storage(path: path)
        queue.start(.interactive) {}
        queue.remove(.library)
        queue.remove(.caches)
        try await waitFor { queue.activity == "Waiting for another scan" && queue.results[.protected] != nil }
        XCTAssertEqual(queue.results[.protected]?.url, first.url)
        XCTAssertNotNil(lock)
        lock = nil
        try await waitFor { queue.active == nil }
        let second = try XCTUnwrap(queue.results[.protected])
        XCTAssertNotEqual(first.url, second.url)
        XCTAssertNotNil(second.report.previous)
        XCTAssertTrue(fm.fileExists(atPath: second.analyticsURL.path))
        let files = try fm.contentsOfDirectory(atPath: first.url.deletingLastPathComponent().path)
        XCTAssertEqual(files.count, 4)
    }
}
