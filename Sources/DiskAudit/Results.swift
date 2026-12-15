import AuditCore
import SwiftUI

private func size(_ value: Int64?, signed: Bool = false) -> String {
    guard let value else { return "—" }
    if value == 0 { return "0 B" }
    let number = Double(abs(value))
    let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
    let unit = min(units.count - 1, Int(log10(number) / 3))
    let sign = value < 0 ? "−" : signed ? "+" : ""
    let text = (number / pow(1000, Double(unit))).formatted(.number.precision(.fractionLength(0...2)))
    return sign + text + " " + units[unit]
}

private struct Entry: Identifiable {
    let row: Row
    let depth: Int
    let expandable: Bool
    let fraction: Double
    var id: String { row.id }
}

struct Results: View {
    let report: Report
    @State private var expanded: Set<String> = ["containers", "library"]
    @State private var age = 30
    @State private var showIssues = false

    private func aged(_ row: Row) -> Int64? {
        switch age {
        case 7: row.older7Days
        case 90: row.older90Days
        case 180: row.older180Days
        default: row.older30Days
        }
    }

    private var visible: [Entry] {
        let children = Dictionary(grouping: report.rows) { $0.parent ?? "" }
        func visit(_ parent: String, _ depth: Int) -> [Entry] {
            let rows = (children[parent] ?? []).sorted {
                let a = $0.allocated ?? -1, b = $1.allocated ?? -1
                return a == b ? $0.label < $1.label : a > b
            }
            let largest = max(1, Double(rows.first?.allocated ?? 0))
            var entries = [Entry]()
            for row in rows {
                entries.append(Entry(row: row, depth: depth, expandable: children[row.id] != nil,
                                     fraction: Double(row.allocated ?? 0) / largest))
                if expanded.contains(row.id) { entries += visit(row.id, depth + 1) }
            }
            return entries
        }
        return visit("", 0)
    }

    var body: some View {
        let roots = report.rows.filter { $0.parent == nil }
        let denied = roots.reduce(0) { $0 + $1.counts.denied }
        let errors = roots.reduce(0) { $0 + $1.counts.otherErrors }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(report.finished.formatted(date: .abbreviated, time: .standard)).font(.headline)
                if let prior = report.previous {
                    Text("vs. \(prior.formatted(date: .abbreviated, time: .standard))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Age", selection: $age) {
                    ForEach([7, 30, 90, 180], id: \.self) { Text("\($0)+ days").tag($0) }
                }
                .frame(width: 145)
                Label("\(size(report.freeBytes)) free", systemImage: "internaldrive")
            }
            if denied + errors > 0 {
                HStack {
                    Label("\(denied) access denials and \(errors) other errors. Partial totals may be low.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    Button("Inspect errors") { showIssues = true }
                        .popover(isPresented: $showIssues) { issuePanel }
                }
            }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Location").frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(["Allocated", "Unshared", "\(age)+ days", "Change"], id: \.self) {
                        Text($0).frame(width: 98, alignment: .trailing)
                    }
                    Text("Coverage").frame(width: 90, alignment: .trailing)
                }
                .font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(12)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { entry in
                            rowView(entry)
                            Divider()
                        }
                    }
                }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            Text("Unshared estimates exclusive storage. Age uses modification dates. Change compares complete scans only.\nIndented rows are included in their parents. A dash means no measurement is available.")
                .font(.callout).lineSpacing(2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var issuePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scan errors").font(.headline)
            Text("Locations use masked identifiers. A directory may be below the display threshold.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(report.issues.indices, id: \.self) { i in
                        let issue = report.issues[i]
                        let description = String(cString: strerror(issue.errno))
                        Text("\(issue.operation) · errno \(issue.errno) · \(description) × \(issue.count)")
                            .fontWeight(.medium)
                        Text(issue.location).font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary).textSelection(.enabled)
                        Divider()
                    }
                }
            }
            if report.issuesOmitted > 0 { Text("\(report.issuesOmitted) further errors are included in counts.") }
        }.padding(18).frame(width: 510, height: 290)
    }

    private func rowView(_ entry: Entry) -> some View {
        let row = entry.row
        let incomplete = row.coverage == .partial || row.coverage == .unavailable
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                if entry.expandable {
                    Button {
                        if !expanded.insert(row.id).inserted { expanded.remove(row.id) }
                    } label: {
                        Image(systemName: expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.bold)).frame(width: 18, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Toggle \(row.label) details")
                } else { Color.clear.frame(width: 18, height: 26) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.label).fontWeight(entry.depth == 0 ? .medium : .regular)
                        .lineLimit(1).help(row.label)
                    if row.allocated != nil {
                        GeometryReader { proxy in
                            Capsule().fill(.teal).frame(width: proxy.size.width * entry.fraction)
                        }.frame(height: 3).background(.quaternary, in: Capsule())
                        .help("Allocated space relative to the largest row at this level")
                    }
                }
            }
            .padding(.leading, CGFloat(entry.depth * 12)).frame(maxWidth: .infinity, alignment: .leading)
            Text(size(row.allocated)).frame(width: 98, alignment: .trailing)
            Text(size(row.unshared)).frame(width: 98, alignment: .trailing)
            Text(size(aged(row))).frame(width: 98, alignment: .trailing)
            Text(size(row.change, signed: true)).frame(width: 98, alignment: .trailing)
            Text(row.coverage.rawValue.capitalized).font(.callout)
                .foregroundStyle(incomplete ? Color.orange : .secondary)
                .frame(width: 90, alignment: .trailing)
                .help("\(row.counts.denied) denied, \(row.counts.otherErrors) errors, \(row.counts.excluded) exclusions, \(row.counts.linksSkipped) symlinks, \(row.counts.mountsSkipped) mounts, \(row.counts.unknownPrivate) unknown private sizes")
        }.monospacedDigit().padding(.horizontal, 12).padding(.vertical, 8)
    }
}
