import Foundation

/// Saved stories: one JSON file per story under Application Support/Mirage/Stories, with each story's illustrations
/// in its own folder under Stories/Media. A scene may only reference an image inside its story's folder.
@MainActor
final class StoryLibrary {
    static let shared = StoryLibrary()
    static let maximumImageBytes = 25 * 1_024 * 1_024

    let root: URL
    private let fm = FileManager.default

    init(root: URL? = nil) {
        self.root = root ?? Paths.appSupport.appendingPathComponent("Stories", isDirectory: true)
    }

    func list() -> [StoryDocument] {
        guard let urls = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? StoryDocumentCodec.decode(Data(contentsOf: $0)) }
            .sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }

    func save(_ document: StoryDocument) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try StoryDocumentCodec.encode(document).write(to: fileURL(for: document.id), options: [.atomic])
    }

    func delete(id: String) throws {
        let url = fileURL(for: id)
        if fm.fileExists(atPath: url.path) { try fm.trashItem(at: url, resultingItemURL: nil) }
        let media = mediaDirectory(for: id)
        if fm.fileExists(atPath: media.path) { try fm.trashItem(at: media, resultingItemURL: nil) }
    }

    /// Copies a finished render into the story's own folder and returns the path to store on the scene.
    func adoptImage(at source: URL, storyID: String, sceneID: String) throws -> String {
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile != false, let size = values.fileSize, size > 0, size <= Self.maximumImageBytes else {
            throw StoryLibraryError.imageTooLarge
        }
        let directory = mediaDirectory(for: storyID)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(Self.safe(sceneID))-\(UUID().uuidString)").appendingPathExtension(source.pathExtension.isEmpty ? "png" : source.pathExtension)
        try fm.copyItem(at: source, to: destination)
        return destination.path
    }

    func removeImage(path: String, storyID: String) {
        guard let url = imageURL(for: path, storyID: storyID) else { return }
        try? fm.removeItem(at: url)
    }

    /// The image file for a scene reference, only when it lives inside this story's media folder.
    func imageURL(for reference: String?, storyID: String) -> URL? {
        guard let reference, reference.hasPrefix("/") else { return nil }
        let candidate = URL(fileURLWithPath: reference).resolvingSymlinksInPath().standardizedFileURL
        let directory = mediaDirectory(for: storyID).resolvingSymlinksInPath().standardizedFileURL
        guard candidate.path.hasPrefix(directory.path + "/"), fm.fileExists(atPath: candidate.path) else { return nil }
        return candidate
    }

    private func fileURL(for id: String) -> URL { root.appendingPathComponent(Self.safe(id)).appendingPathExtension("json") }

    private func mediaDirectory(for id: String) -> URL {
        root.appendingPathComponent("Media", isDirectory: true).appendingPathComponent(Self.safe(id), isDirectory: true)
    }

    private static func safe(_ value: String) -> String {
        Data(value.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    }
}

enum StoryLibraryError: LocalizedError {
    case imageTooLarge
    var errorDescription: String? { "The illustration is larger than the 25 MB a story may keep." }
}
