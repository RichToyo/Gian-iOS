import SwiftUI
import GianCore

/// The conversation's repository changes, read-only: everything not yet
/// committed, or what the last turn changed; a file opens its diff.
struct ChangesSheet: View {
    let read: (ChangeScope) async -> ChangesResponse
    let diff: (ChangedFile, ChangeScope) async -> FileDiffResponse
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            ChangesListView(read: read, diff: diff)
        }
        .environment(\.closeWorkspaceBrowser, onClose)
    }
}

struct ChangesListView: View {
    let read: (ChangeScope) async -> ChangesResponse
    let diff: (ChangedFile, ChangeScope) async -> FileDiffResponse

    @State private var changeScope: ChangeScope = .uncommitted
    @State private var files: [ChangedFile] = []
    @State private var loaded: ChangeScope?
    @State private var loading = true
    @State private var failure: String?
    @State private var unsupported = false
    @Environment(\.closeWorkspaceBrowser) private var close

    var body: some View {
        List {
            Section {
                ForEach(files) { file in
                    NavigationLink {
                        DiffScreen(file: file, changeScope: changeScope, load: diff)
                    } label: {
                        ChangedFileRow(file: file)
                    }
                }
            } header: {
                Picker("Changes", selection: $changeScope) {
                    Text("Uncommitted").tag(ChangeScope.uncommitted)
                    Text("Last turn").tag(ChangeScope.lastTurn)
                }
                .pickerStyle(.segmented)
                .textCase(nil)
                .padding(.vertical, 6)
            } footer: {
                if !files.isEmpty { Text(summary).font(GianTheme.Typography.caption) }
            }
        }
        .listStyle(.plain)
        .overlay { stateView }
        .navigationTitle("Changes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { CloseWorkspaceBrowserItem(close: close) }
        .task(id: changeScope) { await load() }
        .refreshable { await load() }
        .accessibilityIdentifier("changes-list")
    }

    private var summary: String {
        let added = files.reduce(0) { $0 + $1.added }
        let removed = files.reduce(0) { $0 + $1.removed }
        return "\(files.count) \(files.count == 1 ? "file" : "files") · +\(added) −\(removed)"
    }

    @ViewBuilder
    private var stateView: some View {
        if files.isEmpty {
            if loading {
                ProgressView()
            } else if unsupported {
                ContentUnavailableView("Changes can't be shown here", systemImage: "plusminus",
                                       description: Text("This Host doesn't show this conversation's changes to this device. Updating Gian on the Host adds it."))
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn't read the changes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                ContentUnavailableView(changeScope == .lastTurn ? "The last turn changed no files" : "No uncommitted changes",
                                       systemImage: "checkmark.circle")
            }
        }
    }

    private func load() async {
        let requested = changeScope
        if loaded != requested { files = [] }
        loading = true
        defer { loading = false }
        let result = await read(requested)
        guard requested == changeScope else { return }
        loaded = requested
        switch result {
        case .files(let list):
            files = list.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            failure = nil
        case .failed(let message):
            files = []
            failure = message
        case .unsupported:
            unsupported = true
        }
    }
}

struct ChangedFileRow: View {
    let file: ChangedFile

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 22)
                .accessibilityLabel(kindLabel)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(GianTheme.Typography.body)
                    .foregroundStyle(GianTheme.Colors.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !folder.isEmpty {
                    Text(folder)
                        .font(GianTheme.Typography.caption)
                        .foregroundStyle(GianTheme.Colors.secondaryLabel)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            if file.added > 0 || file.removed > 0 {
                HStack(spacing: 4) {
                    if file.added > 0 { Text("+\(file.added)").foregroundStyle(DiffColors.added) }
                    if file.removed > 0 { Text("−\(file.removed)").foregroundStyle(DiffColors.removed) }
                }
                .font(.caption.monospacedDigit().weight(.medium))
                .accessibilityLabel("\(file.added) added, \(file.removed) removed")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: String { (file.path as NSString).lastPathComponent }
    private var folder: String { (file.path as NSString).deletingLastPathComponent }

    private var icon: String {
        switch file.kind {
        case .created: "plus.square"
        case .updated: "pencil.line"
        case .deleted: "minus.square"
        case .renamed: "arrow.right.square"
        }
    }

    private var tint: Color {
        switch file.kind {
        case .created: DiffColors.added
        case .deleted: DiffColors.removed
        case .updated, .renamed: GianTheme.Colors.secondaryLabel
        }
    }

    private var kindLabel: String {
        switch file.kind {
        case .created: "Added"
        case .updated: "Changed"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        }
    }
}

enum DiffColors {
    static let added = Color(light: 0x1A7F37, dark: 0x3FB950)
    static let removed = Color(light: 0xCF222E, dark: 0xF85149)
    static let addedBackground = Color(light: 0xDAFBE1, dark: 0x12261E)
    static let removedBackground = Color(light: 0xFFEBE9, dark: 0x2D1215)
}

/// One file's unified diff: added lines green, removed red, hunk headers
/// dimmed; Git's own header lines are left out. Long lines scroll sideways.
struct DiffScreen: View {
    let file: ChangedFile
    let changeScope: ChangeScope
    let load: (ChangedFile, ChangeScope) async -> FileDiffResponse

    @State private var lines: [DiffLine]?
    @State private var failure: String?
    @Environment(\.closeWorkspaceBrowser) private var close

    var body: some View {
        Group {
            if let lines, !lines.isEmpty {
                GeometryReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        // At least as wide as the screen, so short lines' colour
                        // reaches the edge like the longest one's.
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(lines) { line in
                                DiffLineView(line: line)
                            }
                        }
                        .padding(.vertical, 8)
                        .frame(minWidth: proxy.size.width, alignment: .leading)
                    }
                }
                .accessibilityIdentifier("diff-lines")
            } else if lines != nil {
                ContentUnavailableView("No text changes", systemImage: "doc",
                                       description: Text("A binary file, or only its mode changed."))
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn't read this diff", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { Task { await reload() } }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle((file.path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { CloseWorkspaceBrowserItem(close: close) }
        .task { if lines == nil { await reload() } }
    }

    private func reload() async {
        failure = nil
        switch await load(file, changeScope) {
        case .diff(let text): lines = DiffLine.parse(text)
        case .failed(let message): failure = message
        case .unsupported: failure = "This Host doesn't show this conversation's changes to this device."
        }
    }
}

struct DiffLine: Identifiable, Equatable {
    enum Kind: Equatable { case context, added, removed, hunk }
    let id: Int
    let kind: Kind
    let text: String

    /// Unified diff text → display lines (without `diff --git`, `index`,
    /// `---`/`+++` and other Git headers before the first hunk of a file).
    static func parse(_ diff: String) -> [DiffLine] {
        var result: [DiffLine] = []
        var inHunk = false
        for raw in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("diff --git ") { inHunk = false; continue }
            if line.hasPrefix("@@") {
                inHunk = true
                result.append(DiffLine(id: result.count, kind: .hunk, text: line))
                continue
            }
            guard inHunk else { continue }
            if line.hasPrefix("\\") { continue } // "\ No newline at end of file"
            let kind: Kind = line.hasPrefix("+") ? .added : line.hasPrefix("-") ? .removed : .context
            result.append(DiffLine(id: result.count, kind: kind, text: line))
        }
        // The split leaves an empty last line after the final newline.
        if let last = result.last, last.kind == .context, last.text.isEmpty { result.removeLast() }
        return result
    }
}

private struct DiffLineView: View {
    let line: DiffLine

    var body: some View {
        Text(line.text.isEmpty ? " " : line.text)
            .font(.system(.footnote, design: .monospaced))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .padding(.vertical, line.kind == .hunk ? 4 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
    }

    private var foreground: Color {
        switch line.kind {
        case .hunk: GianTheme.Colors.secondaryLabel
        case .added, .removed, .context: GianTheme.Colors.label
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: DiffColors.addedBackground
        case .removed: DiffColors.removedBackground
        case .hunk: GianTheme.Colors.secondaryLabel.opacity(0.08)
        case .context: .clear
        }
    }
}
