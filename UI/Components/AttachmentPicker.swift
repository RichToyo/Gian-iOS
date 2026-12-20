import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import GianCore

/// Native attachment acquisition for the composer: Photos picker and file
/// importer. File URLs are opened with security-scoped access; bytes go
/// straight into `.addDraftAttachment` — the UI never persists or transports
/// them itself. Thumbnails are captured in a UI-local cache for display only.
struct AttachmentPickerButton: View {
    /// UI-local thumbnails, keyed by the attachment id returned after add.
    /// Because the add action assigns the id inside the core, thumbnails are
    /// keyed by content hash here and resolved by the composer mapper.
    var onPicked: (AttachmentDraftInput, Image?) -> Void

    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var fileImporterPresented = false

    var body: some View {
        Menu {
            PhotosPicker(
                selection: $photoSelection,
                maxSelectionCount: 10,
                matching: .images,
                photoLibrary: .shared()
            ) {
                Label("Photo library", systemImage: "photo")
            }
            Button {
                fileImporterPresented = true
            } label: {
                Label("Files", systemImage: "folder")
            }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .foregroundStyle(GianTheme.Colors.label)
                .gianHitTarget()
        }
        .accessibilityLabel("Add attachment")
        .task(id: photoSelection) {
            await loadPhotos()
        }
        .fileImporter(
            isPresented: $fileImporterPresented,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls.prefix(10) { loadFile(url) }
            case .failure:
                break
            }
        }
    }

    private func loadPhotos() async {
        let selection = photoSelection
        guard !selection.isEmpty else { return }
        defer { photoSelection = [] }
        for (input, thumbnail) in await Self.load(photos: selection) {
            onPicked(input, thumbnail)
        }
    }

    private func loadFile(_ url: URL) {
        if let picked = Self.load(fileURL: url) {
            onPicked(picked.0, picked.1)
        }
    }
}

// MARK: - Shared Loading (also used by the IM v2 composer)

extension AttachmentPickerButton {
    /// Reads picked library photos as readable images (HEIC becomes JPEG,
    /// huge images are scaled down) named "Photo <date> <n>.<ext>".
    @MainActor
    static func load(photos selection: [PhotosPickerItem]) async -> [(AttachmentDraftInput, Image?)] {
        let stamp = PickedImage.stamp.string(from: Date())
        var result: [(AttachmentDraftInput, Image?)] = []
        for (index, item) in selection.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = PickedImage.prepare(data, type: item.supportedContentTypes.first) else { continue }
            // Not `itemIdentifier`: that is the library's asset ID ("UUID/L0/001"),
            // and its "/" made every library photo an unsafe filename.
            let number = selection.count > 1 ? " \(index + 1)" : ""
            let filename = "Photo \(stamp)\(number).\(image.fileExtension)"
            let thumbnail = UIImage(data: image.data).map { Image(uiImage: $0) }
            result.append((AttachmentDraftInput(filename: filename, mime: image.mime, bytes: image.data), thumbnail))
        }
        return result
    }

    /// Reads a file from the Files picker with security-scoped access.
    static func load(fileURL url: URL) -> (AttachmentDraftInput, Image?)? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true, let image = PickedImage.prepare(data, type: type) {
            let name = image.data == data ? url.lastPathComponent
                : url.deletingPathExtension().lastPathComponent + "." + image.fileExtension
            return (AttachmentDraftInput(filename: name, mime: image.mime, bytes: image.data),
                    UIImage(data: image.data).map { Image(uiImage: $0) })
        }
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        return (AttachmentDraftInput(filename: url.lastPathComponent, mime: mime, bytes: data), nil)
    }
}

#Preview("Attachment picker") {
    AttachmentPickerButton { _, _ in }
        .padding()
}
