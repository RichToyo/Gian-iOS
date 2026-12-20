import SwiftUI
import UIKit
import GianCore

// MARK: - Attachment Loading

/// Fetches attachment bytes. Live builds download through Gian-IM
/// (`GET /v2/attachments/download`, signed with the device key); preview
/// builds draw fictional images offline.
protocol IMV2AttachmentLoading: Sendable {
    func data(for attachment: IMV2Attachment, conversationID: String) async throws -> Data
}

/// Downloads with the signed-in device's credentials.
/// `IMV2Store` does not expose attachment downloads yet, so this builds its own
/// `IMV2APIClient` from the same credentials (reported as an API request).
struct IMV2LiveAttachmentLoader: IMV2AttachmentLoading {
    let credentials: IMV2SessionCredentials

    func data(for attachment: IMV2Attachment, conversationID: String) async throws -> Data {
        let client = IMV2APIClient(credentials: credentials)
        return try await client.downloadAttachment(conversationID: conversationID, attachmentID: attachment.id).data
    }
}

/// Nothing to load (signed out).
struct IMV2UnavailableAttachmentLoader: IMV2AttachmentLoading {
    func data(for attachment: IMV2Attachment, conversationID: String) async throws -> Data {
        throw IMV2APIError.unauthorized(code: nil, message: "Not signed in.")
    }
}

extension EnvironmentValues {
    @Entry var imv2AttachmentLoader: any IMV2AttachmentLoading = IMV2UnavailableAttachmentLoader()
}

/// Keeps downloaded bytes and decoded images for the session, and writes
/// files under their own names for sharing.
@MainActor
final class IMV2AttachmentCache {
    static let shared = IMV2AttachmentCache()

    private var dataByID: [String: Data] = [:]
    private var imageByID: [String: UIImage] = [:]
    private var inFlight: [String: Task<Data, Error>] = [:]

    func cachedImage(_ attachment: IMV2Attachment) -> UIImage? {
        imageByID[attachment.id]
    }

    func data(
        for attachment: IMV2Attachment,
        conversationID: String,
        loader: any IMV2AttachmentLoading
    ) async throws -> Data {
        if let cached = dataByID[attachment.id] { return cached }
        if let running = inFlight[attachment.id] { return try await running.value }
        let task = Task { try await loader.data(for: attachment, conversationID: conversationID) }
        inFlight[attachment.id] = task
        defer { inFlight[attachment.id] = nil }
        let data = try await task.value
        dataByID[attachment.id] = data
        return data
    }

    func image(
        for attachment: IMV2Attachment,
        conversationID: String,
        loader: any IMV2AttachmentLoading
    ) async throws -> UIImage {
        if let cached = imageByID[attachment.id] { return cached }
        let data = try await data(for: attachment, conversationID: conversationID, loader: loader)
        guard let image = UIImage(data: data) else {
            throw IMV2APIError.decodingFailed("The image could not be read.")
        }
        imageByID[attachment.id] = image
        return image
    }

    /// A temporary file named like the attachment, for the share sheet.
    func fileURL(
        for attachment: IMV2Attachment,
        conversationID: String,
        loader: any IMV2AttachmentLoading
    ) async throws -> URL {
        let data = try await data(for: attachment, conversationID: conversationID, loader: loader)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gian-attachments", isDirectory: true)
            .appendingPathComponent(attachment.id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = attachment.name.isEmpty ? attachment.id : attachment.name.replacingOccurrences(of: "/", with: "-")
        let url = dir.appendingPathComponent(safeName)
        try data.write(to: url, options: .atomic)
        return url
    }
}

// MARK: - Share Sheet

struct IMV2ShareItem: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct IMV2ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Image Grid

/// Up to two image tiles side by side; the second carries "+N" for the rest.
/// Tapping a tile opens the lightbox at that image.
struct IMV2ImageGrid: View {
    let images: [IMV2Attachment]
    let conversationID: String
    var onOpen: (Int) -> Void

    var body: some View {
        let visible = IMV2ImageGridLayout.visibleCount(total: images.count)
        let overflow = IMV2ImageGridLayout.overflow(total: images.count)
        HStack(spacing: IMV2Space.md) {
            ForEach(Array(images.prefix(visible).enumerated()), id: \.element.id) { index, attachment in
                Button {
                    onOpen(index)
                } label: {
                    IMV2AttachmentImageTile(attachment: attachment, conversationID: conversationID)
                        .aspectRatio(visible == 1 ? 4.0 / 3.0 : 1.3, contentMode: .fit)
                        .frame(maxWidth: visible == 1 ? 300 : .infinity)
                        .overlay {
                            if index == visible - 1 && overflow > 0 {
                                ZStack {
                                    Color.black.opacity(0.42)
                                    Text("+\(overflow)")
                                        .font(.title.bold())
                                        .foregroundStyle(.white)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous))
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(overflow > 0 && index == visible - 1
                    ? "\(attachment.name), and \(overflow) more images"
                    : attachment.name)
                .accessibilityHint("Opens the image")
            }
            if visible == 1 { Spacer(minLength: 0) }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }
}

/// One image, loaded through the environment's loader, cropped to fill.
struct IMV2AttachmentImageTile: View {
    let attachment: IMV2Attachment
    let conversationID: String
    var contentMode: ContentMode = .fill
    var showsBorder: Bool = true
    var placeholder: Color = IMV2Color.surface2

    @Environment(\.imv2AttachmentLoader) private var loader
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Rectangle()
            .fill(placeholder)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else if failed {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(IMV2Color.label3)
                } else {
                    ProgressView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous))
            .overlay {
                if showsBorder {
                    RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous)
                        .stroke(IMV2Color.hairline, lineWidth: 0.5)
                }
            }
            .task(id: attachment.id) {
                if let cached = IMV2AttachmentCache.shared.cachedImage(attachment) {
                    image = cached
                    return
                }
                do {
                    image = try await IMV2AttachmentCache.shared.image(for: attachment, conversationID: conversationID, loader: loader)
                } catch {
                    failed = true
                }
            }
    }
}

// MARK: - File Chip

/// A file attachment: type icon, name, "Markdown · 4 KB", and a Share button
/// that downloads the file and opens the share sheet.
struct IMV2FileChip: View {
    let attachment: IMV2Attachment
    let conversationID: String

    @Environment(\.gianAccent) private var accent
    @Environment(\.imv2AttachmentLoader) private var loader
    @State private var preparing = false
    @State private var shareItem: IMV2ShareItem?
    @State private var errorText: String?

    var body: some View {
        HStack(spacing: IMV2Space.gap) {
            Image(systemName: IMV2AttachmentKind.symbol(for: attachment))
                .font(.title3)
                .foregroundStyle(IMV2Color.onAccent)
                .frame(width: 36, height: 36)
                .background(IMV2Color.avatarTint(for: attachment.name), in: RoundedRectangle(cornerRadius: IMV2Radius.medium, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.name.isEmpty ? "Attachment" : attachment.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(IMV2Color.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(errorText ?? IMV2AttachmentKind.detail(for: attachment))
                    .font(.caption)
                    .foregroundStyle(errorText == nil ? IMV2Color.label3 : IMV2Color.badge)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)

            Button {
                share()
            } label: {
                Group {
                    if preparing {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body.weight(.medium))
                            .foregroundStyle(IMV2Color.label2)
                    }
                }
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(preparing)
            .accessibilityLabel("Share \(attachment.name)")
        }
        .padding(10)
        .frame(maxWidth: 420, alignment: .leading)
        .background(IMV2Color.surface, in: RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous)
                .stroke(IMV2Color.hairline2, lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: IMV2Radius.card, style: .continuous))
        .onTapGesture { share() }
        .accessibilityElement(children: .combine)
        .sheet(item: $shareItem) { item in
            IMV2ShareSheet(items: item.items)
                .presentationDetents([.medium, .large])
        }
    }

    private func share() {
        guard !preparing else { return }
        preparing = true
        errorText = nil
        Task {
            defer { preparing = false }
            do {
                let url = try await IMV2AttachmentCache.shared.fileURL(for: attachment, conversationID: conversationID, loader: loader)
                shareItem = IMV2ShareItem(items: [url])
            } catch {
                errorText = "Couldn't download"
            }
        }
    }
}

// MARK: - Lightbox

/// Which image of which message the lightbox shows. Transient: closed on
/// fold, unfold and rotation like other sheets.
struct IMV2LightboxState: Identifiable, Equatable {
    let conversationID: String
    let messageID: String
    var index: Int

    var id: String { "\(conversationID)|\(messageID)" }
}

/// Full-screen black image viewer: swipe between a message's images, Close,
/// Share and Save in the bar (the Duo's rail), sender and position below.
struct IMV2LightboxView: View {
    let store: IMV2Store
    let state: IMV2LightboxState
    var onClose: () -> Void

    @Environment(\.imv2AttachmentLoader) private var loader
    @Environment(\.imv2ReferenceDate) private var referenceDate
    @State private var index: Int = 0
    @State private var shareItem: IMV2ShareItem?
    @State private var savedNotice: String?

    private var message: IMV2Message? {
        if let main = store.messagesByConversation[state.conversationID]?.first(where: { $0.id == state.messageID }) {
            return main
        }
        for replies in store.threadMessagesByRoot.values {
            if let reply = replies.first(where: { $0.id == state.messageID }) { return reply }
        }
        return nil
    }

    private var images: [IMV2Attachment] {
        (message?.attachments ?? []).filter(IMV2AttachmentKind.isImage)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomLeading) {
                Color.black.ignoresSafeArea()

                TabView(selection: $index) {
                    ForEach(Array(images.enumerated()), id: \.element.id) { offset, attachment in
                        IMV2AttachmentImageTile(
                            attachment: attachment,
                            conversationID: state.conversationID,
                            contentMode: .fit,
                            showsBorder: false,
                            placeholder: .black
                        )
                        .tag(offset)
                        .accessibilityLabel(attachment.name)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                caption
                    .padding(IMV2Space.margin)
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark", action: onClose)
                        .accessibilityIdentifier("lightbox.close")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Share", systemImage: "square.and.arrow.up") { shareCurrent() }
                    Button("Save", systemImage: "square.and.arrow.down") { saveCurrent() }
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { index = min(max(0, state.index), max(0, images.count - 1)) }
        .sheet(item: $shareItem) { item in
            IMV2ShareSheet(items: item.items)
                .presentationDetents([.medium, .large])
        }
        .accessibilityIdentifier("lightbox")
    }

    @ViewBuilder
    private var caption: some View {
        if let message, images.indices.contains(index) {
            let sender = store.membersByID[message.sender.id]
            HStack(spacing: IMV2Space.gap) {
                IMV2MemberAvatar(member: sender, fallbackName: message.sender.id, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sender?.displayName ?? message.sender.id)
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                    Text("\(images[index].name) · \(index + 1) of \(images.count) · \(IMV2TimeFormat.dayAndTime(message.createdAt, now: referenceDate ?? Date()))")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    if let savedNotice {
                        Text(savedNotice)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func currentAttachment() -> IMV2Attachment? {
        images.indices.contains(index) ? images[index] : nil
    }

    private func shareCurrent() {
        guard let attachment = currentAttachment() else { return }
        Task {
            if let url = try? await IMV2AttachmentCache.shared.fileURL(for: attachment, conversationID: state.conversationID, loader: loader) {
                shareItem = IMV2ShareItem(items: [url])
            }
        }
    }

    private func saveCurrent() {
        guard let attachment = currentAttachment() else { return }
        Task {
            guard let image = try? await IMV2AttachmentCache.shared.image(for: attachment, conversationID: state.conversationID, loader: loader) else {
                savedNotice = "Couldn't load the image"
                return
            }
            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            savedNotice = "Saved to Photos"
        }
    }
}
