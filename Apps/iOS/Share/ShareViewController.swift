import os
import PerchKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Add to Perch" in the share sheet, in two modes.
///
/// - Clip (the default for links, pages and pictures): the share, a note and Work or Personal go to the outbox
///   in the App Group, then up to the Relay in a background upload that finishes after the sheet closes. The
///   Relay writes the card in the notebook's Clips folder. Without a token or a Relay address yet, the clip
///   waits in the outbox and the app sends it later.
/// - Task: the text is saved to the inbox, and Perch makes it a task the next time it runs.
///
/// The sheet closes only once what was shared is kept. If it can't be kept, it says why and stays open.
/// Pictures are read from files and made small enough to keep while the sheet is open, so a 48 MP photo
/// never has to be decoded whole inside the extension's memory limit.
final class ShareViewController: UIViewController {
    /// Kept while the extension runs, so its session's events reach the outbox if the uploads finish first.
    private var upload: ClipBackgroundUpload?
    /// Where pictures are copied from the sharing app, until they are prepared.
    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("PerchShare-\(UUID().uuidString)", isDirectory: true)

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareForm(
            load: { [weak self] in await self?.sharedItems() ?? SharedItems() },
            addTask: { [weak self] text in
                guard let self else { return nil }
                if let problem = saveTask(text) { return problem }
                finish()
                return nil
            },
            saveClip: { [weak self] items, note, area in
                guard let self else { return nil }
                if let problem = await saveClip(items, note: note, area: area) { return problem }
                finish()
                return nil
            },
            cancel: { [weak self] in self?.finish() }
        ))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func finish() {
        try? FileManager.default.removeItem(at: scratch)
        extensionContext?.completeRequest(returningItems: nil)
    }

    // MARK: Reading the share

    private func sharedItems() async -> SharedItems {
        var items = SharedItems()
        var pictures: [(file: URL, fileExtension: String)] = []
        let attachments = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        for provider in attachments {
            #if DEBUG
            // What each app puts on the share sheet (the Threads app's is not known yet). Debug builds only.
            ShareLog.log.debug("shared item types: \(provider.registeredTypeIdentifiers.joined(separator: ", "), privacy: .public)")
            #endif
            if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier),
               let item = try? await provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) as? NSDictionary,
               let results = item[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any] {
                // Safari's preprocessing (ClipPreprocessor.js): the page as the person sees it.
                items.page = ClipEnvelope.Page(javaScriptResults: results)
                items.pageHTML = ClipEnvelope.pageHTML(javaScriptResults: results)
                if let address = results["url"] as? String, let url = URL(string: address), Self.isWeb(url) { items.pageURL = url }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                items.pictures += 1
                if let picture = await picture(from: provider) { pictures.append(picture) }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                if Self.isWeb(url) { items.urls.append(url) }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                items.texts.append(text)
            }
        }
        // One at a time, off the main thread, each file deleted once it is done: HEIC and the like become a
        // JPEG of at most 4096 pixels, read straight from the file by ImageIO.
        let prepared = await Task.detached(priority: .userInitiated) { () -> [ClipMediaFile] in
            var media: [ClipMediaFile] = []
            for picture in pictures {
                if case let .success(file) = ClipMediaFile.prepareShared(fileAt: picture.file, fileExtension: picture.fileExtension) { media.append(file) }
                try? FileManager.default.removeItem(at: picture.file)
            }
            return media
        }.value
        items.media = prepared
        return items
    }

    private static func isWeb(_ url: URL) -> Bool {
        url.scheme == "http" || url.scheme == "https"
    }

    /// A shared picture copied to a file here, in whatever form the sharing app offered it. Nothing is held in
    /// memory that a file can hold instead.
    private func picture(from provider: NSItemProvider) async -> (file: URL, fileExtension: String)? {
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let type = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first { $0.conforms(to: .image) } ?? .image
        let scratch = scratch
        let copied: URL? = await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                // The file is only there until this returns, so it is copied now.
                guard let url else { return continuation.resume(returning: nil) }
                let fileExtension = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "jpg") : url.pathExtension
                let target = scratch.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
                continuation.resume(returning: (try? FileManager.default.copyItem(at: url, to: target)) == nil ? nil : target)
            }
        }
        if let copied { return (copied, copied.pathExtension) }
        // Some apps offer only a picture object, not a file.
        guard let item = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) else { return nil }
        let data: Data?
        var fileExtension = type.preferredFilenameExtension ?? "jpg"
        if let url = item as? URL, url.isFileURL {
            data = try? Data(contentsOf: url, options: .mappedIfSafe)
            if !url.pathExtension.isEmpty { fileExtension = url.pathExtension }
        } else if let bytes = item as? Data {
            data = bytes
        } else if let image = item as? UIImage {
            data = image.jpegData(compressionQuality: 0.9)
            fileExtension = "jpg"
        } else {
            data = nil
        }
        guard let data, !data.isEmpty else { return nil }
        let target = scratch.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
        guard (try? data.write(to: target)) != nil else { return nil }
        return (target, fileExtension)
    }

    // MARK: Saving

    /// Nil once the task text is in the inbox, else why it isn't.
    private func saveTask(_ text: String) -> String? {
        guard let inbox = SharedStore.inboxURL else { return "Perch can't reach its shared folder on this iPhone." }
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try text.write(to: inbox.appendingPathComponent(UUID().uuidString + ".txt"), atomically: true, encoding: .utf8)
            return nil
        } catch {
            return "Couldn't keep the task on this iPhone: \(error.localizedDescription)"
        }
    }

    /// Nil once the clip is in the outbox (and, with a token, on its way), else why it isn't.
    private func saveClip(_ items: SharedItems, note: String, area: ClipEnvelope.Area) async -> String? {
        PhoneClips.area = area
        guard let outbox = PhoneClips.outbox else { return "Perch can't reach its shared folder on this iPhone." }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = ClipEnvelope(
            url: items.clipURL?.absoluteString, text: items.clipText, note: trimmedNote.isEmpty ? nil : trimmedNote,
            area: area, savedAt: ClipEnvelope.timestamp(Date()), savedFrom: .iphoneShare, page: items.page
        ).limited()
        let media = items.media
        let pageHTML = items.pageHTML
        let kept = await Task.detached(priority: .userInitiated) { () -> Result<ClipOutbox.Entry, Error> in
            Result { try outbox.add(envelope, media: media, pageHTML: pageHTML) }
        }.value
        let entry: ClipOutbox.Entry
        switch kept {
        case let .success(added): entry = added
        case let .failure(error as ClipOutbox.AddError): return error.errorDescription
        case let .failure(error): return "Couldn't keep the clip on this iPhone: \(error.localizedDescription)"
        }
        // Kept. Without an address or token yet, the app sends it later.
        guard let uploader = PhoneClips.uploader() else { return nil }
        let upload = ClipBackgroundUpload(
            outbox: outbox,
            identifier: ClipBackgroundUpload.newIdentifier(prefix: Bundle.main.bundleIdentifier ?? "perch"),
            sharedContainer: SharedStore.groupID
        )
        upload.submit(entry, with: uploader)
        // Every part is handed over: the session finishes them, then lets go of itself and this delegate.
        upload.finishSubmitting()
        self.upload = upload
        return nil
    }
}

#if DEBUG
enum ShareLog {
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "perch.share", category: "share")
}
#endif

/// What came in the share, gathered from every item.
struct SharedItems {
    var urls: [URL] = []
    var texts: [String] = []
    var page: ClipEnvelope.Page?
    /// The page's own address, from Safari's preprocessing.
    var pageURL: URL?
    /// The page's HTML as Safari has it, for the Relay to read when the site refuses it. Kept in the outbox
    /// as a file beside the clip, never in its JSON.
    var pageHTML: String?
    /// Pictures shared, and those ready to send. A picture that couldn't be read, or is over 50 MB as it
    /// must go, is in the first count only.
    var pictures = 0
    var media: [ClipMediaFile] = []

    /// Links, pages and pictures default to a clip; plain text to a task. Some apps share a post's link only
    /// inside its text, so a web address found in the text counts as a link too.
    var suitsClip: Bool { clipURL != nil || page != nil || pictures > 0 }
    /// What the Relay takes: a web address, text or a picture. A note or a page title alone is not a clip.
    var canBeClip: Bool { clipURL != nil || clipText != nil || !media.isEmpty }
    var leftOutPictures: Int { pictures - media.count }

    var clipURL: URL? { pageURL ?? urls.first ?? linkInText }

    /// The first web address in the shared text.
    var linkInText: URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: range) {
                if let url = match.url, url.scheme == "http" || url.scheme == "https" { return url }
            }
        }
        return nil
    }

    /// Shared text, less any that is only the link again.
    var clipText: String? {
        let address = clipURL?.absoluteString
        let kept = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0 != address }
        return kept.isEmpty ? nil : kept.joined(separator: "\n\n")
    }

    /// What the Task mode starts with, as the share sheet always gave it: the links, then the text.
    var taskText: String {
        ((pageURL.map { [$0] } ?? urls).map(\.absoluteString) + texts).joined(separator: "\n")
    }

    var title: String? { page?.og?["og:title"] ?? page?.title }
}

private struct ShareForm: View {
    enum Mode: Hashable { case clip, task }

    let load: () async -> SharedItems
    /// Each returns nil when it kept the share (and the sheet closes), else why it couldn't.
    let addTask: (String) -> String?
    let saveClip: (SharedItems, String, ClipEnvelope.Area) async -> String?
    let cancel: () -> Void

    @State private var items = SharedItems()
    @State private var loaded = false
    @State private var mode = Mode.clip
    @State private var text = ""
    @State private var note = ""
    @State private var area = PhoneClips.area
    @State private var canSend = true
    @State private var saving = false
    /// Why the last Save or Add didn't keep the share. The sheet stays open with it.
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Save as", selection: $mode) {
                        Text("Clip").tag(Mode.clip)
                        Text("Task").tag(Mode.task)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
                switch mode {
                case .clip: clipSections
                case .task: taskSection
                }
            }
            .navigationTitle("Add to Perch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    switch mode {
                    case .clip:
                        Button("Save") {
                            saving = true
                            problem = nil
                            Task {
                                problem = await saveClip(items, note, area)
                                saving = false
                            }
                        }
                        .disabled(!loaded || !items.canBeClip || saving)
                    case .task:
                        Button("Add") {
                            problem = addTask(text)
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .task {
            items = await load()
            text = items.taskText
            mode = items.suitsClip ? .clip : .task
            canSend = PhoneClips.uploader() != nil
            loaded = true
        }
    }

    @ViewBuilder private var clipSections: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                if let title = items.title {
                    Text(title).font(.headline).lineLimit(3)
                }
                if let url = items.clipURL {
                    Text(url.absoluteString).font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                } else if let words = items.clipText {
                    Text(words).font(.body).lineLimit(4)
                }
                if !loaded {
                    Label("Reading what was shared", systemImage: "hourglass").font(.footnote).foregroundStyle(.secondary)
                } else if !items.media.isEmpty {
                    Label(items.media.count == 1 ? "1 picture" : "\(items.media.count) pictures", systemImage: "photo")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if loaded, items.leftOutPictures > 0 {
                    Text(items.leftOutPictures == 1
                        ? "1 picture can't be read, or is over 50 MB, and is left out."
                        : "\(items.leftOutPictures) pictures can't be read, or are over 50 MB, and are left out.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        Section {
            TextField("Note", text: $note, axis: .vertical).lineLimit(2...6)
            Picker("Area", selection: $area) {
                ForEach(ClipEnvelope.Area.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } footer: {
            if loaded, !items.canBeClip {
                Text("There is no link, text or picture here that can be saved as a clip. Choose Task to keep it as a task.")
            } else {
                Text(canSend
                    ? "Perch sends it to your notebook's Clips folder now, or as soon as you are online."
                    : "Add the clip token in Perch, Settings, Clips. Until then clips wait on this iPhone.")
            }
        }
    }

    private var taskSection: some View {
        Section {
            TextField("Task", text: $text, axis: .vertical).lineLimit(3...8)
        } footer: {
            Text("The first line becomes the task. Use tomorrow, #Personal, or !p1 as usual.")
        }
    }
}
