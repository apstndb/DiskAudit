import AuditCore
import SwiftUI

private final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct DiskAudit: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate

    var body: some Scene {
        Window("DiskAudit", id: "main") { Dashboard() }
            .windowResizability(.contentMinSize)
            .defaultSize(width: 1050, height: 700)
            .commands { CommandGroup(replacing: .newItem) {} }
    }
}

@MainActor
private final class Session: ObservableObject {
    @Published var scope: Scope = .protected
    @Published var results: [Scope: ResultFile] = [:]
    @Published var activity = ""
    @Published var message = ""
    @Published private var runID: UUID?
    @Published var measuring: Scope?
    private var task: Task<Void, Error>?
    private var started = false
    var running: Bool { runID != nil }

    func launch() {
        guard !started else { return }
        started = true
        switch LaunchPlan(arguments: Array(CommandLine.arguments.dropFirst())) {
        case .interactive:
            scan(LaunchPlan.defaults)
        case .once(let scopes):
            scope = scopes[0]
            scan(scopes, quitWhenFinished: true)
        case .invalid:
            message = "Unsupported arguments. No automatic scan was started."
        }
    }

    private func receive(_ file: ResultFile) {
        results[file.report.scope] = file
    }

    func scan(_ scopes: [Scope], quitWhenFinished: Bool = false) {
        guard !running else { return }
        let id = UUID()
        runID = id
        activity = "Preparing"
        message = ""
        let job = Task.detached(priority: .userInitiated) { [self] in
            for (offset, selected) in scopes.enumerated() {
                try Task.checkCancellation()
                let file = try Audit.run(selected) { label in
                    Task { @MainActor [self] in
                        guard self.runID == id else { return }
                        self.measuring = selected
                        self.activity = "\(offset + 1)/\(scopes.count)  \(selected.title) · \(label)"
                    }
                }
                await receive(file)
            }
        }
        task = job
        Task {
            do {
                try await job.value
            } catch is CancellationError {
                message = "Canceled. Completed reports are still available."
            } catch AuditError.profile {
                message = "Invalid bundled profile. Rebuild with a valid profile before scanning."
            } catch AuditError.busy {
                message = "Another scan is in progress. Wait for it to finish."
            } catch AuditError.home {
                message = "Cannot verify the home directory. Run DiskAudit as the signed-in user."
            } catch AuditError.unsafeDestination {
                message = "Cannot verify the reports folder. Check ownership, permissions and symbolic links."
            } catch {
                message = "Could not save a new report. Check the available space and folder permissions."
            }
            runID = nil
            task = nil
            measuring = nil
            if quitWhenFinished { NSApplication.shared.terminate(nil) }
        }
    }

    func cancel() { task?.cancel() }
}

private extension Scope {
    var detail: String {
        switch self {
        case .protected: "App and group containers, Pictures and Trash. Expand large folders to inspect their contents by size."
        case .caches: "23 locations for developer tools and browsers. Old files can still be in use."
        case .library: "All of ~/Library, grouped by category. This includes some app data and caches."
        }
    }
}

private struct Dashboard: View {
    @StateObject private var session = Session()
    private var result: ResultFile? { session.results[session.scope] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Scope", selection: $session.scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 360)
                .onChange(of: session.scope) { session.message = "" }
                Spacer()
                if session.running {
                    ProgressView().controlSize(.small)
                    Text(session.activity).lineLimit(1).foregroundStyle(.secondary)
                    Button("Cancel") { session.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button { session.scan([session.scope]) } label: {
                        Label(result == nil ? "Scan" : "Scan again", systemImage: "chart.bar.xaxis")
                            .frame(minWidth: 96)
                    }
                    .controlSize(.large).buttonStyle(.borderedProminent)
                    .keyboardShortcut("r", modifiers: .command)
                }
            }
            Text(session.scope.detail).foregroundStyle(.secondary)
            if !session.message.isEmpty {
                Label(session.message, systemImage: "info.circle").foregroundStyle(.orange)
            }
            if let file = result {
                Results(report: file.report).id(file.url)
            } else {
                VStack(spacing: 15) {
                    Image(systemName: "internaldrive").font(.system(size: 46)).foregroundStyle(.teal)
                    Text(session.running ? (session.measuring == session.scope ? "Measuring disk usage" : "Waiting for results") : "Measure \(session.scope.title.lowercased())")
                        .font(.title2.weight(.semibold))
                    Text("Only file metadata is measured. Reports contain totals and masked folder identifiers.\nSymbolic links and other volumes are skipped.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).lineSpacing(4)
                    if session.scope != .caches {
                        Label("For protected folders, add DiskAudit in System Settings → Privacy & Security → Full Disk Access, then reopen it.", systemImage: "lock.shield")
                            .foregroundStyle(.secondary).font(.callout).frame(width: 470)
                            .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Label("Private reports · JSON and NDJSON", systemImage: "folder")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let file = result {
                    Button("Show reports in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([file.url, file.analyticsURL])
                    }
                } else {
                    Text("Local reports only").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(22).frame(minWidth: 890, minHeight: 570)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { session.launch() }
        .onDisappear { session.cancel() }
    }
}
