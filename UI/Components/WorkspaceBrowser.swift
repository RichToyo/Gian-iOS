import SwiftUI
import GianCore

/// The conversation's workspace, read-only: folders open in place, files in
/// the file viewer. Hidden entries and node_modules aren't listed (the Host's
/// rules); a folder shows 200 entries at a time.
struct WorkspaceBrowserSheet: View {
    let browse: (String, String?) async -> WorkspaceListingResponse
    let open: (String) async -> FileReferencePreviewResponse
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            WorkspaceFolderView(directory: "", title: "Files", browse: browse, open: open)
        }
        // Every level (folders, the file viewer) can close the whole sheet.
        .environment(\.closeWorkspaceBrowser, onClose)
    }
}

private struct CloseWorkspaceBrowserKey: EnvironmentKey {
    static var defaultValue: (() -> Void)? { nil }
}

extension EnvironmentValues {
    var closeWorkspaceBrowser: (() -> Void)? {
        get { self[CloseWorkspaceBrowserKey.self] }
        set { self[CloseWorkspaceBrowserKey.self] = newValue }
    }
}

/// Done on every level of the Files sheet.
struct CloseWorkspaceBrowserItem: ToolbarContent {
    let close: (() -> Void)?

    var body: some ToolbarContent {
        if let close {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", action: close)
            }
        }
    }
}

struct WorkspaceFolderView: View {
    let directory: String
    let title: String
    let browse: (String, String?) async -> WorkspaceListingResponse
    let open: (String) async -> FileReferencePreviewResponse

    @State private var entries: [WorkspaceEntry] = []
    @State private var hasMore = false
    @State private var failure: String?
    @State private var loading = true
    @State private var unsupported = false
    @Environment(\.closeWorkspaceBrowser) private var close

    var body: some View {
        List {
            ForEach(entries) { entry in
                if entry.isDirectory {
                    NavigationLink {
                        WorkspaceFolderView(directory: entry.reference, title: entry.name, browse: browse, open: open)
                    } label: {
                        Label(entry.name, systemImage: "folder")
                    }
                } else {
                    NavigationLink {
                        FilePreviewScreen(reference: entry.reference, load: open)
                    } label: {
                        Label(entry.name, systemImage: Self.icon(for: entry.name))
                    }
                }
            }
            if hasMore {
                Button("Show more") { Task { await load(after: entries.last?.name) } }
                    .foregroundStyle(GianTheme.Colors.tint)
            }
        }
        .listStyle(.plain)
        .overlay { stateView }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { CloseWorkspaceBrowserItem(close: close) }
        .task { if entries.isEmpty { await load(after: nil) } }
        .refreshable { await load(after: nil) }
        .accessibilityIdentifier("workspace-folder")
    }

    @ViewBuilder
    private var stateView: some View {
        if entries.isEmpty {
            if loading {
                ProgressView()
            } else if unsupported {
                ContentUnavailableView("Files can't be browsed here", systemImage: "folder.badge.questionmark",
                                       description: Text("This Host doesn't share files with this device."))
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn't open this folder", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try Again") { Task { await load(after: nil) } }
                }
            } else {
                ContentUnavailableView("Empty folder", systemImage: "folder")
            }
        }
    }

    private func load(after: String?) async {
        loading = true
        defer { loading = false }
        switch await browse(directory, after) {
        case .entries(let page, let more):
            entries = after == nil ? page : entries + page
            hasMore = more
            failure = nil
        case .failed(let message):
            if after == nil { entries = [] }
            failure = message
        case .unsupported:
            unsupported = true
        }
    }

    static func icon(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "swift", "ts", "tsx", "js", "jsx", "py", "go", "rs", "java", "kt", "c", "h", "cpp", "m", "rb", "sh": "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "rtf": "doc.text"
        case "json", "yaml", "yml", "toml", "plist", "xml": "curlybraces"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": "photo"
        case "pdf": "doc.richtext"
        default: "doc"
        }
    }
}
