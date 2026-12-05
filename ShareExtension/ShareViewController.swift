import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share to Gian: text, a link or up to four images become a new chat's
/// draft the next time Gian opens (the extension can't reach the Host
/// itself; the app holds the keys and the connection).
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }
        model.cancel = { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { await model.load(items) }
    }
}

@MainActor @Observable
final class ShareModel {
    enum Phase: Equatable { case loading, ready, saved, failed(String) }

    var text = ""
    var images: [SharedFile] = []
    var phase: Phase = .loading
    @ObservationIgnored var finish: () -> Void = {}
    @ObservationIgnored var cancel: () -> Void = {}

    func load(_ items: [NSExtensionItem]) async {
        var texts: [String] = []
        for item in items {
            if let typed = item.attributedContentText?.string, !typed.isEmpty { texts.append(typed) }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier), images.count < SharedInbox.maxFiles {
                    if let image = await Self.image(from: provider, index: images.count) { images.append(image) }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                          let url = await Self.loadURL(provider), !url.isFileURL {
                    texts.append(url.absoluteString)
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let string = await Self.loadText(provider) {
                    texts.append(string)
                }
            }
        }
        // A page shared with its title and link gives both; keep each once.
        var seen = Set<String>()
        text = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: "\n\n")
        phase = .ready
    }

    var canSave: Bool { phase == .ready && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty) }

    func save() {
        do {
            try SharedInbox().add(text: text, files: images)
            phase = .saved
        } catch {
            phase = .failed("Gian couldn't keep this. Try again, or open Gian and paste it.")
        }
    }

    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { string, _ in continuation.resume(returning: string) }
        }
    }

    private static func image(from provider: NSItemProvider, index: Int) async -> SharedFile? {
        let type = provider.registeredContentTypes.first { $0.conforms(to: .image) } ?? .image
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: type) { data, _ in continuation.resume(returning: data) }
        }
        guard let data, let prepared = PickedImage.prepare(data, type: type) else { return nil }
        let base = provider.suggestedName.flatMap { ($0 as NSString).deletingPathExtension.isEmpty ? nil : ($0 as NSString).deletingPathExtension }
            ?? "Shared \(PickedImage.stamp.string(from: .now))\(index > 0 ? " \(index + 1)" : "")"
        return SharedFile(name: base + "." + prepared.fileExtension, mime: prepared.mime, data: prepared.data)
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Send to Gian")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if model.phase != .saved { Button("Cancel", action: model.cancel) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if model.phase == .saved {
                            Button("Done", action: model.finish)
                        } else {
                            Button("Save") { model.save() }.disabled(!model.canSave)
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
        case .saved:
            ContentUnavailableView("Saved for Gian", systemImage: "checkmark.circle",
                                   description: Text("Open Gian: it starts a new chat with this. Choose the Agent and send."))
        case .ready, .failed:
            Form {
                Section {
                    TextField("Message", text: $model.text, axis: .vertical)
                        .lineLimit(3...12)
                }
                if !model.images.isEmpty {
                    Section("\(model.images.count) \(model.images.count == 1 ? "image" : "images")") {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(Array(model.images.enumerated()), id: \.offset) { _, image in
                                    if let preview = UIImage(data: image.data) {
                                        Image(uiImage: preview)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            }
                        }
                    }
                }
                if case .failed(let message) = model.phase {
                    Text(message).foregroundStyle(.red)
                }
            }
        }
    }
}
