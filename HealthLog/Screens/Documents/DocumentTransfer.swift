import CoreTransferable
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Out: the stored original as a shared file

/// The original of a stored document for a `ShareLink`: its name and type
/// are known at once, the bytes load only when a target asks for them. They
/// go to the system as data, so no copy of the file stays behind in the
/// app's temporary folder.
struct DocumentShareFile: Transferable {
    let filename: String
    let type: UTType
    let load: @Sendable () async throws -> Data

    /// The types the vault previews; every other file goes out as plain data
    /// under its own name.
    static let namedTypes: [UTType] = [.pdf, .jpeg, .png, .webP, .gif]

    static var transferRepresentation: some TransferRepresentation {
        original(.pdf)
        original(.jpeg)
        original(.png)
        original(.webP)
        original(.gif)
        DataRepresentation(exportedContentType: .data) { file in try await file.load() }
            .exportingCondition { file in !namedTypes.contains(file.type) }
            .suggestedFileName { file in file.filename }
    }

    private static func original(_ type: UTType) -> some TransferRepresentation<DocumentShareFile> {
        DataRepresentation(exportedContentType: type) { file in try await file.load() }
            .exportingCondition { file in file.type == type }
            .suggestedFileName { file in file.filename }
    }

    /// The name the file goes out under: its own, with the extension of its
    /// type where the name has none that fits.
    static func filename(_ stored: String?, type: UTType) -> String {
        let name = stored.flatMap { $0.isEmpty ? nil : $0 } ?? "document"
        guard let wanted = type.preferredFilenameExtension else { return name }
        if let own = UTType(filenameExtension: (name as NSString).pathExtension), own.conforms(to: type) { return name }
        return name + "." + wanted
    }
}

extension DocumentShareFile {
    /// The original of `document`, read through the store's session. `failed`
    /// hears of a read that did not work; a share sheet put away early is no
    /// failure.
    @MainActor
    init(document: InboundDocument, store: DocumentsStore, failed: @escaping @MainActor @Sendable () -> Void) {
        let type = UTType(mimeType: document.mimeType) ?? .data
        let id = document.id
        self.init(filename: Self.filename(document.filename, type: type), type: type) {
            try await Self.bytes(of: id, from: store, failed: failed)
        }
    }

    @MainActor
    private static func bytes(of id: String, from store: DocumentsStore, failed: @MainActor () -> Void) async throws -> Data {
        do {
            return try await store.original(id: id).0
        } catch {
            if !Task.isCancelled, !(error is CancellationError) { failed() }
            throw error
        }
    }
}

// MARK: - In: files dropped on the vault

/// One PDF or picture dropped on the vault. The dropped file is gone once the
/// drop is over, so its bytes are read while it is handed over; `nil` when
/// they could not be read, so the import can count it instead of losing it.
struct DroppedDocument: Transferable, Sendable, Equatable {
    let filename: String
    let data: Data?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .pdf) { received in DroppedDocument(reading: received.file) }
        FileRepresentation(importedContentType: .image) { received in DroppedDocument(reading: received.file) }
    }

    init(filename: String, data: Data?) {
        self.filename = filename
        self.data = data
    }

    init(reading url: URL) {
        self.init(filename: url.lastPathComponent, data: try? Data(contentsOf: url))
    }
}

/// How dropped files become uploads.
enum DocumentDropIntake {
    enum Form: Equatable {
        /// A type the server stores: the bytes go up as they are.
        case original(mimeType: String)
        /// A picture the server does not take (HEIC): it goes up as a JPEG,
        /// like one from the photo library.
        case jpeg
    }

    /// The form of a file, from its name and the extensions the server takes.
    static func form(filename: String, acceptedExtensions: [String]) -> Form {
        let ext = (filename as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let accepted = acceptedExtensions.map { ($0.hasPrefix(".") ? String($0.dropFirst()) : $0).lowercased() }
        // A PDF cannot be re-encoded: the server says itself if it takes none.
        guard let mimeType = type?.preferredMIMEType, accepted.contains(ext) || type == .pdf else { return .jpeg }
        return .original(mimeType: mimeType)
    }

    /// The name a re-encoded picture goes up under.
    static func jpegName(_ filename: String) -> String {
        let base = (filename as NSString).deletingPathExtension
        return (base.isEmpty ? "photo" : base) + ".jpg"
    }

    /// The uploads of one drop, and how many of its files could not be read.
    @MainActor
    static func drafts(
        from dropped: [DroppedDocument],
        acceptedExtensions: [String],
        episodeId: String?
    ) async -> (drafts: [DocumentUploadDraft], unreadable: Int) {
        var drafts: [DocumentUploadDraft] = []
        var unreadable = 0
        for file in dropped {
            if let draft = await draft(from: file, acceptedExtensions: acceptedExtensions, episodeId: episodeId) {
                drafts.append(draft)
            } else {
                unreadable += 1
            }
        }
        return (drafts, unreadable)
    }

    /// One dropped file as an upload; `nil` when its bytes or its picture
    /// could not be read.
    @MainActor
    private static func draft(
        from file: DroppedDocument,
        acceptedExtensions: [String],
        episodeId: String?
    ) async -> DocumentUploadDraft? {
        guard var data = file.data else { return nil }
        var filename = file.filename
        var mimeType = "image/jpeg"
        switch form(filename: filename, acceptedExtensions: acceptedExtensions) {
        case let .original(type):
            mimeType = type
        case .jpeg:
            // Off the main actor; only the finished JPEG comes back.
            guard let jpeg = await DocumentImageEncoder.jpeg(from: data) else { return nil }
            data = jpeg
            filename = jpegName(filename)
        }
        return DocumentUploadPreset.vault.draft(
            data: data,
            filename: filename,
            mimeType: mimeType,
            episodeIds: episodeId.map { [$0] } ?? []
        )
    }
}
