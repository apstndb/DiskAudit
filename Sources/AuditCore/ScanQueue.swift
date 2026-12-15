import Combine
import Foundation

/// Only the worker reads the disk. All queue transitions happen on the main actor.
@MainActor
package final class ScanQueue: ObservableObject {
    typealias Progress = @Sendable (String) -> Void
    typealias Worker = @Sendable (Scope, @escaping Progress) async throws -> ResultFile
    typealias History = @Sendable () async throws -> [ResultFile]

    @Published package var selection: Scope = .protected
    @Published package private(set) var results: [Scope: ResultFile] = [:]
    @Published package private(set) var active: Scope?
    @Published package private(set) var pending: [Scope] = []
    @Published package private(set) var activity = ""
    @Published package private(set) var stopping = false
    @Published package private(set) var message = ""
    package private(set) var oneShot = false

    private let worker: Worker
    private let history: History
    private var onExit: (() -> Void)?
    private var task: Task<ResultFile, Error>?
    private var historyTask: Task<Void, Never>?
    private var generation = UUID()
    private var started = false

    package convenience init() {
        self.init(history: { try Audit.recent() }, worker: { scope, progress in
            try Audit.run(scope, progress: progress)
        })
    }

    init(history: @escaping History, worker: @escaping Worker) {
        self.history = history
        self.worker = worker
    }

    package func start(_ plan: LaunchPlan, onExit: @escaping () -> Void) {
        guard !started else { return }
        started = true
        switch plan {
        case .interactive:
            restoreHistory()
            pending = LaunchPlan.defaults
        case .once(let scopes):
            oneShot = true
            self.onExit = onExit
            selection = scopes.first ?? .protected
            pending = scopes
        case .invalid:
            message = "Unsupported arguments. No automatic scan was started."
            return
        }
        startNext()
    }

    private func restoreHistory() {
        let load = history
        historyTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let files = try? await load(), !Task.isCancelled else { return }
            await self?.restore(files)
        }
    }

    private func restore(_ files: [ResultFile]) {
        for file in files where results[file.report.scope] == nil {
            results[file.report.scope] = file
        }
    }

    // One pending entry per scope, including at most one repeat of the active scan.
    package func enqueue(_ scope: Scope) {
        guard !oneShot, !pending.contains(scope) else { return }
        message = ""
        pending.append(scope)
        startNext()
    }

    package func moveNext(_ scope: Scope) {
        guard !oneShot, let index = pending.firstIndex(of: scope), index != 0 else { return }
        var reordered = pending
        reordered.insert(reordered.remove(at: index), at: 0)
        pending = reordered
    }

    package func remove(_ scope: Scope) {
        guard !oneShot else { return }
        pending.removeAll { $0 == scope }
    }

    package func cancelCurrent() {
        guard task != nil, !stopping else { return }
        stopping = true
        task?.cancel()
    }

    package func cancelAll() {
        pending.removeAll()
        cancelCurrent()
    }

    package func close() {
        historyTask?.cancel()
        cancelAll()
    }

    private func startNext() {
        guard active == nil else { return }
        guard !pending.isEmpty else {
            let exit = onExit
            onExit = nil
            exit?()
            return
        }
        let scope = pending.removeFirst()
        active = scope
        activity = "Preparing"
        let id = UUID()
        generation = id
        let run = worker
        let progress: Progress = { [weak self] label in
            Task { @MainActor in
                guard let self, self.generation == id, self.active == scope, !self.stopping else { return }
                self.activity = label
            }
        }
        let job = Task.detached(priority: .userInitiated) {
            while true {
                try Task.checkCancellation()
                do {
                    return try await run(scope, progress)
                } catch AuditError.busy {
                    // Another instance owns the report lock. Keep the real
                    // lock check in Storage so retrying never races publication.
                    progress("Waiting for another scan")
                    try await Task.sleep(for: .milliseconds(350))
                }
            }
        }
        task = job
        Task { [weak self] in
            let outcome = await job.result
            self?.complete(scope, outcome)
        }
    }

    private func complete(_ scope: Scope, _ outcome: Result<ResultFile, Error>) {
        // A cancellation request can arrive after publication. Keep that
        // successfully published result and only then start the next worker.
        switch outcome {
        case .success(let file):
            results[scope] = file
        case .failure(is CancellationError):
            message = "\(scope.title) scan canceled. Completed reports are still available."
        case .failure(AuditError.profile):
            message = "Invalid bundled profile. Rebuild with a valid profile before scanning."
            pending.removeAll()
        case .failure(AuditError.home):
            message = "Cannot verify the home directory. Run DiskAudit as the signed-in user."
            pending.removeAll()
        case .failure(AuditError.unsafeDestination):
            message = "Cannot verify the reports folder. Check ownership, permissions and symbolic links."
            pending.removeAll()
        case .failure:
            message = "Could not save the \(scope.title) report. Check free space and permissions."
        }
        active = nil
        activity = ""
        stopping = false
        task = nil
        startNext()
    }
}
