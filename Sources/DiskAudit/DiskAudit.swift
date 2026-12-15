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
    @StateObject private var queue = ScanQueue()

    var body: some View {
        DashboardContent(queue: queue)
            .onAppear {
                queue.start(LaunchPlan(arguments: Array(CommandLine.arguments.dropFirst()))) {
                    NSApplication.shared.terminate(nil)
                }
            }
            .onDisappear { queue.close() }
    }
}

struct DashboardContent: View {
    @ObservedObject var queue: ScanQueue
    private var result: ResultFile? { queue.results[queue.selection] }
    private var position: Int? { queue.pending.firstIndex(of: queue.selection) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Scope", selection: $queue.selection) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 345)
                Spacer()
                if !queue.oneShot { scanAction }
            }
            Text(queue.selection.detail).foregroundStyle(.secondary)
            if let active = queue.active {
                queuePanel(active)
            }
            if !queue.message.isEmpty {
                Label(queue.message, systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if let file = result {
                Results(report: file.report).id(queue.selection)
            } else {
                emptyState
            }
            HStack {
                if result != nil && (queue.active == queue.selection || position != nil) {
                    Label("Showing the last saved report", systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                } else {
                    Label("Private reports · JSON and NDJSON", systemImage: "folder")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let file = result {
                    Button("Show reports in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([file.url, file.analyticsURL])
                    }
                }
            }.font(.callout)
        }
        .padding(22).frame(minWidth: 890, minHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var scanAction: some View {
        if let position {
            if position > 0 {
                Button("Run next") { queue.moveNext(queue.selection) }
                    .keyboardShortcut("r", modifiers: .command)
                    .buttonStyle(.borderedProminent)
            }
            Button("Remove from queue") { queue.remove(queue.selection) }
        } else {
            let title = queue.active == nil ? (result == nil ? "Scan" : "Scan again")
                : queue.active == queue.selection ? "Queue again" : "Queue scan"
            Button { queue.enqueue(queue.selection) } label: {
                Label(title, systemImage: queue.active == nil ? "chart.bar.xaxis" : "plus")
                    .frame(minWidth: 100)
            }
            .controlSize(.large).buttonStyle(.borderedProminent)
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private func queuePanel(_ active: Scope) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(active.title).fontWeight(.semibold)
                Text(queue.stopping ? "Canceling…" : queue.activity)
                    .lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button(queue.pending.isEmpty ? "Cancel" : "Cancel current") { queue.cancelCurrent() }
                    .keyboardShortcut(.cancelAction).disabled(queue.stopping)
                if !queue.pending.isEmpty {
                    Button("Cancel all") { queue.cancelAll() }
                }
            }
            if !queue.pending.isEmpty {
                Divider()
                HStack(spacing: 12) {
                    Text("Up next").foregroundStyle(.secondary)
                    ForEach(Array(queue.pending.enumerated()), id: \.element) { index, scope in
                        HStack(spacing: 6) {
                            Button("\(index + 1). \(scope.title)") { queue.selection = scope }
                                .buttonStyle(.plain).help("View \(scope.title)")
                            if !queue.oneShot {
                                if index > 0 {
                                    Button { queue.moveNext(scope) } label: {
                                        Image(systemName: "arrow.left.to.line")
                                    }
                                    .help("Run \(scope.title) next")
                                    .accessibilityLabel("Run \(scope.title) next")
                                }
                                Button { queue.remove(scope) } label: {
                                    Image(systemName: "xmark")
                                }
                                .help("Remove \(scope.title) from queue")
                                .accessibilityLabel("Remove \(scope.title) from queue")
                            }
                        }
                        .buttonStyle(.borderless).padding(.vertical, 5).padding(.horizontal, 9)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    }
                }.font(.callout)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
    }

    private var emptyState: some View {
        VStack(spacing: 15) {
            Image(systemName: "internaldrive").font(.system(size: 46)).foregroundStyle(.teal)
            Group {
                if queue.active == queue.selection {
                    Text(queue.stopping ? "Canceling scan" : "Measuring disk usage")
                } else if let position {
                    Text("Queued · Position \(position + 1)")
                } else {
                    Text("No saved \(queue.selection.title.lowercased()) report")
                }
            }.font(.title2.weight(.semibold))
            Text("Only file metadata is measured. Reports contain totals and masked folder identifiers.\nSymbolic links and other volumes are skipped.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).lineSpacing(4)
            if queue.selection != .caches {
                Label("For protected folders, add DiskAudit in System Settings → Privacy & Security → Full Disk Access, then reopen it.", systemImage: "lock.shield")
                    .foregroundStyle(.secondary).font(.callout).frame(width: 470)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
    }
}
